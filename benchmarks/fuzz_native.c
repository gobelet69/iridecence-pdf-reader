#include "iridescence_native.h"
#include <assert.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <unistd.h>

static uint64_t rng_state = 0x517cc1b727220a95ULL;
static inline uint64_t xorshift64(void) {
    uint64_t x = rng_state;
    x ^= x >> 12;
    x ^= x << 25;
    x ^= x >> 27;
    rng_state = x;
    return x * 0x2545F4914F6CDD1DULL;
}

static inline uint8_t to_lower_ascii(uint8_t b) {
    return (b >= 'A' && b <= 'Z') ? (uint8_t)(b | 0x20u) : b;
}

static ssize_t ref_find_ci(const uint8_t *h, size_t hlen, const uint8_t *n_lower, size_t nlen) {
    if (!h || !n_lower || nlen == 0 || hlen < nlen) return -1;
    for (size_t i = 0; i <= hlen - nlen; i++) {
        size_t j = 0;
        for (; j < nlen; j++) {
            if (to_lower_ascii(h[i + j]) != n_lower[j]) break;
        }
        if (j == nlen) return (ssize_t)i;
    }
    return -1;
}

static int ref_is_ascii(const uint8_t *b, size_t len) {
    if (!b || len == 0) return 1;
    for (size_t i = 0; i < len; i++) {
        if (b[i] >= 0x80) return 0;
    }
    return 1;
}

static size_t ref_collapse_ws(const uint8_t *src, size_t len, uint8_t *dst) {
    if (!src || !dst || len == 0) return 0;
    size_t out = 0;
    int prev_space = 1; // match ir_utf8_collapse_ws trimming leading/trailing spaces
    for (size_t i = 0; i < len; i++) {
        uint8_t c = src[i];
        if (c == ' ' || c == '\n' || c == '\r' || c == '\t') {
            if (!prev_space) {
                dst[out++] = ' ';
                prev_space = 1;
            }
        } else {
            dst[out++] = c;
            prev_space = 0;
        }
    }
    if (prev_space && out > 0) {
        out--;
    }
    return out;
}

typedef struct {
    uint8_t *raw_map;
    size_t   total_map;
    uint8_t *rw_page;
    size_t   page_sz;
} GuardArena;

static GuardArena make_guard_arena(void) {
    size_t psz = (size_t)getpagesize();
    size_t total = psz * 3;
    uint8_t *p = (uint8_t *)mmap(NULL, total, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0);
    assert(p != MAP_FAILED);
    assert(mprotect(p, psz, PROT_NONE) == 0);
    assert(mprotect(p + psz * 2, psz, PROT_NONE) == 0);
    GuardArena g = {p, total, p + psz, psz};
    return g;
}

static void free_guard_arena(GuardArena g) {
    munmap(g.raw_map, g.total_map);
}

