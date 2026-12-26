// SPDX-License-Identifier: GPL-3.0-or-later
// The snapshot reader of the teletext pages (pages.h). The file is read whole into one of two
// buffers, one byte larger than a snapshot, and checked there field by field, little-endian at the
// offsets of the guest's docs/snapshot.md (no struct is laid over the bytes). A file that breaks a
// rule is turned down whole: the last valid snapshot stays, and the reason goes to stderr once per
// file. A file that is gone takes the snapshot with it (the guest was stopped). Whether what stays
// is still young enough to be shown is pages_current's question, asked every frame.
#include "pages.h"
#include "snapio.h"

#include <errno.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <time.h>

// Offsets (snapshot.md, "Header" and "Page entries").
#define O_VERSION 8
#define O_SIZE 12
#define O_WRITTEN 16
#define O_STATE 24
#define O_CODE 26
#define O_COUNT 32
#define O_RESERVED 34
#define O_ENTRY 64
#define ENTRY 968
#define O_CRC 185920

#define MAX_COMPOSED 64 // numbers 300-399
#define MAX_FIXED 128   // all others
#define WRITTEN_MAX 253402300799LL

// What one call of the check does at most: about the same work for the CRC and for the pages.
#define CRC_SLICE 32768
#define ENTRY_SLICE 32

static int is_code(int c) { return (c >= '0' && c <= '9') || (c >= 'A' && c <= 'Z' && c != 'I' && c != 'L' && c != 'O' && c != 'U'); }

static int on_page(int c) {
    return (c >= 0x01 && c <= 0x09) || c == 0x0C || c == 0x0D || (c >= 0x11 && c <= 0x17) || (c >= 0x1C && c <= 0x7F);
}

// ---------- the check, a slice at a time ----------

typedef struct {
    Pages *p;
    const uint8_t *b;
    size_t n, at; // bytes in b; how far the CRC is
    uint32_t crc;
    int phase, entry, composed;
} Check;

enum { C_HEAD, C_CRC, C_FIELDS, C_ENTRIES, C_REST };

static void check_start(Check *c, Pages *p, const uint8_t *b, size_t n) {
    memset(c, 0, sizeof *c);
    memset(p, 0, sizeof *p);
    c->p = p;
    c->b = b;
    c->n = n;
}

static const char *entry_check(Check *c, int i) {
    const uint8_t *e = c->b + O_ENTRY + (size_t)ENTRY * i, *grid = e + 8;
    Page *g = &c->p->page[i];
    g->number = (uint16_t)le16(e);
    g->sub = e[2];
    g->dwell = e[3];
    g->grid = grid;
    if (g->number < 100 || g->number > 899) return "page number is out of range";
    if (g->sub < 1 || g->sub > 99) return "subpage is out of range";
    if (g->dwell < 5 || g->dwell > 120) return "dwell time is out of range";
    if (!zero(e + 4, 4)) return "reserved byte is not zero";
    if (i && (g->number < g[-1].number || (g->number == g[-1].number && g->sub <= g[-1].sub)))
        return "pages are not in ascending order";
    for (int k = 0; k < PAGES_GRID; k++)
        if (!on_page(grid[k])) return "byte is not allowed on a page";
    for (int k = 0; k < 40; k++)
        if (grid[k] != 0x20) return "row 0 is not blank";
    if (memchr(grid + 23 * 40, 0x0D, 40)) return "double height in the last row";
    c->composed += g->number >= 300 && g->number <= 399;
    return NULL;
}

