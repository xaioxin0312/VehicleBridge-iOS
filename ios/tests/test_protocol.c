/* Production source is included once to test private AES against NIST vectors.
 * No test-only crypto paths or changes to the public header. MIT; see PROTOCOL.md.
 * All dkey inputs are generated synthetic bytes, never vehicle credentials. */
#include <stdio.h>
#include <stdlib.h>
#include "../VehicleBridge/Key/Core/SKProtocol.c"

static unsigned long checks;
static size_t fuzz_bytes, fuzz_emits;
#define CHECK(x) do { ++checks; if (!(x)) { \
    fprintf(stderr, "FAIL line %d: %s\n", __LINE__, #x); exit(1); } } while (0)

static bool zero(const void *p, size_t n) {
    const uint8_t *b = p;
    for (size_t i = 0; i < n; ++i) if (b[i] != 0) return false;
    return true;
}
static void hex(const char *s, uint8_t *out, size_t n) {
    CHECK(strlen(s) == n * 2);
    for (size_t i = 0; i < n; ++i) {
        unsigned int byte = 0;
        CHECK(sscanf(s + i * 2, "%2x", &byte) == 1);
        out[i] = (uint8_t)byte;
    }
}
static void equals_hex(const uint8_t *p, size_t n, const char *s) {
    uint8_t expected[64];
    CHECK(n <= sizeof(expected)); hex(s, expected, n);
    CHECK(memcmp(p, expected, n) == 0);
}
#define FAIL_ZERO(expr, out) do { memset((out), 0xA5, sizeof(out)); \
    CHECK(!(expr)); CHECK(zero((out), sizeof(out))); } while (0)

static void test_primitives(void) {
    uint8_t digest[32], key[16], msg[64], tag[16], iv[16], encrypted[16];
    CHECK(sk_crc8((const uint8_t *)"123456789", 9) == 0xF4);
    CHECK(sk_crc8(NULL, 0) == 0); CHECK(sk_crc8(NULL, 1) == 0);
    CHECK(sk_crc8((const uint8_t *)"x", SIZE_MAX) == 0);
    CHECK(sk_sha256(NULL, 0, digest));
    equals_hex(digest, 32, "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855");
    CHECK(sk_sha256((const uint8_t *)"abc", 3, digest));
    equals_hex(digest, 32, "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad");
    const char *long_msg = "abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq";
    CHECK(sk_sha256((const uint8_t *)long_msg, 56, digest));
    equals_hex(digest, 32, "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1");
    uint8_t *million = malloc(1000000); CHECK(million != NULL);
    memset(million, 'a', 1000000);
    CHECK(sk_sha256(million, 1000000, digest)); free(million);
    equals_hex(digest, 32, "cdc76e5c9914fb9281a1c7e284d73e67f1809a48a497200e046d39ccc7112cd0");
    FAIL_ZERO(sk_sha256(NULL, 1, digest), digest);
    FAIL_ZERO(sk_sha256((const uint8_t *)"x", SIZE_MAX, digest), digest);
#if SIZE_MAX > UINT32_MAX
    FAIL_ZERO(sk_sha256((const uint8_t *)"x", (size_t)UINT32_MAX + 1, digest), digest);
#endif
    CHECK(!sk_sha256(NULL, 0, NULL));
    memcpy(digest, "abc", 3); CHECK(sk_sha256(digest, 3, digest));
    equals_hex(digest, 32, "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad");
    hex("2b7e151628aed2a6abf7158809cf4f3c", key, 16);
    hex("6bc1bee22e409f96e93d7e117393172aae2d8a571e03ac9c9eb76fac45af8e5130c81c46a35ce411e5fbc1191a0a52eff69f2445df4f9b17ad2b417be66c3710", msg, 64);
    CHECK(sk_aes_block(key, msg, NULL, encrypted));
    equals_hex(encrypted, 16, "3ad77bb40d7a3660a89ecaf32466ef97");
    hex("000102030405060708090a0b0c0d0e0f", iv, 16);
    CHECK(sk_aes_block(key, msg, iv, encrypted));
    equals_hex(encrypted, 16, "7649abac8119b246cee98e9b12e9197d");
    memcpy(iv, encrypted, 16);
    CHECK(sk_aes_block(key, msg + 16, iv, encrypted));
    equals_hex(encrypted, 16, "5086cb9b507219ee95db113a917678b2");
    FAIL_ZERO(sk_aes_block(NULL, msg, NULL, encrypted), encrypted);
    FAIL_ZERO(sk_aes_block(key, NULL, NULL, encrypted), encrypted);
    CHECK(!sk_aes_block(key, msg, NULL, NULL));
    static const size_t lengths[] = {0,16,40,64};
    static const char *tags[] = {
        "bb1d6929e95937287fa37d129b756746", "070a16b46b4d4144f79bdd9dd04a287c",
        "dfa66747de9ae63030ca32611497c827", "51f0bebf7e3b9d92fc49741779363cfe"};
    for (size_t i = 0; i < 4; ++i) {
        CHECK(sk_aes_cmac(key, i == 0 ? NULL : msg, lengths[i], tag));
        equals_hex(tag, 16, tags[i]);
    }
    FAIL_ZERO(sk_aes_cmac(NULL, msg, 16, tag), tag);
    FAIL_ZERO(sk_aes_cmac(key, NULL, 1, tag), tag);
    FAIL_ZERO(sk_aes_cmac(key, msg, SIZE_MAX, tag), tag);
    CHECK(!sk_aes_cmac(key, msg, 16, NULL));
    uint8_t alias[64]; memcpy(alias, msg, 64);
    CHECK(sk_aes_cmac(key, alias, 64, alias)); equals_hex(alias, 16, tags[3]);
    memcpy(alias, key, 16);
    CHECK(sk_aes_cmac(alias, msg, 64, alias)); equals_hex(alias, 16, tags[3]);
    memcpy(encrypted, msg, 16);
    CHECK(sk_aes_block(key, encrypted, NULL, encrypted));
    equals_hex(encrypted, 16, "3ad77bb40d7a3660a89ecaf32466ef97");
}

