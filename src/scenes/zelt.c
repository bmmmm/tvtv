// SPDX-License-Identifier: GPL-3.0-or-later
// The circus tent of bitcircus101 as a teletext page: 40 x 24 cells of 9 x 12 pixels, mosaic
// blocks of 2 x 3 per cell, eight colours. The page number rolls up to 101, the tent drops into
// place block by block, the curtain opens on a 101 in the green and the frame of the favicon
// (web/favicon.svg); flag, lamps and stars stay alive. All of it is a function of t.
#include "core.h"

#include <stdio.h>
#include <string.h>

#define BW 80 // blocks: columns 5 + 4 pixels wide, rows 4 high
#define BH 72
#define FALL 0.3f // seconds a block falls before it sits
#define T_FLAG 3.7f
#define T_LAMPS 4.2f
#define T_OPEN 4.7f
#define OPEN_SECS 1.3f

enum { BLACK, RED, GREEN, YELLOW, BLUE, MAGENTA, CYAN, WHITE, FAV, NCOL };

static uint16_t pal[NCOL];
static uint8_t tent[BH][BW]; // the finished tent, BLACK where there is sky
static uint8_t page[BH][BW]; // this frame
static uint16_t born[BH][BW]; // ms at which a block of the tent sits
static int ready;

static const char *const one[12] = {"..###..", ".####..", "#####..", "..###..", "..###..", "..###..",
                                    "..###..", "..###..", "..###..", "..###..", "#######", "#######"};
static const char *const nought[12] = {".######.", "########", "###..###", "###..###", "###..###", "###..###",
                                       "###..###", "###..###", "###..###", "###..###", "########", ".######."};
static const char *const moon[9] = {"..###...", ".##.....", "###.....", "###.....", "###.....",
                                    "####....", ".####..#", ".#######", "...####."};

static uint32_t hash(int a, int b) {
    uint32_t h = (uint32_t)a * 0x9E3779B1u + (uint32_t)b * 0x85EBCA6Bu;
    h ^= h >> 15;
    h *= 0x2C1B3C6Du;
    return h ^ (h >> 13);
}

// Block (x, y) of the tent gets colour c and sits at time t.
static void put(int x, int y, int c, float t) {
    tent[y][x] = (uint8_t)c;
    born[y][x] = (uint16_t)((t + (hash(x, y) % 160) * 0.001f) * 1000);
}

static void init(void) {
    if (ready) return;
    ready = 1;
    static const uint8_t col[NCOL][3] = {{0, 0, 0},     {255, 0, 0},   {0, 255, 0},   {255, 255, 0},    {0, 0, 255},
                                         {255, 0, 255}, {0, 255, 255}, {255, 255, 255}, {0x3C, 0xFF, 0x8C}};
    for (int i = 0; i < NCOL; i++) pal[i] = rgb(col[i][0], col[i][1], col[i][2]);
    memset(tent, BLACK, sizeof tent);

    for (int x = 0; x < BW; x++) { // ground, from the middle outwards
        float t = 0.35f + fabsf(x - 39.5f) * 0.008f;
        put(x, 54, GREEN, t);
        if ((x + 1) % 4 < 2) put(x, 55, GREEN, t);
    }
    for (int y = 39; y < 54; y++) // walls, bottom up
        for (int x = 10; x < 70; x++) {
            int stripe = (int)(fabsf(x - 39.5f) / 5);
            put(x, y, stripe & 1 ? WHITE : RED, 0.6f + (53 - y) * 0.085f);
        }
    for (int y = 39; y < 54; y++) // the doorway: the favicon's black screen in its blue stroke
        for (int x = 24; x < 56; x++) {
            int edge = x < 26 || x >= 54 || y < 41;
            int corner = y == 39 && (x == 24 || x == 55);
            if (!corner) tent[y][x] = edge ? BLUE : BLACK;
        }
    for (int x = 8; x < 72; x++) { // valance: a blue band for the lamps, yellow scallops
        int p = x % 8;
        float t = 1.9f + (x - 8) * 0.004f;
        put(x, 35, BLUE, t);
        put(x, 36, BLUE, t);
        if (p != 0 && p != 7) put(x, 37, YELLOW, t + 0.1f);
        if (p >= 2 && p <= 5) put(x, 38, YELLOW, t + 0.15f);
    }
    for (int y = 18; y < 35; y++) { // roof: eight stripes that meet at the mast
        float hw = 3 + 29 * powf((y - 18) / 16.0f, 1.4f);
        for (int x = 0; x < BW; x++) {
            float u = (x - 39.5f) / hw;
            if (fabsf(u) > 1) continue;
            int stripe = (int)((u + 1) * 3.999f);
            put(x, y, y < 22 || !(stripe & 1) ? RED : WHITE, 2.15f + (34 - y) * 0.075f);
        }
    }
    for (int y = 10; y < 18; y++) // mast
        for (int x = 39; x < 41; x++) put(x, y, WHITE, 3.45f + (17 - y) * 0.03f);
}