// One slice. Returns 1 while there is more to do; 0 at the end, with *why set if b is no snapshot.
static int check_step(Check *c, const char **why) {
    const uint8_t *b = c->b;
    Pages *p = c->p;
#define BAD(s) return *why = (s), 0
    *why = NULL;
    switch (c->phase) {
    case C_HEAD:
        if (c->n != PAGES_SIZE) BAD("snapshot has the wrong size");
        if (memcmp(b, "RPOSTSHW", 8)) BAD("magic is wrong");
        if (le32(b + O_VERSION) != 1) BAD("version is unknown");
        if (le32(b + O_SIZE) != PAGES_SIZE) BAD("snapshot has the wrong size");
        c->phase = C_CRC;
        return 1;
    case C_CRC: {
        size_t len = O_CRC - c->at;
        if (len > CRC_SLICE) len = CRC_SLICE;
        c->crc = crc_add(c->crc, b + c->at, len);
        c->at += len;
        if (c->at < O_CRC) return 1;
        if (c->crc != le32(b + O_CRC)) BAD("checksum is wrong");
        c->phase = C_FIELDS;
        return 1;
    }
    case C_FIELDS: {
        uint64_t written = le64(b + O_WRITTEN); // as unsigned, a negative one is too large
        if (written < 1 || written > WRITTEN_MAX) BAD("written_at is out of range");
        p->written_at = (int64_t)written;
        p->state = b[O_STATE];
        if (p->state < PAGES_PAGES || p->state > PAGES_ADS_OFF) BAD("state is unknown");
        if (b[O_STATE + 1] || !zero(b + O_RESERVED, O_ENTRY - O_RESERVED)) BAD("reserved byte is not zero");
        if (!zero(b + O_CODE, 6)) {
            if (p->state != PAGES_PAGES) BAD("code is malformed or does not fit the state");
            for (int k = 0; k < 6; k++)
                if (!is_code(b[O_CODE + k])) BAD("code is malformed or does not fit the state");
            memcpy(p->code, b + O_CODE, 6);
        }
        p->count = (int)le16(b + O_COUNT);
        if (p->count > PAGES_MAX) BAD("too many pages");
        if (p->state == PAGES_PAUSE && p->count) BAD("pages do not fit the state");
        c->phase = C_ENTRIES;
        return 1;
    }
    case C_ENTRIES: {
        for (int k = 0; k < ENTRY_SLICE && c->entry < p->count; k++, c->entry++) {
            const char *err = entry_check(c, c->entry);
            if (err) BAD(err);
        }
        if (c->entry < p->count) return 1;
        if (c->composed > MAX_COMPOSED || p->count - c->composed > MAX_FIXED) BAD("too many pages");
        if (p->state == PAGES_ADS_OFF && c->composed) BAD("pages do not fit the state");
        c->phase = C_REST;
        return 1;
    }
    default: {
        int k = ENTRY_SLICE < PAGES_MAX - c->entry ? ENTRY_SLICE : PAGES_MAX - c->entry;
        if (!zero(b + O_ENTRY + (size_t)ENTRY * c->entry, (size_t)ENTRY * k)) BAD("unused page entry is not zero");
        c->entry += k;
        return c->entry < PAGES_MAX;
    }
    }
#undef BAD
}

const char *pages_parse(Pages *p, const uint8_t *b, size_t n) {
    Check c;
    const char *why;
    check_start(&c, p, b, n);
    while (check_step(&c, &why)) {}
    return why;
}

// ---------- the file ----------

static uint8_t raw[2][PAGES_SIZE + 1]; // one more: a longer file shows as one
static Pages snap[2];
static int cur, have, busy; // the valid one is [cur]; the other is being checked while busy
static Check job;
static char error[200];
static double due;
static Seen seen;
static int64_t (*clock_fn)(void);

const char *pages_path(void) {
    const char *env = getenv("BC101_PAGES");
    return env && *env ? env : "/run/tvtv-pages/show.bin";
}

int64_t pages_now(void) { return clock_fn ? clock_fn() : (int64_t)time(NULL); }
void pages_set_clock(int64_t (*clock)(void)) { clock_fn = clock; }

int pages_fresh(int64_t written_at, int64_t now) {
    int64_t age = now - written_at;
    return age >= -PAGES_AHEAD && age <= PAGES_FRESH;
}

static void turned_down(const char *why) {
    snprintf(error, sizeof error, "%s", why);
    fprintf(stderr, "pages: %s turned down: %s%s\n", pages_path(), why, have ? "; the last valid one stays" : "");
}

// One slice of the running check, or all that is left of it. 1 if it ended with a new snapshot.
static int run_check(int all) {
    const char *why;
    do {
        if (check_step(&job, &why)) continue;
        busy = 0;
        if (why) {
            turned_down(why);
            return 0;
        }
        error[0] = 0;
        cur = !cur;
        have = 1;
        return 1;
    } while (all);
    return 0;
}

int pages_poll(int force) {
    int took = 0;
    if (busy) {
        took = run_check(force);
        if (!force) return took;
    }
    double tn = mono();
    if (!force && tn < due) return took;
    due = tn + 0.5;
    const char *path = pages_path();
    struct stat st;
    if (stat(path, &st)) {
        // no file is the normal state without the guest; anything else is said, once
        const char *why = strerror(errno);
        if (have || (errno != ENOENT && strcmp(error, why)))
            fprintf(stderr, "pages: %s: %s; the channel goes blank\n", path, why);
        snprintf(error, sizeof error, "%s", why);
        have = 0;
        seen.valid = 0;
        return took;
    }
    if (seen_is(&seen, &st)) return took;
    size_t n = 0;
    const char *err = slurp(path, raw[!cur], sizeof raw[0], &n);
    if (err) { // tried again at the next look, as a chmod shows in none of the fields; said once
        seen.valid = 0;
        if (strcmp(error, err)) turned_down(err);
        return took;
    }
    seen_mark(&seen, &st);
    check_start(&job, &snap[!cur], raw[!cur], n);
    busy = 1;
    return force ? run_check(1) : took;
}

const Pages *pages_get(void) {
    pages_poll(0);
    return have ? &snap[cur] : NULL;
}

const Pages *pages_current(void) {
    const Pages *p = pages_get();
    return p && pages_fresh(p->written_at, pages_now()) ? p : NULL;
}

const char *pages_error(void) { return error; }
