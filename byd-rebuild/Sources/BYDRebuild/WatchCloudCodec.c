#include "WatchCloudCodec.h"

#include <stdlib.h>
#include <string.h>
#include <limits.h>

/* A fixed, non-extensible intermediate program generated offline. No raw
 * opcodes are decoded at runtime. All addresses below name synthetic regions.
 */
typedef struct WcOperand {
    uint64_t imm;
    uint8_t reg, index, bits;
    int8_t ext;
    uint8_t shift, amount, kind;
} WcOperand;
typedef struct WcInstruction {
    uint8_t op, bits, condition, reserved;
    WcOperand p[4];
} WcInstruction;
#include "WatchCloudProgram.inc"
#include "WatchCloudTables.inc"

#define WC_INPUT UINT64_C(0x1000000)
#define WC_OUTPUT UINT64_C(0x1100000)
#define WC_KEY UINT64_C(0x1200000)
#define WC_STRUCT UINT64_C(0x1300000)
#define WC_STACK UINT64_C(0x2000000)
#define WC_STACK_SIZE 0x2000u
#define WC_STACK_TOP (WC_STACK + WC_STACK_SIZE)
#define WC_STEP_CAP 1000000u

typedef struct WcVM {
    uint64_t r[65]; /* x0..x30, sp, low64(v0)..low64(v31), zero */
    uint8_t stack[WC_STACK_SIZE], known[WC_STACK_SIZE];
    uint8_t input[16], output[16], output_known[16];
    const uint8_t *key;
    uint64_t cmp_a, cmp_b;
    uint32_t pc, cmp_bits, compared, fault;
    WatchCloudBlockStats stats;
} WcVM;

static const uint8_t *const wc_keys[4] = {
    wc_wb_enc0, wc_wb_enc1, wc_wb_dec0, wc_wb_dec1
};
static const uint8_t *const wc_maps[6] = {
    wc_T_PRE_IV0, wc_T_PRE_DATA_IN0, wc_T_PRE_DATA_OUT0,
    wc_T_PRE_IV1, wc_T_PRE_DATA_IN1, wc_T_PRE_DATA_OUT1
};

static uint64_t wc_mask(unsigned bits) {
    return bits >= 64 ? UINT64_MAX : (UINT64_C(1) << bits) - 1;
}
/* Sign extension / arithmetic shift use unsigned arithmetic only. This avoids
 * implementation-defined signed right shifts and signed overflow in C99.
 */
