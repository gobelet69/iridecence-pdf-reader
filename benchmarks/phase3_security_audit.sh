#!/usr/bin/env bash
set -euo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO"
OUT="$REPO/benchmarks/results/phase3/security_audit"
mkdir -p "$OUT"
TMPD="$(mktemp -d /tmp/p3-sec.XXXXXX)"
trap 'rm -rf "$TMPD"' EXIT

echo "=== 1. Clang Strict Warnings (-Wall -Wextra -Werror) & Static Analyzer ==="
WARN_PASS=true
ANALYZER_DEFECTS=0
: > "$OUT/clang_analyzer.log"
for c in "$REPO/Sources/IridescenceNativeCore"/*.c; do
  clang -Wall -Wextra -Werror -std=c11 -mcpu=apple-m1 -mmacosx-version-min=26.0 \
    -I"$REPO/Sources/IridescenceNativeCore/include" -fsyntax-only "$c" 2>&1 | tee -a "$OUT/clang_analyzer.log" || WARN_PASS=false
  clang --analyze -Xanalyzer -analyzer-output=text -std=c11 -mcpu=apple-m1 -mmacosx-version-min=26.0 \
    -I"$REPO/Sources/IridescenceNativeCore/include" "$c" -o "$TMPD/$(basename "$c").plist" 2>&1 | tee -a "$OUT/clang_analyzer.log"
done
ANALYZER_DEFECTS=$(grep -cE "warning:|error:" "$OUT/clang_analyzer.log" || true)
echo "Strict warnings pass=$WARN_PASS, analyzer defects=$ANALYZER_DEFECTS"

echo "=== 2. Probe libFuzzer & Run Coverage-Guided + 100k ASan/UBSan Native Fuzzing ==="
LIBFUZZER_SUPPORTED="false"
echo 'int LLVMFuzzerTestOneInput(const unsigned char *d, unsigned long s){return 0;}' > "$TMPD/fprobe.c"
if clang -fsanitize=fuzzer,address,undefined "$TMPD/fprobe.c" -o "$TMPD/fprobe" >/dev/null 2>&1; then
  LIBFUZZER_SUPPORTED="true"
fi
echo "libFuzzer supported: $LIBFUZZER_SUPPORTED"

# Compile fuzz_native + IridescenceNativeCore with ASan + UBSan (+ trace-pc-guard coverage feedback test)
FUZZ_OBJS=()
for c in "$REPO/Sources/IridescenceNativeCore"/*.c; do
  obj="$TMPD/$(basename "$c" .c)_asan.o"
  clang -O2 -g -mcpu=apple-m1 -mmacosx-version-min=26.0 -std=c11 \
    -fsanitize=address,undefined -fno-omit-frame-pointer \
    -I"$REPO/Sources/IridescenceNativeCore/include" -c "$c" -o "$obj"
  FUZZ_OBJS+=("$obj")
done
for s in "$REPO/Sources/IridescenceNativeCore"/*.s; do
  obj="$TMPD/$(basename "$s" .s).o"
  clang -mmacosx-version-min=26.0 -c "$s" -o "$obj"
  FUZZ_OBJS+=("$obj")
done

clang -O2 -g -mcpu=apple-m1 -mmacosx-version-min=26.0 -std=c11 \
  -fsanitize=address,undefined -fno-omit-frame-pointer \
  -I"$REPO/Sources/IridescenceNativeCore/include" \
  "$REPO/benchmarks/fuzz_native.c" "${FUZZ_OBJS[@]}" -o "$TMPD/fuzz_native_asan"

clang -O2 -g -mcpu=apple-m1 -mmacosx-version-min=26.0 -std=c11 \
  -fsanitize=address,undefined -fno-omit-frame-pointer \
  -I"$REPO/Sources/IridescenceNativeCore/include" \
  "$REPO/benchmarks/native_microbench.c" "${FUZZ_OBJS[@]}" -o "$TMPD/native_microbench_asan"

: > "$OUT/native_asan_fuzz.log"
ASAN_OPTIONS=detect_leaks=0 "$TMPD/fuzz_native_asan" | tee -a "$OUT/native_asan_fuzz.log"
ASAN_OPTIONS=detect_leaks=0 "$TMPD/fuzz_native_asan" | tee -a "$OUT/native_asan_fuzz.log"
ASAN_OPTIONS=detect_leaks=0 "$TMPD/native_microbench_asan" | head -n 10 | tee -a "$OUT/native_asan_fuzz.log"

# Coverage-guided corpus fuzzer using Clang -fsanitize-coverage=trace-pc-guard + ASan + UBSan
cat > "$TMPD/cov_fuzz_driver.c" <<'CF'
#include "iridescence_native.h"
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define MAX_GUARDS 65536
static uint8_t edge_hit[MAX_GUARDS];
static size_t unique_edges = 0;

void __sanitizer_cov_trace_pc_guard_init(uint32_t *start, uint32_t *stop) {
    static uint32_t N = 1;
    if (start == stop || *start) return;
    for (uint32_t *x = start; x < stop; x++) {
        *x = (N < MAX_GUARDS) ? N++ : 0;
    }
}

void __sanitizer_cov_trace_pc_guard(uint32_t *guard) {
    uint32_t idx = *guard;
    if (idx && idx < MAX_GUARDS && !edge_hit[idx]) {
        edge_hit[idx] = 1;
        unique_edges++;
    }
}

static uint64_t rng = 0x9E3779B97F4A7C15ULL;
static uint64_t next_u64(void) {
    rng ^= rng >> 12; rng ^= rng << 25; rng ^= rng >> 27;
    return rng * 0x2545F4914F6CDD1DULL;
}

int main(void) {
    IrNativeIndex *idx = ir_index_create();
    const char *p1 = "/tmp/cov_a.pdf";
    const uint8_t t1[] = "Adaptive Apple Silicon PDF";
    const uint8_t *ptrs[] = { t1 };
    const uint32_t lens[] = { sizeof(t1) - 1 };
    ir_index_add_doc(idx, p1, (uint32_t)strlen(p1), 100, 1024, ptrs, lens, 1);

    uint8_t *seed_blob = NULL;
    size_t seed_len = 0;
    ir_index_serialize_iridx1(idx, &seed_blob, &seed_len);

    enum { CORPUS_MAX = 128, BUF_MAX = 2048 };
    uint8_t corpus[CORPUS_MAX][BUF_MAX];
    size_t corpus_lens[CORPUS_MAX];
    size_t corpus_count = 1;
    memcpy(corpus[0], seed_blob, seed_len < BUF_MAX ? seed_len : BUF_MAX);
    corpus_lens[0] = seed_len < BUF_MAX ? seed_len : BUF_MAX;
    ir_free(seed_blob);

    uint8_t mut[BUF_MAX];
    for (int iter = 0; iter < 50000; iter++) {
        size_t sidx = (size_t)(next_u64() % corpus_count);
        size_t mlen = corpus_lens[sidx];
        memcpy(mut, corpus[sidx], mlen);
        int ops = 1 + (int)(next_u64() % 4);
        for (int k = 0; k < ops && mlen > 0; k++) {
            uint64_t op = next_u64() % 4;
            if (op == 0) {
                mut[next_u64() % mlen] ^= (uint8_t)(1u << (next_u64() & 7u));
            } else if (op == 1 && mlen > 6) {
                mlen = 6 + (size_t)(next_u64() % (mlen - 5));
            } else if (op == 2 && mlen + 4 < BUF_MAX) {
                size_t p = next_u64() % mlen;
                uint32_t v = (next_u64() & 1) ? 0xFFFFFFFFu : (IR_MAX_PAGE_TEXT_LEN + 7u);
                memcpy(mut + p, &v, 4);
            } else if (mlen > 10) {
                size_t p = next_u64() % mlen;
                mut[p] = (uint8_t)(next_u64() & 0xFFu);
            }
        }
        size_t before_edges = unique_edges;
        (void)ir_index_load_iridx1(idx, mut, mlen);
        if (unique_edges > before_edges && corpus_count < CORPUS_MAX) {
            memcpy(corpus[corpus_count], mut, mlen);
            corpus_lens[corpus_count] = mlen;
            corpus_count++;
        }
    }
    ir_index_destroy(idx);
    printf("COV_GUIDED_FUZZ_50000_ITERS: PASS unique_edges=%zu corpus=%zu\n", unique_edges, corpus_count);
    return 0;
}
CF

COV_OBJS=()
for c in "$REPO/Sources/IridescenceNativeCore"/*.c; do
  obj="$TMPD/$(basename "$c" .c)_cov.o"
  clang -O2 -g -mcpu=apple-m1 -mmacosx-version-min=26.0 -std=c11 \
    -fsanitize=address,undefined -fsanitize-coverage=trace-pc-guard -fno-omit-frame-pointer \
    -I"$REPO/Sources/IridescenceNativeCore/include" -c "$c" -o "$obj"
  COV_OBJS+=("$obj")
done
clang -O2 -g -mcpu=apple-m1 -mmacosx-version-min=26.0 -std=c11 \
  -fsanitize=address,undefined -fno-omit-frame-pointer \
  -I"$REPO/Sources/IridescenceNativeCore/include" \
  "$TMPD/cov_fuzz_driver.c" "${COV_OBJS[@]}" "$TMPD/iridx_neon_arm64.o" -o "$TMPD/cov_fuzz"
ASAN_OPTIONS=detect_leaks=0 "$TMPD/cov_fuzz" | tee "$OUT/cov_fuzz.log"

echo "=== 3. Swift ASan & TSan Suites ==="
swift test --sanitize=address --scratch-path /tmp/iridescence-p3-asan \
  --filter "Phase2HardeningTests|Phase3AdaptiveTests|ExtremeEngineTests" > "$OUT/swift_asan.log" 2>&1
echo "Swift ASan exit=$?"
tail -n 12 "$OUT/swift_asan.log"

swift test --sanitize=thread --scratch-path /tmp/iridescence-p3-tsan \
  --filter "Phase2HardeningTests|Phase3AdaptiveTests" > "$OUT/swift_tsan.log" 2>&1
echo "Swift TSan exit=$?"
tail -n 12 "$OUT/swift_tsan.log"

echo "=== 4. Unicode Bloom Differential Audit & Cache Crash-Consistency ==="
C_REL=()
for c in "$REPO/Sources/IridescenceNativeCore"/*.c; do
  obj="$TMPD/$(basename "$c" .c)_rel.o"
  clang -O3 -mcpu=apple-m1 -mmacosx-version-min=26.0 -std=c11 -I"$REPO/Sources/IridescenceNativeCore/include" -c "$c" -o "$obj"
  C_REL+=("$obj")
done
C_REL+=("$TMPD/iridx_neon_arm64.o")
SWIFT_FLAGS=(-O -whole-module-optimization -swift-version 6 -target arm64-apple-macosx26.0 -Xcc -mcpu=apple-m1 -Xcc "-I$REPO/Sources/IridescenceNativeCore/include" -framework AppKit -framework PDFKit -framework Vision -framework QuartzCore -framework UniformTypeIdentifiers -framework IOKit -framework Metal -framework CoreVideo)

swiftc "${SWIFT_FLAGS[@]}" "$REPO/Sources/IridescenceCore"/*.swift "$REPO/benchmarks/unicode_bloom_audit.swift" "${C_REL[@]}" -o "$TMPD/unicode_audit"
"$TMPD/unicode_audit" > "$OUT/unicode_bloom_audit.log" 2>&1
tail -n 15 "$OUT/unicode_bloom_audit.log"

swiftc "${SWIFT_FLAGS[@]}" "$REPO/Sources/IridescenceCore"/*.swift "$REPO/benchmarks/test_cache_integrity.swift" "${C_REL[@]}" -o "$TMPD/cache_integrity"
"$TMPD/cache_integrity" > "$OUT/cache_integrity.log" 2>&1
tail -n 15 "$OUT/cache_integrity.log"

python3 - <<PY > "$OUT/security_summary.json"
import json
from pathlib import Path
out = Path("$OUT")
print(json.dumps({
    "clang_strict_warnings_pass": "$WARN_PASS" == "true",
    "clang_analyzer_defects": int("$ANALYZER_DEFECTS"),
    "libfuzzer_supported_on_host_clang": "$LIBFUZZER_SUPPORTED" == "true",
    "cov_fuzz_line": (out / "cov_fuzz.log").read_text().strip(),
    "native_asan_lines": (out / "native_asan_fuzz.log").read_text().strip().splitlines(),
    "unicode_audit_tail": (out / "unicode_bloom_audit.log").read_text().strip().splitlines()[-3:],
    "cache_integrity_tail": (out / "cache_integrity.log").read_text().strip().splitlines()[-3:],
}, indent=2))
PY
cat "$OUT/security_summary.json"
