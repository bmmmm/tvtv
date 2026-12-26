// SPDX-License-Identifier: GPL-3.0-or-later
// What the two snapshot readers (social.c, pages.c) share: little-endian fields, the CRC, and the
// file, read whole and looked at again only when it changed.
#ifndef SNAPIO_H
#define SNAPIO_H

#include <errno.h>
#include <fcntl.h>
#include <stdint.h>
#include <string.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>

static inline uint32_t le16(const uint8_t *b) { return (uint32_t)b[0] | (uint32_t)b[1] << 8; }
static inline uint32_t le32(const uint8_t *b) { return le16(b) | le16(b + 2) << 16; }
static inline uint64_t le64(const uint8_t *b) { return (uint64_t)le32(b) | (uint64_t)le32(b + 4) << 32; }

// CRC-32 as zlib has it (ISO-HDLC, reflected).
static inline uint32_t crc_add(uint32_t crc, const uint8_t *b, size_t n) {
    static uint32_t tab[256];
    if (!tab[1])
        for (uint32_t i = 0; i < 256; i++) {
            uint32_t c = i;
            for (int k = 0; k < 8; k++) c = c & 1 ? 0xEDB88320u ^ (c >> 1) : c >> 1;
            tab[i] = c;
        }
    crc = ~crc;
    for (size_t i = 0; i < n; i++) crc = tab[(crc ^ b[i]) & 255] ^ (crc >> 8);
    return ~crc;
}

static inline int zero(const uint8_t *b, size_t n) {
    for (size_t i = 0; i < n; i++)
        if (b[i]) return 0;
    return 1;
}

static inline double mono(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return ts.tv_sec + ts.tv_nsec * 1e-9;
}

#ifdef __APPLE__
#define MTIME(st) ((st).st_mtimespec)
#else
#define MTIME(st) ((st).st_mtim)
#endif

// The file as it was last read: the same one needs no second look.
typedef struct {
    int valid;
    dev_t dev;
    ino_t ino;
    off_t size;
    time_t sec;
    long nsec;
} Seen;

static inline int seen_is(const Seen *s, const struct stat *st) {
    return s->valid && s->dev == st->st_dev && s->ino == st->st_ino && s->size == st->st_size &&
           s->sec == MTIME(*st).tv_sec && s->nsec == MTIME(*st).tv_nsec;
}

static inline void seen_mark(Seen *s, const struct stat *st) {
    *s = (Seen){1, st->st_dev, st->st_ino, st->st_size, MTIME(*st).tv_sec, MTIME(*st).tv_nsec};
}

// At most max bytes: a buffer one byte larger than a snapshot shows a longer file as one. Never
// blocks: a FIFO or a device in the file's place is no regular file, and a link is not followed.
// NULL with *n set, or why it could not be read.
static inline const char *slurp(const char *path, uint8_t *to, size_t max, size_t *n) {
    int fd = open(path, O_RDONLY | O_NOCTTY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC);
    if (fd < 0) return strerror(errno);
    struct stat st;
    if (fstat(fd, &st) || !S_ISREG(st.st_mode)) {
        close(fd);
        return "not a regular file";
    }
    size_t len = 0;
    while (len < max) {
        ssize_t r = read(fd, to + len, max - len);
        if (r < 0 && errno == EINTR) continue;
        if (r < 0) {
            const char *why = strerror(errno);
            close(fd);
            return why;
        }
        if (!r) break;
        len += (size_t)r;
    }
    close(fd);
    *n = len;
    return NULL;
}

#endif
