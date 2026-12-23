// SPDX-License-Identifier: GPL-3.0-or-later
// The teletext snapshot reader (src/pages.c) on the bench, for tests/pages.bats; built with ASan
// and UBSan there.
//   pages-check <file>...                each through pages_parse: "ok state=<n> ..." or "bad: <why>"
//   pages-check watch <path> <file>...   moves each file to <path> in turn, as the writer does, and
//                                        says what the show then holds: "<written_at|none> <why or ok>";
//                                        a file "-" removes <path>
//   pages-check poll <path>              what the show holds with $BC101_PAGES at <path>, whatever
//                                        <path> is (a FIFO, a device, a symlink)
//   pages-check clock <file> <now>...    for each clock: "pages" or "none"
//   pages-check age <file> <now>...      one load, then the clock moves: "pages" or "none" each time
//   pages-check slices <path>            loads as the show does, a slice per call: the calls it took
//   pages-check bytes <file>             every byte value in a page cell, the checksum made right: the
//                                        ones accepted, as hex
//   pages-check fuzz <file> <n> <seed>   n mutations of a valid snapshot, half of them with the CRC
//                                        made right again: nothing may crash; prints how many changed
//                                        ones passed, exit 1 if none did
//   pages-check turns <path> <n> [from]  the length in seconds of the scene's next n appearances
//   pages-check bench <file> <n>         average time of a whole check and the longest of one slice
#include "core.h"
#include "pages.h"
#include "scenes.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

static uint8_t data[PAGES_SIZE + 64];
static int64_t fake_now;

static int64_t fake_clock(void) { return fake_now; }

static size_t load(const char *path) {
    FILE *f = fopen(path, "rb");
    if (!f) {
        perror(path);
        exit(2);
    }
    size_t n = fread(data, 1, sizeof data, f);
    fclose(f);
    return n;
}

static void summary(const Pages *p) {
    int composed = 0;
    for (int i = 0; i < p->count; i++) composed += p->page[i].number >= 300 && p->page[i].number <= 399;
    printf("ok written=%lld state=%d count=%d composed=%d code=%s\n", (long long)p->written_at, p->state, p->count,
           composed, p->code[0] ? p->code : "-");
}

// its own CRC, not the reader's
static uint32_t crc32(const uint8_t *b, size_t n) {
    static uint32_t tab[256];
    if (!tab[1])
        for (uint32_t i = 0; i < 256; i++) {
            uint32_t c = i;
            for (int k = 0; k < 8; k++) c = c & 1 ? 0xEDB88320u ^ (c >> 1) : c >> 1;
            tab[i] = c;
        }
    uint32_t c = 0xFFFFFFFFu;
    for (size_t i = 0; i < n; i++) c = tab[(c ^ b[i]) & 255] ^ (c >> 8);
    return ~c;
}

static void fix_crc(uint8_t *b) {
    uint32_t c = crc32(b, PAGES_SIZE - 4);
    for (int k = 0; k < 4; k++) b[PAGES_SIZE - 4 + k] = (uint8_t)(c >> (8 * k));
}

static uint32_t seed;
static uint32_t next(void) {
    seed ^= seed << 13;
    seed ^= seed >> 17;
    seed ^= seed << 5;
    return seed;
}

static void held(void) {
    const Pages *p = pages_get();
    const char *err = pages_error();
    if (p) printf("%lld %s\n", (long long)p->written_at, *err ? err : "ok");
    else printf("none %s\n", *err ? err : "ok");
}

static double now_s(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return ts.tv_sec + ts.tv_nsec * 1e-9;
}

static void valid_or_die(Pages *p, const char *path, size_t n) {
    const char *why = pages_parse(p, data, n);
    if (why) {
        fprintf(stderr, "%s: not a valid snapshot to start from: %s\n", path, why);
        exit(2);
    }
}

