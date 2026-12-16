#include "iridescence_native.h"
#include <ctype.h>
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <stdlib.h>
#include <string.h>
#include <sys/attr.h>
#include <sys/stat.h>
#include <sys/vnode.h>
#include <unistd.h>

typedef struct {
    dev_t dev;
    ino_t ino;
} IrDirID;

typedef struct {
    IrDirID *entries;
    uint8_t *used;
    size_t   cap;
    size_t   count;
} IrDirSet;

static bool ir_dir_set_init(IrDirSet *s, size_t cap) {
    s->cap = cap;
    s->count = 0;
    s->entries = (IrDirID *)calloc(cap, sizeof(IrDirID));
    if (!s->entries) {
        s->used = NULL;
        return false;
    }
    s->used = (uint8_t *)calloc(cap, sizeof(uint8_t));
    if (!s->used) {
        free(s->entries);
        s->entries = NULL;
        return false;
    }
    return true;
}

static void ir_dir_set_free(IrDirSet *s) {
    free(s->entries);
    free(s->used);
    s->entries = NULL;
    s->used = NULL;
}

static inline size_t ir_hash_dir_id(dev_t dev, ino_t ino) {
    uint64_t h = ((uint64_t)ino * 11400714819323198485ULL) ^ ((uint64_t)dev * 0x9E3779B97F4A7C15ULL);
    h ^= h >> 30;
    return (size_t)h;
}

// Returns true if inserted (new), false if already present.
static bool ir_dir_set_insert(IrDirSet *s, dev_t dev, ino_t ino) {
    if ((s->count + 1) * 2 >= s->cap) {
        size_t new_cap = s->cap * 2;
        IrDirID *ne = (IrDirID *)calloc(new_cap, sizeof(IrDirID));
        uint8_t *nu = (uint8_t *)calloc(new_cap, sizeof(uint8_t));
        if (!ne || !nu) {
            free(ne);
            free(nu);
            return false;
        }
        for (size_t i = 0; i < s->cap; i++) {
            if (s->used[i]) {
                size_t idx = ir_hash_dir_id(s->entries[i].dev, s->entries[i].ino) & (new_cap - 1);
                while (nu[idx]) idx = (idx + 1) & (new_cap - 1);
                ne[idx] = s->entries[i];
                nu[idx] = 1;
            }
        }
        free(s->entries);
        free(s->used);
        s->entries = ne;
        s->used = nu;
        s->cap = new_cap;
    }

    size_t mask = s->cap - 1;
    size_t idx = ir_hash_dir_id(dev, ino) & mask;
    while (s->used[idx]) {
        if (s->entries[idx].dev == dev && s->entries[idx].ino == ino) return false;
        idx = (idx + 1) & mask;
    }
    s->entries[idx].dev = dev;
    s->entries[idx].ino = ino;
    s->used[idx] = 1;
    s->count++;
    return true;
}

static inline bool ir_ends_with_ci(const char *s, size_t len, const char *suffix, size_t slen) {
    if (len < slen) return false;
    const char *tail = s + (len - slen);
    for (size_t i = 0; i < slen; i++) {
        if (tolower((unsigned char)tail[i]) != (unsigned char)suffix[i]) return false;
    }
    return true;
}

static inline bool ir_is_icloud_placeholder(const char *name, size_t len) {
    return len > 7 && name[0] == '.' && ir_ends_with_ci(name, len, ".icloud", 7);
}

static inline bool ir_is_pdf_or_placeholder(const char *name, size_t len) {
    return ir_ends_with_ci(name, len, ".pdf", 4) || ir_ends_with_ci(name, len, ".pdf.icloud", 11);
}

typedef struct {
    char    *logical_lower;
    char    *full_path;
    uint32_t path_len;
    uint64_t mtime;
    uint64_t file_size;
    uint8_t  is_placeholder;
} IrLocalFile;

typedef struct {
    IrScannedFile *items;
    uint32_t       count;
    uint32_t       cap;
} IrScanVec;

static bool ir_scan_vec_push(IrScanVec *v, const IrLocalFile *f) {
    if (v->count >= v->cap) {
        uint32_t ncap = v->cap ? v->cap * 2 : 256;
        IrScannedFile *ni = (IrScannedFile *)realloc(v->items, (size_t)ncap * sizeof(IrScannedFile));
        if (!ni) return false;
        v->items = ni;
        v->cap = ncap;
    }
    IrScannedFile item;
    item.path = strdup(f->full_path);
    if (!item.path) return false;
    item.path_len = f->path_len;
    item.mtime = f->mtime;
    item.file_size = f->file_size;
    item.is_placeholder = f->is_placeholder;
    v->items[v->count++] = item;
    return true;
}