static void test_guard_pages_asm_and_simd(void) {
    GuardArena ha = make_guard_arena();
    GuardArena na = make_guard_arena();
    GuardArena ca = make_guard_arena();
    GuardArena cb = make_guard_arena();

    const size_t lengths[] = {0, 1, 2, 3, 4, 7, 8, 15, 16, 17, 31, 32, 33, 47, 63, 64, 65, 95, 127, 128, 129, 255, 511, 1024};
    size_t n_lengths = sizeof(lengths) / sizeof(lengths[0]);

    for (size_t li = 0; li < n_lengths; li++) {
        size_t hlen = lengths[li];
        // Test BOTH right-aligned up to PROT_NONE upper guard AND left-aligned at PROT_NONE lower guard
        for (int align_right = 0; align_right <= 1; align_right++) {
            uint8_t *hptr = align_right ? (ha.rw_page + ha.page_sz - hlen) : ha.rw_page;
            for (int iter = 0; iter < 40; iter++) {
                for (size_t k = 0; k < hlen; k++) {
                    hptr[k] = (uint8_t)((iter % 5 == 0) ? (xorshift64() & 0xFFu) : (32 + (xorshift64() % 95)));
                }
                int r_ref = ref_is_ascii(hptr, hlen);
                int r_c = ir_is_ascii(hptr, hlen);
#if defined(__aarch64__)
                int r_asm = ir_is_ascii_arm64(hptr, hlen);
                assert(r_asm == r_ref);
#endif
                assert(r_c == r_ref);

                bool a1 = false, a2 = false;
                IrBloom256 b256 = ir_neon_ascii_bloom256(hptr, hlen, &a1);
                uint64_t b64 = ir_neon_ascii_bloom64(hptr, hlen, &a2);
                assert(a1 == (r_ref == 1));
                assert(a2 == (r_ref == 1));
                if (!a1) {
                    assert((b256.w[0] | b256.w[1] | b256.w[2] | b256.w[3]) == 0);
                    assert(b64 == 0);
                }

                // Substring search differential across multiple nlen and tail boundaries
                for (size_t nlen = 1; nlen <= 37; nlen += (nlen < 6 ? 1 : 5)) {
                    uint8_t *nptr = na.rw_page + na.page_sz - nlen;
                    if (hlen >= nlen && (iter % 2 == 0)) {
                        size_t off = (size_t)(xorshift64() % (hlen - nlen + 1));
                        for (size_t j = 0; j < nlen; j++) nptr[j] = to_lower_ascii(hptr[off + j]);
                    } else {
                        for (size_t j = 0; j < nlen; j++) nptr[j] = (uint8_t)('a' + (xorshift64() % 26));
                    }
                    ssize_t expected = ref_find_ci(hptr, hlen, nptr, nlen);
                    ssize_t got_c = ir_neon_find_ci(hptr, hlen, nptr, nlen);
                    assert(got_c == expected);
#if defined(__aarch64__)
                    ssize_t got_asm = ir_neon_find_ci_arm64(hptr, hlen, nptr, nlen);
                    assert(got_asm == expected);
#endif
                    if (expected >= 0 && r_ref == 1 && nlen >= 2) {
                        IrBloom256 qb = ir_bloom256_compute(nptr, nlen);
                        assert(((b256.w[0] & qb.w[0]) == qb.w[0]) &&
                               ((b256.w[1] & qb.w[1]) == qb.w[1]) &&
                               ((b256.w[2] & qb.w[2]) == qb.w[2]) &&
                               ((b256.w[3] & qb.w[3]) == qb.w[3]));
                    }
                }

                // Collapse WS guard test
                uint8_t *dst_a = ca.rw_page + ca.page_sz - (hlen > 0 ? hlen : 1);
                uint8_t *dst_b = cb.rw_page + cb.page_sz - (hlen > 0 ? hlen : 1);
                size_t l1 = ir_utf8_collapse_ws(hptr, hlen, dst_a);
                size_t l2 = ref_collapse_ws(hptr, hlen, dst_b);
                assert(l1 == l2);
                if (l1 > 0) assert(memcmp(dst_a, dst_b, l1) == 0);
            }
        }
    }

    // Null/zero defensive boundary checks
    assert(ir_is_ascii(NULL, 100) == 1);
    assert(ir_neon_find_ci(NULL, 10, (const uint8_t *)"ab", 2) == -1);
    assert(ir_neon_find_ci((const uint8_t *)"ab", 2, NULL, 1) == -1);
    assert(ir_neon_find_ci((const uint8_t *)"ab", 2, (const uint8_t *)"", 0) == -1);
#if defined(__aarch64__)
    assert(ir_is_ascii_arm64(NULL, 100) == 1);
    assert(ir_neon_find_ci_arm64(NULL, 10, (const uint8_t *)"ab", 2) == -1);
    assert(ir_neon_find_ci_arm64((const uint8_t *)"ab", 2, NULL, 1) == -1);
    assert(ir_neon_find_ci_arm64((const uint8_t *)"ab", 2, (const uint8_t *)"", 0) == -1);
#endif

    free_guard_arena(ha);
    free_guard_arena(na);
    free_guard_arena(ca);
    free_guard_arena(cb);
    printf("GUARD_PAGE_ASM_SIMD: PASS\n");
}

static size_t build_valid_iridx1(uint8_t *out, size_t max_out, uint32_t docs) {
    assert(max_out >= 10);
    memcpy(out, "IRIDX1", 6);
    memcpy(out + 6, &docs, 4);
    size_t c = 10;
    for (uint32_t d = 0; d < docs; d++) {
        char path[64];
        int plen = snprintf(path, sizeof(path), "/tmp/fuzz/doc_%u.pdf", d);
        uint32_t u_plen = (uint32_t)plen;
        memcpy(out + c, &u_plen, 4); c += 4;
        memcpy(out + c, path, u_plen); c += u_plen;
        uint64_t mt = 1700000000ULL + d;
        uint64_t sz = 1024ULL + d * 17ULL;
        uint32_t pc = 2;
        memcpy(out + c, &mt, 8); c += 8;
        memcpy(out + c, &sz, 8); c += 8;
        memcpy(out + c, &pc, 4); c += 4;
        for (uint32_t p = 0; p < pc; p++) {
            char txt[96];
            int tlen = snprintf(txt, sizeof(txt), "Page %u of doc %u café NEON fuzz_needle_%u", p, d, d);
            uint32_t u_tlen = (uint32_t)tlen;
            memcpy(out + c, &u_tlen, 4); c += 4;
            memcpy(out + c, txt, u_tlen); c += u_tlen;
        }
    }
    return c;
}

