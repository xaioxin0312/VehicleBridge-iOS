/*
 * SongKey16 portable BYD dkey codec. No BLE, account or vehicle I/O.
 * Protocol adapted from zyzo/byd-ios-app, BleCodec.swift, and
 * PoorGrammerA/BydBleAutoLock. Original MIT notices retained below.
 *
 * MIT License
 * Copyright (c) 2026 Antoine Dang
 * Copyright (c) 2026 BLE AutoLock contributors
 *
 * Permission is hereby granted, free of charge, to any person obtaining a copy
 * of this software and associated documentation files (the "Software"), to deal
 * in the Software without restriction, including without limitation the rights
 * to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
 * copies of the Software, and to permit persons to whom the Software is
 * furnished to do so, subject to the following conditions:
 *
 * The above copyright notice and this permission notice shall be included in all
 * copies or substantial portions of the Software.
 *
 * THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
 * IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
 * FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
 * AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
 * LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
 * OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
 * SOFTWARE.
 */
#include "SKProtocol.h"
#include <limits.h>
#include <string.h>
#if defined(__APPLE__)
#include <CommonCrypto/CommonCryptor.h>
#include <CommonCrypto/CommonDigest.h>
#else
#include <openssl/evp.h>
#endif

/* Volatile byte stores cannot be optimized into a dead memset. */
static void sk_wipe(void *p, size_t n) {
    volatile uint8_t *v = (volatile uint8_t *)p;
    if (v != NULL) while (n != 0) { *v++ = 0; --n; }
}

static bool sk_span(const void *p, size_t n) {
    return n <= (size_t)PTRDIFF_MAX && (p != NULL || n == 0);
}

uint8_t sk_crc8(const uint8_t *data, size_t length) {
    uint8_t crc = 0;
    if (!sk_span(data, length)) return 0;
    for (size_t i = 0; i < length; ++i) {
        crc ^= data[i];
        for (unsigned bit = 0; bit < 8; ++bit) {
            crc = (uint8_t)((crc & 0x80u) != 0
                ? ((unsigned)crc << 1) ^ 0x07u : (unsigned)crc << 1);
        }
    }
    return crc;
}

static bool sk_space(unsigned char c) {
    return c == ' ' || c == '\t' || c == '\r' || c == '\n' ||
           c == '\f' || c == '\v';
}

static int sk_nibble(unsigned char c) {
    if (c >= '0' && c <= '9') return (int)(c - '0');
    if (c >= 'a' && c <= 'f') return (int)(c - 'a') + 10;
    if (c >= 'A' && c <= 'F') return (int)(c - 'A') + 10;
    return -1;
}

bool sk_hex_decode(const char *hex, uint8_t *out, size_t capacity, size_t *length) {
    uint8_t decoded[32] = {0};
    size_t digits = 0;
    bool ok = false;
    if (length != NULL) *length = 0;
    /* An impossible span cannot be safely cleared or dereferenced. */
    if (!sk_span(out, capacity)) return false;
    if (hex == NULL || out == NULL || length == NULL) goto done;
    while (sk_space((unsigned char)*hex)) ++hex;
    while (*hex != '\0' && !sk_space((unsigned char)*hex)) {
        int n = sk_nibble((unsigned char)*hex++);
        if (n < 0 || digits == 64) goto done;
        if ((digits & 1u) == 0) decoded[digits / 2] = (uint8_t)((unsigned)n << 4);
        else decoded[digits / 2] |= (uint8_t)n;
        ++digits;
    }
    while (sk_space((unsigned char)*hex)) ++hex;
    if (*hex != '\0' || digits == 0 || (digits & 1u) != 0 || digits / 2 > capacity) goto done;
    ok = true;
done:
    sk_wipe(out, capacity);
    if (ok) {
        memcpy(out, decoded, digits / 2);
        *length = digits / 2;
    }
    sk_wipe(decoded, sizeof(decoded));
    return ok;
}

bool sk_sha256(const uint8_t *data, size_t length, uint8_t out[32]) {
    uint8_t digest[32] = {0};
    bool ok = false;
    if (out == NULL) return false;
    /* Same one-shot CC_SHA256 limit on both backends; no narrowing overflow. */
    if (!sk_span(data, length) || length > UINT32_MAX) goto done;
#if defined(__APPLE__)
    {
        const uint8_t empty = 0;
        ok = CC_SHA256(data != NULL ? data : &empty, (CC_LONG)length, digest) != NULL;
    }
#else
    {
        EVP_MD_CTX *ctx = EVP_MD_CTX_new();
        unsigned int written = 0;
        if (ctx != NULL) {
            ok = EVP_DigestInit_ex(ctx, EVP_sha256(), NULL) == 1 &&
                 (length == 0 || EVP_DigestUpdate(ctx, data, length) == 1) &&
                 EVP_DigestFinal_ex(ctx, digest, &written) == 1 && written == 32;
            EVP_MD_CTX_free(ctx);
        }
    }
#endif
done:
    if (ok) memcpy(out, digest, 32);
    else sk_wipe(out, 32);
    sk_wipe(digest, sizeof(digest));
    return ok;
}

