// SPDX-License-Identifier: GPL-3.0-or-later
// A heart monitor: the tube switches on, the beam sweeps with a phosphor afterglow and beats, in
// its third sweep it draws a heart, which fills, beats at 101 a minute and goes dark again. The
// picture is a function of t alone: every point of the trace knows when the beam passed it.
#include "core.h"

#include <stdio.h>
#include <string.h>

#define DUR 15.0f
#define PERIOD (60.0f / 101) // one heartbeat

#define X0 30 // the trace
#define X1 330
#define CX 180
#define BASE 204 // the baseline, and the tip of the heart
#define SWEEP 2.5f
#define SPEED ((X1 - X0) / SWEEP)
#define T_ON 0.6f // the first sweep starts
#define T_C (T_ON + 2 * SWEEP)
#define T_HEART (T_C + (CX - X0) / SPEED) // the beam leaves the baseline
#define HEART_SECS 2.2f
#define T_CLOSE (T_HEART + HEART_SECS)
#define T_FULL (T_CLOSE + (X1 - CX) / SPEED) // end of the third sweep, the heart is filled
#define T_OFF 13.7f
#define PERSIST 2.2f // afterglow; a bit less than a sweep, which leaves a gap ahead of the beam
#define R_BEAT (T_ON + 40 / SPEED)

#define HK 4.58f // heart: pixels per unit of the classic curve
#define NH 360   // and segments of its outline
#define HX 104   // the fill's box
#define HY 68
#define HW 153
#define HH 138
#define MAXPT 7000
#define NAGE 111 // afterglow table, 20 ms a step
#define RED 64   // levels from here on are the heart's colour

typedef struct {
    int16_t x, y;
    uint16_t ms;
    uint8_t heart;
} Pt;

static Pt pt[MAXPT];
static int npt, first_c; // first_c: the first point of the third sweep, which stays lit
static uint8_t lv[W * H]; // beam intensity 0..63, plus RED; the brighter one wins
static uint8_t hmap[HH][HW]; // fill level of the heart at rest, 0 outside
static uint16_t bg[W * H], pal[128];
static uint8_t decay[NAGE], head[9][9];
static int8_t wave[64];
static float hvx[NH + 1], hvy[NH + 1];
static int ready;

static const uint8_t brush[5][5] = {
    {0, 14, 22, 14, 0}, {14, 48, 62, 48, 14}, {22, 62, 64, 62, 22}, {14, 48, 62, 48, 14}, {0, 14, 22, 14, 0}};

// one beat around its R peak: P, Q, R, S, T
static const int8_t beat[][2] = {{-28, 0},  {-23, -7}, {-19, -11}, {-15, -7}, {-11, 0},
                                 {-6, 0},   {-3, 9},   {1, -100},  {5, 32},   {9, 0},
                                 {13, 0},   {17, -9},  {21, -20},  {25, -11}, {28, 0}};
#define NBEAT (int)(sizeof beat / sizeof beat[0])

static void add_pt(float x, float y, float t, int heart) {
    if (npt >= MAXPT || x < X0 || x > X1) return;
    pt[npt++] = (Pt){(int16_t)(x + 0.5f), (int16_t)(y + 0.5f), (uint16_t)(t * 1000), (uint8_t)heart};
}

// A piece of baseline or wave from a to b (a left of b); the beam's time follows from x.
static void seg(float ax, float ay, float bx, float by, float t0) {
    float dx = bx - ax, dy = by - ay;
    int n = (int)fmaxf(fabsf(dx), fabsf(dy)) + 1;
    for (int i = 0; i < n; i++) {
        float x = ax + dx * i / n;
        add_pt(x, ay + dy * i / n, t0 + (x - X0) / SPEED, 0);
    }
}

// From x = from to x = to with beats at c[] (ascending); t0 is the time the beam is at X0.
static void sweep(float t0, float from, float to, const float *c, int n) {
    float x = from, y = BASE;
    for (int k = 0; k < n; k++)
        for (int i = 0; i < NBEAT; i++) {
            float nx = c[k] + beat[i][0], ny = BASE + beat[i][1];
            if (nx <= from || nx >= to) continue;
            // a beat cut off by the edge starts on its own slope, not on the baseline
            if (i && c[k] + beat[i - 1][0] <= from) {
                float f = (from - c[k] - beat[i - 1][0]) / (beat[i][0] - beat[i - 1][0]);
                x = from;
                y = BASE + beat[i - 1][1] + f * (beat[i][1] - beat[i - 1][1]);
            }
            seg(x, y, nx, ny, t0);
            x = nx;
            y = ny;
        }
    seg(x, y, to, BASE, t0);
}

