#include "iridescence_native.h"
#include <errno.h>
#include <fcntl.h>
#include <malloc/malloc.h>
#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <unistd.h>

#define IR_OFFSET_MMAP_BIT (1ULL << 63)
#define IR_OFFSET_MASK     ((1ULL << 63) - 1ULL)

static atomic_bool g_prefer_arm64_asm = false;

void ir_set_prefer_arm64_asm(bool prefer) {
    atomic_store_explicit(&g_prefer_arm64_asm, prefer, memory_order_relaxed);
}

typedef struct {
    uint64_t path_offset; // bit 63 set => mmap_base, else => slab
    uint32_t path_len;
    uint32_t first_page_idx;
    uint32_t page_count;
    uint64_t mtime;
    uint64_t file_size;
} IrDocDesc;

struct IrNativeIndex {
    IrDocDesc  *docs;
    uint32_t    doc_count;
    uint32_t    doc_cap;

    IrPageDesc *pages;
    uint32_t    page_count;
    uint32_t    page_cap;

    uint8_t    *slab;
    size_t      slab_used;
    size_t      slab_cap;

    uint8_t    *mmap_base;
    size_t      mmap_len;
};

static inline const uint8_t *ir_resolve_ptr(const IrNativeIndex *idx, uint64_t tagged_off) {
    uint64_t off = tagged_off & IR_OFFSET_MASK;
    if ((tagged_off & IR_OFFSET_MMAP_BIT) != 0) {
        return idx->mmap_base + off;
    }
    return idx->slab + off;
}

static bool ir_valid_utf8(const uint8_t *s, size_t len, bool *out_is_ascii) {
    if (len == 0) {
        if (out_is_ascii) *out_is_ascii = true;
        return true;
    }
    // Fast-path: if purely ASCII, single ARM64/NEON SIMD pass validates UTF-8 in full!
#if defined(__aarch64__)
    if (ir_is_ascii_arm64(s, len)) {
        if (out_is_ascii) *out_is_ascii = true;
        return true;
    }
#else
    if (ir_is_ascii(s, len)) {
        if (out_is_ascii) *out_is_ascii = true;
        return true;
    }
#endif
    if (out_is_ascii) *out_is_ascii = false;

    size_t i = 0;
    while (i < len) {
        uint8_t b = s[i];
        if (b < 0x80) {
            i++;
            continue;
        }
        if ((b & 0xE0) == 0xC0) {
            if (i + 1 >= len || b < 0xC2 || (s[i + 1] & 0xC0) != 0x80) return false;
            i += 2;
        } else if ((b & 0xF0) == 0xE0) {
            if (i + 2 >= len || (s[i + 1] & 0xC0) != 0x80 || (s[i + 2] & 0xC0) != 0x80) return false;
            uint32_t cp = ((uint32_t)(b & 0x0F) << 12) | ((uint32_t)(s[i + 1] & 0x3F) << 6) | (uint32_t)(s[i + 2] & 0x3F);
            if (cp < 0x800 || (cp >= 0xD800 && cp <= 0xDFFF)) return false;
            i += 3;
        } else if ((b & 0xF8) == 0xF0) {
            if (i + 3 >= len || (s[i + 1] & 0xC0) != 0x80 || (s[i + 2] & 0xC0) != 0x80 || (s[i + 3] & 0xC0) != 0x80) return false;
            uint32_t cp = ((uint32_t)(b & 0x07) << 18) | ((uint32_t)(s[i + 1] & 0x3F) << 12) | ((uint32_t)(s[i + 2] & 0x3F) << 6) | (uint32_t)(s[i + 3] & 0x3F);
            if (cp < 0x10000 || cp > 0x10FFFF) return false;
            i += 4;
        } else {
            return false;
        }
    }
    return true;
}

static bool ir_ensure_slab(IrNativeIndex *idx, size_t extra) {
    size_t needed = 0;
    if (__builtin_add_overflow(idx->slab_used, extra, &needed)) return false;
    if (needed <= idx->slab_cap) return true;

    size_t new_cap = idx->slab_cap ? idx->slab_cap : 65536;
    while (new_cap < needed) {
        if (__builtin_mul_overflow(new_cap, 2, &new_cap)) {
            new_cap = needed;
            break;
        }
    }
    uint8_t *new_slab = (uint8_t *)realloc(idx->slab, new_cap);
    if (!new_slab) return false;
    idx->slab = new_slab;
    idx->slab_cap = new_cap;
    return true;
}