static void test_hex(void) {
    uint8_t out[40]; size_t n = 99;
    CHECK(sk_hex_decode(" \tAa00fF\r\n", out, sizeof(out), &n));
    CHECK(n == 3 && out[0] == 0xAA && out[1] == 0 && out[2] == 0xFF);
    CHECK(zero(out + 3, sizeof(out) - 3));
    const char *bad[] = {"", " \t", "a", "abc", "gg", "00 11", "0x11", "00\x80", "+1"};
    for (size_t i = 0; i < sizeof(bad)/sizeof(bad[0]); ++i) {
        n = 99; FAIL_ZERO(sk_hex_decode(bad[i], out, sizeof(out), &n), out); CHECK(n == 0);
    }
    char text[67]; memset(text, 'a', 64); text[64] = '\0';
    CHECK(sk_hex_decode(text, out, sizeof(out), &n)); CHECK(n == 32);
    text[64] = 'b'; text[65] = 'b'; text[66] = '\0';
    FAIL_ZERO(sk_hex_decode(text, out, sizeof(out), &n), out); CHECK(n == 0);
    FAIL_ZERO(sk_hex_decode(NULL, out, sizeof(out), &n), out); CHECK(n == 0);
    FAIL_ZERO(sk_hex_decode("aa", out, sizeof(out), NULL), out);
    memset(out, 0xA5, sizeof(out)); n = 99;
    CHECK(!sk_hex_decode("aabb", out, 1, &n)); CHECK(n == 0 && out[0] == 0 && out[1] == 0xA5);
    CHECK(!sk_hex_decode("aa", NULL, 0, &n)); CHECK(n == 0);
    CHECK(!sk_hex_decode("aa", out, SIZE_MAX, &n)); CHECK(n == 0);
}