/* A single AES-128 block, no padding. NULL IV selects ECB, otherwise CBC. */
static bool sk_aes_block(const uint8_t key[16], const uint8_t input[16],
                         const uint8_t *iv, uint8_t out[16]) {
    uint8_t encrypted[32] = {0};
    bool ok = false;
    if (out == NULL) return false;
    if (key == NULL || input == NULL) goto done;
#if defined(__APPLE__)
    {
        size_t written = 0;
        CCOptions options = iv == NULL ? kCCOptionECBMode : 0;
        ok = CCCrypt(kCCEncrypt, kCCAlgorithmAES128, options, key, 16, iv,
                     input, 16, encrypted, sizeof(encrypted), &written) == kCCSuccess &&
             written == 16;
    }
#else
    {
        EVP_CIPHER_CTX *ctx = EVP_CIPHER_CTX_new();
        int first = 0, last = 0;
        if (ctx != NULL) {
            const EVP_CIPHER *cipher = iv == NULL ? EVP_aes_128_ecb() : EVP_aes_128_cbc();
            ok = EVP_EncryptInit_ex(ctx, cipher, NULL, key, iv) == 1 &&
                 EVP_CIPHER_CTX_set_padding(ctx, 0) == 1 &&
                 EVP_EncryptUpdate(ctx, encrypted, &first, input, 16) == 1 && first == 16 &&
                 EVP_EncryptFinal_ex(ctx, encrypted + first, &last) == 1 && last == 0;
            EVP_CIPHER_CTX_free(ctx);
        }
    }
#endif
done:
    if (ok) memcpy(out, encrypted, 16);
    else sk_wipe(out, 16);
    sk_wipe(encrypted, sizeof(encrypted));
    return ok;
}

static void sk_double(const uint8_t input[16], uint8_t out[16]) {
    uint8_t carry = 0;
    for (size_t i = 16; i != 0; --i) {
        uint8_t byte = input[i - 1];
        out[i - 1] = (uint8_t)(((unsigned)byte << 1) | carry);
        carry = (uint8_t)(byte >> 7);
    }
    /* RFC4493 Rb = 0x87; mask avoids a key-dependent branch. */
    out[15] ^= (uint8_t)(0x87u & (0u - (unsigned)(input[0] >> 7)));
}

bool sk_aes_cmac(const uint8_t key[16], const uint8_t *data, size_t length, uint8_t out[16]) {
    uint8_t l[16] = {0}, k1[16] = {0}, k2[16] = {0};
    uint8_t state[16] = {0}, block[16] = {0};
    bool ok = false;
    if (out == NULL) return false;
    if (key == NULL || !sk_span(data, length)) goto done;
    if (!sk_aes_block(key, block, NULL, l)) goto done;
    sk_double(l, k1);
    sk_double(k1, k2);
    /* Division first, never (length + 15), so SIZE_MAX cannot overflow. */
    size_t blocks = length / 16 + (length % 16 != 0 ? 1u : 0u);
    if (blocks == 0) blocks = 1;
    size_t last = (blocks - 1) * 16;
    for (size_t b = 0; b < blocks - 1; ++b) {
        for (size_t i = 0; i < 16; ++i) block[i] = (uint8_t)(state[i] ^ data[b * 16 + i]);
        if (!sk_aes_block(key, block, NULL, state)) goto done;
    }
    memset(block, 0, sizeof(block));
    size_t remaining = length - last;
    if (remaining != 0) memcpy(block, data + last, remaining);
    bool complete = length != 0 && remaining == 16;
    if (!complete) block[remaining] = 0x80;
    for (size_t i = 0; i < 16; ++i) block[i] ^= (uint8_t)(state[i] ^ (complete ? k1[i] : k2[i]));
    if (!sk_aes_block(key, block, NULL, state)) goto done;
    ok = true;
done:
    if (ok) memcpy(out, state, 16);
    else sk_wipe(out, 16);
    sk_wipe(l, sizeof(l)); sk_wipe(k1, sizeof(k1)); sk_wipe(k2, sizeof(k2));
    sk_wipe(state, sizeof(state)); sk_wipe(block, sizeof(block));
    return ok;
}

void sk_session_clear(SKSession *s) {
    if (s != NULL) sk_wipe(s, sizeof(*s));
}

bool sk_session_init(SKSession *s, const uint8_t *dkey, size_t length,
                     const uint8_t vehicleRandom[8], const uint8_t appRandom[8]) {
    uint8_t material[48] = {0}, digest[32] = {0};
    SKSession next;
    memset(&next, 0, sizeof(next));
    bool ok = false;
    if (s == NULL || dkey == NULL || length == 0 || length > 32 ||
        vehicleRandom == NULL || appRandom == NULL) goto done;
    memcpy(material, dkey, length);
    memcpy(material + length, vehicleRandom, 8);
    memcpy(material + length + 8, appRandom, 8);
    if (!sk_sha256(material, length + 16, digest)) goto done;
    memcpy(next.iv, vehicleRandom, 8);
    memcpy(next.iv + 8, appRandom, 8);
    memcpy(next.aesKey, digest, 16);
    memcpy(next.cmacKey, digest + 16, 16);
    next.sequence = 0;
    next.valid = true;
    ok = true;
done:
    sk_session_clear(s);
    if (ok) memcpy(s, &next, sizeof(next));
    sk_wipe(material, sizeof(material)); sk_wipe(digest, sizeof(digest));
    sk_wipe(&next, sizeof(next));
    return ok;
}