static void set(int x, int y, int c) {
    if ((unsigned)x < BW && (unsigned)y < BH) page[y][x] = (uint8_t)c;
}

static void sky(float t) {
    for (int y = 0; y < 9; y++)
        for (int x = 0; x < 8; x++)
            if (moon[y][x] == '#') set(9 + x, 12 + y, YELLOW);
    static const uint8_t star[][2] = {{20, 12}, {29, 17}, {17, 25}, {8, 29},  {26, 10}, {62, 12}, {71, 17},
                                      {58, 21}, {66, 26}, {73, 31}, {53, 18}, {23, 21}, {69, 10}, {12, 33}};
    for (int i = 0; i < (int)(sizeof star / sizeof star[0]); i++) {
        int x = star[i][0], y = star[i][1], beat = (int)(t * 2.5f + i * 3) % 9;
        set(x, y, i % 3 == 2 ? CYAN : WHITE);
        if (beat < 2) { // a slow glint, never off
            set(x - 1, y, BLUE);
            set(x + 1, y, BLUE);
            set(x, y - 1, BLUE);
            set(x, y + 1, BLUE);
        }
    }
}

static void build(float t) {
    int ms = (int)(t * 1000);
    for (int y = 0; y < BH; y++)
        for (int x = 0; x < BW; x++) {
            if (!born[y][x]) continue;
            int left = born[y][x] - ms;
            if (left <= 0) page[y][x] = tent[y][x];
            else if (left < (int)(FALL * 1000) && y - left / 22 > 8) // still falling, below the header
                set(x, y - left / 22, tent[y][x]);
        }
}

static void flag(float t) {
    if (t < T_FLAG) return;
    int len = (int)((t - T_FLAG) * 30);
    if (len > 15) len = 15;
    for (int i = 0; i < len; i++) {
        float amp = 0.3f + i * 0.09f; // the free end swings further than the hoist
        int dy = (int)lroundf(sinf(i * 0.55f - t * 6) * amp);
        for (int y = 0; y < 6; y++) {
            if (i >= 12 && y >= 3 - (i - 11) && y < 3 + (i - 11)) continue; // swallowtail
            set(41 + i, 10 + y + dy, y == 2 || y == 3 ? YELLOW : MAGENTA);
        }
    }
}

static void lamps(float t) {
    if (t < T_LAMPS) return;
    static const uint8_t c[4] = {WHITE, YELLOW, MAGENTA, CYAN};
    int step = (int)(t * 4);
    for (int k = 0; k < 16; k++) {
        unsigned phase = (unsigned)(k - step) % 4; // unsigned: they run on for any t
        for (int dx = 0; dx < 2; dx++)
            for (int dy = 0; dy < 2; dy++) set(9 + k * 4 + dx, 35 + dy, phase ? c[phase] : BLACK);
    }
}

