#include "../../ios/VehicleBridge/LegacyKeyProtocol.h"
#include <assert.h>
#include <stdio.h>
#include <string.h>
#include "test_vectors.h"
static unsigned checks=0;
#define CHECK(x) do { checks++; if(!(x)) {fprintf(stderr,"FAIL %s:%d: %s\n",__FILE__,__LINE__,#x);return 1;} } while(0)
#define COUNT(x) (sizeof(x)/sizeof((x)[0]))
static LKConfig config(void) {
    LKConfig c;unsigned i;lk_config_defaults(&c);memcpy(c.uid,V_uid,11);memcpy(c.pwd,V_pwd14,14);
    c.p1=101;c.p2=307;c.exponent=19;
    for(i=0;i<13;i++) c.version_nonce[i]=(uint8_t)i;
    for(i=0;i<6;i++) c.ka_noise[i]=(uint8_t)(0xa0u+i);
    return c;
}
static int crypto_test(void) {
    size_t i;uint8_t out[32],tmp[16];LKKeys k;LKKA ka;uint32_t crc,next;uint16_t serial;
    CHECK(lk_crc8((const uint8_t *)"123456789",9)==0xf4);
    CHECK(lk_crc32((const uint8_t *)"123456789",9)==0xcbf43926u);
    CHECK(lk_crc8(0,0)==0&&lk_crc32(0,0)==0);
    for(i=0;i<COUNT(V_CRYPTO);i++) {
        memcpy(k.word,V_CRYPTO[i].k,sizeof k.word);
        CHECK(lk_encrypt16(&k,V_CRYPTO[i].p,16,out,32)==LK_OK);
        CHECK(!memcmp(out,V_CRYPTO[i].c,16));
        CHECK(lk_decrypt16(&k,out,16,tmp,16)==LK_OK&&!memcmp(tmp,V_CRYPTO[i].p,16));
        CHECK(lk_decrypt16(&k,out,16,out,32)==LK_OK&&!memcmp(out,V_CRYPTO[i].p,16));
    }
    for(i=0;i<COUNT(V_KA);i++) {
        CHECK(lk_ka_init(&ka,V_KA[i].p1,V_KA[i].p2,V_KA[i].r)==LK_OK&&ka.g1==V_KA[i].g1);
        CHECK(lk_derive_keys(&ka,V_KA[i].g2,&k)==LK_OK);
        CHECK(!memcmp(k.word,V_KA[i].k,sizeof k.word));
    }
    CHECK(lk_ka_init(&ka,101,101,19)==LK_ERR_PARAMETERS);
    CHECK(lk_ka_init(&ka,9,307,19)==LK_ERR_PARAMETERS);
    CHECK(lk_ka_init(&ka,101,307,1)==LK_ERR_PARAMETERS);
    CHECK(lk_pwd14_from_hex("00112233445566778899aabbccddeeff",32,out,32)==LK_OK&&!memcmp(out,V_pwd14,14));
    CHECK(lk_pwd14_from_hex("001122334455667788993A676C1C",28,out,32)==LK_OK&&!memcmp(out,V_pwd14,14));
    memset(out,0xa7,sizeof out);
    CHECK(lk_pwd14_from_hex("001122334455667788993a676c1g",28,out,32)==LK_ERR_PARAMETERS&&out[0]==0xa7);
    CHECK(lk_pwd14_from_hex("",0,out,32)==LK_ERR_LENGTH);
    CHECK(lk_pwd14_from_hex("001122334455667788993a676c1c",28,out,13)==LK_ERR_LENGTH);
    CHECK(lk_credential_crc(V_uid,11,V_pwd14,14,&crc)==LK_OK&&crc==V_CREDENTIAL_CRC);
    CHECK(lk_ka_init(&ka,101,307,19)==LK_OK);
    CHECK(lk_verify_value(&ka,V_uid,11,V_pwd14,14,&crc)==LK_OK&&crc==V_VERIFY);
    CHECK(lk_native_serial_next(0,&next,&serial)==LK_OK&&next==1&&serial==1);
    CHECK(lk_native_serial_next(4095,&next,&serial)==LK_OK&&next==4096&&serial==4096);
    CHECK(lk_native_serial_next(65534,&next,&serial)==LK_OK&&next==65535&&serial==65535);
    CHECK(lk_native_serial_next(65535,&next,&serial)==LK_OK&&next==65536&&serial==0);
    CHECK(lk_native_serial_next(65536,&next,&serial)==LK_OK&&next==1&&serial==1);
    CHECK(lk_native_serial_next(65537,&next,&serial)==LK_ERR_PARAMETERS);
    return 0;
}
static int frames_test(void) {
    LKConfig c=config();LKKA ka;LKKeys k;LKPayload payload,sentinel;LKKAReply reply;LKControlReply ctrl;
    uint8_t out[32],plain[16],v;size_t n,i;uint8_t *p=out;
    CHECK(lk_ka_init(&ka,101,307,19)==LK_OK&&lk_derive_keys(&ka,211,&k)==LK_OK);
    CHECK(lk_wake_frame(out,32)==LK_OK&&!memcmp(out,V_wake,7));
    CHECK(lk_version_frame(c.version_nonce,13,out,32)==LK_OK&&!memcmp(out,V_version,20));
    CHECK(lk_ka_frame(&ka,c.ka_noise,6,out,32)==LK_OK&&!memcmp(out,V_ka,20));
    CHECK(lk_user_frame(&k,c.uid,11,out,32)==LK_OK&&!memcmp(out,V_user,20));
    CHECK(lk_password_frame(&k,c.pwd,14,out,32)==LK_OK&&!memcmp(out,V_password,20));
    CHECK(lk_control_frame(&k,c.uid,11,c.pwd,14,3,0x1234,out,32)==LK_OK&&!memcmp(out,V_control3,20));
    CHECK(lk_control_frame(&k,c.uid,11,c.pwd,14,4,0,out,32)==LK_OK&&!memcmp(out,V_control4,20));
    CHECK(lk_decrypt16(&k,V_control3+2,16,plain,16)==LK_OK&&plain[4]==0);
    CHECK(lk_parse_receive(0,V_rx_version,20,&payload)==LK_OK&&!payload.encrypted);
    CHECK(lk_parse_version(payload.data,16,&v)==LK_OK&&v==1);
    CHECK(lk_parse_receive(0,V_rx_ka,20,&payload)==LK_OK);
    memcpy(plain,payload.data,16);
    CHECK(lk_parse_ka(payload.data,16,&reply)==LK_OK&&reply.g2==211&&reply.verify==V_VERIFY);
    CHECK(!memcmp(plain,payload.data,16)); /* native parseG2 mutates; ours deliberately does not */
    CHECK(lk_parse_receive(&k,V_rx_auth,20,&payload)==LK_OK&&payload.encrypted);
    CHECK(lk_parse_auth(payload.data,16,&v)==LK_OK&&v==1);
    CHECK(lk_parse_receive(&k,V_rx_control,20,&payload)==LK_OK);
    CHECK(lk_parse_control(payload.data,16,&ctrl)==LK_OK&&ctrl.echo==3&&ctrl.result==1);
    CHECK(lk_parse_receive(0,V_rx_auth,20,&payload)==LK_ERR_NO_KEYS);
    memset(&sentinel,0xa7,sizeof sentinel);payload=sentinel;
    for(n=0;n<20;n++) CHECK(lk_parse_receive(&k,V_rx_auth,n,&payload)==LK_ERR_LENGTH&&!memcmp(&sentinel,&payload,sizeof payload));
    CHECK(lk_parse_receive(&k,V_rx_auth,21,&payload)==LK_ERR_LENGTH);
    memcpy(out,V_rx_auth_plain,20);out[17]^=1;
    CHECK(lk_parse_receive(&k,out,20,&payload)==LK_ERR_CRC&&!memcmp(&sentinel,&payload,sizeof payload));
    for(i=0;i<20;i++) {
        memcpy(out,V_rx_auth_plain,20);out[i]^=1;
        CHECK(lk_parse_receive(&k,out,20,&payload)<0);
    }
    for(n=0;n<9;n++) CHECK(lk_parse_ka(plain,n,&reply)==LK_ERR_LENGTH);
    CHECK(lk_parse_version(plain,0,&v)==LK_ERR_LENGTH);
    CHECK(lk_parse_auth(plain,2,&v)==LK_ERR_LENGTH);
    CHECK(lk_parse_control(plain,3,&ctrl)==LK_ERR_LENGTH);
    CHECK(lk_parse_receive(&k,0,20,&payload)==LK_ERR_ARGUMENT);
    CHECK(lk_wake_frame(p,6)==LK_ERR_LENGTH);
    CHECK(lk_user_frame(&k,c.uid,10,p,32)==LK_ERR_LENGTH);
    CHECK(lk_password_frame(&k,c.pwd,13,p,32)==LK_ERR_LENGTH);
    return 0;
}
static int emit(LKSession *s,uint64_t now,const uint8_t *expected,size_t length,LKWriteToken *token) {
    uint8_t out[20];size_t size;
    CHECK(lk_session_poll(s,now,out,20,&size,token)==LK_OK&&size==length&&!memcmp(out,expected,length));
    return 0;
}
static int to_password(LKSession *s) {
    LKConfig c=config();LKWriteToken t,wrong;LKEvent e;uint8_t out[20];size_t n=88;
    CHECK(lk_session_start(s,&c,100,0)==LK_OK);
    CHECK(!emit(s,0,V_wake,7,&t));wrong=t;wrong.epoch++;
    CHECK(lk_session_write_result(s,wrong,1,0)==LK_IGNORED);
    CHECK(lk_session_poll(s,0,out,20,&n,&wrong)==LK_NOT_READY&&n==0&&wrong.epoch==0&&wrong.sequence==0);
    CHECK(lk_session_write_result(s,t,1,1)==LK_OK);
    CHECK(lk_session_poll(s,200,out,20,&n,&wrong)==LK_NOT_READY);
    CHECK(!emit(s,201,V_wake,7,&t));CHECK(lk_session_write_result(s,t,1,202)==LK_OK);
    CHECK(!emit(s,602,V_version,20,&t));
    CHECK(lk_session_receive(s,100,V_rx_version,20,602,&e)==LK_IGNORED&&e.kind==LK_EVENT_NONE);
    CHECK(lk_session_write_result(s,t,1,603)==LK_OK);
    CHECK(lk_session_receive(s,100,V_rx_version,20,604,&e)==LK_OK&&e.kind==LK_EVENT_VERSION);
    CHECK(lk_session_receive(s,100,V_rx_version,20,604,&e)==LK_IGNORED&&e.kind==LK_EVENT_NONE);
    CHECK(!emit(s,804,V_ka,20,&t));CHECK(lk_session_write_result(s,t,1,805)==LK_OK);
    CHECK(lk_session_receive(s,100,V_rx_ka,20,806,&e)==LK_OK&&e.kind==LK_EVENT_KA&&e.verify_matches==1);
    CHECK(!emit(s,986,V_user,20,&t));CHECK(lk_session_write_result(s,t,1,987)==LK_OK);
    CHECK(s->stage==LK_STAGE_PASSWORD_READY);return 0;
}
static int authenticated(LKSession *s) {
    LKWriteToken t;LKEvent e;
    CHECK(!to_password(s));CHECK(!emit(s,1167,V_password,20,&t));CHECK(lk_session_write_result(s,t,1,1168)==LK_OK);
    CHECK(lk_session_receive(s,100,V_rx_auth,20,1169,&e)==LK_OK&&e.kind==LK_EVENT_AUTHENTICATED);
    CHECK(lk_session_receive(s,100,V_rx_auth,20,1169,&e)==LK_IGNORED&&e.kind==LK_EVENT_NONE);return 0;
}
static int session_test(void) {
    LKSession s;LKWriteToken t,wrong;LKEvent e;LKConfig c=config();uint8_t b[20],out[20];size_t n;unsigned i;
    CHECK(!authenticated(&s));
    CHECK(lk_session_queue_control(&s,3,0x1234,9,500,1170)==LK_OK);
    CHECK(!emit(&s,1171,V_control3,20,&t));
    CHECK(lk_session_write_result(&s,t,1,1172)==LK_OK);
    CHECK(lk_session_receive(&s,100,V_rx_control_wrong_echo,20,1173,&e)==LK_IGNORED&&e.kind==LK_EVENT_NONE);
    memcpy(b,V_rx_control_plain,20);b[17]^=1;
    memset(&e,0xa7,sizeof e);
    CHECK(lk_session_receive(&s,100,b,20,1174,&e)==LK_ERR_CRC&&e.kind==LK_EVENT_NONE);
    CHECK(lk_session_receive(&s,99,V_rx_control,20,1175,&e)==LK_IGNORED&&e.kind==LK_EVENT_NONE);
    CHECK(lk_session_receive(&s,100,V_rx_control,20,1176,&e)==LK_OK&&e.kind==LK_EVENT_CONTROL_RECEIPT&&e.result==1&&e.operation_id==9);
    CHECK(lk_session_receive(&s,100,V_rx_control,20,1176,&e)==LK_IGNORED&&e.kind==LK_EVENT_NONE);
    CHECK(lk_session_queue_control(&s,3,0x1235,9,500,1177)==LK_ERR_PARAMETERS);
    CHECK(lk_session_queue_control(&s,3,0x1235,10,500,1178)==LK_OK);
    CHECK(lk_session_poll(&s,1179,out,20,&n,&t)==LK_OK);
    CHECK(lk_session_write_result(&s,t,1,1180)==LK_OK);
    CHECK(lk_session_receive(&s,100,V_rx_control_plain,20,1181,&e)==LK_IGNORED&&e.kind==LK_EVENT_NONE); /* cross-envelope replay */
    CHECK(lk_session_receive(&s,100,V_rx_control_reject,20,1182,&e)==LK_OK&&e.kind==LK_EVENT_CONTROL_RECEIPT&&e.result==0);
    /* Reply observed before full write completion is consumed as an early reply. */
    CHECK(!authenticated(&s));CHECK(lk_session_queue_control(&s,3,1,1,500,1170)==LK_OK);
    CHECK(lk_session_receive(&s,100,V_rx_control,20,1171,&e)==LK_IGNORED&&e.kind==LK_EVENT_NONE);
    CHECK(lk_session_poll(&s,1172,out,20,&n,&t)==LK_OK);
    CHECK(lk_session_receive(&s,100,V_rx_control,20,1173,&e)==LK_IGNORED&&e.kind==LK_EVENT_NONE);
    CHECK(lk_session_write_result(&s,t,1,1174)==LK_OK);
    CHECK(lk_session_receive(&s,100,V_rx_control,20,1175,&e)==LK_IGNORED&&e.kind==LK_EVENT_NONE);
    CHECK(lk_session_tick(&s,1674)==LK_ERR_TIMEOUT&&s.stage==LK_STAGE_FAILED&&s.keys_ready==0);
    CHECK(lk_session_receive(&s,100,V_rx_control,20,1675,&e)==LK_ERR_TIMEOUT&&e.kind==LK_EVENT_NONE);
    /* Early auth is also consumed. */
    CHECK(!to_password(&s));CHECK(lk_session_receive(&s,100,V_rx_auth,20,1166,&e)==LK_IGNORED&&e.kind==LK_EVENT_NONE);
    CHECK(!emit(&s,1167,V_password,20,&t));CHECK(lk_session_write_result(&s,t,1,1168)==LK_OK);
    CHECK(lk_session_receive(&s,100,V_rx_auth,20,1169,&e)==LK_IGNORED&&e.kind==LK_EVENT_NONE);
    /* Write failure / version deadline / clock regression never authenticate. */
    CHECK(lk_session_start(&s,&c,100,0)==LK_OK);CHECK(!emit(&s,0,V_wake,7,&t));
    CHECK(lk_session_write_result(&s,t,0,1)==LK_ERR_WRITE&&s.stage==LK_STAGE_FAILED);
    CHECK(lk_session_start(&s,&c,101,0)==LK_OK);CHECK(!emit(&s,0,V_wake,7,&t));
    CHECK(lk_session_write_result(&s,t,1,1)==LK_OK);CHECK(lk_session_tick(&s,0)==LK_ERR_CLOCK);
    CHECK(lk_session_start(&s,&c,101,0)==LK_OK);CHECK(!emit(&s,0,V_wake,7,&t));
    CHECK(lk_session_write_result(&s,t,1,1000)==LK_ERR_TIMEOUT);
    CHECK(!to_password(&s));CHECK(!emit(&s,1167,V_password,20,&t));CHECK(lk_session_write_result(&s,t,1,1168)==LK_OK);
    CHECK(lk_session_receive(&s,100,V_rx_auth,20,2768,&e)==LK_ERR_TIMEOUT&&e.kind==LK_EVENT_NONE);
    CHECK(!authenticated(&s));CHECK(lk_session_queue_control(&s,3,1,1,500,1170)==LK_OK);
    CHECK(lk_session_poll(&s,1171,out,20,&n,&t)==LK_OK);wrong=t;wrong.sequence--;
    CHECK(lk_session_write_result(&s,wrong,1,1172)==LK_IGNORED&&s.stage==LK_STAGE_CONTROL_WRITE);
    CHECK(lk_session_tick(&s,2171)==LK_ERR_TIMEOUT);
    /* All lengths, all single-byte corruptions, and wrong headers leave event empty. */
    CHECK(!authenticated(&s));
    for(i=0;i<20;i++) CHECK(lk_session_receive(&s,100,V_rx_auth,i,1170,&e)==LK_ERR_LENGTH&&e.kind==LK_EVENT_NONE);
    /* No replay eviction. Cache fills with unique, CRC-correct synthetic ACKs. */
    for(i=0;i<15;i++) {
        memcpy(b,V_rx_control_plain,20);b[6]=(uint8_t)i;b[17]=lk_crc8(b,17);
        CHECK(lk_session_receive(&s,100,b,20,1170,&e)==LK_IGNORED&&e.kind==LK_EVENT_NONE);
    }
    memcpy(b,V_rx_control_plain,20);b[6]=99;b[17]=lk_crc8(b,17);
    CHECK(lk_session_receive(&s,100,b,20,1171,&e)==LK_ERR_REPLAY_FULL&&e.kind==LK_EVENT_NONE);
    lk_session_clear(&s);for(i=0;i<sizeof s;i++) CHECK(((uint8_t *)&s)[i]==0);
    return 0;
}
int main(void) {
    if(crypto_test()||frames_test()||session_test()) return 1;
    printf("PASS %u assertions; crypto=%zu KA=%zu; strict parser/write/deadline/replay tests\n",checks,COUNT(V_CRYPTO),COUNT(V_KA));
    return 0;
}
