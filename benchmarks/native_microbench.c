#define _DARWIN_C_SOURCE
#include <assert.h>
#include <ctype.h>
#include <mach/mach_time.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <unistd.h>
#include "iridescence_native.h"

static double ticks_to_ns_factor = 0.0;

static void init_timebase(void) {
    mach_timebase_info_data_t info;
    mach_timebase_info(&info);
    ticks_to_ns_factor = (double)info.numer / (double)info.denom;
}

static inline uint64_t now_ticks(void) {
    return mach_absolute_time();
}

static int cmp_double(const void *a, const void *b) {
    double da = *(const double *)a;
    double db = *(const double *)b;
    return (da > db) - (da < db);
}

static ssize_t ref_scalar_find_ci(const uint8_t *hay, size_t hlen, const uint8_t *needle_lower, size_t nlen) {
    if (!hay || !needle_lower || nlen == 0 || hlen < nlen) return -1;
    size_t limit = hlen - nlen;
    for (size_t i = 0; i <= limit; i++) {
        bool ok = true;
        for (size_t j = 0; j < nlen; j++) {
            uint8_t c = hay[i + j];
            uint8_t lc = (c >= 'A' && c <= 'Z') ? (uint8_t)(c | 0x20) : c;
            if (lc != needle_lower[j]) {
                ok = false;
                break;
            }
        }
        if (ok) return (ssize_t)i;
    }
    return -1;
}

static int ref_scalar_is_ascii(const uint8_t *buf, size_t len) {
    if (!buf || len == 0) return 1;
    for (size_t i = 0; i < len; i++) {
        if (buf[i] >= 0x80) return 0;
    }
    return 1;
}