static char *ir_dup_lower(const char *s, size_t len) {
    char *out = (char *)malloc(len + 1);
    if (!out) return NULL;
    for (size_t i = 0; i < len; i++) out[i] = (char)tolower((unsigned char)s[i]);
    out[len] = '\0';
    return out;
}

static int ir_cmp_local_file(const void *a, const void *b) {
    const IrLocalFile *fa = (const IrLocalFile *)a;
    const IrLocalFile *fb = (const IrLocalFile *)b;
    return strcmp(fa->logical_lower, fb->logical_lower);
}

static int ir_cmp_cstr(const void *a, const void *b) {
    const char *const *sa = (const char *const *)a;
    const char *const *sb = (const char *const *)b;
    return strcmp(*sa, *sb);
}

typedef struct {
    bool                 show_hidden;
    bool                 include_placeholders;
    uint32_t             max_items;
    int                  max_depth;
    IrDirSet             visited;
    IrScanVec            vec;
    uint8_t             *attr_buf;
    size_t               attr_buf_size;
    const volatile uint8_t *cancel_flag;
} IrScanCtx;

static void ir_walk_dir(IrScanCtx *ctx, const char *dir_path, int depth) {
    if (ctx->cancel_flag && *ctx->cancel_flag) return;
    if (depth > ctx->max_depth || ctx->vec.count >= ctx->max_items) return;

    struct stat dir_st;
    if (stat(dir_path, &dir_st) != 0 || !S_ISDIR(dir_st.st_mode)) return;
    if (!ir_dir_set_insert(&ctx->visited, dir_st.st_dev, dir_st.st_ino)) return;

    int dfd = open(dir_path, O_RDONLY | O_DIRECTORY | O_CLOEXEC);
    if (dfd < 0) return;

    size_t dlen = strlen(dir_path);
    bool has_slash = (dlen > 0 && dir_path[dlen - 1] == '/');

    char **subdirs = NULL;
    size_t sub_count = 0, sub_cap = 0;
    IrLocalFile *files = NULL;
    size_t file_count = 0, file_cap = 0;

    // Darwin getattrlistbulk: retrieve name, objtype, modtime, and file data length in batched syscalls
    struct attrlist al;
    memset(&al, 0, sizeof(al));
    al.bitmapcount = ATTR_BIT_MAP_COUNT;
    al.commonattr = ATTR_CMN_RETURNED_ATTRS | ATTR_CMN_NAME | ATTR_CMN_OBJTYPE | ATTR_CMN_MODTIME;
    al.fileattr = ATTR_FILE_DATALENGTH;

    bool bulk_supported = (ctx->attr_buf != NULL && ctx->attr_buf_size > 0);

    while (bulk_supported) {
        if (ctx->cancel_flag && *ctx->cancel_flag) break;
        int ret = getattrlistbulk(dfd, &al, ctx->attr_buf, ctx->attr_buf_size, 0);
        if (ret < 0) {
            if (errno == ENOTSUP || errno == EINVAL) {
                bulk_supported = false;
            }
            break;
        }
        if (ret == 0) break;

        uint8_t *ptr = ctx->attr_buf;
        for (int e = 0; e < ret; e++) {
            uint32_t entry_len = *(const uint32_t *)ptr;
            if (entry_len == 0) break;
            const uint8_t *field = ptr + sizeof(uint32_t);
            ptr += entry_len;

            attribute_set_t returned;
            memcpy(&returned, field, sizeof(returned));
            field += sizeof(returned);

            const char *name = NULL;
            if (returned.commonattr & ATTR_CMN_NAME) {
                attrreference_t name_ref;
                memcpy(&name_ref, field, sizeof(name_ref));
                name = (const char *)field + name_ref.attr_dataoffset;
                field += sizeof(name_ref);
            }
            if (!name) continue;
            if (name[0] == '.' && (name[1] == '\0' || (name[1] == '.' && name[2] == '\0'))) continue;

            size_t nlen = strlen(name);
            bool is_ph = ir_is_icloud_placeholder(name, nlen);
            if (!ctx->show_hidden && name[0] == '.' && !is_ph) continue;

            fsobj_type_t objtype = VNON;
            if (returned.commonattr & ATTR_CMN_OBJTYPE) {
                memcpy(&objtype, field, sizeof(objtype));
                field += sizeof(objtype);
            }

            struct timespec mtime_ts = {0, 0};
            if (returned.commonattr & ATTR_CMN_MODTIME) {
                memcpy(&mtime_ts, field, sizeof(mtime_ts));
                field += sizeof(mtime_ts);
            }

            off_t data_len = 0;
            bool got_size = false;
            if (returned.fileattr & ATTR_FILE_DATALENGTH) {
                memcpy(&data_len, field, sizeof(data_len));
                got_size = true;
            }

            bool is_dir = (objtype == VDIR);
            bool is_reg = (objtype == VREG);
            if (objtype == VLNK || (!is_dir && !is_reg)) {
                struct stat st;
                if (fstatat(dfd, name, &st, 0) != 0) continue;
                is_dir = S_ISDIR(st.st_mode);
                is_reg = S_ISREG(st.st_mode);
                if (is_reg) {
                    mtime_ts = st.st_mtimespec;
                    data_len = st.st_size;
                    got_size = true;
                }
            }

            if (!is_dir && (!is_reg || !ir_is_pdf_or_placeholder(name, nlen))) continue;
            if (!is_dir && is_ph && !ctx->include_placeholders) continue;

            size_t full_len = dlen + (has_slash ? 0 : 1) + nlen;
            if (full_len > IR_MAX_PATH_LEN) continue;
            char *full = (char *)malloc(full_len + 1);
            if (!full) continue;
            memcpy(full, dir_path, dlen);
            if (!has_slash) full[dlen] = '/';
            memcpy(full + dlen + (has_slash ? 0 : 1), name, nlen);
            full[full_len] = '\0';

            if (is_dir) {
                if (sub_count >= sub_cap) {
                    size_t ncap = sub_cap ? sub_cap * 2 : 32;
                    char **ns = (char **)realloc(subdirs, ncap * sizeof(char *));
                    if (!ns) { free(full); continue; }
                    subdirs = ns;
                    sub_cap = ncap;
                }
                subdirs[sub_count++] = full;
            } else {
                if (!got_size) {
                    struct stat st;
                    if (fstatat(dfd, name, &st, 0) == 0) {
                        mtime_ts = st.st_mtimespec;
                        data_len = st.st_size;
                    }
                }
                if (file_count >= file_cap) {
                    size_t ncap = file_cap ? file_cap * 2 : 64;
                    IrLocalFile *nf = (IrLocalFile *)realloc(files, ncap * sizeof(IrLocalFile));
                    if (!nf) { free(full); continue; }
                    files = nf;
                    file_cap = ncap;
                }
                IrLocalFile lf;
                lf.logical_lower = is_ph ? ir_dup_lower(name + 1, nlen - 8) : ir_dup_lower(name, nlen);
                lf.full_path = full;
                lf.path_len = (uint32_t)full_len;
                lf.mtime = (uint64_t)(int64_t)mtime_ts.tv_sec;
                lf.file_size = data_len > 0 ? (uint64_t)data_len : 0;
                lf.is_placeholder = is_ph ? 1 : 0;
                if (!lf.logical_lower) {
                    free(lf.full_path);
                    continue;
                }
                files[file_count++] = lf;
            }
        }
    }

    if (!bulk_supported) {
        // Fallback: POSIX fdopendir/readdir/fstatat
        DIR *dir = fdopendir(dfd);
        if (dir) {
            struct dirent *de;
            while ((de = readdir(dir)) != NULL) {
                if (ctx->cancel_flag && *ctx->cancel_flag) break;
                const char *name = de->d_name;
                if (name[0] == '.' && (name[1] == '\0' || (name[1] == '.' && name[2] == '\0'))) continue;
                size_t nlen = strlen(name);
                bool is_ph = ir_is_icloud_placeholder(name, nlen);
                if (!ctx->show_hidden && name[0] == '.' && !is_ph) continue;

                bool is_dir = (de->d_type == DT_DIR);
                bool is_reg = (de->d_type == DT_REG);
                struct stat st;
                bool have_stat = false;
                if (!is_dir && is_reg) {
                    if (!ir_is_pdf_or_placeholder(name, nlen)) continue;
                    if (is_ph && !ctx->include_placeholders) continue;
                } else if (!is_dir) {
                    if (fstatat(dfd, name, &st, 0) != 0) continue;
                    have_stat = true;
                    is_dir = S_ISDIR(st.st_mode);
                    is_reg = S_ISREG(st.st_mode);
                    if (!is_dir && (!is_reg || !ir_is_pdf_or_placeholder(name, nlen))) continue;
                    if (!is_dir && is_ph && !ctx->include_placeholders) continue;
                }

                size_t full_len = dlen + (has_slash ? 0 : 1) + nlen;
                if (full_len > IR_MAX_PATH_LEN) continue;
                char *full = (char *)malloc(full_len + 1);
                if (!full) continue;
                memcpy(full, dir_path, dlen);
                if (!has_slash) full[dlen] = '/';
                memcpy(full + dlen + (has_slash ? 0 : 1), name, nlen);
                full[full_len] = '\0';

                if (is_dir) {
                    if (sub_count >= sub_cap) {
                        size_t ncap = sub_cap ? sub_cap * 2 : 32;
                        char **ns = (char **)realloc(subdirs, ncap * sizeof(char *));
                        if (!ns) { free(full); continue; }
                        subdirs = ns;
                        sub_cap = ncap;
                    }
                    subdirs[sub_count++] = full;
                } else {
                    if (!have_stat && fstatat(dfd, name, &st, 0) != 0) {
                        free(full);
                        continue;
                    }
                    if (file_count >= file_cap) {
                        size_t ncap = file_cap ? file_cap * 2 : 64;
                        IrLocalFile *nf = (IrLocalFile *)realloc(files, ncap * sizeof(IrLocalFile));
                        if (!nf) { free(full); continue; }
                        files = nf;
                        file_cap = ncap;
                    }
                    IrLocalFile lf;
                    lf.logical_lower = is_ph ? ir_dup_lower(name + 1, nlen - 8) : ir_dup_lower(name, nlen);
                    lf.full_path = full;
                    lf.path_len = (uint32_t)full_len;
                    lf.mtime = (uint64_t)(int64_t)st.st_mtimespec.tv_sec;
                    lf.file_size = st.st_size > 0 ? (uint64_t)st.st_size : 0;
                    lf.is_placeholder = is_ph ? 1 : 0;
                    if (!lf.logical_lower) {
                        free(lf.full_path);
                        continue;
                    }
                    files[file_count++] = lf;
                }
            }
            closedir(dir); // also closes dfd
            dfd = -1;
        }
    }
    if (dfd >= 0) close(dfd);

    if (file_count > 1) {
        qsort(files, file_count, sizeof(IrLocalFile), ir_cmp_local_file);
    }

    // Deduplicate shadowed .icloud placeholders when materialized .pdf exists with same logical_lower
    for (size_t i = 0; i < file_count; i++) {
        if (ctx->vec.count >= ctx->max_items || (ctx->cancel_flag && *ctx->cancel_flag)) break;
        if (files[i].is_placeholder) {
            bool shadowed = false;
            if (i > 0 && !files[i - 1].is_placeholder && strcmp(files[i - 1].logical_lower, files[i].logical_lower) == 0) shadowed = true;
            if (i + 1 < file_count && !files[i + 1].is_placeholder && strcmp(files[i + 1].logical_lower, files[i].logical_lower) == 0) shadowed = true;
            if (shadowed) continue;
        }
        ir_scan_vec_push(&ctx->vec, &files[i]);
    }

    for (size_t i = 0; i < file_count; i++) {
        free(files[i].logical_lower);
        free(files[i].full_path);
    }
    free(files);

    if (sub_count > 1) {
        qsort(subdirs, sub_count, sizeof(char *), ir_cmp_cstr);
    }
    for (size_t i = 0; i < sub_count; i++) {
        if (ctx->vec.count < ctx->max_items && !(ctx->cancel_flag && *ctx->cancel_flag)) {
            ir_walk_dir(ctx, subdirs[i], depth + 1);
        }
        free(subdirs[i]);
    }
    free(subdirs);
}