static bool ir_ensure_docs(IrNativeIndex *idx, uint32_t extra) {
    uint64_t needed64 = (uint64_t)idx->doc_count + (uint64_t)extra;
    if (needed64 > IR_MAX_ITEM_COUNT) return false;
    uint32_t needed = (uint32_t)needed64;
    if (needed <= idx->doc_cap) return true;
    uint32_t new_cap = idx->doc_cap ? idx->doc_cap * 2 : 128;
    if (new_cap < needed) new_cap = needed;
    if (new_cap > IR_MAX_ITEM_COUNT) new_cap = IR_MAX_ITEM_COUNT;
    IrDocDesc *nd = (IrDocDesc *)realloc(idx->docs, (size_t)new_cap * sizeof(IrDocDesc));
    if (!nd) return false;
    idx->docs = nd;
    idx->doc_cap = new_cap;
    return true;
}

static bool ir_ensure_pages(IrNativeIndex *idx, uint32_t extra) {
    uint64_t needed64 = (uint64_t)idx->page_count + (uint64_t)extra;
    if (needed64 > UINT32_MAX) return false;
    uint32_t needed = (uint32_t)needed64;
    if (needed <= idx->page_cap) return true;
    uint64_t new_cap64 = idx->page_cap ? (uint64_t)idx->page_cap * 2 : 512;
    if (new_cap64 < needed) new_cap64 = needed;
    if (new_cap64 > UINT32_MAX) new_cap64 = needed;
    size_t bytes = 0;
    if (__builtin_mul_overflow((size_t)new_cap64, sizeof(IrPageDesc), &bytes)) return false;
    IrPageDesc *np = (IrPageDesc *)realloc(idx->pages, bytes);
    if (!np) return false;
    idx->pages = np;
    idx->page_cap = (uint32_t)new_cap64;
    return true;
}

static void ir_unmap_file(IrNativeIndex *idx) {
    if (idx->mmap_base && idx->mmap_len > 0) {
        munmap(idx->mmap_base, idx->mmap_len);
    }
    idx->mmap_base = NULL;
    idx->mmap_len = 0;
}

IrNativeIndex *ir_index_create(void) {
    return (IrNativeIndex *)calloc(1, sizeof(IrNativeIndex));
}

void ir_index_destroy(IrNativeIndex *idx) {
    if (!idx) return;
    ir_unmap_file(idx);
    free(idx->docs);
    free(idx->pages);
    free(idx->slab);
    free(idx);
}

void ir_index_clear(IrNativeIndex *idx) {
    if (!idx) return;
    ir_unmap_file(idx);
    free(idx->docs);
    idx->docs = NULL;
    idx->doc_count = 0;
    idx->doc_cap = 0;
    free(idx->pages);
    idx->pages = NULL;
    idx->page_count = 0;
    idx->page_cap = 0;
    free(idx->slab);
    idx->slab = NULL;
    idx->slab_used = 0;
    idx->slab_cap = 0;
}

void ir_malloc_pressure_relief(void) {
    malloc_zone_pressure_relief(NULL, 0);
}

static inline uint32_t ir_read_u32_le(const uint8_t *p) {
    uint32_t v;
    memcpy(&v, p, 4);
    return v;
}

static inline uint64_t ir_read_u64_le(const uint8_t *p) {
    uint64_t v;
    memcpy(&v, p, 8);
    return v;
}

static inline void ir_write_u32_le(uint8_t *p, uint32_t v) {
    memcpy(p, &v, 4);
}

static inline void ir_write_u64_le(uint8_t *p, uint64_t v) {
    memcpy(p, &v, 8);
}

