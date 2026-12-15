#include <mach/mach.h>
#include <mach/mach_time.h>
#include <sqlite3.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>
#include "iridescence_native.h"

static double ticks_to_ms(uint64_t dt) {
    mach_timebase_info_data_t info;
    mach_timebase_info(&info);
    return (double)dt * (double)info.numer / (double)info.denom / 1e6;
}

static uint64_t current_phys_footprint_bytes(void) {
    task_vm_info_data_t vm;
    mach_msg_type_number_t count = TASK_VM_INFO_COUNT;
    if (task_info(mach_task_self(), TASK_VM_INFO, (task_info_t)&vm, &count) == KERN_SUCCESS) {
        return vm.phys_footprint;
    }
    return 0;
}

typedef struct {
    char *path;
    char *page_text;
    uint32_t page_len;
} SyntheticDoc;

static SyntheticDoc *build_corpus(int doc_count, int pages_per_doc) {
    SyntheticDoc *docs = (SyntheticDoc *)calloc((size_t)(doc_count * pages_per_doc), sizeof(SyntheticDoc));
    const char *base_para =
        "The Iridescence PDF reader indexes scientific research documents, architectural blueprints, "
        "compiler optimization logs, and memory allocation traces on Apple Silicon unified memory. "
        "Implementation notes cover balanced trees, SIMD vectorized substring filtering, and latency budgets. ";
    const char *diacritic_para =
        "Rapport détaillé sur l'optimisation mémoire du moteur résumé à l'architecture café-noir et naïve. ";

    char buf[1024];
    for (int d = 0; d < doc_count; d++) {
        for (int p = 0; p < pages_per_doc; p++) {
            int idx = d * pages_per_doc + p;
            int n = 0;
            if (d == doc_count - 1 && p == pages_per_doc - 1) {
                n = snprintf(buf, sizeof(buf), "Doc %d Page %d Tailneedlemarker %s", d, p, base_para);
            } else if (d % 20 == 0 && p == 0) {
                n = snprintf(buf, sizeof(buf), "Doc %d Page %d %s %s", d, p, diacritic_para, base_para);
            } else {
                n = snprintf(buf, sizeof(buf), "Doc %d Page %d %s", d, p, base_para);
            }
            docs[idx].path = (char *)malloc(128);
            snprintf(docs[idx].path, 128, "/tmp/fts_synth/doc_%05d.pdf", d);
            docs[idx].page_text = strdup(buf);
            docs[idx].page_len = (uint32_t)n;
        }
    }
    return docs;
}

static void free_corpus(SyntheticDoc *docs, int doc_count, int pages_per_doc) {
    for (int i = 0; i < doc_count * pages_per_doc; i++) {
        free(docs[i].path);
        free(docs[i].page_text);
    }
    free(docs);
}

