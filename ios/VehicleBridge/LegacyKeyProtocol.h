/* Legacy/KA native profile v1. Recovered offline from supplied arm64 evidence.
 * No I/O, allocation, randomness source, or mutable global state. C99/C++.
 * See tools/legacy-key-core/README.md for evidence, policy deviations and gaps.
 */
#ifndef VEHICLE_BRIDGE_LEGACY_KEY_PROTOCOL_H
#define VEHICLE_BRIDGE_LEGACY_KEY_PROTOCOL_H
#include <stddef.h>
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif
#define LK_CORE_ABI_VERSION 1u
#define LK_FRAME_BYTES 20u
#define LK_WAKE_BYTES 7u
#define LK_PAYLOAD_BYTES 16u
#define LK_UID_BYTES 11u
#define LK_PWD_BYTES 14u
#define LK_ACK_CACHE_ENTRIES 16u

typedef enum {
    LK_OK = 0, LK_IGNORED = 1, LK_NOT_READY = 2,
    LK_ERR_ARGUMENT = -1, LK_ERR_LENGTH = -2, LK_ERR_HEADER = -3,
    LK_ERR_TAIL = -4, LK_ERR_CRC = -5, LK_ERR_NO_KEYS = -6,
    LK_ERR_TYPE = -7, LK_ERR_PARAMETERS = -8, LK_ERR_STATE = -9,
    LK_ERR_TIMEOUT = -10, LK_ERR_WRITE = -11, LK_ERR_CLOCK = -12,
    LK_ERR_VERSION = -13, LK_ERR_VERIFY = -14, LK_ERR_REPLAY_FULL = -15
} LKStatus;
typedef struct { uint32_t word[4]; } LKKeys;
typedef struct { uint16_t p1, p2, exponent, g1; } LKKA;
typedef struct { uint8_t data[LK_PAYLOAD_BYTES]; uint8_t encrypted; } LKPayload;
typedef struct { uint16_t g2; uint32_t verify; } LKKAReply;
typedef struct { uint8_t echo, result; } LKControlReply;

/* These primitive functions require non-null data if size>0. */
uint8_t lk_crc8(const uint8_t *data, size_t size); /* poly 07, init 0, no reflect */
uint32_t lk_crc32(const uint8_t *data, size_t size); /* reflected IEEE */
void lk_secure_zero(void *data, size_t size);
/* Modulus must be nonzero; inputs fit 16 bits, multiply in uint32_t. */
uint16_t lk_modpow(uint16_t base, uint16_t exponent, uint16_t modulus);
LKStatus lk_ka_init(LKKA *ka, uint16_t p1, uint16_t p2, uint16_t exponent);
LKStatus lk_derive_keys(const LKKA *ka, uint16_t g2, LKKeys *keys);
/* Four (not 32) TEA rounds, BE32 blocks, CBC IV FF*8, exactly two blocks. */
LKStatus lk_encrypt16(const LKKeys *keys, const uint8_t *plain, size_t size,
                      uint8_t *cipher, size_t capacity);
LKStatus lk_decrypt16(const LKKeys *keys, const uint8_t *cipher, size_t size,
                      uint8_t *plain, size_t capacity);
/* pwdHex28 -> 14 decoded bytes. pwdHex32 -> decoded[0:10] + BE32(CRC32(last6)). */
LKStatus lk_pwd14_from_hex(const char *hex, size_t size, uint8_t *out, size_t capacity);
LKStatus lk_credential_crc(const uint8_t *uid, size_t uid_size,
                           const uint8_t *pwd, size_t pwd_size, uint32_t *out);
LKStatus lk_verify_value(const LKKA *ka, const uint8_t *uid, size_t uid_size,
                         const uint8_t *pwd, size_t pwd_size, uint32_t *out);

/* Callers provide all entropy. nonce13 and noise6 are opaque random filler;
 * p1/p2 are distinct 16-bit primes >=11; exponent>=2. No PRNG is reproduced. */
LKStatus lk_wake_frame(uint8_t *out, size_t capacity);
LKStatus lk_version_frame(const uint8_t *nonce13, size_t nonce_size,
                          uint8_t *out, size_t capacity);
LKStatus lk_ka_frame(const LKKA *ka, const uint8_t *noise6, size_t noise_size,
                     uint8_t *out, size_t capacity);
LKStatus lk_user_frame(const LKKeys *keys, const uint8_t *uid, size_t uid_size,
                       uint8_t *out, size_t capacity);
LKStatus lk_password_frame(const LKKeys *keys, const uint8_t *pwd, size_t pwd_size,
                           uint8_t *out, size_t capacity);
/* cmd is the raw native byte; no vehicle-specific command mapping inferred.
 * serial is explicitly caller supplied; recomputes credential CRC every time. */
LKStatus lk_control_frame(const LKKeys *keys, const uint8_t *uid, size_t uid_size,
                          const uint8_t *pwd, size_t pwd_size, uint8_t cmd,
                          uint16_t serial, uint8_t *out, size_t capacity);
/* Native global counter rule, independently exposed. Initial value unknown.
 * For current in 0..65536: next=(current>=65536 ? 1 : current+1).
 * current=65535 therefore emits wire 0000 and stores 65536; next emits 0001. */
LKStatus lk_native_serial_next(uint32_t current, uint32_t *next, uint16_t *wire);

/* RX accepts exact20 only: A5 5A plain or B5 5B encrypted; tail F5 FA.
 * CRC covers header+15 plaintext bytes; payload.data[15] is the CRC itself.
 * Encrypted input is decrypted before CRC. No input buffer is mutated.
 * Output structures/buffers change only on LK_OK (session outputs below reset). */