int main(int argc, char **argv) {
    static Pages p;
    if (argc >= 4 && !strcmp(argv[1], "watch")) {
        setenv("BC101_PAGES", argv[2], 1);
        for (int i = 3; i < argc; i++) {
            char tmp[1024];
            snprintf(tmp, sizeof tmp, "%s.tmp", argv[2]);
            if (!strcmp(argv[i], "-")) {
                unlink(argv[2]);
            } else {
                size_t n = load(argv[i]);
                FILE *f = fopen(tmp, "wb");
                if (!f || fwrite(data, 1, n, f) != n || fclose(f) || rename(tmp, argv[2])) {
                    perror(tmp);
                    return 2;
                }
            }
            pages_poll(1);
            held();
        }
        return 0;
    }
    if (argc == 3 && !strcmp(argv[1], "poll")) {
        setenv("BC101_PAGES", argv[2], 1);
        pages_poll(1);
        held();
        return 0;
    }
    if (argc >= 4 && (!strcmp(argv[1], "clock") || !strcmp(argv[1], "age"))) {
        setenv("BC101_PAGES", argv[2], 1);
        pages_set_clock(fake_clock);
        int reload = !strcmp(argv[1], "clock");
        pages_poll(1);
        for (int i = 3; i < argc; i++) {
            fake_now = strtoll(argv[i], NULL, 10);
            if (reload) pages_poll(1);
            printf("%s\n", pages_current() ? "pages" : "none");
        }
        return 0;
    }
    if (argc == 3 && !strcmp(argv[1], "slices")) {
        setenv("BC101_PAGES", argv[2], 1);
        int calls = 1;
        while (!pages_poll(0) && calls < 1000 && !*pages_error()) calls++;
        printf("%d\n", calls);
        return 0;
    }
    if (argc == 3 && !strcmp(argv[1], "bytes")) {
        size_t n = load(argv[2]);
        valid_or_die(&p, argv[2], n);
        uint8_t *cell = data + 64 + 8 + 40 * 5; // entry 0, row 5, column 0
        for (int b = 0; b < 256; b++) {
            *cell = (uint8_t)b;
            fix_crc(data);
            const char *why = pages_parse(&p, data, n);
            if (!why) printf("%02X ", b);
            else if (strcmp(why, "byte is not allowed on a page")) printf("%02X:%s ", b, why);
        }
        printf("\n");
        return 0;
    }
    if (argc == 5 && !strcmp(argv[1], "fuzz")) {
        size_t n = load(argv[2]);
        valid_or_die(&p, argv[2], n);
        static uint8_t orig[PAGES_SIZE];
        memcpy(orig, data, sizeof orig);
        long rounds = atol(argv[3]), passed = 0;
        seed = (uint32_t)atol(argv[4]) | 1;
        for (long r = 0; r < rounds; r++) {
            // a buffer of exactly the length, so that ASan sees a read past it
            size_t len = next() % 64 == 0 ? next() % (PAGES_SIZE + 2) : PAGES_SIZE;
            memcpy(data, orig, sizeof orig);
            int flips = 1 + (int)(next() % 8);
            for (int k = 0; k < flips; k++) {
                // the header and the first entries more often than their share
                uint32_t where = next() % 4;
                uint32_t at = next() % (where == 0 ? 64u : where == 1 ? 64u + 968u * 3 : PAGES_SIZE);
                if (next() % 16 == 0) {
                    size_t run = 1 + next() % 64;
                    if (run > PAGES_SIZE - at) run = PAGES_SIZE - at;
                    memset(data + at, (int)(next() & 255), run);
                } else {
                    data[at] = (uint8_t)next();
                }
            }
            if (r & 1) fix_crc(data);
            uint8_t *exact = malloc(len ? len : 1);
            if (!exact) return 2;
            memcpy(exact, data, len < PAGES_SIZE ? len : PAGES_SIZE);
            if (len > PAGES_SIZE) exact[PAGES_SIZE] = 0;
            if (!pages_parse(&p, exact, len)) {
                // the bytes written back as they were are no mutation: valid even with a wrong CRC repair
                passed += memcmp(data, orig, sizeof orig) != 0;
                for (int i = 0; i < p.count; i++) // whatever passed has to be readable
                    if (p.page[i].grid[PAGES_GRID - 1] == 0) return 3;
            }
            free(exact);
        }
        printf("fuzz %ld rounds, %ld passed\n", rounds, passed);
        return passed ? 0 : 1; // none: all turned down early, the checks behind never ran
    }
    if (argc >= 4 && !strcmp(argv[1], "turns")) {
        setenv("BC101_PAGES", argv[2], 1);
        fake_now = 1800000000;
        pages_set_clock(fake_clock);
        if (argc > 4) teletext_seek(atoi(argv[4]));
        for (int i = 0; i < atoi(argv[3]); i++) {
            scene_teletext.init();
            printf(i ? " %g" : "%g", (double)scene_teletext.length());
        }
        printf("\n");
        return 0;
    }
    if (argc == 4 && !strcmp(argv[1], "bench")) {
        size_t n = load(argv[2]);
        valid_or_die(&p, argv[2], n);
        int rounds = atoi(argv[3]);
        double a = now_s();
        for (int i = 0; i < rounds; i++) valid_or_die(&p, argv[2], n);
        double whole = (now_s() - a) / rounds;
        setenv("BC101_PAGES", argv[2], 1);
        double worst = 0;
        int took = 0;
        for (int i = 0; i < 100 && !took; i++) {
            double b = now_s();
            took = pages_poll(0);
            double d = now_s() - b;
            if (d > worst) worst = d;
        }
        printf("whole check %.3f ms, longest call %.3f ms\n", whole * 1e3, worst * 1e3);
        return 0;
    }
    if (argc < 2) {
        fprintf(stderr, "usage: pages-check <file>... | watch <path> <file>... | poll <path> | clock|age <file> <now>...\n"
                        "       pages-check slices <path> | bytes <file> | fuzz <file> <n> <seed> | bench <file> <n>\n");
        return 2;
    }
    int bad = 0;
    for (int i = 1; i < argc; i++) {
        size_t n = load(argv[i]);
        const char *why = pages_parse(&p, data, n);
        if (why) {
            printf("bad: %s\n", why);
            bad = 1;
        } else {
            summary(&p);
        }
    }
    return bad;
}
