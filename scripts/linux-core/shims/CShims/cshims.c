#define OPENSSL_SUPPRESS_DEPRECATED
#include "cshims.h"
#include <lzfse.h>
#include <openssl/sha.h>
#include <stdlib.h>
#include <string.h>
#include <zlib.h>

_Static_assert(sizeof(margin_sha256) >= sizeof(SHA256_CTX), "SHA256_CTX does not fit");
void margin_sha256_init(margin_sha256 *s) { memset(s, 0, sizeof *s); SHA256_Init((SHA256_CTX *)s); }
void margin_sha256_update(margin_sha256 *s, const void *b, size_t n) { if (n) SHA256_Update((SHA256_CTX *)s, b, n); }
void margin_sha256_final(margin_sha256 *s, uint8_t *out) { SHA256_Final(out, (SHA256_CTX *)s); }

uint8_t *margin_deflate(const uint8_t *in, size_t n, size_t *out_n) {
    z_stream z = {0};
    if (deflateInit2(&z, 5, Z_DEFLATED, -MAX_WBITS, 8, Z_DEFAULT_STRATEGY) != Z_OK) return NULL;
    size_t cap = deflateBound(&z, n) + 16;
    uint8_t *out = malloc(cap);
    z.next_in = (Bytef *)in; z.avail_in = n; z.next_out = out; z.avail_out = cap;
    int r = deflate(&z, Z_FINISH);
    *out_n = z.total_out;
    deflateEnd(&z);
    if (r != Z_STREAM_END) { free(out); return NULL; }
    return out;
}

uint8_t *margin_inflate(const uint8_t *in, size_t n, size_t *out_n) {
    z_stream z = {0};
    if (inflateInit2(&z, -MAX_WBITS) != Z_OK) return NULL;
    size_t cap = n * 4 + 1024, used = 0;
    uint8_t *out = malloc(cap);
    z.next_in = (Bytef *)in; z.avail_in = n;
    int r;
    do {
        if (used == cap) out = realloc(out, cap *= 2);
        size_t room = cap - used;
        z.next_out = out + used; z.avail_out = room;
        r = inflate(&z, Z_NO_FLUSH);
        used += room - z.avail_out;
    } while (r == Z_OK && (z.avail_in > 0 || z.avail_out == 0));
    inflateEnd(&z);
    if (r != Z_STREAM_END) { free(out); return NULL; }
    *out_n = used;
    return out;
}

uint8_t *margin_lzfse_encode(const uint8_t *in, size_t n, size_t *out_n) {
    size_t cap = n + n / 8 + 4096;
    uint8_t *out = malloc(cap);
    *out_n = lzfse_encode_buffer(out, cap, in, n, NULL);
    if (*out_n == 0) { free(out); return NULL; }
    return out;
}

uint8_t *margin_lzfse_decode(const uint8_t *in, size_t n, size_t *out_n) {
    // A full buffer means "maybe truncated": grow until there is room to spare. 0 means bad input.
    for (size_t cap = n * 4 + 4096; cap < ((size_t)1 << 32); cap *= 4) {
        uint8_t *out = malloc(cap);
        size_t got = lzfse_decode_buffer(out, cap, in, n, NULL);
        if (got > 0 && got < cap) { *out_n = got; return out; }
        free(out);
        if (got == 0) return NULL;
    }
    return NULL;
}
