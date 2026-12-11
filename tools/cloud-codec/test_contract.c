/* Standalone C99 known-answer and API-contract checks; no Python runtime. */
#include "../../ios/VehicleBridge/WatchCloudCodec.h"
#include <stdio.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

static unsigned checks;
#define CHECK(expr) do { checks++; if (!(expr)) { \
    fprintf(stderr,"FAIL line %d: %s\n",__LINE__,#expr); return 1; } } while (0)
static int filled(const uint8_t *p,size_t n,uint8_t value) {
    size_t j;for(j=0;j<n;j++) if(p[j]!=value) return 0;return 1;
}
static const char hello_encoded[]="FsFbBBn9/qw4cYEF9S1Jk6w==";
static const char app_plain[]=
    "{\"appVersion\":\"470\",\"softType\":\"0\",\"ostype\":\"and\",\"imei\":\"BANGCLE01234\","
    "\"mac\":\"00:00:00:00:00:00\",\"model\":\"WATCH\",\"sdk\":\"35\",\"serviceTime\":\"1758800000000\","
    "\"mod\":\"Xiaomi\",\"checkcode\":\"8c9f921072ed65b381a0b3a34906a616\"}";
static const char app_encoded[]=
    "FcP2mCMhuTTclKaBGJg2MyZx7Q4RxJlCF3oCp9UIvXPuGeLOFQ93P3Bu3wi0Ev+ODGvQBZ4HBclNJyg+TYablWIHzl4If8W5t6+rKcVkdz+IlNblRvIUfDfpN0TkdmZVK/ASxT3zWQcj0IFjsE64pkd0JnaOBlqb5M+PrAYZW0lsIPvtGd2yPgEz49/FN4QOm5sGhkURJJ/3HvWHEXYy0hDqNbc+eUeJMWANHzEUs036cdkZOetMBQGYLyvJzKn806gvh1Vozi7foo+0hn1yT16g9HdSjVLMGbrCMJ5pSK7M=";
static const uint8_t enc0_fixed[16]={0x9a,0x8c,0xf0,0x35,0x8b,0x55,0x38,0x1a,0xce,0x0f,0x16,0x60,0xd9,0x6b,0x24,0x1b};
static const uint8_t dec0_fixed[16]={0x78,0x64,0x17,0xc1,0xf8,0x81,0x5f,0x66,0x38,0x24,0xfa,0x2a,0xbf,0x0e,0x6f,0xd7};

int main(void) {
    static const struct { const char *text; WatchCloudStatus status; } errors[]={
        {"",WATCH_CLOUD_INVALID_LENGTH},{"F",WATCH_CLOUD_INVALID_BASE64},
        {"SAAAA",WATCH_CLOUD_INVALID_PREFIX},{"fAAAA",WATCH_CLOUD_INVALID_PREFIX},
        {"F!!!!",WATCH_CLOUD_INVALID_BASE64},{"FA===",WATCH_CLOUD_INVALID_BASE64},
        {"FAA=A",WATCH_CLOUD_INVALID_BASE64},{"FZh==",WATCH_CLOUD_INVALID_BASE64},
        {"FZm9=",WATCH_CLOUD_INVALID_BASE64},{"FZg==\n",WATCH_CLOUD_INVALID_BASE64},
        {"FAAAA",WATCH_CLOUD_INVALID_LENGTH},{"FZg==",WATCH_CLOUD_INVALID_LENGTH},
        {"FUJEulQZL55yPHP6zMFx27g==",WATCH_CLOUD_INVALID_PADDING},
        {"FgcFXxd5kLLzuI+WAaF6rBg==",WATCH_CLOUD_INVALID_PADDING},
        {"FLCQSnGSWKkts3iyL1SI62A==",WATCH_CLOUD_INVALID_PADDING},
        {"FQo53v7PmLlQl5qTxagdPGg==",WATCH_CLOUD_INVALID_PADDING}
    };
    static const size_t lengths[]={0,1,15,16,17,31,32,33,255,256,257,1024};
    uint8_t src[1024],out[2048],decoded[2048],alias[2048],iv[16]={0};
    char encoded[2048];
    size_t j,k,n,capacity;
    WatchCloudBlockStats stats;
    for(j=0;j<sizeof src;j++) src[j]=(uint8_t)j;
    CHECK(watch_cloud_block(WATCH_CLOUD_ENC0,src,out,&stats)==WATCH_CLOUD_OK);
    CHECK(memcmp(out,enc0_fixed,16)==0);
    CHECK(stats.steps==11421 && stats.dispatches==262 && stats.key_bytes_read==176 && stats.stack_restored==1 && stats.fault_pc==0);
    CHECK(watch_cloud_block(WATCH_CLOUD_DEC0,src,out,&stats)==WATCH_CLOUD_OK);
    CHECK(memcmp(out,dec0_fixed,16)==0);
    CHECK(stats.steps==11438 && stats.dispatches==262 && stats.key_bytes_read==176 && stats.stack_restored==1 && stats.fault_pc==0);
    CHECK(watch_cloud_encode_f((const uint8_t *)"hello",5,encoded,sizeof encoded,&n)==WATCH_CLOUD_OK);
    CHECK(n==strlen(hello_encoded) && strcmp(encoded,hello_encoded)==0);
    CHECK(watch_cloud_decode_f(hello_encoded,strlen(hello_encoded),decoded,sizeof decoded,&n)==WATCH_CLOUD_OK);
    CHECK(n==5 && memcmp(decoded,"hello",5)==0);
    CHECK(strlen(app_plain)==217 && strlen(app_encoded)==301);
    CHECK(watch_cloud_encode_f((const uint8_t *)app_plain,strlen(app_plain),encoded,sizeof encoded,&n)==WATCH_CLOUD_OK);
    CHECK(n==strlen(app_encoded) && strcmp(encoded,app_encoded)==0);
    CHECK(watch_cloud_decode_f(app_encoded,strlen(app_encoded),decoded,sizeof decoded,&n)==WATCH_CLOUD_OK);
    CHECK(n==strlen(app_plain) && memcmp(decoded,app_plain,n)==0);
    for(j=0;j<sizeof lengths/sizeof lengths[0];j++) {
        size_t length=lengths[j];
        CHECK(watch_cloud_encoded_capacity(length,&capacity)==WATCH_CLOUD_OK);
        CHECK(capacity==2+4*((length+16-length%16+2)/3));
        memset(encoded,0xa5,sizeof encoded);
        CHECK(watch_cloud_encode_f(src,length,encoded,capacity-1,&n)==WATCH_CLOUD_BUFFER_TOO_SMALL);
        CHECK(n==capacity-1 && filled((const uint8_t *)encoded,sizeof encoded,0xa5));
        CHECK(watch_cloud_encode_f(src,length,encoded,capacity,&n)==WATCH_CLOUD_OK);
        CHECK(n==capacity-1 && encoded[n]=='\0');
        memset(decoded,0xa5,sizeof decoded);
        CHECK(watch_cloud_decode_f(encoded,n,decoded,length,&k)==WATCH_CLOUD_OK);
        CHECK(k==length && memcmp(decoded,src,length)==0 && filled(decoded+length,sizeof decoded-length,0xa5));
        if(length) {
            memset(decoded,0xa5,sizeof decoded);
            CHECK(watch_cloud_decode_f(encoded,n,decoded,length-1,&k)==WATCH_CLOUD_BUFFER_TOO_SMALL);
            CHECK(k==length && filled(decoded,sizeof decoded,0xa5));
        }
        memcpy(alias,src,length);
        CHECK(watch_cloud_encode_f(alias,length,(char *)alias,sizeof alias,&k)==WATCH_CLOUD_OK);
        CHECK(k==n && memcmp(alias,encoded,n+1)==0);
        CHECK(watch_cloud_decode_f((const char *)alias,k,alias,sizeof alias,&k)==WATCH_CLOUD_OK);
        CHECK(k==length && memcmp(alias,src,length)==0);
    }
    for(j=0;j<sizeof errors/sizeof errors[0];j++) {
        memset(out,0xa5,sizeof out);n=999;
        CHECK(watch_cloud_decode_f(errors[j].text,strlen(errors[j].text),out,sizeof out,&n)==errors[j].status);
        CHECK(n==0 && filled(out,sizeof out,0xa5));
    }
    CHECK(watch_cloud_encoded_capacity(SIZE_MAX,&capacity)==WATCH_CLOUD_OVERFLOW && capacity==0);
    CHECK(watch_cloud_encode_f(src,SIZE_MAX,encoded,sizeof encoded,&n)==WATCH_CLOUD_OVERFLOW && n==0);
    CHECK(watch_cloud_encode_f(NULL,1,encoded,sizeof encoded,&n)==WATCH_CLOUD_INVALID_ARGUMENT && n==0);
    CHECK(watch_cloud_encode_f(src,1,encoded,sizeof encoded,NULL)==WATCH_CLOUD_INVALID_ARGUMENT);
    CHECK(watch_cloud_decode_f(NULL,1,out,sizeof out,&n)==WATCH_CLOUD_INVALID_ARGUMENT && n==0);
    CHECK(watch_cloud_decode_f(hello_encoded,strlen(hello_encoded),out,sizeof out,NULL)==WATCH_CLOUD_INVALID_ARGUMENT);
    CHECK(watch_cloud_cbc(WATCH_CLOUD_ENC0,NULL,0,iv,NULL)==WATCH_CLOUD_OK);
    CHECK(watch_cloud_cbc(WATCH_CLOUD_ENC0,src,17,iv,out)==WATCH_CLOUD_INVALID_LENGTH);
    CHECK(watch_cloud_cbc(WATCH_CLOUD_ENC0,src,16,iv,src+1)==WATCH_CLOUD_INVALID_ARGUMENT);
    CHECK(watch_cloud_map(WATCH_CLOUD_IN0,src,16,src+1)==WATCH_CLOUD_INVALID_ARGUMENT);
    CHECK(watch_cloud_map(WATCH_CLOUD_IN0,NULL,0,NULL)==WATCH_CLOUD_OK);
    CHECK(watch_cloud_block((WatchCloudKey)4,src,out,&stats)==WATCH_CLOUD_INVALID_ARGUMENT);
    CHECK(stats.steps==0 && stats.dispatches==0 && stats.key_bytes_read==0 && stats.stack_restored==0 && stats.fault_pc==0);
    CHECK(strcmp(watch_cloud_status_string(WATCH_CLOUD_INVALID_PADDING),"invalid_padding")==0);
    CHECK(strcmp(watch_cloud_status_string((WatchCloudStatus)-1),"unknown_status")==0);
    printf("PASS C99 contract: %u assertions; hello/appVersion encode+decode embedded expected; boundaries/alias/errors\n",checks);
    return 0;
}
