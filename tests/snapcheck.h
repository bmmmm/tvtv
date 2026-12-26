// SPDX-License-Identifier: GPL-3.0-or-later
// What the two benches of the snapshot readers (social-check.c, pages-check.c) share.
#ifndef SNAPCHECK_H
#define SNAPCHECK_H

#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <unistd.h>

static inline size_t load(const char *path, uint8_t *to, size_t max) {
    FILE *f = fopen(path, "rb");
    if (!f) {
        perror(path);
        exit(2);
    }
    size_t n = fread(to, 1, max, f);
    fclose(f);
    return n;
}

// its own CRC, not the reader's
static inline uint32_t crc32(const uint8_t *b, size_t n) {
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

static uint32_t seed; // of the fuzzing
static inline uint32_t next(void) {
    seed ^= seed << 13;
    seed ^= seed >> 17;
    seed ^= seed << 5;
    return seed;
}

// What the show holds: "<seq or written_at | none> <why or ok>"; have: it holds a snapshot.
static inline void held_line(int have, unsigned long long id, const char *err) {
    if (have) printf("%llu %s\n", id, *err ? err : "ok");
    else printf("none %s\n", *err ? err : "ok");
}

// Each file in turn moved to path, as the writer does ("-": path removed), then look().
static inline int watch(const char *path, char **file, int n, uint8_t *buf, size_t max, void (*look)(void)) {
    for (int i = 0; i < n; i++) {
        char tmp[1024];
        snprintf(tmp, sizeof tmp, "%s.tmp", path);
        if (file[i][0] == '-' && !file[i][1]) {
            unlink(path);
        } else {
            size_t len = load(file[i], buf, max);
            FILE *f = fopen(tmp, "wb");
            if (!f || fwrite(buf, 1, len, f) != len || fclose(f) || rename(tmp, path)) {
                perror(tmp);
                return 2;
            }
        }
        look();
    }
    return 0;
}

#endif
