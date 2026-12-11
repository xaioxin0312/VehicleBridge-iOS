#include "LegacyKeyProtocol.h"
#include <string.h>
#include <limits.h>

static uint16_t be16(const uint8_t *p) { return (uint16_t)(((uint16_t)p[0] << 8) | p[1]); }
static uint32_t be32(const uint8_t *p) { return ((uint32_t)p[0] << 24) | ((uint32_t)p[1] << 16) | ((uint32_t)p[2] << 8) | p[3]; }
static void put16(uint8_t *p, uint16_t v) { p[0] = (uint8_t)(v >> 8); p[1] = (uint8_t)v; }
static void put32(uint8_t *p, uint32_t v) { p[0]=(uint8_t)(v>>24); p[1]=(uint8_t)(v>>16); p[2]=(uint8_t)(v>>8); p[3]=(uint8_t)v; }
void lk_secure_zero(void *data, size_t size) { volatile uint8_t *p=(volatile uint8_t *)data; if (!p) return; while (size--) *p++=0; }
uint8_t lk_crc8(const uint8_t *data, size_t size) {
    uint8_t crc=0; size_t i; unsigned b;
    for (i=0;i<size;i++) { crc^=data[i]; for(b=0;b<8;b++) crc=(uint8_t)((crc&0x80u)?(unsigned)crc*2u^7u:(unsigned)crc*2u); }
    return crc;
}
uint32_t lk_crc32(const uint8_t *data, size_t size) {
    uint32_t crc=UINT32_MAX; size_t i; unsigned b;
    for(i=0;i<size;i++) { crc^=data[i]; for(b=0;b<8;b++) crc=(crc>>1)^((crc&1u)?UINT32_C(0xedb88320):0u); }
    return ~crc;
}
static int prime16(uint16_t v) {
    uint32_t d;
    if(v<2) return 0;
    if(!(v&1u)) return v==2;
    for(d=3;d*d<=(uint32_t)v;d+=2) if(v%d==0) return 0;
    return 1;
}
uint16_t lk_modpow(uint16_t base, uint16_t exponent, uint16_t modulus) {
    uint32_t a, result=1;
    if(!modulus) return 0;
    a=(uint32_t)base%modulus;
    while(exponent) { if(exponent&1u) result=(result*a)%modulus; a=(a*a)%modulus; exponent=(uint16_t)(exponent>>1); }
    return (uint16_t)result;
}
LKStatus lk_ka_init(LKKA *ka,uint16_t p1,uint16_t p2,uint16_t exponent) {
    LKKA tmp;
    if(!ka) return LK_ERR_ARGUMENT;
    if(p1<11 || p2<11 || p1==p2 || exponent<2 || !prime16(p1) || !prime16(p2)) return LK_ERR_PARAMETERS;
    tmp.p1=p1;tmp.p2=p2;tmp.exponent=exponent;tmp.g1=lk_modpow(p1,exponent,p2);*ka=tmp;
    return LK_OK;
}
static int valid_ka(const LKKA *ka) {
    LKKA tmp;
    return ka && lk_ka_init(&tmp,ka->p1,ka->p2,ka->exponent)==LK_OK && tmp.g1==ka->g1;
}
LKStatus lk_derive_keys(const LKKA *ka,uint16_t g2,LKKeys *keys) {
    LKKeys tmp; uint8_t b[2]; uint16_t values[4];unsigned i;
    if(!ka || !keys) return LK_ERR_ARGUMENT;
    if(!valid_ka(ka) || !g2) return LK_ERR_PARAMETERS;
    values[0]=lk_modpow(g2,ka->exponent,ka->p2); values[1]=(uint16_t)(ka->p1^ka->p2);values[2]=ka->g1;values[3]=g2;
    for(i=0;i<4;i++) {put16(b,values[i]);tmp.word[i]=lk_crc32(b,2);} *keys=tmp;
    lk_secure_zero(values,sizeof values);lk_secure_zero(&tmp,sizeof tmp);return LK_OK;
}
static void tea(uint32_t *v0,uint32_t *v1,const LKKeys *k,int decrypt) {
    uint32_t a=*v0,b=*v1,s=decrypt?UINT32_C(0x78dde6e4):0u;unsigned r;
    for(r=0;r<4;r++) {
        if(decrypt) {
            b-=((a<<4)+k->word[2])^(a+s)^((a>>5)+k->word[3]);
            a-=((b<<4)+k->word[0])^(b+s)^((b>>5)+k->word[1]); s-=UINT32_C(0x9e3779b9);
        } else {
            s+=UINT32_C(0x9e3779b9);a+=((b<<4)+k->word[0])^(b+s)^((b>>5)+k->word[1]);
            b+=((a<<4)+k->word[2])^(a+s)^((a>>5)+k->word[3]);
        }
    } *v0=a;*v1=b;
}
static LKStatus crypt16(const LKKeys *keys,const uint8_t *in,size_t size,uint8_t *out,size_t capacity,int decrypt) {
    uint8_t tmp[16];uint32_t c0=UINT32_MAX,c1=UINT32_MAX,a,b,n0,n1;unsigned i;
    if(!keys || !in || !out) return LK_ERR_ARGUMENT;
    if(size!=16 || capacity<16) return LK_ERR_LENGTH;
    for(i=0;i<16;i+=8) {
        a=be32(in+i);b=be32(in+i+4);
        if(decrypt) {n0=a;n1=b;tea(&a,&b,keys,1);a^=c0;b^=c1;c0=n0;c1=n1;}
        else {a^=c0;b^=c1;tea(&a,&b,keys,0);c0=a;c1=b;}
        put32(tmp+i,a);put32(tmp+i+4,b);
    } memcpy(out,tmp,16);lk_secure_zero(tmp,sizeof tmp);return LK_OK;
}
LKStatus lk_encrypt16(const LKKeys *k,const uint8_t *p,size_t n,uint8_t *o,size_t c) {return crypt16(k,p,n,o,c,0);}
LKStatus lk_decrypt16(const LKKeys *k,const uint8_t *p,size_t n,uint8_t *o,size_t c) {return crypt16(k,p,n,o,c,1);}
static int hexval(unsigned char c) {
    if(c>='0'&&c<='9') return c-'0';
    if(c>='a'&&c<='f') return c-'a'+10;
    if(c>='A'&&c<='F') return c-'A'+10;
    return -1;
}
LKStatus lk_pwd14_from_hex(const char *hex,size_t size,uint8_t *out,size_t capacity) {
    uint8_t b[16];size_t i;int hi,lo;
    if(!hex || !out) return LK_ERR_ARGUMENT;
    if((size!=28 && size!=32)||capacity<14) return LK_ERR_LENGTH;
    for(i=0;i<size/2;i++) {hi=hexval((unsigned char)hex[i*2]);lo=hexval((unsigned char)hex[i*2+1]);if(hi<0 || lo<0){lk_secure_zero(b,sizeof b);return LK_ERR_PARAMETERS;}b[i]=(uint8_t)(hi*16+lo);}
    if(size==32) put32(b+10,lk_crc32(b+10,6));
    memcpy(out,b,14);lk_secure_zero(b,sizeof b);return LK_OK;
}
static LKStatus credentials(const uint8_t *uid,size_t un,const uint8_t *pwd,size_t pn) {
    if(!uid || !pwd) return LK_ERR_ARGUMENT;
    return un==11 && pn==14?LK_OK:LK_ERR_LENGTH;
}
LKStatus lk_credential_crc(const uint8_t *uid,size_t un,const uint8_t *pwd,size_t pn,uint32_t *out) {
    uint8_t b[25];LKStatus s=credentials(uid,un,pwd,pn);
    if(!out) return LK_ERR_ARGUMENT;
    if(s!=LK_OK) return s;
    memcpy(b,uid,11);memcpy(b+11,pwd,14);*out=lk_crc32(b,25);lk_secure_zero(b,sizeof b);return LK_OK;
}
LKStatus lk_verify_value(const LKKA *ka,const uint8_t *uid,size_t un,const uint8_t *pwd,size_t pn,uint32_t *out) {
    uint8_t b[29];LKStatus s=credentials(uid,un,pwd,pn);
    if(!ka||!out) return LK_ERR_ARGUMENT;
    if(s!=LK_OK) return s;
    if(!valid_ka(ka)) return LK_ERR_PARAMETERS;
    put32(b,ka->g1);memcpy(b+4,uid,11);memcpy(b+15,pwd,14);*out=lk_crc32(b,29);lk_secure_zero(b,sizeof b);return LK_OK;
}
static void frame_init(uint8_t b[20],uint8_t encrypted,uint8_t type) {
    memset(b,0xff,20);b[0]=encrypted?0x5b:0x5a;b[1]=encrypted?0xb5:0xa5;b[2]=type;b[18]=0xf5;b[19]=0xfa;
}
static void frame_finish(uint8_t b[20],const LKKeys *keys) {b[17]=lk_crc8(b,17);if(keys) (void)lk_encrypt16(keys,b+2,16,b+2,16);}
LKStatus lk_wake_frame(uint8_t *out,size_t capacity) {
    static const uint8_t b[7]={0x5a,0xa5,0xd5,0,0,0xf5,0xfa};
    if(!out) return LK_ERR_ARGUMENT;
    if(capacity<7) return LK_ERR_LENGTH;
    memcpy(out,b,7);return LK_OK;
}
LKStatus lk_version_frame(const uint8_t *nonce,size_t size,uint8_t *out,size_t capacity) {
    uint8_t b[20];
    if(!nonce||!out) return LK_ERR_ARGUMENT;
    if(size!=13 || capacity<20) return LK_ERR_LENGTH;
    frame_init(b,0,0xd1);b[3]=1;memcpy(b+4,nonce,13);frame_finish(b,0);memcpy(out,b,20);return LK_OK;
}
LKStatus lk_ka_frame(const LKKA *ka,const uint8_t *noise,size_t size,uint8_t *out,size_t capacity) {
    uint8_t b[20];
    if(!ka||!noise||!out) return LK_ERR_ARGUMENT;
    if(size!=6||capacity<20) return LK_ERR_LENGTH;
    if(!valid_ka(ka)) return LK_ERR_PARAMETERS;
    frame_init(b,0,0xd0);b[3]=noise[0];b[4]=noise[1];put16(b+5,ka->p1);b[7]=noise[2];b[8]=noise[3];put16(b+9,ka->p2);b[11]=noise[4];b[12]=noise[5];put16(b+13,ka->g1);frame_finish(b,0);memcpy(out,b,20);return LK_OK;
}
LKStatus lk_user_frame(const LKKeys *keys,const uint8_t *uid,size_t size,uint8_t *out,size_t capacity) {
    uint8_t b[20];
    if(!keys||!uid||!out) return LK_ERR_ARGUMENT;
    if(size!=11||capacity<20) return LK_ERR_LENGTH;
    frame_init(b,1,0xe1);memcpy(b+3,uid,11);frame_finish(b,keys);memcpy(out,b,20);lk_secure_zero(b,sizeof b);return LK_OK;
}
LKStatus lk_password_frame(const LKKeys *keys,const uint8_t *pwd,size_t size,uint8_t *out,size_t capacity) {
    uint8_t b[20];
    if(!keys||!pwd||!out) return LK_ERR_ARGUMENT;
    if(size!=14||capacity<20) return LK_ERR_LENGTH;
    frame_init(b,1,0xe2);memcpy(b+3,pwd,14);frame_finish(b,keys);memcpy(out,b,20);lk_secure_zero(b,sizeof b);return LK_OK;
}
LKStatus lk_control_frame(const LKKeys *keys,const uint8_t *uid,size_t un,const uint8_t *pwd,size_t pn,uint8_t cmd,uint16_t serial,uint8_t *out,size_t capacity) {
    uint8_t b[20];uint32_t crc;LKStatus s;
    if(!keys||!out) return LK_ERR_ARGUMENT;
    if(capacity<20) return LK_ERR_LENGTH;
    s=lk_credential_crc(uid,un,pwd,pn,&crc);if(s!=LK_OK) return s;
    frame_init(b,1,0xe5);b[3]=cmd;put16(b+4,serial);b[6]=cmd==3?0:0xff;put32(b+13,crc);frame_finish(b,keys);memcpy(out,b,20);lk_secure_zero(b,sizeof b);return LK_OK;
}
LKStatus lk_native_serial_next(uint32_t current,uint32_t *next,uint16_t *wire) {
    uint32_t v;
    if(!next||!wire) return LK_ERR_ARGUMENT;
    if(current>65536u) return LK_ERR_PARAMETERS;
    v=current>=65536u?1u:current+1u;*next=v;*wire=(uint16_t)v;return LK_OK;
}
LKStatus lk_parse_receive(const LKKeys *keys,const uint8_t *frame,size_t size,LKPayload *out) {
    LKPayload tmp;uint8_t check[17];
    if(!frame||!out) return LK_ERR_ARGUMENT;
    if(size!=20) return LK_ERR_LENGTH;
    if(frame[0]==0xa5 && frame[1]==0x5a) tmp.encrypted=0;
    else if(frame[0]==0xb5 && frame[1]==0x5b) tmp.encrypted=1;
    else return LK_ERR_HEADER;
    if(frame[18]!=0xf5 || frame[19]!=0xfa) return LK_ERR_TAIL;
    if(tmp.encrypted) {if(!keys) return LK_ERR_NO_KEYS;(void)lk_decrypt16(keys,frame+2,16,tmp.data,16);}
    else memcpy(tmp.data,frame+2,16);
    check[0]=frame[0];check[1]=frame[1];memcpy(check+2,tmp.data,15);
    if(lk_crc8(check,17)!=tmp.data[15]) {lk_secure_zero(&tmp,sizeof tmp);lk_secure_zero(check,sizeof check);return LK_ERR_CRC;}
    *out=tmp;lk_secure_zero(&tmp,sizeof tmp);lk_secure_zero(check,sizeof check);return LK_OK;
}
LKStatus lk_parse_version(const uint8_t *p,size_t n,uint8_t *out) {
    if(!p||!out) return LK_ERR_ARGUMENT;
    if(n<2) return LK_ERR_LENGTH;
    if(p[0]!=0x22) return LK_ERR_TYPE;
    *out=p[1];return LK_OK;
}
LKStatus lk_parse_ka(const uint8_t *p,size_t n,LKKAReply *out) {
    LKKAReply tmp;
    if(!p||!out) return LK_ERR_ARGUMENT;
    if(n<9) return LK_ERR_LENGTH;
    if(p[0]!=0x20) return LK_ERR_TYPE;
    tmp.g2=be16(p+3);tmp.verify=be32(p+5);*out=tmp;return LK_OK;
}
LKStatus lk_parse_auth(const uint8_t *p,size_t n,uint8_t *out) {
    if(!p||!out) return LK_ERR_ARGUMENT;
    if(n<3) return LK_ERR_LENGTH;
    if(p[0]!=0x21 || p[1]!=0xe2) return LK_ERR_TYPE;
    *out=p[2];return LK_OK;
}
LKStatus lk_parse_control(const uint8_t *p,size_t n,LKControlReply *out) {
    LKControlReply tmp;
    if(!p||!out) return LK_ERR_ARGUMENT;
    if(n<4) return LK_ERR_LENGTH;
    if(p[0]!=0x24 || p[1]!=0xe5) return LK_ERR_TYPE;
    tmp.echo=p[2];tmp.result=p[3];*out=tmp;return LK_OK;
}