int32_t ir_index_add_doc(
    IrNativeIndex *idx,
    const char *path,
    uint32_t path_len,
    uint64_t mtime,
    uint64_t file_size,
    const uint8_t *const *page_ptrs,
    const uint32_t *page_lens,
    uint32_t page_count
) {
    if (!idx || !path || idx->doc_count >= IR_MAX_ITEM_COUNT) return -1;
    uint32_t clamped_path_len = path_len > IR_MAX_PATH_LEN ? IR_MAX_PATH_LEN : path_len;
    uint32_t clamped_pages = page_count > IR_MAX_PAGE_COUNT ? IR_MAX_PAGE_COUNT : page_count;

    size_t slab_need = (size_t)clamped_path_len + 1;
    for (uint32_t p = 0; p < clamped_pages; p++) {
        uint32_t plen = (page_lens && page_lens[p] > IR_MAX_PAGE_TEXT_LEN) ? IR_MAX_PAGE_TEXT_LEN : (page_lens ? page_lens[p] : 0);
        if (plen > 0 && (!page_ptrs || !page_ptrs[p])) return -1;
        if (__builtin_add_overflow(slab_need, (size_t)plen, &slab_need)) return -1;
    }

    if (!ir_ensure_docs(idx, 1)) return -1;
    if (!ir_ensure_pages(idx, clamped_pages)) return -1;
    if (!ir_ensure_slab(idx, slab_need)) return -1;

    uint32_t doc_idx = idx->doc_count;
    uint64_t path_off = (uint64_t)idx->slab_used;
    if (clamped_path_len > 0) {
        memcpy(idx->slab + idx->slab_used, path, clamped_path_len);
    }
    idx->slab[idx->slab_used + clamped_path_len] = '\0';
    idx->slab_used += clamped_path_len + 1;

    uint32_t first_page = idx->page_count;
    for (uint32_t p = 0; p < clamped_pages; p++) {
        uint32_t plen = page_lens ? (page_lens[p] > IR_MAX_PAGE_TEXT_LEN ? IR_MAX_PAGE_TEXT_LEN : page_lens[p]) : 0;
        uint64_t toff = (uint64_t)idx->slab_used;
        const uint8_t *src = page_ptrs ? page_ptrs[p] : NULL;
        if (plen > 0 && src) {
            memcpy(idx->slab + idx->slab_used, src, plen);
        }
        idx->slab_used += plen;

        bool is_ascii = false;
        IrBloom256 b256 = ir_neon_ascii_bloom256(idx->slab + toff, plen, &is_ascii);

        IrPageDesc desc;
        memset(&desc, 0, sizeof(desc));
        desc.bloom = b256;
        desc.text_offset = toff;
        desc.text_len = plen;
        desc.doc_idx = doc_idx;
        desc.page_idx = p;
        desc.flags = is_ascii ? (IR_PAGE_FLAG_ASCII | IR_PAGE_FLAG_BLOOM_VALID) : 0;
        idx->pages[idx->page_count++] = desc;
    }

    IrDocDesc doc;
    doc.path_offset = path_off;
    doc.path_len = clamped_path_len;
    doc.first_page_idx = first_page;
    doc.page_count = clamped_pages;
    doc.mtime = mtime;
    doc.file_size = file_size;
    idx->docs[idx->doc_count++] = doc;
    return (int32_t)doc_idx;
}

