#ifndef VEHICLE_BRIDGE_WATCH_CLOUD_CODEC_H
#define VEHICLE_BRIDGE_WATCH_CLOUD_CODEC_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/* Portable reconstruction of the frozen WatchChan bounded byte model.
 * No Android, JNI, ELF loader, Python, network, or platform crypto at runtime.
 * This is table-driven model evidence, not a constant-time implementation.
 * Source ELF SHA256: 7b81bdc7ab6a1e7163a2378a7e6ae170dc9f71ecfc3bcc7b7bd375074acf6cd9
 */
typedef enum WatchCloudStatus {
    WATCH_CLOUD_OK = 0,
    WATCH_CLOUD_INVALID_ARGUMENT = 1,
    WATCH_CLOUD_BUFFER_TOO_SMALL = 2,
    WATCH_CLOUD_OVERFLOW = 3,
    WATCH_CLOUD_INVALID_PREFIX = 4,
    WATCH_CLOUD_INVALID_BASE64 = 5,
    WATCH_CLOUD_INVALID_LENGTH = 6,
    WATCH_CLOUD_INVALID_PADDING = 7,
    WATCH_CLOUD_MODEL_FAULT = 8,
    WATCH_CLOUD_ALLOCATION_FAILED = 9
} WatchCloudStatus;

typedef enum WatchCloudKey {
    WATCH_CLOUD_ENC0 = 0,
    WATCH_CLOUD_ENC1 = 1,
    WATCH_CLOUD_DEC0 = 2,
    WATCH_CLOUD_DEC1 = 3
} WatchCloudKey;

typedef enum WatchCloudMap {
    WATCH_CLOUD_IV0 = 0,
    WATCH_CLOUD_IN0 = 1,
    WATCH_CLOUD_OUT0 = 2,
    WATCH_CLOUD_IV1 = 3,
    WATCH_CLOUD_IN1 = 4,
    WATCH_CLOUD_OUT1 = 5
} WatchCloudMap;

typedef struct WatchCloudBlockStats {
    uint32_t steps;
    uint32_t dispatches;
    uint32_t key_bytes_read;
    uint32_t stack_restored;
    uint32_t fault_pc;
} WatchCloudBlockStats;

const char *watch_cloud_status_string(WatchCloudStatus status);
const char *watch_cloud_source_sha256(void);

/* Byte substitution only. Supports identical input/output and disjoint buffers.
 * Partial overlap is an argument error. NULL is permitted only for length zero.
 * IV1/IN1/OUT1 are independently recovered maps, NOT inverses of the *0 maps.
 * The caller supplies the data length; IN1 here does not append the DEX's 256
 * zero bytes, and OUT1 here does not remove padding (see decode_f below).
 */
WatchCloudStatus watch_cloud_map(WatchCloudMap map, const uint8_t *input,
                                size_t length, uint8_t *output);

/* Exactly one 16-byte core block. All four APK key bodies are modelled.
 * ENC1/DEC1 have block-model cross-checks only, no embedded S-envelope vector.
 * Input/output may alias. Output is written only on success. Optional stats
 * expose the bounded model's instruction/dispatcher/known-memory checks.
 */
WatchCloudStatus watch_cloud_block(WatchCloudKey key, const uint8_t input[16],
                                  uint8_t output[16], WatchCloudBlockStats *stats);

/* CBC over complete blocks, without byte maps or padding. length may be zero.
 * ENC keys encrypt; DEC keys decrypt. The 16-byte IV is already mapped.
 * Identical input/output and disjoint buffers are accepted; partial overlap
 * is an argument error. Output may contain completed blocks on model failure.
 */
WatchCloudStatus watch_cloud_cbc(WatchCloudKey key, const uint8_t *input,
                                size_t length, const uint8_t iv[16],
                                uint8_t *output);

/* Required encode output capacity INCLUDING the terminating NUL.
 * Checked for size_t overflow before any memory is read or allocated.
 */
WatchCloudStatus watch_cloud_encoded_capacity(size_t wrapped_length,
                                             size_t *capacity);

/* Exact proven F path:
 * already-wrapped UTF-8 bytes -> IN0 -> encoded padding table[1..16] ->
 * CBC ENC0 with IV0(zero16) -> OUT0 -> 'F'+canonical base64.
 * output_length excludes the terminating NUL. A NULL output/capacity=0 query
 * returns BUFFER_TOO_SMALL and the exact character count. No JSON/MD5 work is
 * performed here. Swift must preserve WatchChan appendField string ordering,
 * add ostype,imei,mac,model,sdk,serviceTime,mod, then checkcode; the latter is
 * lower-case MD5 hex text sliced as [12:16]+[4:8]+[8:12]+[0:4]. No reserialization
 * after checkcode. Device values and serviceTime are supplied by that layer.
 * hello is unchanged by wrapDevice. See tools/cloud-codec/README.md for the
 * exact synthetic appVersion fixture and appendField's array edge behaviour.
 */
WatchCloudStatus watch_cloud_encode_f(const uint8_t *wrapped_utf8, size_t length,
                                     char *output, size_t capacity,
                                     size_t *output_length);

/* Independent F decode: strict canonical base64 -> IN1 -> CBC DEC0 with
 * IV1(zero16) -> OUT1 -> strict 1..16-byte repeated decoded padding removal.
 * The DEX adds 256 zero bytes before native decrypt and consumes only the
 * original ciphertext prefix. CBC prefix independence permits skipping that
 * suffix in this core; expected hello + appVersion were checked separately.
 * This contract rejects malformed length/base64/padding. DEX out1 instead
 * trusts its last mapped byte (0 means 256) and does not check repetitions.
 * This strict behaviour is intentional, not a claim of malformed-input parity.
 * Output is bytes, not UTF-8 replacement-decoded text. No NUL is appended.
 * BUFFER_TOO_SMALL reports exact plaintext bytes; other failures report zero.
 * No output bytes are changed on any error, including BUFFER_TOO_SMALL.
 * Authentication, checkcode verification and inner AES/HMAC are separate.
 */
WatchCloudStatus watch_cloud_decode_f(const char *envelope, size_t length,
                                     uint8_t *output, size_t capacity,
                                     size_t *output_length);

#ifdef __cplusplus
}
#endif
#endif