static void synthetic(uint8_t dkey[32], uint8_t vehicle[8], uint8_t app[8]) {
    for (size_t i = 0; i < 32; ++i) dkey[i] = (uint8_t)(i * 13 + 17);
    for (size_t i = 0; i < 8; ++i) { vehicle[i] = (uint8_t)(i * 7 + 3); app[i] = (uint8_t)(i * 11 + 5); }
}

static void test_frames_and_sessions(void) {
    uint8_t dkey[32], vehicle[8], app[8], out[20], wake[7], prior[20];
    SKSession s, snapshot;
    synthetic(dkey, vehicle, app);
    CHECK(sk_wakeup_frame(wake) == 7);
    equals_hex(wake, 7, "5aa5d50000f5fa"); CHECK(sk_wakeup_frame(NULL) == 0);
    for (unsigned k = 0; k <= 255; ++k) {
        CHECK(sk_random_frame((uint8_t)k, app, out));
        CHECK(out[0] == 0x5A && out[1] == 0xA5 && out[2] == 0xD6 && out[11] == k);
        CHECK(memcmp(out + 3, app, 8) == 0);
        CHECK(out[12] == 0xFF && out[16] == 0xFF);
        CHECK(out[17] == sk_crc8(out, 17) && out[18] == 0xF5 && out[19] == 0xFA);
    }
    FAIL_ZERO(sk_random_frame(0, NULL, out), out);
    CHECK(!sk_random_frame(0, app, NULL));
    for (size_t n = 1; n <= 32; ++n) {
        CHECK(sk_session_init(&s, dkey, n, vehicle, app)); CHECK(s.valid && s.sequence == 0);
        CHECK(memcmp(s.iv, vehicle, 8) == 0 && memcmp(s.iv + 8, app, 8) == 0);
    }
    CHECK(sk_session_init(&s, dkey, 16, vehicle, app));
    CHECK(sk_auth_frame(&s, out));
    equals_hex(out, 20, "5bb5f403044f569a25e102638e893e6c02ebf5fa"); CHECK(s.sequence == 0);
    CHECK(sk_control_frame(&s, SK_LOCK, out));
    equals_hex(out, 20, "5bb59bfaa47ae028ccb9c6a6a71a977d0b33f5fa"); CHECK(s.sequence == 1);
    CHECK(sk_control_frame(&s, SK_UNLOCK, out));
    equals_hex(out, 20, "5bb59a560c98cc1c5118283a38a8346a1b4bf5fa"); CHECK(s.sequence == 2);
    memcpy(&snapshot, &s, sizeof(s));
    for (unsigned c = 0; c <= 255; ++c) {
        if (sk_control_command_allowed((uint8_t)c)) continue;
        FAIL_ZERO(sk_control_frame(&s, (uint8_t)c, out), out);
        CHECK(memcmp(&s, &snapshot, sizeof(s)) == 0);
    }
    CHECK(!sk_control_frame(&s, SK_LOCK, NULL)); CHECK(memcmp(&s, &snapshot, sizeof(s)) == 0);
    CHECK(!sk_auth_frame(&s, NULL));
    FAIL_ZERO(sk_auth_frame(NULL, out), out); FAIL_ZERO(sk_control_frame(NULL, SK_LOCK, out), out);
    sk_session_clear(&s); CHECK(zero(&s, sizeof(s)));
    FAIL_ZERO(sk_auth_frame(&s, out), out); FAIL_ZERO(sk_control_frame(&s, SK_LOCK, out), out);
    CHECK(!sk_session_init(&s, dkey, 0, vehicle, app)); CHECK(zero(&s, sizeof(s)));
    CHECK(!sk_session_init(&s, dkey, 33, vehicle, app)); CHECK(zero(&s, sizeof(s)));
    CHECK(!sk_session_init(&s, dkey, SIZE_MAX, vehicle, app)); CHECK(zero(&s, sizeof(s)));
    CHECK(!sk_session_init(&s, NULL, 16, vehicle, app)); CHECK(zero(&s, sizeof(s)));
    CHECK(!sk_session_init(&s, dkey, 16, NULL, app)); CHECK(zero(&s, sizeof(s)));
    CHECK(!sk_session_init(&s, dkey, 16, vehicle, NULL)); CHECK(zero(&s, sizeof(s)));
    CHECK(!sk_session_init(NULL, dkey, 16, vehicle, app)); sk_session_clear(NULL);
    CHECK(sk_session_init(&s, dkey, 16, vehicle, app));
    memcpy(prior, (uint8_t[20]){0}, 20);
    for (unsigned seq = 1; seq <= UINT16_MAX; ++seq) {
        CHECK(sk_control_frame(&s, SK_LOCK, out)); CHECK(s.sequence == seq);
        CHECK(memcmp(prior, out, 20) != 0); memcpy(prior, out, 20);
    }
    memcpy(&snapshot, &s, sizeof(s));
    for (unsigned i = 0; i < 8; ++i) {
        FAIL_ZERO(sk_control_frame(&s, i % 2 == 0 ? SK_LOCK : SK_UNLOCK, out), out);
        CHECK(memcmp(&s, &snapshot, sizeof(s)) == 0);
    }
    CHECK(s.sequence == UINT16_MAX); sk_session_clear(&s); CHECK(zero(&s, sizeof(s)));
}