static int ir_index_parse_iridx1_internal(IrNativeIndex *idx, const uint8_t *blob, size_t blob_len, bool zero_copy_mmap) {
    if (!idx || !blob || blob_len < 10) return -1;
    if (memcmp(blob, "IRIDX1", 6) != 0) return -1;

    size_t off = 6;
    if (4 > blob_len - off) return -1;
    uint32_t doc_count = ir_read_u32_le(blob + off);
    off += 4;
    if (doc_count > IR_MAX_ITEM_COUNT) return -1;

    idx->doc_count = 0;
    idx->page_count = 0;
    idx->slab_used = 0;
    if (!zero_copy_mmap) {
        ir_unmap_file(idx);
    }
    if (doc_count == 0) return 0;
    if (!ir_ensure_docs(idx, doc_count)) return -1;
    if (!zero_copy_mmap && !ir_ensure_slab(idx, blob_len)) return -1;

    for (uint32_t d = 0; d < doc_count; d++) {
        if (4 > blob_len - off) return -1;
        uint32_t path_len = ir_read_u32_le(blob + off);
        off += 4;
        if (path_len > IR_MAX_PATH_LEN || path_len > blob_len - off) return -1;
        size_t blob_path_off = off;
        const uint8_t *path_ptr = blob + blob_path_off;
        if (!ir_valid_utf8(path_ptr, path_len, NULL)) return -1;
        off += path_len;

        if (20 > blob_len - off) return -1;
        uint64_t mtime = ir_read_u64_le(blob + off);
        uint64_t fsize = ir_read_u64_le(blob + off + 8);
        uint32_t pcount = ir_read_u32_le(blob + off + 16);
        off += 20;
        if (pcount > IR_MAX_PAGE_COUNT) return -1;
        if (!ir_ensure_pages(idx, pcount)) return -1;

        uint64_t stored_path_off = 0;
        if (zero_copy_mmap) {
            stored_path_off = ((uint64_t)blob_path_off) | IR_OFFSET_MMAP_BIT;
        } else {
            if (!ir_ensure_slab(idx, (size_t)path_len + 1)) return -1;
            stored_path_off = (uint64_t)idx->slab_used;
            if (path_len > 0) memcpy(idx->slab + idx->slab_used, path_ptr, path_len);
            idx->slab[idx->slab_used + path_len] = '\0';
            idx->slab_used += path_len + 1;
        }

        uint32_t first_page = idx->page_count;
        for (uint32_t p = 0; p < pcount; p++) {
            if (4 > blob_len - off) return -1;
            uint32_t tlen = ir_read_u32_le(blob + off);
            off += 4;
            if (tlen > IR_MAX_PAGE_TEXT_LEN || tlen > blob_len - off) return -1;
            size_t blob_text_off = off;
            const uint8_t *tptr = blob + blob_text_off;
            bool is_ascii = false;
            if (!ir_valid_utf8(tptr, tlen, &is_ascii)) return -1;
            off += tlen;

            uint64_t stored_text_off = 0;
            const uint8_t *scan_ptr = tptr;
            if (zero_copy_mmap) {
                stored_text_off = ((uint64_t)blob_text_off) | IR_OFFSET_MMAP_BIT;
            } else {
                if (!ir_ensure_slab(idx, tlen)) return -1;
                stored_text_off = (uint64_t)idx->slab_used;
                if (tlen > 0) memcpy(idx->slab + idx->slab_used, tptr, tlen);
                idx->slab_used += tlen;
                scan_ptr = idx->slab + stored_text_off;
            }

            IrBloom256 b256 = {{0, 0, 0, 0}};
            if (is_ascii) {
                b256 = ir_neon_ascii_bloom256(scan_ptr, tlen, &is_ascii);
            }

            IrPageDesc desc;
            memset(&desc, 0, sizeof(desc));
            desc.bloom = b256;
            desc.text_offset = stored_text_off;
            desc.text_len = tlen;
            desc.doc_idx = d;
            desc.page_idx = p;
            desc.flags = is_ascii ? (IR_PAGE_FLAG_ASCII | IR_PAGE_FLAG_BLOOM_VALID) : 0;
            idx->pages[idx->page_count++] = desc;
        }

        IrDocDesc doc;
        doc.path_offset = stored_path_off;
        doc.path_len = path_len;
        doc.first_page_idx = first_page;
        doc.page_count = pcount;
        doc.mtime = mtime;
        doc.file_size = fsize;
        idx->docs[idx->doc_count++] = doc;
    }

    return 0;
}

int ir_index_load_iridx1(IrNativeIndex *idx, const uint8_t *blob, size_t blob_len) {
    if (!idx) return -1;
    if (ir_index_parse_iridx1_internal(idx, blob, blob_len, false) != 0) {
        ir_index_clear(idx);
        return -1;
    }
    return 0;
}

int ir_index_load_iridx1_mmap(IrNativeIndex *idx, const char *file_path) {
    if (!idx || !file_path) return -1;
    ir_index_clear(idx);

    int fd = open(file_path, O_RDONLY);
    if (fd < 0) return -1;

    struct stat st;
    if (fstat(fd, &st) != 0 || !S_ISREG(st.st_mode) || st.st_size < 10) {
        close(fd);
        return -1;
    }

    size_t len = (size_t)st.st_size;
    void *mapped = mmap(NULL, len, PROT_READ, MAP_PRIVATE, fd, 0);
    close(fd);
    if (mapped == MAP_FAILED) return -1;

    madvise(mapped, len, MADV_SEQUENTIAL);
    idx->mmap_base = (uint8_t *)mapped;
    idx->mmap_len = len;

    if (ir_index_parse_iridx1_internal(idx, idx->mmap_base, len, true) != 0) {
        ir_index_clear(idx);
        return -1;
    }
    madvise(mapped, len, MADV_NORMAL);
    return 0;
}

