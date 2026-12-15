#include "iridescence_native.h"
#include <string.h>

#if defined(__aarch64__)
#include <arm_neon.h>

static inline uint8x16_t ir_neon_tolower_ascii(uint8x16_t v) {
    // Branchless range fold: (v - 'A') <= 25 => v |= 0x20
    uint8x16_t shifted = vsubq_u8(v, vdupq_n_u8('A'));
    uint8x16_t is_upper = vcleq_u8(shifted, vdupq_n_u8(25));
    return vorrq_u8(v, vandq_u8(is_upper, vdupq_n_u8(0x20)));
}
#endif

int ir_is_ascii(const uint8_t *buf, size_t len) {
    if (!buf || len == 0) return 1;
    size_t i = 0;

#if defined(__aarch64__)
    while (i + 64 <= len) {
        uint8x16_t v0 = vld1q_u8(buf + i);
        uint8x16_t v1 = vld1q_u8(buf + i + 16);
        uint8x16_t v2 = vld1q_u8(buf + i + 32);
        uint8x16_t v3 = vld1q_u8(buf + i + 48);
        uint8x16_t acc = vorrq_u8(vorrq_u8(v0, v1), vorrq_u8(v2, v3));
        if (vmaxvq_u8(acc) >= 0x80) return 0;
        i += 64;
    }
    while (i + 16 <= len) {
        uint8x16_t v = vld1q_u8(buf + i);
        if (vmaxvq_u8(v) >= 0x80) return 0;
        i += 16;
    }
#endif

    uint8_t tail_or = 0;
    while (i < len) {
        tail_or |= buf[i];
        i++;
    }
    return (tail_or & 0x80) == 0 ? 1 : 0;
}

static inline int ir_is_ascii_fast(const uint8_t *buf, size_t len) {
#if defined(__aarch64__)
    return (len < 256) ? ir_is_ascii_arm64(buf, len) : ir_is_ascii(buf, len);
#else
    return ir_is_ascii(buf, len);
#endif
}

IrBloom256 ir_bloom256_compute(const uint8_t *buf, size_t len) {
    IrBloom256 out = {{0, 0, 0, 0}};
    if (!buf || len < 2) return out;

    uint8_t prev = buf[0];
    size_t i = 1;
    while (i + 4 <= len) {
        uint8_t c0 = buf[i];
        uint8_t c1 = buf[i + 1];
        uint8_t c2 = buf[i + 2];
        uint8_t c3 = buf[i + 3];

        uint32_t h0 = ((((uint32_t)prev << 8) | c0) * 0x9E3779B1u) >> 24;
        uint32_t h1 = ((((uint32_t)c0 << 8) | c1) * 0x9E3779B1u) >> 24;
        uint32_t h2 = ((((uint32_t)c1 << 8) | c2) * 0x9E3779B1u) >> 24;
        uint32_t h3 = ((((uint32_t)c2 << 8) | c3) * 0x9E3779B1u) >> 24;

        out.w[h0 >> 6] |= (1ULL << (h0 & 63u));
        out.w[h1 >> 6] |= (1ULL << (h1 & 63u));
        out.w[h2 >> 6] |= (1ULL << (h2 & 63u));
        out.w[h3 >> 6] |= (1ULL << (h3 & 63u));
        prev = c3;
        i += 4;
    }
    while (i < len) {
        uint8_t c = buf[i];
        uint32_t h = ((((uint32_t)prev << 8) | c) * 0x9E3779B1u) >> 24;
        out.w[h >> 6] |= (1ULL << (h & 63u));
        prev = c;
        i++;
    }
    return out;
}