static void heart_outline(void) {
    float len[NH + 1];
    for (int i = 0; i <= NH; i++) {
        float a = PI + i * 2 * PI / NH, s = sinf(a); // from the tip over the left lobe and back
        hvx[i] = CX + 16 * s * s * s * HK;
        hvy[i] = BASE - (13 * cosf(a) - 5 * cosf(2 * a) - 2 * cosf(3 * a) - cosf(4 * a) + 17) * HK;
        len[i] = i ? len[i - 1] + hypotf(hvx[i] - hvx[i - 1], hvy[i] - hvy[i - 1]) : 0;
    }
    for (int i = 0; i < NH; i++) {
        float dx = hvx[i + 1] - hvx[i], dy = hvy[i + 1] - hvy[i];
        int n = (int)fmaxf(fabsf(dx), fabsf(dy)) + 1;
        for (int k = 0; k < n; k++) {
            float l = len[i] + (len[i + 1] - len[i]) * k / n;
            add_pt(hvx[i] + dx * k / n, hvy[i] + dy * k / n, T_HEART + HEART_SECS * l / len[NH], 1);
        }
    }
}

// The inside of the outline, lit like a glossy ball from the upper left.
static void heart_fill(void) {
    memset(hmap, 0, sizeof hmap);
    for (int y = 0; y < HH; y++) {
        float yy = HY + y + 0.5f, cross[8];
        int n = 0;
        for (int i = 0; i < NH && n < 8; i++)
            if ((hvy[i] <= yy) != (hvy[i + 1] <= yy))
                cross[n++] = hvx[i] + (hvx[i + 1] - hvx[i]) * (yy - hvy[i]) / (hvy[i + 1] - hvy[i]);
        for (int i = 1; i < n; i++)
            for (int j = i; j > 0 && cross[j - 1] > cross[j]; j--) {
                float v = cross[j];
                cross[j] = cross[j - 1];
                cross[j - 1] = v;
            }
        for (int i = 0; i + 1 < n; i += 2)
            for (int x = 0; x < HW; x++) {
                float xx = HX + x + 0.5f;
                if (xx < cross[i] || xx > cross[i + 1]) continue;
                float d = hypotf(xx - (CX - 34), yy - 102), spot = hypotf((xx - (CX - 42)) * 0.8f, yy - 94);
                float v = fminf(45, fmaxf(22, 47 - d * 0.24f));
                if (spot < 14) v += (14 - spot) * 1.3f;
                hmap[y][x] = (uint8_t)fminf(61, v);
            }
    }
}

// Piecewise linear colour ramp over 64 levels; stops are {level, r, g, b}.
static void ramp(uint16_t *out, const uint8_t (*s)[4], int n) {
    for (int k = 0; k + 1 < n; k++)
        for (int i = s[k][0]; i <= s[k + 1][0]; i++) {
            int f = (i - s[k][0]) * 256 / (s[k + 1][0] - s[k][0]);
            int c[3];
            for (int j = 0; j < 3; j++) c[j] = s[k][j + 1] + (s[k + 1][j + 1] - s[k][j + 1]) * f / 256;
            out[i] = rgb(c[0], c[1], c[2]);
        }
}

static void init(void) {
    if (ready) return;
    ready = 1;
    static const uint8_t green[][4] = {
        {0, 0, 0, 0}, {16, 0, 56, 26}, {36, 16, 168, 80}, {50, 60, 255, 140}, {63, 225, 255, 235}};
    static const uint8_t red[][4] = {
        {0, 0, 0, 0}, {14, 66, 0, 16}, {30, 160, 4, 40}, {46, 248, 24, 64}, {55, 255, 96, 130}, {63, 255, 228, 232}};
    ramp(pal, green, 5);
    ramp(pal + RED, red, 6);

    for (int y = 0; y < H; y++)
        for (int x = 0; x < W; x++) {
            int grid = (x - CX) % 30 == 0 || (y - BASE) % 30 == 0;
            int major = x == CX || y == BASE;
            bg[y * W + x] = major && grid ? rgb(0, 52, 30) : grid ? rgb(0, 34, 20) : rgb(0, 8, 4);
        }

    for (int i = 0; i < NAGE; i++) {
        float a = i * 0.02f, v;
        if (a < 0.06f) v = 63;
        else if (a < 0.2f) v = 63 - (a - 0.06f) / 0.14f * 13;
        else if (a < 1.6f) v = 50 - (a - 0.2f) / 1.4f * 24;
        else v = fmaxf(0, 26 - (a - 1.6f) / (PERSIST - 1.6f) * 26);
        decay[i] = (uint8_t)v;
    }
    for (int y = 0; y < 9; y++)
        for (int x = 0; x < 9; x++) head[y][x] = (uint8_t)fmaxf(0, fminf(63, 92 - hypotf(x - 4, y - 4) * 19));
    for (int i = 0; i < 64; i++) wave[i] = (int8_t)lroundf(3 * sinf(i * 2 * PI / 64));

    npt = 0;
    float c[12];
    for (int s = 0; s < 2; s++) { // two sweeps of steady beats, the rhythm running on across them
        int n = 0;
        for (int k = 0; k < 12 && n < 12; k++) {
            float x = X0 + 40 + k * SPEED * PERIOD - s * (X1 - X0);
            if (x + 28 > X0 && x - 28 < X1) c[n++] = x;
        }
        sweep(T_ON + s * SWEEP, X0, X1, c, n);
    }
    first_c = npt;
    static const float left = 66, right = 296; // the third keeps its beats clear of the heart
    sweep(T_C, X0, CX, &left, 1);
    heart_outline();
    sweep(T_C + HEART_SECS, CX, X1, &right, 1);
    heart_fill();
}