void lk_config_defaults(LKConfig *c) {
    if(!c) return;
    memset(c,0,sizeof *c);c->version_timeout_ms=900;c->ka_timeout_ms=900;c->auth_timeout_ms=1600;c->write_timeout_ms=1000;
}
void lk_session_clear(LKSession *s) {if(s) lk_secure_zero(s,sizeof *s);}
static LKStatus fail(LKSession *s,LKStatus reason) {
    s->stage=LK_STAGE_FAILED;s->failure=reason;s->keys_ready=0;lk_secure_zero(&s->keys,sizeof s->keys);lk_secure_zero(&s->ka,sizeof s->ka);lk_secure_zero(&s->config,sizeof s->config);return reason;
}
static int writing(LKStage s) {
    return s==LK_STAGE_WAKE1_WRITE||s==LK_STAGE_WAKE2_WRITE||s==LK_STAGE_VERSION_WRITE||s==LK_STAGE_KA_WRITE||s==LK_STAGE_USER_WRITE||s==LK_STAGE_PASSWORD_WRITE||s==LK_STAGE_CONTROL_WRITE;
}
static int waiting(LKStage s) {return s==LK_STAGE_VERSION_WAIT||s==LK_STAGE_KA_WAIT||s==LK_STAGE_AUTH_WAIT||s==LK_STAGE_CONTROL_WAIT;}
static uint64_t after(uint64_t now,uint32_t delta) {return UINT64_MAX-now<delta?UINT64_MAX:now+delta;}
LKStatus lk_session_tick(LKSession *s,uint64_t now) {
    if(!s) return LK_ERR_ARGUMENT;
    if(s->stage==LK_STAGE_IDLE) return LK_ERR_STATE;
    if(s->stage==LK_STAGE_FAILED) return s->failure;
    if(now<s->last_ms) return fail(s,LK_ERR_CLOCK);
    s->last_ms=now;
    if((writing(s->stage)||waiting(s->stage))&&now>=s->deadline_ms) return fail(s,LK_ERR_TIMEOUT);
    return LK_OK;
}
LKStatus lk_session_start(LKSession *s,const LKConfig *c,uint64_t epoch,uint64_t now) {
    LKKA ka;LKConfig copy;LKStatus status;
    if(!s||!c||!epoch) return LK_ERR_ARGUMENT;
    if(!c->version_timeout_ms||!c->ka_timeout_ms||!c->auth_timeout_ms||!c->write_timeout_ms||c->require_verify_match>1) return LK_ERR_PARAMETERS;
    status=lk_ka_init(&ka,c->p1,c->p2,c->exponent);if(status!=LK_OK) return status;
    copy=*c;lk_session_clear(s);s->config=copy;s->ka=ka;s->epoch=epoch;s->last_ms=now;s->ready_ms=now;s->stage=LK_STAGE_WAKE1_READY;
    lk_secure_zero(&copy,sizeof copy);return LK_OK;
}
LKStatus lk_session_poll(LKSession *s,uint64_t now,uint8_t *out,size_t capacity,size_t *size,LKWriteToken *token) {
    LKStatus status;uint8_t b[20];size_t count=20;LKStage next;
    if(size) *size=0;
    if(token) memset(token,0,sizeof *token);
    if(!s||!out||!size||!token) return LK_ERR_ARGUMENT;
    status=lk_session_tick(s,now);if(status!=LK_OK) return status;
    if(now<s->ready_ms) return LK_NOT_READY;
    switch(s->stage) {
    case LK_STAGE_WAKE1_READY:status=lk_wake_frame(b,sizeof b);count=7;next=LK_STAGE_WAKE1_WRITE;break;
    case LK_STAGE_WAKE2_READY:status=lk_wake_frame(b,sizeof b);count=7;next=LK_STAGE_WAKE2_WRITE;break;
    case LK_STAGE_VERSION_READY:status=lk_version_frame(s->config.version_nonce,13,b,sizeof b);next=LK_STAGE_VERSION_WRITE;break;
    case LK_STAGE_KA_READY:status=lk_ka_frame(&s->ka,s->config.ka_noise,6,b,sizeof b);next=LK_STAGE_KA_WRITE;break;
    case LK_STAGE_USER_READY:status=lk_user_frame(&s->keys,s->config.uid,11,b,sizeof b);next=LK_STAGE_USER_WRITE;break;
    case LK_STAGE_PASSWORD_READY:status=lk_password_frame(&s->keys,s->config.pwd,14,b,sizeof b);next=LK_STAGE_PASSWORD_WRITE;break;
    case LK_STAGE_CONTROL_READY:status=lk_control_frame(&s->keys,s->config.uid,11,s->config.pwd,14,s->control_command,s->control_serial,b,sizeof b);next=LK_STAGE_CONTROL_WRITE;break;
    default:return LK_NOT_READY;
    }
    if(status!=LK_OK) {lk_secure_zero(b,sizeof b);return fail(s,status);}
    if(capacity<count) {lk_secure_zero(b,sizeof b);return LK_ERR_LENGTH;}
    if(s->write_sequence==UINT32_MAX) {lk_secure_zero(b,sizeof b);return fail(s,LK_ERR_STATE);}
    memcpy(out,b,count);lk_secure_zero(b,sizeof b);*size=count;s->write_sequence++;token->epoch=s->epoch;token->sequence=s->write_sequence;
    s->stage=next;s->deadline_ms=after(now,s->config.write_timeout_ms);return LK_OK;
}
LKStatus lk_session_write_result(LKSession *s,LKWriteToken token,uint8_t completed,uint64_t now) {
    LKStatus status;
    if(!s) return LK_ERR_ARGUMENT;
    if(token.epoch!=s->epoch||token.sequence!=s->write_sequence||!writing(s->stage)) return LK_IGNORED;
    status=lk_session_tick(s,now);if(status!=LK_OK) return status;
    if(completed!=1) return fail(s,LK_ERR_WRITE);
    switch(s->stage) {
    case LK_STAGE_WAKE1_WRITE:s->stage=LK_STAGE_WAKE2_READY;s->ready_ms=after(now,200);break;
    case LK_STAGE_WAKE2_WRITE:s->stage=LK_STAGE_VERSION_READY;s->ready_ms=after(now,400);break;
    case LK_STAGE_VERSION_WRITE:s->stage=LK_STAGE_VERSION_WAIT;s->deadline_ms=after(now,s->config.version_timeout_ms);break;
    case LK_STAGE_KA_WRITE:s->stage=LK_STAGE_KA_WAIT;s->deadline_ms=after(now,s->config.ka_timeout_ms);break;
    case LK_STAGE_USER_WRITE:s->stage=LK_STAGE_PASSWORD_READY;s->ready_ms=after(now,180);break;
    case LK_STAGE_PASSWORD_WRITE:s->stage=LK_STAGE_AUTH_WAIT;s->deadline_ms=after(now,s->config.auth_timeout_ms);break;
    case LK_STAGE_CONTROL_WRITE:s->stage=LK_STAGE_CONTROL_WAIT;s->deadline_ms=after(now,s->control_timeout_ms);break;
    default:return LK_ERR_STATE;
    }return LK_OK;
}
LKStatus lk_session_queue_control(LKSession *s,uint8_t command,uint16_t serial,uint64_t operation_id,uint32_t timeout,uint64_t now) {
    LKStatus status;
    if(!s||!operation_id||!timeout) return LK_ERR_ARGUMENT;
    status=lk_session_tick(s,now);if(status!=LK_OK) return status;
    if(s->stage!=LK_STAGE_AUTHENTICATED||!s->keys_ready) return LK_ERR_STATE;
    if(operation_id<=s->operation_id) return LK_ERR_PARAMETERS;
    s->operation_id=operation_id;s->control_command=command;s->control_serial=serial;s->control_timeout_ms=timeout;s->stage=LK_STAGE_CONTROL_READY;s->ready_ms=now;return LK_OK;
}
static LKStatus remember(LKSession *s,const uint8_t *p) {
    unsigned i;
    for(i=0;i<s->ack_count;i++) if(!memcmp(s->ack_cache[i],p,15)) return LK_IGNORED;
    if(s->ack_count==LK_ACK_CACHE_ENTRIES) return fail(s,LK_ERR_REPLAY_FULL);
    memcpy(s->ack_cache[s->ack_count++],p,15);return LK_OK;
}
LKStatus lk_session_receive(LKSession *s,uint64_t epoch,const uint8_t *frame,size_t size,uint64_t now,LKEvent *event) {
    LKStatus status;LKPayload p;LKKAReply ka;LKControlReply ctrl;uint32_t expected;uint8_t value;
    if(event) memset(event,0,sizeof *event);
    if(!s||!frame||!event) return LK_ERR_ARGUMENT;
    if(epoch!=s->epoch) return LK_IGNORED;
    status=lk_session_tick(s,now);if(status!=LK_OK) return status;
    status=lk_parse_receive(s->keys_ready?&s->keys:0,frame,size,&p);if(status!=LK_OK) return status;
    if((p.data[0]==0x21&&p.data[1]==0xe2)||(p.data[0]==0x24&&p.data[1]==0xe5)) {
        status=remember(s,p.data);if(status!=LK_OK) {lk_secure_zero(&p,sizeof p);return status;}
    }
    status=LK_IGNORED;
    if(s->stage==LK_STAGE_VERSION_WAIT&&lk_parse_version(p.data,16,&value)==LK_OK) {
        if(value!=1) status=fail(s,LK_ERR_VERSION);
        else {event->kind=LK_EVENT_VERSION;event->version=value;s->stage=LK_STAGE_KA_READY;s->ready_ms=after(now,200);status=LK_OK;}
    } else if(s->stage==LK_STAGE_KA_WAIT&&lk_parse_ka(p.data,16,&ka)==LK_OK) {
        if(!ka.g2||!ka.verify||ka.verify==UINT32_MAX) status=fail(s,LK_ERR_PARAMETERS);
        else {
            (void)lk_verify_value(&s->ka,s->config.uid,11,s->config.pwd,14,&expected);s->verify_matches=(uint8_t)(expected==ka.verify);
            if(s->config.require_verify_match&&!s->verify_matches) status=fail(s,LK_ERR_VERIFY);
            else {
                status=lk_derive_keys(&s->ka,ka.g2,&s->keys);
                if(status!=LK_OK) status=fail(s,status);
                else {s->keys_ready=1;s->stage=LK_STAGE_USER_READY;s->ready_ms=after(now,180);event->kind=LK_EVENT_KA;event->g2=ka.g2;event->verify=ka.verify;event->verify_matches=s->verify_matches;}
            }
        }
    } else if(s->stage==LK_STAGE_AUTH_WAIT&&lk_parse_auth(p.data,16,&value)==LK_OK) {
        event->result=value;event->verify_matches=s->verify_matches;status=LK_OK;
        if(value==1) {event->kind=LK_EVENT_AUTHENTICATED;s->stage=LK_STAGE_AUTHENTICATED;}
        else {event->kind=LK_EVENT_AUTH_REJECTED;(void)fail(s,LK_ERR_STATE);}
    } else if(s->stage==LK_STAGE_CONTROL_WAIT&&lk_parse_control(p.data,16,&ctrl)==LK_OK&&ctrl.echo==s->control_command) {
        event->kind=LK_EVENT_CONTROL_RECEIPT;event->operation_id=s->operation_id;event->echo=ctrl.echo;event->result=ctrl.result;
        s->stage=LK_STAGE_AUTHENTICATED;status=LK_OK;
    }
    if(event->kind!=LK_EVENT_NONE) event->epoch=s->epoch;
    lk_secure_zero(&p,sizeof p);return status;
}
const char *lk_status_name(LKStatus s) {
    switch(s) {
    case LK_OK:return "ok";case LK_IGNORED:return "ignored";case LK_NOT_READY:return "not_ready";
    case LK_ERR_ARGUMENT:return "argument";case LK_ERR_LENGTH:return "length";case LK_ERR_HEADER:return "header";
    case LK_ERR_TAIL:return "tail";case LK_ERR_CRC:return "crc";case LK_ERR_NO_KEYS:return "no_keys";
    case LK_ERR_TYPE:return "type";case LK_ERR_PARAMETERS:return "parameters";case LK_ERR_STATE:return "state";
    case LK_ERR_TIMEOUT:return "timeout";case LK_ERR_WRITE:return "write";case LK_ERR_CLOCK:return "clock";
    case LK_ERR_VERSION:return "version";case LK_ERR_VERIFY:return "verify";case LK_ERR_REPLAY_FULL:return "replay_cache_full";
    default:return "unknown";
    }
}