IrBloom256 ir_neon_ascii_bloom256(const uint8_t *buf, size_t len, bool *out_is_ascii) {
    IrBloom256 out = {{0, 0, 0, 0}};
    if (!buf || len == 0) {
        if (out_is_ascii) *out_is_ascii = true;
        return out;
    }
    if (!ir_is_ascii_fast(buf, len)) {
        if (out_is_ascii) *out_is_ascii = false;
        return out;
    }
    if (out_is_ascii) *out_is_ascii = true;
    if (len < 2) return out;

    uint8_t b0 = buf[0];
    uint8_t prev = (b0 >= 'A' && b0 <= 'Z') ? (uint8_t)(b0 | 0x20) : b0;

    size_t i = 1;
    while (i + 4 <= len) {
        uint8_t c0 = buf[i];
        uint8_t c1 = buf[i + 1];
        uint8_t c2 = buf[i + 2];
        uint8_t c3 = buf[i + 3];
        uint8_t l0 = (c0 >= 'A' && c0 <= 'Z') ? (uint8_t)(c0 | 0x20) : c0;
        uint8_t l1 = (c1 >= 'A' && c1 <= 'Z') ? (uint8_t)(c1 | 0x20) : c1;
        uint8_t l2 = (c2 >= 'A' && c2 <= 'Z') ? (uint8_t)(c2 | 0x20) : c2;
        uint8_t l3 = (c3 >= 'A' && c3 <= 'Z') ? (uint8_t)(c3 | 0x20) : c3;

        uint32_t h0 = ((((uint32_t)prev << 8) | l0) * 0x9E3779B1u) >> 24;
        uint32_t h1 = ((((uint32_t)l0 << 8) | l1) * 0x9E3779B1u) >> 24;
        uint32_t h2 = ((((uint32_t)l1 << 8) | l2) * 0x9E3779B1u) >> 24;
        uint32_t h3 = ((((uint32_t)l2 << 8) | l3) * 0x9E3779B1u) >> 24;

        out.w[h0 >> 6] |= (1ULL << (h0 & 63u));
        out.w[h1 >> 6] |= (1ULL << (h1 & 63u));
        out.w[h2 >> 6] |= (1ULL << (h2 & 63u));
        out.w[h3 >> 6] |= (1ULL << (h3 & 63u));
        prev = l3;
        i += 4;
    }
    while (i < len) {
        uint8_t c = buf[i];
        uint8_t lc = (c >= 'A' && c <= 'Z') ? (uint8_t)(c | 0x20) : c;
        uint32_t h = ((((uint32_t)prev << 8) | lc) * 0x9E3779B1u) >> 24;
        out.w[h >> 6] |= (1ULL << (h & 63u));
        prev = lc;
        i++;
    }
    return out;
}

uint64_t ir_neon_ascii_bloom64(const uint8_t *buf, size_t len, bool *out_is_ascii) {
    if (!buf || len == 0) {
        if (out_is_ascii) *out_is_ascii = true;
        return 0;
    }
    if (!ir_is_ascii_fast(buf, len)) {
        if (out_is_ascii) *out_is_ascii = false;
        return 0;
    }
    if (out_is_ascii) *out_is_ascii = true;
    if (len < 2) return 0;

    uint64_t mask = 0;
    uint8_t b0 = buf[0];
    uint8_t prev = (b0 >= 'A' && b0 <= 'Z') ? (uint8_t)(b0 | 0x20) : b0;

    size_t i = 1;
    while (i + 4 <= len) {
        uint8_t c0 = buf[i];
        uint8_t c1 = buf[i + 1];
        uint8_t c2 = buf[i + 2];
        uint8_t c3 = buf[i + 3];
        uint8_t l0 = (c0 >= 'A' && c0 <= 'Z') ? (uint8_t)(c0 | 0x20) : c0;
        uint8_t l1 = (c1 >= 'A' && c1 <= 'Z') ? (uint8_t)(c1 | 0x20) : c1;
        uint8_t l2 = (c2 >= 'A' && c2 <= 'Z') ? (uint8_t)(c2 | 0x20) : c2;
        uint8_t l3 = (c3 >= 'A' && c3 <= 'Z') ? (uint8_t)(c3 | 0x20) : c3;

        mask |= (1ULL << (((uint64_t)prev * 31ULL ^ l0) & 63ULL));
        mask |= (1ULL << (((uint64_t)l0 * 31ULL ^ l1) & 63ULL));
        mask |= (1ULL << (((uint64_t)l1 * 31ULL ^ l2) & 63ULL));
        mask |= (1ULL << (((uint64_t)l2 * 31ULL ^ l3) & 63ULL));
        prev = l3;
        i += 4;
    }
    while (i < len) {
        uint8_t c = buf[i];
        uint8_t lc = (c >= 'A' && c <= 'Z') ? (uint8_t)(c | 0x20) : c;
        mask |= (1ULL << (((uint64_t)prev * 31ULL ^ lc) & 63ULL));
        prev = lc;
        i++;
    }
    return mask;
}