static void fuzz_iridx_parsers_and_stream(void) {
    uint8_t base_blob[4096];
    size_t valid_len = build_valid_iridx1(base_blob, sizeof(base_blob), 4);

    IrNativeIndex *idx = ir_index_create();
    assert(idx != NULL);

    // 1. Truncate valid blob at EVERY byte offset 0..valid_len-1
    for (size_t cut = 0; cut < valid_len; cut++) {
        assert(ir_index_load_iridx1(idx, base_blob, cut) == -1);
    }
    assert(ir_index_load_iridx1(idx, base_blob, valid_len) == 0);
    assert(ir_index_doc_count(idx) == 4);
    assert(ir_index_page_count(idx) == 8);

    // 2. Round-trip via IrStreamWriter -> mmap -> serialize -> load
    char tmp_path[128], final_path[128];
    snprintf(tmp_path, sizeof(tmp_path), "/tmp/ir_fuzz_stream_%d.tmp", getpid());
    snprintf(final_path, sizeof(final_path), "/tmp/ir_fuzz_stream_%d.bin", getpid());
    IrStreamWriter *w = ir_stream_writer_open(tmp_path);
    assert(w != NULL);
    for (uint32_t d = 0; d < 4; d++) {
        assert(ir_stream_writer_copy_doc(w, idx, d) == 0);
    }
    assert(ir_stream_writer_finish(w, final_path) == 0);
    assert(ir_index_load_iridx1_mmap(idx, final_path) == 0);
    assert(ir_index_doc_count(idx) == 4);
    assert(ir_index_slab_bytes(idx) == valid_len);

    // 3. Batch search + cursor/cancel/cap stress
    uint32_t doc_ids[4] = {0, 1, 2, 3};
    IrSearchHit hits[8];
    uint32_t nd = 0, np = 0;
    const uint8_t needle[] = "neon";
    IrBloom256 qb = ir_bloom256_compute(needle, 4);
    uint32_t got = ir_index_search_batch(idx, doc_ids, 4, 0, 0, needle, 4, qb, true, true, 10, 8, hits, &nd, &np, NULL);
    assert(got == 8);

    // 4. 50,000 ASan+UBSan Fuzz Iterations (bit flips, integer extremes, random bytes, invalid UTF-8)
    uint8_t fuzz_buf[4096];
    for (int iter = 0; iter < 50000; iter++) {
        size_t flen = (size_t)(xorshift64() % sizeof(fuzz_buf));
        if (iter % 3 != 0) {
            // Mutated IRIDX1
            memcpy(fuzz_buf, base_blob, valid_len);
            flen = valid_len;
            int flips = 1 + (int)(xorshift64() % 6);
            for (int f = 0; f < flips; f++) {
                size_t pos = (size_t)(xorshift64() % flen);
                if (iter % 11 == 0 && pos + 4 <= flen) {
                    uint32_t ext = (uint32_t)((iter & 1) ? UINT32_MAX : (IR_MAX_PAGE_TEXT_LEN + 1));
                    memcpy(fuzz_buf + pos, &ext, 4);
                } else {
                    fuzz_buf[pos] ^= (uint8_t)(1u << (xorshift64() & 7u));
                }
            }
        } else {
            // Pure random bytes, sometimes with IRIDX1 header
            for (size_t j = 0; j < flen; j++) fuzz_buf[j] = (uint8_t)(xorshift64() & 0xFFu);
            if (flen >= 10 && (iter & 1)) {
                memcpy(fuzz_buf, "IRIDX1", 6);
            }
        }
        (void)ir_index_load_iridx1(idx, fuzz_buf, flen);
        if ((iter & 255) == 0 && flen >= 10) {
            // Also fuzz real disk mmap loader 200 times
            FILE *fp = fopen(final_path, "wb");
            if (fp) {
                fwrite(fuzz_buf, 1, flen, fp);
                fclose(fp);
                (void)ir_index_load_iridx1_mmap(idx, final_path);
            }
        }
    }

    unlink(tmp_path);
    unlink(final_path);
    ir_index_destroy(idx);
    printf("FUZZ_IRIDX1_50000_ITERS: PASS\n");
}

int main(void) {
    test_guard_pages_asm_and_simd();
    fuzz_iridx_parsers_and_stream();
    return 0;
}