static void rx_frame(uint8_t frame[20], bool alternate, uint8_t salt) {
    frame[0] = alternate ? 0xB5 : 0xA5; frame[1] = alternate ? 0x5B : 0x5A;
    for (size_t i = 2; i < 17; ++i) frame[i] = (uint8_t)(i * 7 + salt);
    frame[17] = sk_crc8(frame, 17); frame[18] = 0xF5; frame[19] = 0xFA;
}
static size_t push(SKAssembler *a, const uint8_t *bytes, size_t n, const uint8_t *expected) {
    uint8_t out[16]; size_t emitted = 0;
    for (size_t i = 0; i < n; ++i) {
        memset(out, 0xA5, 16);
        bool got = sk_assembler_push(a, bytes[i], out);
        CHECK(a->length <= 19);
        if (got) { ++emitted; if (expected != NULL) CHECK(memcmp(out, expected, 16) == 0); }
        else CHECK(zero(out, 16));
    }
    return emitted;
}

static void test_assembler(void) {
    SKAssembler a = {{0},0}; uint8_t f[20], altered[20], out[16];
    for (unsigned h = 0; h < 2; ++h) {
        rx_frame(f, h != 0, 11);
        for (size_t split = 0; split <= 20; ++split) {
            sk_assembler_clear(&a);
            size_t first = push(&a, f, split, f + 2), second = push(&a, f + split, 20 - split, f + 2);
            CHECK(first + second == 1); CHECK(a.length == 0);
        }
        for (size_t position = 0; position < 20; ++position) {
            for (unsigned bit = 0; bit < 8; ++bit) {
                sk_assembler_clear(&a); memcpy(altered, f, 20); altered[position] ^= (uint8_t)(1u << bit);
                CHECK(push(&a, altered, 20, NULL) == 0);
                CHECK(push(&a, f, 20, f + 2) == 1);
            }
        }
    }
    uint8_t stream[60];
    rx_frame(stream, false, 10); rx_frame(stream + 20, true, 20); rx_frame(stream + 40, false, 30);
    sk_assembler_clear(&a); CHECK(push(&a, stream, 60, NULL) == 3);
    const uint8_t junk[] = {0,0xA5,0xB5,0xA5,0xA5,0x5B,0xFF,0xB5,0,0xA5};
    sk_assembler_clear(&a); CHECK(push(&a, junk, sizeof(junk), NULL) == 0);
    rx_frame(f, false, 11); CHECK(push(&a, f, 20, f + 2) == 1);
    const size_t corrupt_lengths[] = {20,255,256,SIZE_MAX};
    for (size_t i = 0; i < sizeof(corrupt_lengths)/sizeof(corrupt_lengths[0]); ++i) {
        memset(a.bytes, 0xA5, sizeof(a.bytes)); a.length = corrupt_lengths[i];
        CHECK(push(&a, f, 20, f + 2) == 1);
    }
    sk_assembler_clear(&a); CHECK(zero(&a, sizeof(a)));
    CHECK(!sk_assembler_push(&a, 0xA5, NULL)); CHECK(a.length == 0);
    FAIL_ZERO(sk_assembler_push(NULL, 0, out), out); sk_assembler_clear(NULL);
}