int ir_index_serialize_subset_iridx1(
    const IrNativeIndex *idx,
    const uint32_t *doc_indices,
    uint32_t doc_count,
    uint8_t **out_buf,
    size_t *out_len
) {
    if (!idx || !out_buf || !out_len) return -1;
    uint32_t clamped_docs = doc_count > IR_MAX_ITEM_COUNT ? IR_MAX_ITEM_COUNT : doc_count;
    if (clamped_docs > 0 && !doc_indices) return -1;

    size_t total = 10;
    for (uint32_t i = 0; i < clamped_docs; i++) {
        uint32_t d = doc_indices[i];
        if (d >= idx->doc_count) return -1;
        const IrDocDesc *doc = &idx->docs[d];
        uint32_t plen = doc->path_len > IR_MAX_PATH_LEN ? IR_MAX_PATH_LEN : doc->path_len;
        uint32_t pcount = doc->page_count > IR_MAX_PAGE_COUNT ? IR_MAX_PAGE_COUNT : doc->page_count;
        size_t per_doc = 4 + (size_t)plen + 20;
        if (__builtin_add_overflow(total, per_doc, &total)) return -1;
        for (uint32_t p = 0; p < pcount; p++) {
            const IrPageDesc *pg = &idx->pages[doc->first_page_idx + p];
            uint32_t tlen = pg->text_len > IR_MAX_PAGE_TEXT_LEN ? IR_MAX_PAGE_TEXT_LEN : pg->text_len;
            if (__builtin_add_overflow(total, 4 + (size_t)tlen, &total)) return -1;
        }
    }

    uint8_t *buf = (uint8_t *)malloc(total);
    if (!buf) return -1;
    memcpy(buf, "IRIDX1", 6);
    ir_write_u32_le(buf + 6, clamped_docs);
    size_t cursor = 10;

    for (uint32_t i = 0; i < clamped_docs; i++) {
        uint32_t d = doc_indices[i];
        const IrDocDesc *doc = &idx->docs[d];
        uint32_t plen = doc->path_len > IR_MAX_PATH_LEN ? IR_MAX_PATH_LEN : doc->path_len;
        uint32_t pcount = doc->page_count > IR_MAX_PAGE_COUNT ? IR_MAX_PAGE_COUNT : doc->page_count;
        ir_write_u32_le(buf + cursor, plen);
        cursor += 4;
        if (plen > 0) {
            memcpy(buf + cursor, ir_resolve_ptr(idx, doc->path_offset), plen);
            cursor += plen;
        }
        ir_write_u64_le(buf + cursor, doc->mtime);
        ir_write_u64_le(buf + cursor + 8, doc->file_size);
        ir_write_u32_le(buf + cursor + 16, pcount);
        cursor += 20;

        for (uint32_t p = 0; p < pcount; p++) {
            const IrPageDesc *pg = &idx->pages[doc->first_page_idx + p];
            uint32_t tlen = pg->text_len > IR_MAX_PAGE_TEXT_LEN ? IR_MAX_PAGE_TEXT_LEN : pg->text_len;
            ir_write_u32_le(buf + cursor, tlen);
            cursor += 4;
            if (tlen > 0) {
                memcpy(buf + cursor, ir_resolve_ptr(idx, pg->text_offset), tlen);
                cursor += tlen;
            }
        }
    }

    *out_buf = buf;
    *out_len = cursor;
    return 0;
}

int ir_index_serialize_iridx1(const IrNativeIndex *idx, uint8_t **out_buf, size_t *out_len) {
    if (!idx || !out_buf || !out_len) return -1;
    uint32_t doc_count = idx->doc_count > IR_MAX_ITEM_COUNT ? IR_MAX_ITEM_COUNT : idx->doc_count;
    if (doc_count == 0) {
        uint8_t *buf = (uint8_t *)malloc(10);
        if (!buf) return -1;
        memcpy(buf, "IRIDX1", 6);
        ir_write_u32_le(buf + 6, 0);
        *out_buf = buf;
        *out_len = 10;
        return 0;
    }
    uint32_t *all = (uint32_t *)malloc((size_t)doc_count * sizeof(uint32_t));
    if (!all) return -1;
    for (uint32_t i = 0; i < doc_count; i++) all[i] = i;
    int rc = ir_index_serialize_subset_iridx1(idx, all, doc_count, out_buf, out_len);
    free(all);
    return rc;
}

uint32_t ir_index_doc_count(const IrNativeIndex *idx) {
    return idx ? idx->doc_count : 0;
}

uint32_t ir_index_page_count(const IrNativeIndex *idx) {
    return idx ? idx->page_count : 0;
}

size_t ir_index_slab_bytes(const IrNativeIndex *idx) {
    return idx ? (idx->slab_used + idx->mmap_len) : 0;
}

int ir_index_get_doc_meta(
    const IrNativeIndex *idx,
    uint32_t doc_idx,
    const char **out_path,
    uint32_t *out_path_len,
    uint64_t *out_mtime,
    uint64_t *out_file_size,
    uint32_t *out_first_page_global_idx,
    uint32_t *out_page_count
) {
    if (!idx || doc_idx >= idx->doc_count) return -1;
    const IrDocDesc *doc = &idx->docs[doc_idx];
    if (out_path) *out_path = (const char *)ir_resolve_ptr(idx, doc->path_offset);
    if (out_path_len) *out_path_len = doc->path_len;
    if (out_mtime) *out_mtime = doc->mtime;
    if (out_file_size) *out_file_size = doc->file_size;
    if (out_first_page_global_idx) *out_first_page_global_idx = doc->first_page_idx;
    if (out_page_count) *out_page_count = doc->page_count;
    return 0;
}