// The 101 and the curtain in front of it, inside the doorway (blocks 26..53, rows 41..53).
static void door(float t) {
    if (t < T_OPEN) { // closed, and built up with the walls
        for (int y = 41; y < 54; y++)
            for (int x = 26; x < 54; x++)
                if ((int)(t * 1000) >= born[y][x]) set(x, y, (x < 40 ? 39 - x : x - 40) % 4 < 2 ? MAGENTA : RED);
        return;
    }
    float o = (t - T_OPEN) / OPEN_SECS;
    int lit = o >= 1;
    float since = t - T_OPEN - OPEN_SECS;
    int white = lit && since < 0.6f && ((int)(since / 0.15f) & 1) == 0; // it flashes on
    int glint = since > 1.2f ? (int)(fmodf(since - 1.2f, 3) * 60) - 16 : -100;
    int x = 27;
    for (int d = 0; d < 3; d++) {
        const char *const *g = d == 1 ? nought : one;
        int w = d == 1 ? 8 : 7;
        for (int y = 0; y < 12; y++)
            for (int i = 0; i < w; i++) {
                if (g[y][i] != '#') continue;
                int k = x + i - 27 - glint + y; // a slanted streak of light passes now and then
                set(x + i, 42 + y, white || (k >= 0 && k < 3) ? WHITE : FAV);
            }
        x += w + 2;
    }
    if (o >= 1) return;
    float e = o * o * (3 - 2 * o);
    int cover = 14 - (int)(e * 14); // blocks each half still covers
    for (int y = 41; y < 54; y++)
        for (int i = 0; i < cover; i++) {
            int c = (cover - 1 - i) % 4 < 2 ? MAGENTA : RED;
            set(26 + i, y, c);
            set(53 - i, y, c);
        }
}

// Blocks to pixels: one line per block row, repeated.
static void render(void) {
    for (int by = 0; by < BH; by++) {
        uint16_t *row = buf + by * 4 * W, *p = row;
        for (int bx = 0; bx < BW; bx++) {
            uint16_t c = pal[page[by][bx]];
            for (int n = bx & 1 ? 4 : 5; n; n--) *p++ = c;
        }
        for (int k = 1; k < 4; k++) memcpy(row + k * W, row, W * sizeof *row);
    }
}

// Text on the cell grid: the 8x16 font's rows 2..13 fill a 9x12 cell; s = 2 is double size.
static void cells(const char *str, int col, int row, int s, int c) {
    for (int i = 0; str[i]; i++)
        for (int gy = 0; gy < 12; gy++)
            for (int gx = 0; gx < fsml.w; gx++)
                if (glyph_px(&fsml, (unsigned char)str[i], gx, gy + 2))
                    rect((col + i * s) * 9 + gx * s, row * 12 + gy * s, s, s, pal[c]);
}

static void frame(float t, float dt) {
    (void)dt;
    memset(page, BLACK, sizeof page);
    sky(t);
    build(t);
    door(t);
    flag(t);
    lamps(t);
    render();

    char s[16];
    // the header: the page number rolls until the decoder has found the page
    int nr = t < 0.6f ? 58 + (int)(fmaxf(0, t) * 70) : 101;
    snprintf(s, sizeof s, "P%03d", nr);
    cells(s, 3, 2, 1, nr == 101 ? WHITE : GREEN);
    cells("ZIRKUSTEXT", 13, 2, 1, CYAN);
    int sec = (int)fmaxf(0, t);
    snprintf(s, sizeof s, "20:15:%02d", sec % 60);
    cells(s, 29, 2, 1, YELLOW);

    if (t > 4.0f) { // the name in double height, then the coloured keys of the page
        const char *name = "BITCIRCUS101";
        char typed[16];
        snprintf(typed, sizeof typed, "%.*s", (int)((t - 4.0f) * 20), name);
        cells(typed, 8, 19, 2, YELLOW);
    }
    if (t > 4.8f) {
        cells("Zelt", 4, 21, 1, RED);
        cells("Werkstatt", 11, 21, 1, GREEN);
        cells("L\xf6ten", 23, 21, 1, YELLOW);
        cells("Manege", 31, 21, 1, CYAN);
    }
}

const Scene scene_zelt = {"zelt", 12, init, frame, NULL};