static int run_fts5_variant(const char *tokenizer, SyntheticDoc *docs, int doc_count, int pages_per_doc, const char *db_path, FILE *csv) {
    unlink(db_path);
    sqlite3 *db = NULL;
    if (sqlite3_open(db_path, &db) != SQLITE_OK) {
        fprintf(stderr, "sqlite3_open failed\n");
        return -1;
    }

    char *err = NULL;
    sqlite3_exec(db, "PRAGMA journal_mode=OFF; PRAGMA synchronous=OFF; PRAGMA temp_store=MEMORY;", NULL, NULL, &err);

    char ddl[256];
    snprintf(ddl, sizeof(ddl), "CREATE VIRTUAL TABLE docs_fts USING fts5(path UNINDEXED, page_idx UNINDEXED, body, tokenize='%s');", tokenizer);
    if (sqlite3_exec(db, ddl, NULL, NULL, &err) != SQLITE_OK) {
        fprintf(stderr, "FTS5 %s unavailable: %s\n", tokenizer, err ? err : "unknown");
        sqlite3_free(err);
        sqlite3_close(db);
        return -1;
    }

    uint64_t fp0 = current_phys_footprint_bytes();
    uint64_t t0 = mach_absolute_time();

    sqlite3_exec(db, "BEGIN;", NULL, NULL, NULL);
    sqlite3_stmt *ins = NULL;
    sqlite3_prepare_v2(db, "INSERT INTO docs_fts(path, page_idx, body) VALUES(?, ?, ?);", -1, &ins, NULL);
    for (int d = 0; d < doc_count; d++) {
        for (int p = 0; p < pages_per_doc; p++) {
            int idx = d * pages_per_doc + p;
            sqlite3_bind_text(ins, 1, docs[idx].path, -1, SQLITE_STATIC);
            sqlite3_bind_int(ins, 2, p);
            sqlite3_bind_text(ins, 3, docs[idx].page_text, (int)docs[idx].page_len, SQLITE_STATIC);
            sqlite3_step(ins);
            sqlite3_reset(ins);
        }
    }
    sqlite3_finalize(ins);
    sqlite3_exec(db, "COMMIT;", NULL, NULL, NULL);

    uint64_t t1 = mach_absolute_time();
    uint64_t fp1 = current_phys_footprint_bytes();

    struct stat st;
    stat(db_path, &st);

    struct QueryCase { const char *label; const char *q; };
    struct QueryCase queries[] = {
        {"hit_common_50", "optimization"},
        {"miss_full", "xyznonexistenttoken999"},
        {"diacritic_resume", "resume"},
        {"substring_midword", "plement"} // inside "Implementation"
    };

    printf("FTS5(%s) build=%.2f ms, disk=%lld bytes, delta_fp=%llu KB\n",
           tokenizer, ticks_to_ms(t1 - t0), st.st_size,
           fp1 > fp0 ? (unsigned long long)((fp1 - fp0) / 1024) : 0ULL);

    if (csv) {
        fprintf(csv, "sqlite_fts5_%s,build_ms,%.3f,%lld,%llu\n",
                tokenizer, ticks_to_ms(t1 - t0), st.st_size,
                fp1 > fp0 ? (unsigned long long)((fp1 - fp0) / 1024) : 0ULL);
    }

    sqlite3_stmt *qstmt = NULL;
    sqlite3_prepare_v2(db, "SELECT path, page_idx FROM docs_fts WHERE docs_fts MATCH ? LIMIT 50;", -1, &qstmt, NULL);

    for (size_t qi = 0; qi < sizeof(queries) / sizeof(queries[0]); qi++) {
        int total_hits = 0;
        const int reps = 10;
        uint64_t qt0 = mach_absolute_time();
        for (int r = 0; r < reps; r++) {
            total_hits = 0;
            sqlite3_bind_text(qstmt, 1, queries[qi].q, -1, SQLITE_STATIC);
            while (sqlite3_step(qstmt) == SQLITE_ROW) {
                total_hits++;
            }
            sqlite3_reset(qstmt);
        }
        uint64_t qt1 = mach_absolute_time();
        double ms = ticks_to_ms(qt1 - qt0) / reps;
        printf("  %-20s -> %.4f ms (hits=%d)\n", queries[qi].label, ms, total_hits);
        if (csv) {
            fprintf(csv, "sqlite_fts5_%s,%s_ms,%.4f,%d,0\n", tokenizer, queries[qi].label, ms, total_hits);
        }
    }
    sqlite3_finalize(qstmt);
    sqlite3_close(db);
    unlink(db_path);
    return 0;
}