LKStatus lk_parse_receive(const LKKeys *keys_or_null, const uint8_t *frame,
                          size_t size, LKPayload *out);
LKStatus lk_parse_version(const uint8_t *payload, size_t size, uint8_t *version);
LKStatus lk_parse_ka(const uint8_t *payload, size_t size, LKKAReply *out);
LKStatus lk_parse_auth(const uint8_t *payload, size_t size, uint8_t *result);
LKStatus lk_parse_control(const uint8_t *payload, size_t size, LKControlReply *out);

/* Integration guard. All time values are caller supplied monotonic milliseconds.
 * External caller serializes all access. This is not a BLE/GATT implementation.
 * Native timings: 200ms wake gap,400ms to version,200ms to KA,180ms to UID,
 * 180ms to password; timeouts version/KA900ms,auth1600ms. Our delays/deadlines
 * start at completed writes (the APK schedules from enqueue): intentional policy.
 * write timeout 1000ms and optional strict verify are integration policy.
 */
typedef enum {
    LK_STAGE_IDLE = 0,
    LK_STAGE_WAKE1_READY, LK_STAGE_WAKE1_WRITE,
    LK_STAGE_WAKE2_READY, LK_STAGE_WAKE2_WRITE,
    LK_STAGE_VERSION_READY, LK_STAGE_VERSION_WRITE, LK_STAGE_VERSION_WAIT,
    LK_STAGE_KA_READY, LK_STAGE_KA_WRITE, LK_STAGE_KA_WAIT,
    LK_STAGE_USER_READY, LK_STAGE_USER_WRITE,
    LK_STAGE_PASSWORD_READY, LK_STAGE_PASSWORD_WRITE, LK_STAGE_AUTH_WAIT,
    LK_STAGE_AUTHENTICATED, LK_STAGE_CONTROL_READY, LK_STAGE_CONTROL_WRITE,
    LK_STAGE_CONTROL_WAIT, LK_STAGE_FAILED
} LKStage;
typedef enum {
    LK_EVENT_NONE = 0, LK_EVENT_VERSION, LK_EVENT_KA,
    LK_EVENT_AUTHENTICATED, LK_EVENT_AUTH_REJECTED,
    LK_EVENT_CONTROL_RECEIPT /* result==1 is a native ACK, not lock state */
} LKEventKind;
typedef struct {
    uint8_t uid[LK_UID_BYTES], pwd[LK_PWD_BYTES];
    uint8_t version_nonce[13], ka_noise[6];
    uint16_t p1, p2, exponent;
    uint32_t version_timeout_ms, ka_timeout_ms, auth_timeout_ms, write_timeout_ms;
    uint8_t require_verify_match; /* default0: original app discards checkIkeyValid */
} LKConfig;
typedef struct { uint64_t epoch; uint32_t sequence; } LKWriteToken;
typedef struct {
    LKEventKind kind;
    uint64_t epoch, operation_id;
    uint8_t version, result, echo, verify_matches;
    uint16_t g2;
    uint32_t verify;
} LKEvent;
typedef struct {
    /* Public for allocation and inspection; treat all fields as read-only. */
    LKConfig config;
    LKKA ka;
    LKKeys keys;
    LKStage stage;
    LKStatus failure;
    uint64_t epoch, last_ms, ready_ms, deadline_ms;
    uint64_t operation_id;
    uint32_t write_sequence, control_timeout_ms;
    uint16_t control_serial;
    uint8_t control_command, keys_ready, verify_matches, ack_count;
    uint8_t ack_cache[LK_ACK_CACHE_ENTRIES][15];
} LKSession;

void lk_config_defaults(LKConfig *config); /* clears credentials/entropy; fill before start */
/* epoch nonzero and unique per connection/authentication context. Restarting
 * requires a fresh epoch + clearing old inbound transport buffers. No wire ID. */
LKStatus lk_session_start(LKSession *session, const LKConfig *config,
                          uint64_t epoch, uint64_t now_ms);
void lk_session_clear(LKSession *session);
/* Poll emits one frame and enters *_WRITE. Repeated poll never re-emits it.
 * Always resets *size and token, including NOT_READY/error paths. */
LKStatus lk_session_poll(LKSession *session, uint64_t now_ms, uint8_t *frame,
                         size_t capacity, size_t *size, LKWriteToken *token);
/* completed must describe actual full-frame transport completion, not enqueue.
 * Stale epoch/sequence is ignored; failure and timeout terminate this epoch. */
LKStatus lk_session_write_result(LKSession *session, LKWriteToken token,
                                 uint8_t completed, uint64_t now_ms);
/* Only after AUTHENTICATED; explicit timeout>0, operation_id>0; one outstanding.
 * ACK has no proven wire serial/token. IDs here are LOCAL correlation only. */
LKStatus lk_session_queue_control(LKSession *session, uint8_t command,
                                  uint16_t serial, uint64_t operation_id,
                                  uint32_t timeout_ms, uint64_t now_ms);
/* Always zeros event first. Dedupe all observed canonical E5 replies, including
 * replies seen before a write completes. Cache never evicts; after 16 unique
 * replies an epoch fails closed. Indistinguishable delayed NEW replies remain
 * a documented wire limitation: receipt is not proof of vehicle state. */
LKStatus lk_session_receive(LKSession *session, uint64_t epoch,
                            const uint8_t *frame, size_t size,
                            uint64_t now_ms, LKEvent *event);
LKStatus lk_session_tick(LKSession *session, uint64_t now_ms);
const char *lk_status_name(LKStatus status);
#ifdef __cplusplus
}
#endif
#endif