int ir_fs_scan_pdfs(
    const char *root_path,
    bool show_hidden,
    bool include_placeholders,
    uint32_t max_items,
    int max_depth,
    IrScanResult *out_result,
    const volatile uint8_t *cancel_flag
) {
    if (!root_path || !out_result) return -1;
    memset(out_result, 0, sizeof(*out_result));

    IrScanCtx ctx;
    memset(&ctx, 0, sizeof(ctx));
    ctx.show_hidden = show_hidden;
    ctx.include_placeholders = include_placeholders;
    ctx.max_items = (max_items == 0 || max_items > IR_MAX_ITEM_COUNT) ? IR_MAX_ITEM_COUNT : max_items;
    ctx.max_depth = (max_depth < 0 || max_depth > IR_MAX_RECURSION_DEPTH) ? IR_MAX_RECURSION_DEPTH : max_depth;
    ctx.cancel_flag = cancel_flag;

    if (!ir_dir_set_init(&ctx.visited, 256)) {
        return -1;
    }

    ctx.attr_buf_size = 32768;
    ctx.attr_buf = (uint8_t *)malloc(ctx.attr_buf_size);
    if (!ctx.attr_buf) {
        ctx.attr_buf_size = 0;
    }

    ir_walk_dir(&ctx, root_path, 0);
    free(ctx.attr_buf);
    ir_dir_set_free(&ctx.visited);

    out_result->items = ctx.vec.items;
    out_result->count = ctx.vec.count;
    return 0;
}

void ir_fs_scan_free(IrScanResult *res) {
    if (!res) return;
    if (res->items) {
        for (uint32_t i = 0; i < res->count; i++) {
            free(res->items[i].path);
        }
        free(res->items);
    }
    res->items = NULL;
    res->count = 0;
}