int main(int argc, char **argv) {
    const char *csv_path = argc > 1 ? argv[1] : NULL;
    FILE *csv = csv_path ? fopen(csv_path, "w") : NULL;
    if (csv) fprintf(csv, "engine,metric,value,extra1,extra2\n");

    const int doc_count = 1000;
    const int pages_per_doc = 5;
    SyntheticDoc *docs = build_corpus(doc_count, pages_per_doc);

    // 1. Compare Native C+NEON engine
    IrNativeIndex *idx = ir_index_create();
    uint32_t *doc_ids = (uint32_t *)malloc((size_t)doc_count * sizeof(uint32_t));

    uint64_t n_fp0 = current_phys_footprint_bytes();
    uint64_t nt0 = mach_absolute_time();
    for (int d = 0; d < doc_count; d++) {
        const uint8_t *ptrs[5];
        uint32_t lens[5];
        for (int p = 0; p < pages_per_doc; p++) {
            int s = d * pages_per_doc + p;
            ptrs[p] = (const uint8_t *)docs[s].page_text;
            lens[p] = docs[s].page_len;
        }
        doc_ids[d] = (uint32_t)ir_index_add_doc(idx, docs[d * pages_per_doc].path, (uint32_t)strlen(docs[d * pages_per_doc].path), 1000, 2000, ptrs, lens, (uint32_t)pages_per_doc);
    }
    uint8_t *ser_buf = NULL;
    size_t ser_len = 0;
    ir_index_serialize_iridx1(idx, &ser_buf, &ser_len);
    uint64_t nt1 = mach_absolute_time();
    uint64_t n_fp1 = current_phys_footprint_bytes();

    printf("IrNativeIndex(NEON) build+ser=%.2f ms, disk=%zu bytes, delta_fp=%llu KB\n",
           ticks_to_ms(nt1 - nt0), ser_len,
           n_fp1 > n_fp0 ? (unsigned long long)((n_fp1 - n_fp0) / 1024) : 0ULL);
    if (csv) {
        fprintf(csv, "ir_native_neon,build_ms,%.3f,%zu,%llu\n",
                ticks_to_ms(nt1 - nt0), ser_len,
                n_fp1 > n_fp0 ? (unsigned long long)((n_fp1 - n_fp0) / 1024) : 0ULL);
    }

    struct { const char *label; const char *q; bool ascii; } native_q[] = {
        {"hit_common_50", "optimization", true},
        {"miss_full", "xyznonexistenttoken999", true},
        {"diacritic_resume", "resume", true},
        {"substring_midword", "plement", true}
    };

    IrSearchHit hits[64];
    for (size_t qi = 0; qi < sizeof(native_q) / sizeof(native_q[0]); qi++) {
        bool qb_ascii = false;
        IrBloom256 qb = ir_neon_ascii_bloom256((const uint8_t *)native_q[qi].q, strlen(native_q[qi].q), &qb_ascii);
        bool qb_valid = (qb.w[0] | qb.w[1] | qb.w[2] | qb.w[3]) != 0;
        uint32_t hit_total = 0;
        const int reps = 50;
        uint64_t qt0 = mach_absolute_time();
        for (int r = 0; r < reps; r++) {
            uint32_t cdoc = 0, cpage = 0;
            hit_total = 0;
            while (cdoc < (uint32_t)doc_count && hit_total < 50) {
                uint32_t nd = 0, np = 0;
                uint32_t h = ir_index_search_batch(idx, doc_ids, (uint32_t)doc_count, cdoc, cpage,
                                                   (const uint8_t *)native_q[qi].q, (uint32_t)strlen(native_q[qi].q),
                                                   qb, qb_ascii, qb_valid, 50 - hit_total, 64, hits, &nd, &np, NULL);
                hit_total += h;
                if (nd <= cdoc && np <= cpage && h == 0) break;
                cdoc = nd;
                cpage = np;
            }
        }
        uint64_t qt1 = mach_absolute_time();
        double ms = ticks_to_ms(qt1 - qt0) / reps;
        printf("  %-20s -> %.4f ms (candidates_or_hits=%u)\n", native_q[qi].label, ms, hit_total);
        if (csv) {
            fprintf(csv, "ir_native_neon,%s_ms,%.4f,%u,0\n", native_q[qi].label, ms, hit_total);
        }
    }

    ir_free(ser_buf);
    free(doc_ids);
    ir_index_destroy(idx);

    run_fts5_variant("unicode61 remove_diacritics 2", docs, doc_count, pages_per_doc, "/tmp/ir_fts5_u61.db", csv);
    run_fts5_variant("trigram", docs, doc_count, pages_per_doc, "/tmp/ir_fts5_tri.db", csv);

    if (csv) fclose(csv);
    free_corpus(docs, doc_count, pages_per_doc);
    return 0;
}
