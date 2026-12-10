/* Minimal portable SHA-256 and HMAC-SHA256 (FIPS 180-4, RFC 2104). */
#pragma once

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct {
    uint32_t h[8];
    uint64_t total;
    uint8_t block[64];
    size_t used;
} dcx_sha256_t;

void dcx_sha256_init(dcx_sha256_t *s);
void dcx_sha256_update(dcx_sha256_t *s, const uint8_t *data, size_t len);
void dcx_sha256_final(dcx_sha256_t *s, uint8_t out[32]);
void dcx_hmac_sha256(const uint8_t *key, size_t key_len, const uint8_t *msg, size_t msg_len, uint8_t out[32]);

#ifdef __cplusplus
}
#endif