int ir_index_get_page_slice(
    const IrNativeIndex *idx,
    uint32_t doc_idx,
    uint32_t page_idx,
    const uint8_t **out_ptr,
    uint32_t *out_len,
    uint8_t *out_flags
) {
    if (!idx || doc_idx >= idx->doc_count) return -1;
    const IrDocDesc *doc = &idx->docs[doc_idx];
    if (page_idx >= doc->page_count) return -1;
    const IrPageDesc *pg = &idx->pages[doc->first_page_idx + page_idx];
    if (out_ptr) *out_ptr = ir_resolve_ptr(idx, pg->text_offset);
    if (out_len) *out_len = pg->text_len;
    if (out_flags) *out_flags = pg->flags;
    return 0;
}

void ir_index_set_page_bloom256(
    IrNativeIndex *idx,
    uint32_t doc_idx,
    uint32_t page_idx,
    IrBloom256 bloom
) {
    if (!idx || doc_idx >= idx->doc_count) return;
    const IrDocDesc *doc = &idx->docs[doc_idx];
    if (page_idx >= doc->page_count) return;
    IrPageDesc *pg = &idx->pages[doc->first_page_idx + page_idx];
    pg->bloom = bloom;
    pg->flags |= IR_PAGE_FLAG_BLOOM_VALID;
}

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
) {
    if (out_next_doc_pos) *out_next_doc_pos = doc_count;
    if (out_next_page_pos) *out_next_page_pos = 0;

    if (!idx || !sorted_doc_indices || !out_hits || out_cap == 0 || max_confirmed_hits == 0) return 0;
    if (query_is_ascii && (!needle_lower || nlen == 0)) return 0;
    if (start_doc_pos >= doc_count) return 0;

#if defined(__aarch64__)
    const bool use_asm = atomic_load_explicit(&g_prefer_arm64_asm, memory_order_relaxed);
#endif

    uint32_t hit_count = 0;
    uint32_t confirmed_count = 0;

    for (uint32_t i = start_doc_pos; i < doc_count; i++) {
        if ((i & 255u) == 0 && cancel_flag && *cancel_flag) return 0;
        uint32_t d_idx = sorted_doc_indices[i];
        if (d_idx >= idx->doc_count) continue;
        const IrDocDesc *doc = &idx->docs[d_idx];
        uint32_t pstart = doc->first_page_idx;
        uint32_t pcount = doc->page_count;
        uint32_t p_begin = (i == start_doc_pos) ? start_page_pos : 0;

        for (uint32_t p = p_begin; p < pcount; p++) {
            const IrPageDesc *pg = &idx->pages[pstart + p];
            bool page_ascii = (pg->flags & IR_PAGE_FLAG_ASCII) != 0;
            bool bloom_valid = (pg->flags & IR_PAGE_FLAG_BLOOM_VALID) != 0;

            if (has_valid_query_bloom && bloom_valid) {
                if (((pg->bloom.w[0] & query_bloom.w[0]) ^ query_bloom.w[0]) |
                    ((pg->bloom.w[1] & query_bloom.w[1]) ^ query_bloom.w[1]) |
                    ((pg->bloom.w[2] & query_bloom.w[2]) ^ query_bloom.w[2]) |
                    ((pg->bloom.w[3] & query_bloom.w[3]) ^ query_bloom.w[3])) {
                    continue;
                }
            }

            const uint8_t *text_ptr = ir_resolve_ptr(idx, pg->text_offset);

            if (query_is_ascii && page_ascii) {
#if defined(__aarch64__)
                ssize_t off = use_asm
                    ? ir_neon_find_ci_arm64(text_ptr, pg->text_len, needle_lower, nlen)
                    : ir_neon_find_ci(text_ptr, pg->text_len, needle_lower, nlen);
#else
                ssize_t off = ir_neon_find_ci(text_ptr, pg->text_len, needle_lower, nlen);
#endif
                if (off >= 0) {
                    IrSearchHit hit;
                    hit.doc_idx = d_idx;
                    hit.page_idx = p;
                    hit.match_offset = (uint32_t)off;
                    hit.match_len = nlen;
                    hit.needs_icu_verify = 0;
                    memset(hit.pad, 0, sizeof(hit.pad));
                    out_hits[hit_count++] = hit;
                    confirmed_count++;
                    if (confirmed_count >= max_confirmed_hits || hit_count >= out_cap) {
                        if (out_next_doc_pos) *out_next_doc_pos = (p + 1 < pcount) ? i : (i + 1);
                        if (out_next_page_pos) *out_next_page_pos = (p + 1 < pcount) ? (p + 1) : 0;
                        return hit_count;
                    }
                }
            } else {
                IrSearchHit hit;
                hit.doc_idx = d_idx;
                hit.page_idx = p;
                hit.match_offset = 0;
                hit.match_len = 0;
                hit.needs_icu_verify = 1;
                memset(hit.pad, 0, sizeof(hit.pad));
                out_hits[hit_count++] = hit;
                if (hit_count >= out_cap) {
                    if (out_next_doc_pos) *out_next_doc_pos = (p + 1 < pcount) ? i : (i + 1);
                    if (out_next_page_pos) *out_next_page_pos = (p + 1 < pcount) ? (p + 1) : 0;
                    return hit_count;
                }
            }
        }
    }
    if (out_next_doc_pos) *out_next_doc_pos = doc_count;
    if (out_next_page_pos) *out_next_page_pos = 0;
    return hit_count;
}