/* Independent rolling-window oracle: no prefilter or production parser calls. */
typedef struct { uint8_t bytes[20]; size_t used; } Oracle;
static uint8_t oracle_crc(const uint8_t *p, size_t n) {
    unsigned c = 0;
    for (size_t i = 0; i < n; ++i) {
        c ^= p[i];
        for (unsigned j = 0; j < 8; ++j) c = ((c << 1) ^ ((c & 128u) != 0 ? 7u : 0u)) & 255u;
    }
    return (uint8_t)c;
}
static bool oracle_push(Oracle *o, uint8_t b, uint8_t out[16]) {
    o->bytes[o->used++] = b;
    if (o->used < 20) return false;
    const uint8_t *p = o->bytes;
    bool good = ((p[0] == 0xA5 && p[1] == 0x5A) || (p[0] == 0xB5 && p[1] == 0x5B)) &&
        p[18] == 0xF5 && p[19] == 0xFA && oracle_crc(p, 17) == p[17];
    if (good) { memcpy(out, p + 2, 16); o->used = 0; }
    else { memmove(o->bytes, o->bytes + 1, 19); o->used = 19; }
    return good;
}
static uint32_t rng = UINT32_C(0x4B455931);
static uint8_t random_byte(void) {
    rng ^= rng << 13; rng ^= rng >> 17; rng ^= rng << 5;
    return (uint8_t)rng;
}
static void fuzz_one(SKAssembler *a, Oracle *o, uint8_t b) {
    uint8_t actual[16], expected[16];
    bool got = sk_assembler_push(a, b, actual), want = oracle_push(o, b, expected);
    ++fuzz_bytes;
    CHECK(got == want); CHECK(a->length <= 19);
    if (got) { CHECK(memcmp(actual, expected, 16) == 0); ++fuzz_emits; }
    else CHECK(zero(actual, 16));
}
static void test_fuzz(void) {
    struct { uint8_t before[16]; SKAssembler a; uint8_t after[16]; } guarded;
    memset(&guarded, 0, sizeof(guarded));
    memset(guarded.before, 0xC3, 16); memset(guarded.after, 0xD4, 16);
    Oracle oracle = {{0},0};
    for (size_t i = 0; i < 250000; ++i) {
        fuzz_one(&guarded.a, &oracle, random_byte());
        if (i % 997 == 0) {
            uint8_t f[20]; rx_frame(f, (i & 1u) != 0, random_byte());
            for (size_t j = 0; j < 20; ++j) fuzz_one(&guarded.a, &oracle, f[j]);
        }
    }
    CHECK(fuzz_emits == 251);
    for (size_t i = 0; i < 16; ++i) { CHECK(guarded.before[i] == 0xC3); CHECK(guarded.after[i] == 0xD4); }
}

int main(void) {
    test_primitives(); test_hex(); test_frames_and_sessions(); test_assembler(); test_fuzz();
    printf("PASS C: %lu assertions; SHA256=4; AES-NIST=3; CMAC-RFC4493=4; "
           "sequences=65535; invalid-controls=244; RX-bit-corruptions=320; "
           "RX-split-cases=42; fuzz-bytes=%zu; fuzz-frames=%zu\n", checks, fuzz_bytes, fuzz_emits);
    return 0;
}