// index of the first point later than ms
static int after(int ms) {
    int a = 0, b = npt;
    while (a < b) {
        int m = (a + b) / 2;
        if (pt[m].ms > ms) b = m;
        else a = m + 1;
    }
    return a;
}

static void stamp(int x, int y, int level, int base) {
    if (x < 2 || y < 2 || x >= W - 2 || y >= H - 2) return;
    uint8_t *p = lv + (y - 2) * W + x - 2;
    for (int dy = 0; dy < 5; dy++, p += W)
        for (int dx = 0; dx < 5; dx++) {
            int v = (level * brush[dy][dx]) >> 6;
            if (v > 2 && v > (p[dx] & 63)) p[dx] = (uint8_t)(base + v);
        }
}

// The beat: a strong push and a weak one, 0..1.
static float pulse(float t) {
    float p = fmodf(t - R_BEAT + PERIOD * 8, PERIOD) / PERIOD;
    if (p < 0.26f) return sinf(PI * p / 0.26f);
    if (p > 0.3f && p < 0.52f) return 0.45f * sinf(PI * (p - 0.3f) / 0.22f);
    return 0;
}

// s256 is the beat's size in 1/256, grown from the tip so that it stays on the baseline.
static void draw_fill(float t, int s256, int boost) {
    int inv = 65536 / s256;
    int x0 = CX + (((HX - CX) * s256) >> 8), x1 = CX + (((HX + HW - CX) * s256) >> 8);
    int y0 = BASE + (((HY - BASE) * s256) >> 8);
    float f = fminf(1, (t - T_CLOSE) / (T_FULL - T_CLOSE)); // it rises like a liquid
    int surface = (int)(BASE + 4 - f * (BASE - HY + 6)), ripple = (int)(t * 90);
    for (int x = x0; x < x1; x++) {
        int sx = CX + (((x - CX) * inv) >> 8) - HX;
        if (sx < 0 || sx >= HW) continue;
        int top = f < 1 ? surface + wave[(x * 2 + ripple) & 63] : y0;
        for (int y = top > y0 ? top : y0; y <= BASE; y++) {
            int sy = BASE + (((y - BASE) * inv) >> 8) - HY;
            if (sy < 0 || sy >= HH || !hmap[sy][sx]) continue;
            int v = hmap[sy][sx] + boost;
            if (f < 1 && y < top + 3) v = 52;
            lv[y * W + x] = (uint8_t)(RED + (v > 63 ? 63 : v));
        }
    }
}

static void compose(void) {
    memcpy(buf, bg, sizeof buf);
    for (int i = 0; i < W * H; i += 4) {
        uint32_t four;
        memcpy(&four, lv + i, 4);
        if (!four) continue;
        for (int k = i; k < i + 4; k++)
            if (lv[k]) buf[k] = add16(buf[k], pal[lv[k]]);
    }
}