static void run_guard_page_safety_suite(void) {
    long page_sz = sysconf(_SC_PAGESIZE);
    assert(page_sz >= 4096);
    // 3 pages: [PROT_NONE guard][RW payload page][PROT_NONE guard]
    uint8_t *region = (uint8_t *)mmap(NULL, (size_t)page_sz * 3, PROT_READ | PROT_WRITE, MAP_ANON | MAP_PRIVATE, -1, 0);
    assert(region != MAP_FAILED);
    assert(mprotect(region, (size_t)page_sz, PROT_NONE) == 0);
    assert(mprotect(region + page_sz * 2, (size_t)page_sz, PROT_NONE) == 0);

    uint8_t *rw = region + page_sz;
    uint8_t *rw_end = rw + page_sz;

    uint64_t rng = 0x123456789ABCDEF0ULL;
    size_t tests_run = 0;

    // 1) Trailing guard edge: payload ends right at rw_end (1 byte before SIGSEGV page)
    for (size_t hlen = 0; hlen <= 129; hlen++) {
        uint8_t *hay = rw_end - hlen;
        for (size_t k = 0; k < hlen; k++) {
            rng = rng * 6364136223846793005ULL + 1442695040888963407ULL;
            hay[k] = (uint8_t)('a' + (rng % 26));
        }
        // Make some uppercase, plus occasional 'Z' decoy
        if (hlen > 5) hay[hlen / 2] = 'Z';

        // Check ir_is_ascii variants right against trailing guard page
        int ref_a = ref_scalar_is_ascii(hay, hlen);
        assert(ir_is_ascii(hay, hlen) == ref_a);
        assert(ir_is_ascii_arm64(hay, hlen) == ref_a);
        tests_run++;

        if (hlen > 0) {
            // Insert 1 high bit near the very end to verify boundary detection
            hay[hlen - 1] = 0xC3;
            assert(ir_is_ascii(hay, hlen) == 0);
            assert(ir_is_ascii_arm64(hay, hlen) == 0);
            hay[hlen - 1] = 'a';
        }

        uint8_t needle[40];
        for (size_t nlen = 1; nlen <= 33; nlen++) {
            for (size_t k = 0; k < nlen; k++) {
                rng = rng * 6364136223846793005ULL + 1442695040888963407ULL;
                needle[k] = (uint8_t)('a' + (rng % 4)); // high decoy frequency
            }
            // Test miss
            ssize_t r0 = ref_scalar_find_ci(hay, hlen, needle, nlen);
            ssize_t c0 = ir_neon_find_ci(hay, hlen, needle, nlen);
            ssize_t a0 = ir_neon_find_ci_arm64(hay, hlen, needle, nlen);
            if (c0 != r0 || a0 != r0) {
                fprintf(stderr, "GUARD FAIL trailing hlen=%zu nlen=%zu ref=%zd c=%zd asm=%zd\n", hlen, nlen, r0, c0, a0);
                abort();
            }
            tests_run++;

            // Test match near end
            if (hlen >= nlen) {
                for (size_t k = 0; k < nlen; k++) {
                    hay[hlen - nlen + k] = (k & 1) ? (uint8_t)toupper(needle[k]) : needle[k];
                }
                ssize_t r1 = ref_scalar_find_ci(hay, hlen, needle, nlen);
                ssize_t c1 = ir_neon_find_ci(hay, hlen, needle, nlen);
                ssize_t a1 = ir_neon_find_ci_arm64(hay, hlen, needle, nlen);
                if (c1 != r1 || a1 != r1) {
                    fprintf(stderr, "GUARD MATCH FAIL trailing hlen=%zu nlen=%zu ref=%zd c=%zd asm=%zd\n", hlen, nlen, r1, c1, a1);
                    abort();
                }
                tests_run++;
            }
        }
    }

    // 2) Leading guard edge + misaligned offsets 0..15
    for (size_t align = 0; align <= 15; align++) {
        uint8_t *hay = rw + align;
        size_t hlen = 97;
        for (size_t k = 0; k < hlen; k++) hay[k] = (uint8_t)('a' + (k % 23));
        uint8_t needle[] = {'w', 'a', 'b', 'c'};
        assert(ir_neon_find_ci(hay, hlen, needle, sizeof(needle)) == ref_scalar_find_ci(hay, hlen, needle, sizeof(needle)));
        assert(ir_neon_find_ci_arm64(hay, hlen, needle, sizeof(needle)) == ref_scalar_find_ci(hay, hlen, needle, sizeof(needle)));
        hay[align + 30] = 'W';
        hay[align + 31] = 'A';
        hay[align + 32] = 'b';
        hay[align + 33] = 'C';
        ssize_t r2 = ref_scalar_find_ci(hay, hlen, needle, sizeof(needle));
        assert(ir_neon_find_ci(hay, hlen, needle, sizeof(needle)) == r2);
        assert(ir_neon_find_ci_arm64(hay, hlen, needle, sizeof(needle)) == r2);
        tests_run++;
    }

    // Check needle crossing trailing guard page? needle itself is allocated right against rw_end too
    for (size_t nlen = 1; nlen <= 33; nlen++) {
        uint8_t *needle_guard = rw_end - nlen;
        for (size_t k = 0; k < nlen; k++) needle_guard[k] = 'x';
        uint8_t hay[128];
        memset(hay, 'y', sizeof(hay));
        hay[90] = 'X';
        assert(ir_neon_find_ci(hay, sizeof(hay), needle_guard, nlen) == ref_scalar_find_ci(hay, sizeof(hay), needle_guard, nlen));
        assert(ir_neon_find_ci_arm64(hay, sizeof(hay), needle_guard, nlen) == ref_scalar_find_ci(hay, sizeof(hay), needle_guard, nlen));
        tests_run++;
    }

    munmap(region, (size_t)page_sz * 3);
    printf("Guard-page boundary & differential equivalence tests PASSED (%zu cases).\n", tests_run);
}

typedef struct {
    const char *name;
    size_t len;
    size_t align;
    size_t nlen;
    double median_ns;
    double mean_ns;
    double p95_ns;
    double gbps;
} BenchRow;

#define MAX_ROWS 256
static BenchRow g_rows[MAX_ROWS];
static size_t g_row_count = 0;