size_t sk_wakeup_frame(uint8_t out[7]) {
    static const uint8_t wake[7] = {0x5A,0xA5,0xD5,0,0,0xF5,0xFA};
    if (out == NULL) return 0;
    memcpy(out, wake, sizeof(wake));
    return sizeof(wake);
}

bool sk_random_frame(uint8_t keyNumber, const uint8_t appRandom[8], uint8_t out[20]) {
    uint8_t frame[20] = {0x5A,0xA5,0xD6};
    bool ok = false;
    if (out == NULL) return false;
    if (appRandom == NULL) goto done;
    memcpy(frame + 3, appRandom, 8);
    frame[11] = keyNumber;
    memset(frame + 12, 0xFF, 5);
    frame[17] = sk_crc8(frame, 17);
    frame[18] = 0xF5; frame[19] = 0xFA;
    ok = true;
done:
    if (ok) memcpy(out, frame, 20);
    else sk_wipe(out, 20);
    sk_wipe(frame, sizeof(frame));
    return ok;
}

static bool sk_wrap(const SKSession *s, uint8_t plain[16], uint8_t out[20]) {
    uint8_t tag[16] = {0}, frame[20] = {0x5B,0xB5};
    bool ok = sk_aes_cmac(s->cmacKey, plain, 12, tag);
    if (ok) {
        memcpy(plain + 12, tag, 4);
        ok = sk_aes_block(s->aesKey, plain, s->iv, frame + 2);
    }
    if (ok) {
        frame[18] = 0xF5; frame[19] = 0xFA;
        memcpy(out, frame, 20);
    } else sk_wipe(out, 20);
    sk_wipe(tag, sizeof(tag)); sk_wipe(frame, sizeof(frame));
    return ok;
}

bool sk_auth_frame(const SKSession *s, uint8_t out[20]) {
    uint8_t plain[16];
    memset(plain, 0xFF, sizeof(plain));
    bool ok = false;
    if (out == NULL) goto done;
    if (s == NULL || !s->valid) { sk_wipe(out, 20); goto done; }
    plain[0] = 0xD8;
    ok = sk_wrap(s, plain, out);
done:
    sk_wipe(plain, sizeof(plain));
    return ok;
}

bool sk_control_frame(SKSession *s, uint8_t control, uint8_t out[20]) {
    uint8_t plain[16];
    memset(plain, 0xFF, sizeof(plain));
    bool ok = false;
    if (out == NULL) goto done;
    if (s == NULL || !s->valid || (control != SK_LOCK && control != SK_UNLOCK) ||
        s->sequence == UINT16_MAX) { sk_wipe(out, 20); goto done; }
    uint16_t next = (uint16_t)(s->sequence + 1u);
    plain[0] = 0xE5; plain[1] = control;
    plain[2] = (uint8_t)(next >> 8); plain[3] = (uint8_t)next;
    ok = sk_wrap(s, plain, out);
    /* A sequence is consumed by frame construction, not by a BLE acknowledgement. */
    if (ok) s->sequence = next;
done:
    sk_wipe(plain, sizeof(plain));
    return ok;
}

void sk_assembler_clear(SKAssembler *a) {
    if (a != NULL) sk_wipe(a, sizeof(*a));
}

static void sk_drop_byte(SKAssembler *a) {
    --a->length;
    memmove(a->bytes, a->bytes + 1, a->length);
    a->bytes[a->length] = 0;
}

bool sk_assembler_push(SKAssembler *a, uint8_t byte, uint8_t payload[16]) {
    if (payload == NULL) return false;
    sk_wipe(payload, 16);
    if (a == NULL) return false;
    /* Only 20 of the contract's 256 reserved bytes are ever used. */
    if (a->length > 19) sk_assembler_clear(a);
    a->bytes[a->length++] = byte;
    while (a->length != 0) {
        if (a->bytes[0] != 0xA5 && a->bytes[0] != 0xB5) { sk_drop_byte(a); continue; }
        if (a->length < 2) return false;
        if (!((a->bytes[0] == 0xA5 && a->bytes[1] == 0x5A) ||
              (a->bytes[0] == 0xB5 && a->bytes[1] == 0x5B))) { sk_drop_byte(a); continue; }
        if (a->length < 20) return false;
        if (a->bytes[18] == 0xF5 && a->bytes[19] == 0xFA &&
            sk_crc8(a->bytes, 17) == a->bytes[17]) {
            /* Upstream's [2..<18] is 15 data bytes PLUS the checked CRC byte. */
            memcpy(payload, a->bytes + 2, 16);
            sk_assembler_clear(a);
            return true;
        }
        sk_drop_byte(a);
    }
    return false;
}
