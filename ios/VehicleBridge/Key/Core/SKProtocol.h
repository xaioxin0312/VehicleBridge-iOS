#ifndef SK_PROTOCOL_H
#define SK_PROTOCOL_H
#include <stdint.h>
#include <stdbool.h>
#include <stddef.h>
#define SK_SERVICE_UUID "42594420-4155-544F-E0A9-E50E24DCCA9E"
#define SK_WRITE_UUID "42590002-4155-544F-E0A9-E50E24DCCA9E"
#define SK_NOTIFY_UUID "42590003-4155-544F-E0A9-E50E24DCCA9E"
enum { SK_UNLOCK=0x05, SK_LOCK=0x07 };
typedef struct { uint8_t iv[16],aesKey[16],cmacKey[16]; uint16_t sequence; bool valid; } SKSession;
typedef struct { uint8_t bytes[256]; size_t length; } SKAssembler;
uint8_t sk_crc8(const uint8_t *data,size_t length);
bool sk_hex_decode(const char *hex,uint8_t *out,size_t capacity,size_t *length);
bool sk_session_init(SKSession *s,const uint8_t *dkey,size_t length,const uint8_t vehicleRandom[8],const uint8_t appRandom[8]);
void sk_session_clear(SKSession *s);
size_t sk_wakeup_frame(uint8_t out[7]);
bool sk_random_frame(uint8_t keyNumber,const uint8_t appRandom[8],uint8_t out[20]);
bool sk_auth_frame(const SKSession *s,uint8_t out[20]);
bool sk_control_frame(SKSession *s,uint8_t control,uint8_t out[20]);
/* Push one byte; true emits a CRC-checked 16-byte payload. No unbounded buffer. */
bool sk_assembler_push(SKAssembler *a,uint8_t byte,uint8_t payload[16]);
void sk_assembler_clear(SKAssembler *a);
/* Testable primitive interfaces; zero output on failure. */
bool sk_sha256(const uint8_t *data,size_t length,uint8_t out[32]);
bool sk_aes_cmac(const uint8_t key[16],const uint8_t *data,size_t length,uint8_t out[16]);
#endif
