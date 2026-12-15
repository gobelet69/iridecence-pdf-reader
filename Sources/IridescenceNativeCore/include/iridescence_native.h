#ifndef IRIDESCENCE_NATIVE_H
#define IRIDESCENCE_NATIVE_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <sys/types.h>

#ifdef __cplusplus
extern "C" {
#endif

// Defensive DoS bounds matching AGENTS.md Rule 3.2
#define IR_MAX_ITEM_COUNT 50000u
#define IR_MAX_PATH_LEN 4096u
#define IR_MAX_PAGE_COUNT 25000u
#define IR_MAX_PAGE_TEXT_LEN 5000000u
#define IR_MAX_RECURSION_DEPTH 25

// Page descriptor flags
#define IR_PAGE_FLAG_ASCII       (1u << 0)
#define IR_PAGE_FLAG_BLOOM_VALID (1u << 1)

// --- SIMD / ASM Primitives ---

// Returns 1 if all bytes in [buf, buf+len) are < 0x80, else 0.
int ir_is_ascii(const uint8_t *buf, size_t len);

typedef struct {
    uint64_t w[4];
} IrBloom256;

// Computes 256-bit bigram Bloom filter on already-folded/lowercased bytes.
IrBloom256 ir_bloom256_compute(const uint8_t *buf, size_t len);

// Computes 256-bit ASCII-lowercased bigram Bloom filter if all bytes are ASCII.
// Sets *out_is_ascii to true/false. Returns zeroed filter if non-ASCII or len < 2.
IrBloom256 ir_neon_ascii_bloom256(const uint8_t *buf, size_t len, bool *out_is_ascii);

// Computes 64-bit ASCII-lowercased bigram Bloom mask if all bytes are ASCII.
// Sets *out_is_ascii to true/false. Returns 0 if non-ASCII or len < 2.
uint64_t ir_neon_ascii_bloom64(const uint8_t *buf, size_t len, bool *out_is_ascii);

// Case-insensitive ASCII substring search (needle_lower must be pre-lowercased ASCII).
// Returns byte offset of first match in haystack, or -1 if not found.
ssize_t ir_neon_find_ci(const uint8_t *haystack, size_t hlen, const uint8_t *needle_lower, size_t nlen);

#if defined(__aarch64__)
// Hand-tuned Apple ARM64 assembly kernels (exported for direct benchmark & differential testing).
int ir_is_ascii_arm64(const uint8_t *buf, size_t len);
ssize_t ir_neon_find_ci_arm64(const uint8_t *haystack, size_t hlen, const uint8_t *needle_lower, size_t nlen);
#endif

// Collapses \n, \r, \t, and consecutive spaces in src[0..len) into dst (capacity >= len).
// Returns collapsed length.
size_t ir_utf8_collapse_ws(const uint8_t *src, size_t len, uint8_t *dst);

// --- Compact Contiguous IRIDX Store ---

typedef struct IrNativeIndex IrNativeIndex;

typedef struct {
    IrBloom256 bloom;
    uint64_t   text_offset;
    uint32_t   text_len;
    uint32_t   doc_idx;
    uint32_t   page_idx;
    uint8_t    flags;
    uint8_t    reserved[7];
} IrPageDesc;

typedef struct {
    uint32_t doc_idx;
    uint32_t page_idx;
    uint32_t match_offset;
    uint32_t match_len;
    uint8_t  needs_icu_verify; // 1 if non-ASCII page/query candidate needing Foundation verify
    uint8_t  pad[3];
} IrSearchHit;

IrNativeIndex *ir_index_create(void);
void ir_index_destroy(IrNativeIndex *idx);
void ir_index_clear(IrNativeIndex *idx);
void ir_malloc_pressure_relief(void);

// Streaming IRIDX1 file writer (writes directly to disk with bounded 64KB buffer, zero slab growth).
typedef struct IrStreamWriter IrStreamWriter;
IrStreamWriter *ir_stream_writer_open(const char *tmp_path);
int ir_stream_writer_write_doc(
    IrStreamWriter *writer,
    const char *path,
    uint32_t path_len,
    uint64_t mtime,
    uint64_t file_size,
    const uint8_t *const *page_ptrs,
    const uint32_t *page_lens,
    uint32_t page_count
);
int ir_stream_writer_copy_doc(IrStreamWriter *writer, const IrNativeIndex *src, uint32_t doc_idx);
uint32_t ir_stream_writer_doc_count(const IrStreamWriter *writer);
int ir_stream_writer_finish(IrStreamWriter *writer, const char *final_path);
void ir_stream_writer_abort(IrStreamWriter *writer);

// Appends a document directly from UTF-8 buffers into the contiguous slab.
// Returns doc index on success, or -1 on limit/OOM.
int32_t ir_index_add_doc(
    IrNativeIndex *idx,
    const char *path,
    uint32_t path_len,
    uint64_t mtime,
    uint64_t file_size,
    const uint8_t *const *page_ptrs,
    const uint32_t *page_lens,
    uint32_t page_count
);

// Parses an IRIDX1 binary buffer directly into IrNativeIndex without allocating per-page heap Strings.
// Returns 0 on success, -1 on invalid/corrupt/out-of-bounds payload.
int ir_index_load_iridx1(
    IrNativeIndex *idx,
    const uint8_t *blob,
    size_t blob_len
);

// Maps an IRIDX1 cache file read-only via mmap (PROT_READ, MAP_PRIVATE) and indexes descriptors
// directly against the mapped file without copying page text onto the heap.
// Returns 0 on success, -1 on IO error / invalid / corrupt / out-of-bounds payload.
int ir_index_load_iridx1_mmap(
    IrNativeIndex *idx,
    const char *file_path
);

// Serializes all documents or a specific active subset of doc_indices into IRIDX1 format
// (caller frees *out_buf with ir_free). Returns 0 on success, -1 on failure.
int ir_index_serialize_iridx1(
    const IrNativeIndex *idx,
    uint8_t **out_buf,
    size_t *out_len
);

int ir_index_serialize_subset_iridx1(
    const IrNativeIndex *idx,
    const uint32_t *doc_indices,
    uint32_t doc_count,
    uint8_t **out_buf,
    size_t *out_len
);

uint32_t ir_index_doc_count(const IrNativeIndex *idx);
uint32_t ir_index_page_count(const IrNativeIndex *idx);
size_t ir_index_slab_bytes(const IrNativeIndex *idx);

// Accessors for lazy Swift materialization on hit or explicit lookup.
int ir_index_get_doc_meta(
    const IrNativeIndex *idx,
    uint32_t doc_idx,
    const char **out_path,
    uint32_t *out_path_len,
    uint64_t *out_mtime,
    uint64_t *out_file_size,
    uint32_t *out_first_page_global_idx,
    uint32_t *out_page_count
);

int ir_index_get_page_slice(
    const IrNativeIndex *idx,
    uint32_t doc_idx,
    uint32_t page_idx,
    const uint8_t **out_ptr,
    uint32_t *out_len,
    uint8_t *out_flags
);

// Sets lazily computed folded Bloom256 for a non-ASCII page so subsequent Unicode queries skip it in O(1).
void ir_index_set_page_bloom256(
    IrNativeIndex *idx,
    uint32_t doc_idx,
    uint32_t page_idx,
    IrBloom256 bloom
);

// Batch search across sorted doc indices `sorted_doc_indices[0..doc_count)` starting at
// `(start_doc_pos, start_page_pos)`.
// Counts ONLY confirmed ASCII hits (needs_icu_verify == 0) toward max_confirmed_hits so false-positive
// Unicode candidates never prematurely truncate search results. Stops when confirmed >= max_confirmed_hits,
// total written hits >= out_cap, or all docs are scanned. Writes resume cursor to *out_next_doc_pos / *out_next_page_pos.
// Returns number of hits written to out_hits (up to out_cap).
uint32_t ir_index_search_batch(
    const IrNativeIndex *idx,
    const uint32_t *sorted_doc_indices,
    uint32_t doc_count,
    uint32_t start_doc_pos,
    uint32_t start_page_pos,
    const uint8_t *needle_lower,
    uint32_t nlen,
    IrBloom256 query_bloom,
    bool query_is_ascii,
    bool has_valid_query_bloom,
    uint32_t max_confirmed_hits,
    uint32_t out_cap,
    IrSearchHit *out_hits,
    uint32_t *out_next_doc_pos,
    uint32_t *out_next_page_pos,
    const volatile uint8_t *cancel_flag
);

// Runtime selector for ARM64 assembly kernel vs C+NEON inside search_batch (set from benchmark result).
void ir_set_prefer_arm64_asm(bool prefer);

// --- Fast Darwin Filesystem Scanner (getattrlistbulk + fstatat) ---

typedef struct {
    char    *path;
    uint32_t path_len;
    uint64_t mtime;
    uint64_t file_size;
    uint8_t  is_placeholder;
} IrScannedFile;

typedef struct {
    IrScannedFile *items;
    uint32_t       count;
} IrScanResult;

// Recursively scans root_path for .pdf (and .pdf.icloud placeholders when include_placeholders is true),
// respecting max_depth (<= 25), max_items (<= 50000), hidden files, and dev+ino symlink cycle detection.
// Returns 0 on success, -1 on error. Caller frees with ir_fs_scan_free(&result).
int ir_fs_scan_pdfs(
    const char *root_path,
    bool show_hidden,
    bool include_placeholders,
    uint32_t max_items,
    int max_depth,
    IrScanResult *out_result,
    const volatile uint8_t *cancel_flag
);

void ir_fs_scan_free(IrScanResult *res);
void ir_free(void *ptr);

#ifdef __cplusplus
}
#endif

#endif // IRIDESCENCE_NATIVE_H