static uint64_t wc_sign_extend(uint64_t value, unsigned bits) {
    uint64_t sign = UINT64_C(1) << (bits - 1);
    value &= wc_mask(bits);
    return (value ^ sign) - sign;
}
static uint64_t wc_asr(uint64_t value, unsigned amount, unsigned bits) {
    uint64_t mask = wc_mask(bits);
    value &= mask;
    if (amount == 0) return value;
    if (amount >= bits) return (value >> (bits-1)) ? mask : 0;
    return (value >> amount) | ((value >> (bits-1)) ? (mask ^ (mask >> amount)) : 0);
}
static uint64_t wc_transform(uint64_t value, const WcOperand *p, unsigned bits) {
    if (p->ext > 0) value &= wc_mask((unsigned)p->ext);
    if (p->ext < 0) value = wc_sign_extend(value, (unsigned)-p->ext);
    switch (p->shift) {
        case 1: value <<= p->amount; break;
        case 2: value = (value & wc_mask(bits)) >> p->amount; break;
        case 3: value = wc_asr(value, p->amount, bits); break;
        case 4:
            if (p->amount) value = ((value >> p->amount) | (value << (bits-p->amount))) & wc_mask(bits);
            break;
        default: break;
    }
    return value;
}
static uint64_t wc_get(const WcVM *v, const WcOperand *p) {
    return v->r[p->reg] & wc_mask(p->bits);
}
static uint64_t wc_value(const WcVM *v, const WcOperand *p, unsigned bits) {
    return wc_transform(p->kind == 1 ? wc_get(v,p) : p->imm,p,bits);
}
static uint64_t wc_address(const WcVM *v, const WcOperand *p) {
    return v->r[p->reg] + wc_transform(v->r[p->index],p,64) + p->imm;
}
static void wc_put(WcVM *v, const WcOperand *p, uint64_t value) {
    if (p->reg != 64) v->r[p->reg] = value & wc_mask(p->bits);
}
static int wc_range(uint64_t address, unsigned width, uint64_t base, size_t size) {
    return address >= base && address-base <= size && width <= size-(size_t)(address-base);
}
static uint64_t wc_read(WcVM *v, uint64_t address, unsigned width) {
    const uint8_t *bytes = NULL, *known = NULL;
    size_t offset = 0;
    uint64_t result = 0;
    unsigned i;
    if (width == 0 || width > 8) { v->fault=1; return 0; }
    if (wc_range(address,width,0xb014,sizeof wc_rodata)) {
        bytes=wc_rodata; offset=(size_t)(address-0xb014);
    } else if (wc_range(address,width,0x7df80,sizeof wc_pointers)) {
        bytes=wc_pointers; offset=(size_t)(address-0x7df80);
    } else if (wc_range(address,width,WC_INPUT,16)) {
        bytes=v->input; offset=(size_t)(address-WC_INPUT);
    } else if (wc_range(address,width,WC_OUTPUT,16)) {
        bytes=v->output; known=v->output_known; offset=(size_t)(address-WC_OUTPUT);
    } else if (wc_range(address,width,WC_KEY,176)) {
        bytes=v->key; offset=(size_t)(address-WC_KEY);
        v->stats.key_bytes_read += width;
    } else if (wc_range(address,width,WC_STACK,WC_STACK_SIZE)) {
        bytes=v->stack; known=v->known; offset=(size_t)(address-WC_STACK);
    } else if (wc_range(address,width,WC_STRUCT,0x20)) {
        /* The frozen key struct has known bytes only at pointer +0 and bits +16. */
        if (address < WC_STRUCT+8 && width <= WC_STRUCT+8-address)
            return WC_KEY >> ((unsigned)(address-WC_STRUCT)*8);
        if (address >= WC_STRUCT+16 && address+width <= WC_STRUCT+20)
            return UINT64_C(128) >> ((unsigned)(address-WC_STRUCT-16)*8);
        v->fault=1; return 0;
    } else { v->fault=1; return 0; }
    for (i=0;i<width;i++) {
        if (known && !known[offset+i]) { v->fault=1; return 0; }
        result |= (uint64_t)bytes[offset+i] << (8*i);
    }
    return result;
}
static void wc_write(WcVM *v, uint64_t address, uint64_t value, unsigned width) {
    uint8_t *bytes, *known;
    size_t offset;
    unsigned i;
    if (width == 0 || width > 8) { v->fault=1; return; }
    if (wc_range(address,width,WC_STACK,WC_STACK_SIZE)) {
        bytes=v->stack; known=v->known; offset=(size_t)(address-WC_STACK);
    } else if (wc_range(address,width,WC_OUTPUT,16)) {
        bytes=v->output; known=v->output_known; offset=(size_t)(address-WC_OUTPUT);
    } else { v->fault=1; return; }
    for (i=0;i<width;i++) { bytes[offset+i]=(uint8_t)(value>>(8*i)); known[offset+i]=1; }
}
static int wc_condition(WcVM *v, unsigned condition) {
    uint64_t sign;
    if (!v->compared) { v->fault=1; return 0; }
    switch (condition) {
        case 1: return v->cmp_a == v->cmp_b;
        case 2: return v->cmp_a > v->cmp_b;
        case 3: return v->cmp_a < v->cmp_b;
        case 4: return v->cmp_a >= v->cmp_b;
        case 5:
            sign=UINT64_C(1) << (v->cmp_bits-1);
            return (v->cmp_a ^ sign) < (v->cmp_b ^ sign);
        default: v->fault=1; return 0;
    }
}
static WatchCloudStatus wc_run(WcVM *v, unsigned decrypt) {
    const WcInstruction *program = decrypt ? wc_ir_dec : wc_ir_enc;
    uint32_t entry = decrypt ? 0x5744u : 0x1a00u;
    uint32_t end = decrypt ? 0x942cu : 0x5744u;
    uint32_t dispatch = decrypt ? 0x5854u : 0x1b1cu;
    unsigned returned=0;
    v->pc=entry;
    while (!v->fault && !returned && v->stats.steps < WC_STEP_CAP) {
        const WcInstruction *i;
        const WcOperand *p;
        uint64_t a=0,b=0,c=0,result=0,address;
        unsigned bits,width,n;
        uint32_t next;
        if (v->pc < entry || v->pc >= end || (v->pc-entry)%4) { v->fault=1; break; }
        i=&program[(v->pc-entry)/4]; p=i->p; bits=i->bits; next=v->pc+4;
        v->stats.steps++;
        if (v->pc==dispatch) v->stats.dispatches++;
        switch (i->op) {
            case WC_OP_MOV: wc_put(v,p,wc_value(v,p+1,bits)); break;
            case WC_OP_ADD: case WC_OP_SUB: case WC_OP_MUL: case WC_OP_MSUB:
                a=wc_value(v,p+1,bits); b=wc_value(v,p+2,bits);
                result=i->op==WC_OP_ADD ? a+b : i->op==WC_OP_SUB ? a-b : a*b;
                if (i->op==WC_OP_MSUB) result=wc_value(v,p+3,bits)-a*b;
                wc_put(v,p,result); break;
            case WC_OP_LSL: case WC_OP_LSR: case WC_OP_ASR:
                a=wc_value(v,p+1,bits); b=wc_value(v,p+2,bits);
                if (b>=bits) { v->fault=1; break; }
                result=i->op==WC_OP_LSL ? a<<b : i->op==WC_OP_LSR ? a>>b : wc_asr(a,(unsigned)b,bits);
                wc_put(v,p,result); break;
            case WC_OP_UBFX: case WC_OP_UBFIZ:
                a=wc_value(v,p+1,bits); b=wc_value(v,p+2,bits); c=wc_value(v,p+3,bits);
                if (b>=bits || c==0 || c>bits || b+c>bits) { v->fault=1; break; }
                wc_put(v,p,i->op==WC_OP_UBFX ? (a>>b)&wc_mask((unsigned)c) : (a&wc_mask((unsigned)c))<<b); break;
            case WC_OP_UXTB: case WC_OP_UMOV:
                wc_put(v,p,wc_value(v,p+1,64)&255); break;
            case WC_OP_USHR: case WC_OP_SSHR: case WC_OP_SHL:
                a=wc_value(v,p+1,64); b=wc_value(v,p+2,64); result=0;
                if (b>=32) { v->fault=1; break; }
                for (n=0;n<2;n++) {
                    c=(a>>(32*n))&UINT32_MAX;
                    c=i->op==WC_OP_SHL ? c<<b : i->op==WC_OP_USHR ? c>>b : wc_asr(c,(unsigned)b,32);
                    result |= (c&UINT32_MAX)<<(32*n);
                }
                wc_put(v,p,result); break;
            case WC_OP_LDR: case WC_OP_LDRB: case WC_OP_LDRH: case WC_OP_LDP:
                address=wc_address(v,p+(i->op==WC_OP_LDP ? 2 : 1));
                width=i->op==WC_OP_LDRB ? 1 : i->op==WC_OP_LDRH ? 2 : bits/8;
                wc_put(v,p,wc_read(v,address,width));
                if (i->op==WC_OP_LDP) wc_put(v,p+1,wc_read(v,address+width,width));
                break;
            case WC_OP_STR: case WC_OP_STRB: case WC_OP_STP:
                address=wc_address(v,p+(i->op==WC_OP_STP ? 2 : 1));
                width=i->op==WC_OP_STRB ? 1 : bits/8;
                wc_write(v,address,wc_get(v,p),width);
                if (i->op==WC_OP_STP) wc_write(v,address+width,wc_value(v,p+1,bits),width);
                break;
            case WC_OP_CMP:
                v->cmp_a=wc_value(v,p,bits)&wc_mask(bits);
                v->cmp_b=wc_value(v,p+1,bits)&wc_mask(bits); v->cmp_bits=bits; v->compared=1;
                break;
            case WC_OP_CSEL: wc_put(v,p,wc_value(v,p+(wc_condition(v,i->condition) ? 1 : 2),bits)); break;
            case WC_OP_B: case WC_OP_BR:
                a=wc_value(v,p,64);
                if (a>UINT32_MAX) v->fault=1;
                else next=(uint32_t)a;
                break;
            case WC_OP_BC:
                if (wc_condition(v,i->condition)) {
                    a=wc_value(v,p,64);
                    if (a>UINT32_MAX) v->fault=1;
                    else next=(uint32_t)a;
                }
                break;
            case WC_OP_RET: returned=1; break;
            default: v->fault=1; break;
        }
        if (v->fault) break;
        v->pc=next;
    }
    v->stats.stack_restored=(uint32_t)(v->r[31]==WC_STACK_TOP);
    if (!returned || v->fault || !v->stats.stack_restored) {
        v->stats.fault_pc=v->pc; return WATCH_CLOUD_MODEL_FAULT;
    }
    {
        unsigned n;
        for (n=0;n<16;n++) if (!v->output_known[n]) {
            v->stats.fault_pc=v->pc; return WATCH_CLOUD_MODEL_FAULT;
        }
    }
    return WATCH_CLOUD_OK;
}