static void record_bench(const char *name, size_t len, size_t align, size_t nlen, double *samples_ns, int reps) {
    qsort(samples_ns, (size_t)reps, sizeof(double), cmp_double);
    double sum = 0.0;
    for (int i = 0; i < reps; i++) sum += samples_ns[i];
    double median = (reps % 2 == 0) ? 0.5 * (samples_ns[reps / 2 - 1] + samples_ns[reps / 2]) : samples_ns[reps / 2];
    double mean = sum / reps;
    int p95_idx = (int)((reps - 1) * 0.95);
    double p95 = samples_ns[p95_idx];
    double gbps = median > 0.0 ? ((double)len / median) : 0.0; // bytes/ns == GB/s

    if (g_row_count < MAX_ROWS) {
        g_rows[g_row_count++] = (BenchRow){name, len, align, nlen, median, mean, p95, gbps};
    }
    printf("%-28s len=%7zu align=%2zu nlen=%2zu median=%9.2f ns  p95=%9.2f ns  %.2f GB/s\n",
           name, len, align, nlen, median, p95, gbps);
}

int main(int argc, char **argv) {
    init_timebase();
    run_guard_page_safety_suite();

    const char *json_path = argc > 1 ? argv[1] : NULL;
    const char *csv_path = argc > 2 ? argv[2] : NULL;

    size_t max_buf = 1048576 + 64;
    uint8_t *raw = (uint8_t *)malloc(max_buf);
    assert(raw != NULL);
    memset(raw, 'e', max_buf);
    raw[max_buf - 1] = '\0';

    const size_t ascii_sizes[] = {64, 512, 4096, 16384, 65536, 1048576};
    const int reps = 15;
    double samples[15];
    volatile int sink = 0;

    // 1. ASCII validation benchmarks (C+NEON vs ARM64 ASM vs scalar)
    for (size_t s = 0; s < sizeof(ascii_sizes) / sizeof(ascii_sizes[0]); s++) {
        size_t len = ascii_sizes[s];
        uint8_t *buf = raw + 16; // aligned
        int iters = len >= 262144 ? 100 : (len >= 16384 ? 2000 : 20000);

        // Warmup
        for (int w = 0; w < 50; w++) sink ^= ir_is_ascii(buf, len) ^ ir_is_ascii_arm64(buf, len);

        for (int r = 0; r < reps; r++) {
            uint64_t t0 = now_ticks();
            for (int k = 0; k < iters; k++) sink ^= ir_is_ascii(buf, len);
            uint64_t t1 = now_ticks();
            samples[r] = ((double)(t1 - t0) * ticks_to_ns_factor) / (double)iters;
        }
        record_bench("is_ascii_c_neon", len, 0, 0, samples, reps);

        for (int r = 0; r < reps; r++) {
            uint64_t t0 = now_ticks();
            for (int k = 0; k < iters; k++) sink ^= ir_is_ascii_arm64(buf, len);
            uint64_t t1 = now_ticks();
            samples[r] = ((double)(t1 - t0) * ticks_to_ns_factor) / (double)iters;
        }
        record_bench("is_ascii_arm64_asm", len, 0, 0, samples, reps);

        for (int r = 0; r < reps; r++) {
            uint64_t t0 = now_ticks();
            for (int k = 0; k < iters; k++) sink ^= ref_scalar_is_ascii(buf, len);
            uint64_t t1 = now_ticks();
            samples[r] = ((double)(t1 - t0) * ticks_to_ns_factor) / (double)iters;
        }
        record_bench("is_ascii_scalar_c", len, 0, 0, samples, reps);
    }

    // 2. Case-insensitive substring search benchmarks (miss & near-end hit & misaligned)
    // Fill realistic mixed-case text with repeating patterns and decoys
    for (size_t i = 0; i < 65536 + 64; i++) {
        raw[i] = (uint8_t)((i % 7 == 0) ? 'E' : ('a' + (i % 25)));
    }
    raw[65536] = '\0';

    const size_t find_sizes[] = {512, 4096, 16384, 65536};
    const uint8_t needle8[] = "research";
    const size_t nlen = 8;

    for (size_t s = 0; s < sizeof(find_sizes) / sizeof(find_sizes[0]); s++) {
        size_t len = find_sizes[s];
        int iters = len >= 16384 ? 1500 : 12000;

        for (size_t align_idx = 0; align_idx < 2; align_idx++) {
            size_t align = align_idx == 0 ? 0 : 3;
            uint8_t *buf = raw + 16 + align;
            // Ensure C-string NUL for strcasestr comparison without corrupting buf beyond len
            uint8_t saved_end = buf[len];
            buf[len] = '\0';

            for (int r = 0; r < reps; r++) {
                uint64_t t0 = now_ticks();
                for (int k = 0; k < iters; k++) sink ^= (int)ir_neon_find_ci(buf, len, needle8, nlen);
                uint64_t t1 = now_ticks();
                samples[r] = ((double)(t1 - t0) * ticks_to_ns_factor) / (double)iters;
            }
            record_bench("find_ci_miss_c_neon", len, align, nlen, samples, reps);

            for (int r = 0; r < reps; r++) {
                uint64_t t0 = now_ticks();
                for (int k = 0; k < iters; k++) sink ^= (int)ir_neon_find_ci_arm64(buf, len, needle8, nlen);
                uint64_t t1 = now_ticks();
                samples[r] = ((double)(t1 - t0) * ticks_to_ns_factor) / (double)iters;
            }
            record_bench("find_ci_miss_arm64_asm", len, align, nlen, samples, reps);

            for (int r = 0; r < reps; r++) {
                uint64_t t0 = now_ticks();
                for (int k = 0; k < iters; k++) {
                    char *hit = strcasestr((const char *)buf, "research");
                    sink ^= (hit != NULL);
                }
                uint64_t t1 = now_ticks();
                samples[r] = ((double)(t1 - t0) * ticks_to_ns_factor) / (double)iters;
            }
            record_bench("find_ci_miss_libc_strcasestr", len, align, nlen, samples, reps);

            // Decoy benchmark where every char is 'r'/'R' except interior mismatch (stress first-byte check vs first+last)
            uint8_t *decoy = (uint8_t *)malloc(len + 1);
            assert(decoy != NULL);
            for (size_t i = 0; i < len; i++) {
                decoy[i] = (i & 1) ? 'r' : 'h';
            }
            decoy[len] = '\0';
            for (int r = 0; r < reps; r++) {
                uint64_t t0 = now_ticks();
                for (int k = 0; k < iters; k++) sink ^= (int)ir_neon_find_ci(decoy, len, needle8, nlen);
                uint64_t t1 = now_ticks();
                samples[r] = ((double)(t1 - t0) * ticks_to_ns_factor) / (double)iters;
            }
            record_bench("find_ci_decoy_c_neon", len, align, nlen, samples, reps);

            for (int r = 0; r < reps; r++) {
                uint64_t t0 = now_ticks();
                for (int k = 0; k < iters; k++) sink ^= (int)ir_neon_find_ci_arm64(decoy, len, needle8, nlen);
                uint64_t t1 = now_ticks();
                samples[r] = ((double)(t1 - t0) * ticks_to_ns_factor) / (double)iters;
            }
            record_bench("find_ci_decoy_arm64_asm", len, align, nlen, samples, reps);
            free(decoy);

            buf[len] = saved_end;
        }
    }

    if (csv_path) {
        FILE *f = fopen(csv_path, "w");
        if (f) {
            fprintf(f, "kernel,len_bytes,align,nlen,median_ns,mean_ns,p95_ns,throughput_gbps\n");
            for (size_t i = 0; i < g_row_count; i++) {
                BenchRow *r = &g_rows[i];
                fprintf(f, "%s,%zu,%zu,%zu,%.3f,%.3f,%.3f,%.4f\n",
                        r->name, r->len, r->align, r->nlen, r->median_ns, r->mean_ns, r->p95_ns, r->gbps);
            }
            fclose(f);
        }
    }

    if (json_path) {
        FILE *f = fopen(json_path, "w");
        if (f) {
            fprintf(f, "{\n  \"sink\": %d,\n  \"results\": [\n", sink);
            for (size_t i = 0; i < g_row_count; i++) {
                BenchRow *r = &g_rows[i];
                fprintf(f, "    {\"kernel\": \"%s\", \"len_bytes\": %zu, \"align\": %zu, \"nlen\": %zu, \"median_ns\": %.3f, \"mean_ns\": %.3f, \"p95_ns\": %.3f, \"throughput_gbps\": %.4f}%s\n",
                        r->name, r->len, r->align, r->nlen, r->median_ns, r->mean_ns, r->p95_ns, r->gbps,
                        (i + 1 < g_row_count) ? "," : "");
            }
            fprintf(f, "  ]\n}\n");
            fclose(f);
        }
    }

    free(raw);
    return 0;
}