void ir_free(void *ptr) {
    free(ptr);
}

// --- Streaming IRIDX1 File Writer ---

#define IR_STREAM_IOBUF_SIZE 131072u

struct IrStreamWriter {
    FILE     *fp;
    char     *tmp_path;
    char     *io_buf;
    uint32_t  doc_count;
    bool      failed;
};

static bool ir_stream_write_all(IrStreamWriter *w, const void *ptr, size_t len) {
    if (!w || w->failed || !w->fp) return false;
    if (len == 0) return true;
    if (fwrite(ptr, 1, len, w->fp) != len) {
        w->failed = true;
        return false;
    }
    return true;
}

static bool ir_stream_write_u32(IrStreamWriter *w, uint32_t val) {
    uint8_t b[4];
    ir_write_u32_le(b, val);
    return ir_stream_write_all(w, b, 4);
}

static bool ir_stream_write_u64(IrStreamWriter *w, uint64_t val) {
    uint8_t b[8];
    ir_write_u64_le(b, val);
    return ir_stream_write_all(w, b, 8);
}

IrStreamWriter *ir_stream_writer_open(const char *tmp_path) {
    if (!tmp_path || tmp_path[0] == '\0') return NULL;
    int fd = open(tmp_path, O_RDWR | O_CREAT | O_TRUNC, 0600);
    if (fd < 0) return NULL;

    FILE *fp = fdopen(fd, "w+");
    if (!fp) {
        close(fd);
        unlink(tmp_path);
        return NULL;
    }

    IrStreamWriter *w = (IrStreamWriter *)calloc(1, sizeof(IrStreamWriter));
    if (!w) {
        fclose(fp);
        unlink(tmp_path);
        return NULL;
    }
    w->fp = fp;
    w->tmp_path = strdup(tmp_path);
    w->io_buf = (char *)malloc(IR_STREAM_IOBUF_SIZE);
    if (!w->tmp_path) {
        free(w->io_buf);
        fclose(fp);
        unlink(tmp_path);
        free(w);
        return NULL;
    }
    if (w->io_buf) {
        setvbuf(fp, w->io_buf, _IOFBF, IR_STREAM_IOBUF_SIZE);
    }

    uint8_t hdr[10];
    memcpy(hdr, "IRIDX1", 6);
    ir_write_u32_le(hdr + 6, 0);
    if (!ir_stream_write_all(w, hdr, sizeof(hdr))) {
        ir_stream_writer_abort(w);
        return NULL;
    }
    return w;
}