static int wc_overlap(const void *input, const void *output, size_t length) {
    uintptr_t a=(uintptr_t)input,b=(uintptr_t)output;
    return a!=b && ((a<b && b-a<length) || (b<a && a-b<length));
}
static void wc_clear(void *buffer, size_t length) {
    volatile uint8_t *p=(volatile uint8_t *)buffer;
    while (length--) *p++=0;
}

const char *watch_cloud_source_sha256(void) {
    return "7b81bdc7ab6a1e7163a2378a7e6ae170dc9f71ecfc3bcc7b7bd375074acf6cd9";
}
const char *watch_cloud_status_string(WatchCloudStatus status) {
    static const char *const names[] = {"ok","invalid_argument","buffer_too_small","overflow",
        "invalid_prefix","invalid_base64","invalid_length","invalid_padding","model_fault","allocation_failed"};
    return (unsigned)status<sizeof names/sizeof names[0] ? names[status] : "unknown_status";
}
WatchCloudStatus watch_cloud_map(WatchCloudMap map, const uint8_t *input, size_t length, uint8_t *output) {
    size_t n;
    if ((unsigned)map>=6 || (length && (!input || !output)) || wc_overlap(input,output,length))
        return WATCH_CLOUD_INVALID_ARGUMENT;
    for (n=0;n<length;n++) output[n]=wc_maps[map][input[n]];
    return WATCH_CLOUD_OK;
}
WatchCloudStatus watch_cloud_block(WatchCloudKey key, const uint8_t input[16],
                                  uint8_t output[16], WatchCloudBlockStats *stats) {
    WcVM vm;
    WatchCloudStatus status;
    unsigned n;
    if (stats) memset(stats,0,sizeof *stats);
    if ((unsigned)key>=4 || !input || !output) return WATCH_CLOUD_INVALID_ARGUMENT;
    memset(&vm,0,sizeof vm);
    for (n=0;n<31;n++) vm.r[n]=n;
    for (n=0;n<32;n++) vm.r[32+n]=n;
    vm.r[0]=WC_INPUT; vm.r[1]=WC_OUTPUT; vm.r[2]=WC_STRUCT; vm.r[31]=WC_STACK_TOP;
    memcpy(vm.input,input,16); vm.key=wc_keys[key];
    status=wc_run(&vm,(unsigned)key>=2);
    if (status==WATCH_CLOUD_OK) memcpy(output,vm.output,16);
    if (stats) *stats=vm.stats;
    wc_clear(&vm,sizeof vm);
    return status;
}
WatchCloudStatus watch_cloud_cbc(WatchCloudKey key, const uint8_t *input, size_t length,
                                const uint8_t iv[16], uint8_t *output) {
    uint8_t previous[16], block[16], result[16];
    size_t offset;
    unsigned j;
    WatchCloudStatus status=WATCH_CLOUD_OK;
    if ((unsigned)key>=4 || !iv || (length && (!input || !output)) || wc_overlap(input,output,length))
        return WATCH_CLOUD_INVALID_ARGUMENT;
    if (length%16) return WATCH_CLOUD_INVALID_LENGTH;
    memcpy(previous,iv,16);
    for (offset=0;offset<length;offset+=16) {
        memcpy(block,input+offset,16);
        if ((unsigned)key<2) for (j=0;j<16;j++) block[j]^=previous[j];
        status=watch_cloud_block(key,block,result,NULL);
        if (status!=WATCH_CLOUD_OK) break;
        if ((unsigned)key>=2) {
            for (j=0;j<16;j++) result[j]^=previous[j];
            memcpy(previous,block,16);
        } else memcpy(previous,result,16);
        memcpy(output+offset,result,16);
    }
    wc_clear(previous,16); wc_clear(block,16); wc_clear(result,16);
    return status;
}
WatchCloudStatus watch_cloud_encoded_capacity(size_t length, size_t *capacity) {
    size_t padded,groups;
    if (!capacity) return WATCH_CLOUD_INVALID_ARGUMENT;
    *capacity=0;
    if (length>SIZE_MAX-(16-length%16)) return WATCH_CLOUD_OVERFLOW;
    padded=length+(16-length%16);
    if (padded>SIZE_MAX-2) return WATCH_CLOUD_OVERFLOW;
    groups=(padded+2)/3;
    if (groups>(SIZE_MAX-2)/4) return WATCH_CLOUD_OVERFLOW;
    *capacity=2+groups*4; /* F + base64 + NUL */
    return WATCH_CLOUD_OK;
}
static const char wc_b64[]="ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
static void wc_base64_encode(const uint8_t *input,size_t length,char *output) {
    size_t p=0,n=0;
    while (p<length) {
        size_t remaining=length-p;
        uint32_t a=input[p++],b=remaining>1 ? input[p++] : 0,c=remaining>2 ? input[p++] : 0;
        uint32_t word=(a<<16)|(b<<8)|c;
        output[n++]=wc_b64[word>>18]; output[n++]=wc_b64[(word>>12)&63];
        output[n++]=remaining>1 ? wc_b64[(word>>6)&63] : '=';
        output[n++]=remaining>2 ? wc_b64[word&63] : '=';
    }
    output[n]='\0';
}
static int wc_b64_value(unsigned char ch) {
    if (ch>='A' && ch<='Z') return ch-'A';
    if (ch>='a' && ch<='z') return ch-'a'+26;
    if (ch>='0' && ch<='9') return ch-'0'+52;
    if (ch=='+') return 62;
    if (ch=='/') return 63;
    return -1;
}
/* Validate entire canonical spelling before a decoded buffer is allocated. */
static WatchCloudStatus wc_base64_size(const char *text,size_t length,size_t *decoded) {
    size_t p,tail=0;
    if (!length || length%4) return WATCH_CLOUD_INVALID_BASE64;
    if (text[length-1]=='=') tail++;
    if (text[length-2]=='=') tail++;
    for (p=0;p<length-tail;p++) if (wc_b64_value((unsigned char)text[p])<0) return WATCH_CLOUD_INVALID_BASE64;
    if (tail==1 && (wc_b64_value((unsigned char)text[length-2])&3)) return WATCH_CLOUD_INVALID_BASE64;
    if (tail==2 && (wc_b64_value((unsigned char)text[length-3])&15)) return WATCH_CLOUD_INVALID_BASE64;
    *decoded=length/4*3-tail;
    return WATCH_CLOUD_OK;
}
static void wc_base64_decode(const char *text,size_t length,uint8_t *output) {
    size_t p,n=0;
    for (p=0;p<length;p+=4) {
        uint32_t a=(uint32_t)wc_b64_value((unsigned char)text[p]);
        uint32_t b=(uint32_t)wc_b64_value((unsigned char)text[p+1]);
        uint32_t c=text[p+2]=='=' ? 0 : (uint32_t)wc_b64_value((unsigned char)text[p+2]);
        uint32_t d=text[p+3]=='=' ? 0 : (uint32_t)wc_b64_value((unsigned char)text[p+3]);
        uint32_t w=(a<<18)|(b<<12)|(c<<6)|d;
        output[n++]=(uint8_t)(w>>16);
        if (text[p+2]!='=') output[n++]=(uint8_t)(w>>8);
        if (text[p+3]!='=') output[n++]=(uint8_t)w;
    }
}
WatchCloudStatus watch_cloud_encode_f(const uint8_t *wrapped_utf8,size_t length,
                                     char *output,size_t capacity,size_t *output_length) {
    WatchCloudStatus status;
    size_t needed,padded,n;
    unsigned padding;
    uint8_t *buffer,iv[16];
    if (!output_length) return WATCH_CLOUD_INVALID_ARGUMENT;
    *output_length=0;
    if ((!wrapped_utf8 && length) || (!output && capacity)) return WATCH_CLOUD_INVALID_ARGUMENT;
    status=watch_cloud_encoded_capacity(length,&needed);
    if (status!=WATCH_CLOUD_OK) return status;
    *output_length=needed-1;
    if (capacity<needed || !output) return WATCH_CLOUD_BUFFER_TOO_SMALL;
    padding=(unsigned)(16-length%16); padded=length+padding;
    buffer=(uint8_t *)malloc(padded);
    if (!buffer) { *output_length=0; return WATCH_CLOUD_ALLOCATION_FAILED; }
    for (n=0;n<length;n++) buffer[n]=wc_T_PRE_DATA_IN0[wrapped_utf8[n]];
    memset(buffer+length,wc_rodata[0xb250-0xb014+padding],padding);
    memset(iv,wc_T_PRE_IV0[0],16);
    status=watch_cloud_cbc(WATCH_CLOUD_ENC0,buffer,padded,iv,buffer);
    if (status==WATCH_CLOUD_OK) {
        for (n=0;n<padded;n++) buffer[n]=wc_T_PRE_DATA_OUT0[buffer[n]];
        output[0]='F'; wc_base64_encode(buffer,padded,output+1);
    } else *output_length=0;
    wc_clear(buffer,padded); free(buffer);
    return status;
}
WatchCloudStatus watch_cloud_decode_f(const char *envelope,size_t length,
                                     uint8_t *output,size_t capacity,size_t *output_length) {
    WatchCloudStatus status;
    size_t bytes,n,plain;
    uint8_t *buffer,iv[16],padding;
    if (!output_length) return WATCH_CLOUD_INVALID_ARGUMENT;
    *output_length=0;
    if ((!envelope && length) || (!output && capacity)) return WATCH_CLOUD_INVALID_ARGUMENT;
    if (!length) return WATCH_CLOUD_INVALID_LENGTH;
    if (envelope[0]!='F') return WATCH_CLOUD_INVALID_PREFIX;
    status=wc_base64_size(envelope+1,length-1,&bytes);
    if (status!=WATCH_CLOUD_OK) return status;
    if (!bytes || bytes%16) return WATCH_CLOUD_INVALID_LENGTH;
    buffer=(uint8_t *)malloc(bytes);
    if (!buffer) return WATCH_CLOUD_ALLOCATION_FAILED;
    wc_base64_decode(envelope+1,length-1,buffer);
    for (n=0;n<bytes;n++) buffer[n]=wc_T_PRE_DATA_IN1[buffer[n]];
    memset(iv,wc_T_PRE_IV1[0],16);
    status=watch_cloud_cbc(WATCH_CLOUD_DEC0,buffer,bytes,iv,buffer);
    if (status!=WATCH_CLOUD_OK) goto done;
    for (n=0;n<bytes;n++) buffer[n]=wc_T_PRE_DATA_OUT1[buffer[n]];
    padding=buffer[bytes-1];
    if (!padding || padding>16 || padding>bytes) { status=WATCH_CLOUD_INVALID_PADDING; goto done; }
    for (n=bytes-padding;n<bytes;n++) if (buffer[n]!=padding) { status=WATCH_CLOUD_INVALID_PADDING; goto done; }
    plain=bytes-padding;
    *output_length=plain;
    if (capacity<plain || (!output && plain)) { status=WATCH_CLOUD_BUFFER_TOO_SMALL; goto done; }
    if (plain) memcpy(output,buffer,plain);
done:
    wc_clear(buffer,bytes); free(buffer);
    return status;
}
