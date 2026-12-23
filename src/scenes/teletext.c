// SPDX-License-Identifier: GPL-3.0-or-later
// Channel 27, the teletext pages of the snapshot (pages.h): 40 x 24 cells of 9 x 12 pixels, which
// is the whole canvas, drawn after the control codes of the guest's docs/edition.md, section 1.
// The scene draws row 0 itself: page number, the counter of the set, date and clock.
// One appearance is one page number with all its subpages, each for its dwell time, after the
// counter in the header has run up to the number; the next appearance takes the next number of
// the file, so a held channel pages through it. Without a fresh snapshot: KEIN EMPFANG; with the
// state pause: SENDEPAUSE.
#include "core.h"
#include "pages.h"
#include "teletext-font.h"

#include <stdio.h>
#include <string.h>
#include <time.h>

#define COLS 40
#define ROWS 24
#define ROLL 1.5f      // seconds the counter runs before the page is there
#define ROLL_RATE 50   // numbers per second
#define CARD_SECS 10   // KEIN EMPFANG, SENDEPAUSE
#define CODE_PAGE 777  // gets the tube code
#define CODE_AT 497    // row 12, columns 17 to 22

typedef struct {
    uint8_t ch, fg, bg;
    uint8_t mosaic, flash, tall;
} Cell;

static int last;          // the number of the last appearance, 0: none yet
static int seek;          // the next one is the first number >= seek, 0: the one after last
static int number;        // the number on air, 0: none
static float len_s = CARD_SECS;

void teletext_seek(int n) { seek = n; }

// ---------- which page ----------

// The first number >= from in the file, else its first one; the pages are in ascending order.
static int number_from(const Pages *p, int from) {
    for (int i = 0; i < p->count; i++)
        if (p->page[i].number >= from) return p->page[i].number;
    return p->count ? p->page[0].number : 0;
}

static float dwell_of(const Pages *p, int n) {
    float s = 0;
    for (int i = 0; i < p->count; i++)
        if (p->page[i].number == n) s += p->page[i].dwell;
    return s;
}

// The subpage of n that is on the screen s seconds after the first one came.
static const Page *subpage_at(const Pages *p, int n, float s) {
    float total = dwell_of(p, n);
    if (!(total > 0)) return NULL;
    s = fmodf(s > 0 ? s : 0, total);
    const Page *g = NULL;
    for (int i = 0; i < p->count; i++) {
        if (p->page[i].number != n) continue;
        g = &p->page[i];
        if (s < g->dwell) break;
        s -= g->dwell;
    }
    return g;
}

static void init(void) {
    pages_poll(1); // here, between two scenes, the whole check at once
    const Pages *p = pages_current();
    number = 0;
    len_s = CARD_SECS;
    if (!p || !p->count) return;
    number = number_from(p, seek ? seek : last + 1);
    last = number;
    seek = 0;
    len_s = ROLL + dwell_of(p, number);
}

static float length(void) { return len_s; }

// ---------- one row ----------

// The cells of a row after its control codes (edition.md 1.3 to 1.5). Returns whether the row has
// double height, so that the one below shows its lower halves and is not read.
static int decode(const uint8_t *row, Cell cell[COLS]) {
    int fg = 7, bg = 0, flash = 0, tall = 0, mosaic = 0, hold = 0, held = ' ', any = 0;
    for (int c = 0; c < COLS; c++) {
        int b = row[c];
        // what acts at its own cell
        if (b == 0x09) flash = 0;
        else if (b == 0x0C) {
            if (tall) held = ' ';
            tall = 0;
        } else if (b == 0x1C) bg = 0;
        else if (b == 0x1D) bg = fg;
        else if (b == 0x1E) hold = 1;

        Cell *o = &cell[c];
        o->fg = (uint8_t)fg;
        o->bg = (uint8_t)bg;
        o->flash = (uint8_t)flash;
        o->tall = (uint8_t)tall;
        o->mosaic = 0;
        o->ch = ' ';
        if (b >= 0x20) {
            o->ch = (uint8_t)b;
            if (mosaic && (b & 0x20)) { // 0x40 to 0x5F stay characters
                o->mosaic = 1;
                held = b;
            }
            continue;
        }
        if (hold && mosaic) {
            o->ch = (uint8_t)held;
            o->mosaic = 1;
        }

        // what acts from the next cell on
        if ((b >= 0x01 && b <= 0x07) || (b >= 0x11 && b <= 0x17)) {
            fg = b & 7;
            if (mosaic != (b >= 0x11)) held = ' ';
            mosaic = b >= 0x11;
        } else if (b == 0x08) flash = 1;
        else if (b == 0x0D) {
            any = 1;
            if (!tall) held = ' ';
            tall = 1;
        } else if (b == 0x1F) hold = 0;
    }
    return any;
}