int ir_stream_writer_write_doc(
    IrStreamWriter *writer,
    const char *path,
    uint32_t path_len,
    uint64_t mtime,
    uint64_t file_size,
    const uint8_t *const *page_ptrs,
    const uint32_t *page_lens,
    uint32_t page_count
) {
    if (!writer || writer->failed || !path || writer->doc_count >= IR_MAX_ITEM_COUNT) return -1;
    uint32_t clamped_path_len = path_len > IR_MAX_PATH_LEN ? IR_MAX_PATH_LEN : path_len;
    uint32_t clamped_pages = page_count > IR_MAX_PAGE_COUNT ? IR_MAX_PAGE_COUNT : page_count;

    if (!ir_stream_write_u32(writer, clamped_path_len)) return -1;
    if (!ir_stream_write_all(writer, path, clamped_path_len)) return -1;
    if (!ir_stream_write_u64(writer, mtime)) return -1;
    if (!ir_stream_write_u64(writer, file_size)) return -1;
    if (!ir_stream_write_u32(writer, clamped_pages)) return -1;

    for (uint32_t p = 0; p < clamped_pages; p++) {
        uint32_t tlen = (page_lens && page_lens[p] > IR_MAX_PAGE_TEXT_LEN) ? IR_MAX_PAGE_TEXT_LEN : (page_lens ? page_lens[p] : 0);
        if (!ir_stream_write_u32(writer, tlen)) return -1;
        if (tlen > 0 && page_ptrs && page_ptrs[p]) {
            if (!ir_stream_write_all(writer, page_ptrs[p], tlen)) return -1;
        } else if (tlen > 0) {
            writer->failed = true;
            return -1;
        }
    }

    writer->doc_count++;
    return 0;
}

int ir_stream_writer_copy_doc(IrStreamWriter *writer, const IrNativeIndex *src, uint32_t doc_idx) {
    if (!writer || writer->failed || !src || doc_idx >= src->doc_count || writer->doc_count >= IR_MAX_ITEM_COUNT) {
        return -1;
    }
    const IrDocDesc *doc = &src->docs[doc_idx];
    uint32_t plen = doc->path_len > IR_MAX_PATH_LEN ? IR_MAX_PATH_LEN : doc->path_len;
    uint32_t pcount = doc->page_count > IR_MAX_PAGE_COUNT ? IR_MAX_PAGE_COUNT : doc->page_count;
    const uint8_t *path_ptr = ir_resolve_ptr(src, doc->path_offset);

    if (!ir_stream_write_u32(writer, plen)) return -1;
    if (!ir_stream_write_all(writer, path_ptr, plen)) return -1;
    if (!ir_stream_write_u64(writer, doc->mtime)) return -1;
    if (!ir_stream_write_u64(writer, doc->file_size)) return -1;
    if (!ir_stream_write_u32(writer, pcount)) return -1;

    for (uint32_t p = 0; p < pcount; p++) {
        const IrPageDesc *pg = &src->pages[doc->first_page_idx + p];
        uint32_t tlen = pg->text_len > IR_MAX_PAGE_TEXT_LEN ? IR_MAX_PAGE_TEXT_LEN : pg->text_len;
        if (!ir_stream_write_u32(writer, tlen)) return -1;
        if (tlen > 0) {
            const uint8_t *tptr = ir_resolve_ptr(src, pg->text_offset);
            if (!ir_stream_write_all(writer, tptr, tlen)) return -1;
        }
    }

    writer->doc_count++;
    return 0;
}

uint32_t ir_stream_writer_doc_count(const IrStreamWriter *writer) {
    return writer ? writer->doc_count : 0;
}

int ir_stream_writer_finish(IrStreamWriter *writer, const char *final_path) {
    if (!writer) return -1;
    int rc = -1;
    if (!writer->failed && final_path && writer->fp) {
        if (fflush(writer->fp) == 0 && fseeko(writer->fp, 6, SEEK_SET) == 0) {
            uint8_t cnt[4];
            ir_write_u32_le(cnt, writer->doc_count);
            if (fwrite(cnt, 1, 4, writer->fp) == 4 && fflush(writer->fp) == 0) {
                int fd = fileno(writer->fp);
                if (fd >= 0) {
                    (void)fsync(fd);
                }
                if (fclose(writer->fp) == 0) {
                    writer->fp = NULL;
                    if (rename(writer->tmp_path, final_path) == 0) {
                        rc = 0;
                    }
                }
            }
        }
    }
    if (writer->fp) {
        fclose(writer->fp);
        writer->fp = NULL;
    }
    if (rc != 0 && writer->tmp_path) {
        unlink(writer->tmp_path);
    }
    free(writer->tmp_path);
    free(writer->io_buf);
    free(writer);
    return rc;
}

void ir_stream_writer_abort(IrStreamWriter *writer) {
    if (!writer) return;
    if (writer->fp) {
        fclose(writer->fp);
        writer->fp = NULL;
    }
    if (writer->tmp_path) {
        unlink(writer->tmp_path);
        free(writer->tmp_path);
    }
    free(writer->io_buf);
    free(writer);
}