static void readouts(float t) {
    static const char *const icon[] = {".##...##.", "####.####", "#########", "#########",
                                       ".#######.", "..#####..", "...###...", "....#...."};
    uint16_t green = rgb(60, 255, 140), dim = rgb(20, 150, 80);
    int on = t >= R_BEAT;
    text(&fbig, "PULS", 36, 24, 1, dim);
    text(&fbig, on ? "101" : "---", 36 + 5 * fbig.w, 24, 1, green);
    uint16_t red = on && pulse(t) > 0.35f ? rgb(255, 40, 80) : rgb(110, 0, 30);
    for (int y = 0; y < 8; y++)
        for (int x = 0; x < 9; x++)
            if (icon[y][x] == '#') rect(36 + 9 * fbig.w + x * 3, 28 + y * 3, 3, 3, red);
    text(&fbig, "EKG", W - 36 - 3 * fbig.w, 24, 1, dim);

    const char *name = "bitcircus101";
    char typed[16];
    int n = (int)((t - T_FULL) / 0.07f);
    if (n <= 0) return;
    snprintf(typed, sizeof typed, "%.*s", n, name);
    text_shadow(&fbig, typed, (W - text_w(&fbig, name, 1)) / 2, 230, 1, rgb(235, 255, 245));
}

// Squeeze the picture towards its middle line, k256 of 256 of its height: a tube switching.
static void squeeze(int k256) {
    for (int off = 0; off < H / 2; off++) {
        int src = off * 256 / k256;
        uint16_t *up = buf + (H / 2 - 1 - off) * W, *down = buf + (H / 2 + off) * W;
        if (src >= H / 2) {
            memset(up, 0, W * sizeof *buf);
            memset(down, 0, W * sizeof *buf);
        } else if (src != off) {
            memcpy(up, buf + (H / 2 - 1 - src) * W, W * sizeof *buf);
            memcpy(down, buf + (H / 2 + src) * W, W * sizeof *buf);
        }
    }
}

// The line and the dot a switching tube leaves: half width w, brightness k 0..256.
static void afterline(int w, int k) {
    clear(0);
    rect(CX - w - 3, H / 2 - 4, 2 * w + 6, 8, scale16(rgb(20, 120, 70), k));
    rect(CX - w, H / 2 - 2, 2 * w, 4, scale16(rgb(225, 255, 235), k));
}

static void frame(float t, float dt) {
    (void)dt;
    if (t < 0.2f) {
        afterline(4 + (int)(fmaxf(0, t) / 0.2f * 146), 256);
        return;
    }
    if (t >= T_OFF + 0.4f) {
        float u = t - T_OFF - 0.4f;
        if (u < 0.3f) afterline(4 + (int)((1 - u / 0.3f) * (1 - u / 0.3f) * 146), 256);
        else afterline(4, (int)(256 * fmaxf(0, 1 - (u - 0.3f) / (DUR - T_OFF - 0.7f))));
        return;
    }

    memset(lv, 0, sizeof lv);
    float p = t >= T_FULL ? pulse(t) : 0;
    int s256 = 256 + (int)(p * 22);
    if (t > T_CLOSE) draw_fill(t, s256, (int)(p * 9));

    int ms = (int)(t * 1000), end = after(ms);
    int from = after(ms - (int)(PERSIST * 1000));
    if (t >= T_C && from > first_c) from = first_c; // the heart's sweep is burnt in
    for (int i = from; i < end; i++) {
        const Pt *q = &pt[i];
        int age = (ms - q->ms) / 20, v = age < NAGE ? decay[age] : 0;
        int x = q->x, y = q->y;
        if (i >= first_c) {
            int hold = q->heart ? (t >= T_FULL ? 44 + (int)(p * 18) : 44) : 30 + (int)(p * 16);
            if (v < hold) v = hold;
        }
        if (q->heart) {
            x = CX + (((x - CX) * s256) >> 8);
            y = BASE + (((y - BASE) * s256) >> 8);
        }
        stamp(x, y, v, q->heart ? RED : 0);
    }

    // the beam itself: a bright, wide dot
    if (t > 0.45f && t < T_FULL) {
        int x = end ? pt[end - 1].x : X0, y = end ? pt[end - 1].y : BASE;
        int base = end && pt[end - 1].heart ? RED : 0;
        for (int dy = -4; dy <= 4; dy++)
            for (int dx = -4; dx <= 4; dx++) {
                int v = head[dy + 4][dx + 4];
                uint8_t *q = lv + (y + dy) * W + x + dx;
                if (v > 2 && v > (*q & 63)) *q = (uint8_t)(base + v);
            }
    }

    compose();
    readouts(t);
    if (t < 0.55f) {
        float u = (t - 0.2f) / 0.35f;
        squeeze(6 + (int)(250 * u * u));
    } else if (t >= T_OFF) {
        float u = 1 - (t - T_OFF) / 0.4f;
        squeeze(4 + (int)(252 * u * u));
    }
}

const Scene scene_herz = {"herz", DUR, init, frame, NULL};
