// SPDX-License-Identifier: GPL-3.0-or-later
// The teletext pages (channel 27): the snapshot that the guest `pages` writes for the show, one
// file of 185 924 bytes with up to 192 pages of 24 x 40 cells, the tube code and a state (its
// docs/snapshot.md, normative). The show only reads that file ($BC101_PAGES, default
// /run/tvtv-pages/show.bin) and, as it comes from outside, checks every byte of it before
// anything is shown, also of pages that are not on the screen.
#pragma once
#include <stddef.h>
#include <stdint.h>

#define PAGES_SIZE 185924
#define PAGES_MAX 192
#define PAGES_GRID 960
#define PAGES_FRESH 900 // seconds a snapshot is shown after written_at
#define PAGES_AHEAD 300 // how far written_at may lie in the future

enum { PAGES_PAGES = 1, PAGES_PAUSE, PAGES_ADS_OFF };

typedef struct {
    uint16_t number;
    uint8_t sub, dwell;
    const uint8_t *grid; // PAGES_GRID bytes, in the buffer that was parsed
} Page;

typedef struct {
    int64_t written_at;
    int state, count;
    char code[7]; // the tube code, or ""
    Page page[PAGES_MAX];
} Pages;

const char *pages_path(void);
// NULL if b is a valid snapshot, else why. p->page[].grid point into b.
const char *pages_parse(Pages *p, const uint8_t *b, size_t n);
// Looks at the file at most every 0.5 s. A new file is read at once and then checked a slice at a
// time, one slice per call, so that no frame pays for all of it; force: look and finish now.
// Returns 1 if a new snapshot was taken.
int pages_poll(int force);
const Pages *pages_get(void);     // the last valid snapshot, however old, or NULL (polls)
const Pages *pages_current(void); // the same if the clock still allows it, else NULL: no reception
int pages_fresh(int64_t written_at, int64_t now);
const char *pages_error(void); // why the file was last turned down, "" if it was not

// The clock of the channel, Unix seconds. The show has the real one and no way to set another:
// only tools/preview.c and web/shim.c call pages_set_clock, for pictures of an older file.
int64_t pages_now(void);
void pages_set_clock(int64_t (*clock)(void));

// The scene (src/scenes/teletext.c): its next appearance takes the first page number >= number.
void teletext_seek(int number);
