#pragma once
#include <stddef.h>
#include <stdint.h>

// Big enough and aligned for OpenSSL's SHA256_CTX (checked in cshims.c). A plain struct, so copies are independent.
typedef struct { uint64_t opaque[14]; } margin_sha256;
void margin_sha256_init(margin_sha256 *s);
void margin_sha256_update(margin_sha256 *s, const void *bytes, size_t count);
void margin_sha256_final(margin_sha256 *s, uint8_t *out32);

// Raw DEFLATE (what Apple calls .zlib) and LZFSE. Both return a malloc'd buffer, or NULL when the input is bad.
uint8_t *margin_deflate(const uint8_t *in, size_t n, size_t *out_n);
uint8_t *margin_inflate(const uint8_t *in, size_t n, size_t *out_n);
uint8_t *margin_lzfse_encode(const uint8_t *in, size_t n, size_t *out_n);
uint8_t *margin_lzfse_decode(const uint8_t *in, size_t n, size_t *out_n);