// The 9 bits of line y (0..11) of a cell, bit 8 leftmost.
static unsigned cell_bits(const Cell *c, int y) {
    if (!c->mosaic) return teletext_font[c->ch - 0x20][y];
    // 2 x 3 blocks: the left column 5 pixels wide, the right one 4, every row 4 high
    static const uint8_t left[3] = {0x01, 0x04, 0x10}, right[3] = {0x02, 0x08, 0x40};
    return (c->ch & left[y / 4] ? 0x1F0u : 0) | (c->ch & right[y / 4] ? 0x00Fu : 0);
}

// half: 0 the cell as it is, 1 the upper and 2 the lower half of a double one, 3 background only
static void draw_cell(const Cell *c, int x, int y, int half, int blink_off) {
    static uint16_t pal[8];
    if (!pal[7])
        for (int i = 0; i < 8; i++) pal[i] = rgb(i & 1 ? 255 : 0, i & 2 ? 255 : 0, i & 4 ? 255 : 0);
    uint16_t bg = pal[c->bg], fg = c->flash && blink_off ? bg : pal[c->fg];
    for (int k = 0; k < TELETEXT_H; k++) {
        unsigned bits = half == 3 ? 0 : cell_bits(c, half ? (k + (half == 2 ? TELETEXT_H : 0)) / 2 : k);
        uint16_t *d = buf + (y + k) * W + x;
        for (int i = 0; i < TELETEXT_W; i++) d[i] = bits & (0x100u >> i) ? fg : bg;
    }
}

// Draws row r; returns how many rows it took.
static int draw_row(const uint8_t *row, int r, int blink_off) {
    Cell cell[COLS];
    int any = decode(row, cell);
    for (int c = 0; c < COLS; c++) {
        draw_cell(&cell[c], c * TELETEXT_W, r * TELETEXT_H, cell[c].tall ? 1 : 0, blink_off);
        if (any && r + 1 < ROWS)
            draw_cell(&cell[c], c * TELETEXT_W, (r + 1) * TELETEXT_H, cell[c].tall ? 2 : 3, blink_off);
    }
    return any ? 2 : 1;
}

// ---------- the screen ----------

static void header(int want, int counter) {
    static const char *const day[7] = {"So", "Mo", "Di", "Mi", "Do", "Fr", "Sa"};
    time_t now = (time_t)pages_now();
    struct tm tm;
    localtime_r(&now, &tm);
    char s[48], h[COLS + 1];
    memset(h, ' ', COLS);
    int n = snprintf(s, sizeof s, "P%03d", want);
    memcpy(h + 1, s, (size_t)n);
    h[6] = 0x02; // green
    n = snprintf(s, sizeof s, "%03d", counter);
    memcpy(h + 7, s, (size_t)n);
    h[21] = 0x07; // white
    n = snprintf(s, sizeof s, "%s %02d.%02d.", day[tm.tm_wday % 7], tm.tm_mday % 100, (tm.tm_mon + 1) % 100);
    memcpy(h + 22, s, (size_t)n);
    h[31] = 0x03; // yellow
    n = snprintf(s, sizeof s, "%02d:%02d:%02d", tm.tm_hour % 100, tm.tm_min % 100, tm.tm_sec % 100);
    memcpy(h + 32, s, (size_t)n);
    draw_row((const uint8_t *)h, 0, 0);
}

static void card(const char *s) {
    clear(0);
    text(&fbig, s, (W - text_w(&fbig, s, 1)) / 2, H / 2 - 24, 1, rgb(255, 255, 255));
    const char *sub = "Kanal 27 \xb7 teletext";
    text(&fsml, sub, (W - text_w(&fsml, sub, 1)) / 2, H / 2 + 16, 1, rgb(255, 255, 0));
}

static void frame(float t, float dt) {
    (void)dt;
    const Pages *p = pages_current();
    if (!p) {
        card("KEIN EMPFANG");
        return;
    }
    if (p->state == PAGES_PAUSE || !p->count) {
        card("SENDEPAUSE");
        return;
    }
    // the file may have been replaced since init: the number may be gone
    if (!number || !(dwell_of(p, number) > 0)) {
        number = number_from(p, number);
        last = number;
    }
    clear(0);
    if (t < ROLL) { // the counter runs up to the number and ends on it
        int back = (int)ceilf((ROLL - t) * ROLL_RATE);
        header(number, 100 + ((number - 100 - back) % 800 + 800) % 800);
        return;
    }
    header(number, number);
    const Page *g = subpage_at(p, number, t - ROLL);
    if (!g) return;
    const uint8_t *grid = g->grid;
    uint8_t coded[PAGES_GRID];
    if (number == CODE_PAGE && p->code[0]) { // into the grid, before its control codes apply
        memcpy(coded, grid, sizeof coded);
        memcpy(coded + CODE_AT, p->code, 6);
        grid = coded;
    }
    int blink_off = fmodf(t, 1.0f) >= 0.5f;
    for (int r = 1; r < ROWS;) r += draw_row(grid + r * COLS, r, blink_off);
}

const Scene scene_teletext = {"teletext", CARD_SECS, init, frame, length};