static inline bool ir_verify_interior_ci(const uint8_t *hay, const uint8_t *needle_lower, size_t nlen) {
    for (size_t j = 1; j + 1 < nlen; j++) {
        uint8_t c = hay[j];
        uint8_t lc = (c >= 'A' && c <= 'Z') ? (uint8_t)(c | 0x20) : c;
        if (lc != needle_lower[j]) return false;
    }
    return true;
}

ssize_t ir_neon_find_ci(const uint8_t *haystack, size_t hlen, const uint8_t *needle_lower, size_t nlen) {
    if (!haystack || !needle_lower || nlen == 0 || hlen < nlen) {
        return -1;
    }

    uint8_t first = needle_lower[0];
    uint8_t last = needle_lower[nlen - 1];
    size_t limit = hlen - nlen;
    size_t i = 0;

#if defined(__aarch64__)
    if (nlen == 1) {
        uint8x16_t vfirst = vdupq_n_u8(first);
        while (i + 16 <= hlen) {
            uint8x16_t chunk = ir_neon_tolower_ascii(vld1q_u8(haystack + i));
            uint8x16_t eq = vceqq_u8(chunk, vfirst);
            if (vmaxvq_u8(eq) != 0) {
                uint64_t nibbles = vget_lane_u64(vreinterpret_u64_u8(vshrn_n_u16(vreinterpretq_u16_u8(eq), 4)), 0);
                if (nibbles != 0) {
                    return (ssize_t)(i + ((size_t)__builtin_ctzll(nibbles) >> 2));
                }
            }
            i += 16;
        }
        while (i < hlen) {
            uint8_t c = haystack[i];
            uint8_t lc = (c >= 'A' && c <= 'Z') ? (uint8_t)(c | 0x20) : c;
            if (lc == first) return (ssize_t)i;
            i++;
        }
        return -1;
    }

    uint8x16_t vfirst = vdupq_n_u8(first);
    uint8x16_t vlast = vdupq_n_u8(last);

    // Strictly bounded: never read past haystack[hlen - 1]
    while (i + (nlen - 1) + 16 <= hlen) {
        uint8x16_t c0 = ir_neon_tolower_ascii(vld1q_u8(haystack + i));
        uint8x16_t c1 = ir_neon_tolower_ascii(vld1q_u8(haystack + i + nlen - 1));
        uint8x16_t eq = vandq_u8(vceqq_u8(c0, vfirst), vceqq_u8(c1, vlast));

        if (vmaxvq_u8(eq) != 0) {
            uint64_t nibbles = vget_lane_u64(vreinterpret_u64_u8(vshrn_n_u16(vreinterpretq_u16_u8(eq), 4)), 0);
            while (nibbles != 0) {
                unsigned tz = (unsigned)__builtin_ctzll(nibbles);
                size_t pos = i + (tz >> 2);
                if (ir_verify_interior_ci(haystack + pos, needle_lower, nlen)) {
                    return (ssize_t)pos;
                }
                nibbles &= ~(0xFULL << (tz & ~3u));
            }
        }
        i += 16;
    }
#endif

    while (i <= limit) {
        uint8_t c0 = haystack[i];
        uint8_t l0 = (c0 >= 'A' && c0 <= 'Z') ? (uint8_t)(c0 | 0x20) : c0;
        if (l0 == first) {
            uint8_t cl = haystack[i + nlen - 1];
            uint8_t ll = (cl >= 'A' && cl <= 'Z') ? (uint8_t)(cl | 0x20) : cl;
            if (ll == last && ir_verify_interior_ci(haystack + i, needle_lower, nlen)) {
                return (ssize_t)i;
            }
        }
        i++;
    }
    return -1;
}

size_t ir_utf8_collapse_ws(const uint8_t *src, size_t len, uint8_t *dst) {
    if (!src || !dst || len == 0) return 0;
    size_t out = 0;
    bool last_ws = true; // trims leading spaces
    for (size_t i = 0; i < len; i++) {
        uint8_t b = src[i];
        if (b == ' ' || b == '\n' || b == '\r' || b == '\t') {
            if (!last_ws) {
                dst[out++] = ' ';
                last_ws = true;
            }
        } else {
            dst[out++] = b;
            last_ws = false;
        }
    }
    if (last_ws && out > 0) {
        out--;
    }
    return out;
}
