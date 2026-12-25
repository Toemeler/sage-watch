#include "FlowCore.h"

#include <arm_neon.h>
#include <math.h>
#include <stdlib.h>
#include <string.h>

typedef float32x4_t f4;

static inline f4 lerp(f4 a, f4 b, f4 t) { return vfmaq_f32(a, vsubq_f32(b, a), t); }
static inline f4 all(float x) { return vdupq_n_f32(x); }
static inline f4 clamp(f4 x, f4 lo, f4 hi) { return vmaxq_f32(vminq_f32(x, hi), lo); }

static float clampf(float x, float lo, float hi) { return x < lo ? lo : (x > hi ? hi : x); }

static void *room(size_t bytes) {
    void *q = NULL;
    if (posix_memalign(&q, 64, bytes) != 0) abort();
    memset(q, 0, bytes);
    return q;
}

/// 4 x (1 - distance / radius), softly from 0 to 1, for places at `ex`, with ey^2 / r^2 = `eyy`
static inline f4 blob(f4 ex, f4 inverse, f4 eyy) {
    f4 d = vsqrtq_f32(vfmaq_f32(eyy, vmulq_f32(ex, ex), inverse));
    f4 s = clamp(vmulq_f32(vsubq_f32(all(1), d), all(0.66667f)), all(0), all(1));
    return vmulq_f32(vmulq_f32(s, s), vfmsq_f32(all(3), all(2), s));
}

// MARK: light

enum {
    W = 81, H = 98,       // cells of the flow
    DW = 162, DH = 197,   // places of the colour
    // One cell of margin on every side. A row has a few unused places at its end, so that four cells at once never
    // run into the next row. Cell 0 of each row lies at a multiple of 16 bytes.
    FIRST = 4, ROW = 88, CELLS = ROW * (H + 2),
    DROW = 168
};
const int flow_fluid_stride = DROW;

static const float narrow = 0.8214286f;

struct FlowFluid {
    float *ux, *uy, *vx, *vy, *bx, *by, *p, *p2, *c1, *c2;
    float *colour, *colour2;
};

FlowFluid *flow_fluid_make(void) {
    FlowFluid *f = room(sizeof *f);
    float **all[] = {&f->ux, &f->uy, &f->vx, &f->vy, &f->bx, &f->by, &f->p, &f->p2, &f->c1, &f->c2};
    for (int i = 0; i < 10; i++) *all[i] = room(CELLS * sizeof(float));
    f->colour = room(DROW * DH * 2 * sizeof(float));
    f->colour2 = room(DROW * DH * 2 * sizeof(float));
    return f;
}

void flow_fluid_free(FlowFluid *f) {
    float *all[] = {f->ux, f->uy, f->vx, f->vy, f->bx, f->by, f->p, f->p2, f->c1, f->c2, f->colour, f->colour2};
    for (int i = 0; i < 12; i++) free(all[i]);
    free(f);
}

const float *flow_fluid_colour(const FlowFluid *f) { return f->colour; }

static inline void swap(float **a, float **b) {
    float *q = *a;
    *a = *b;
    *b = q;
}

/// first cell of row y
static inline float *at(float *q, int y) { return q + (y + 1) * ROW + FIRST; }

/// copies the outer cells into the margin around them
static void edges(float *q) {
    for (int y = 0; y < H; y++) {
        float *r = at(q, y);
        r[-1] = r[0];
        r[W] = r[W - 1];
    }
    memcpy(at(q, -1) - 1, at(q, 0) - 1, (W + 2) * sizeof(float));
    memcpy(at(q, H) - 1, at(q, H - 1) - 1, (W + 2) * sizeof(float));
}

/// the flow bounces off the edge of the screen
static void wall(float *q) {
    for (int y = 0; y < H; y++) {
        float *r = at(q, y);
        r[0] = -r[1];
        r[W - 1] = -r[W - 2];
    }
    float *top = at(q, 0), *bottom = at(q, H - 1);
    for (int x = 1; x < W - 1; x++) {
        top[x] = -top[x + ROW];
        bottom[x] = -bottom[x - ROW];
    }
    top[0] = top[W - 1] = bottom[0] = bottom[W - 1] = 0;
}

static void walls(FlowFluid *f) {
    wall(f->ux);
    wall(f->uy);
}

/// the flow carries itself along
static void carry(FlowFluid *f, float dt, float fade) {
    const float *ux = at(f->ux, 0), *uy = at(f->uy, 0);
    const f4 step = all(dt), right = all(W - 1), low = all(H - 1), zero = all(0), weaker = all(fade);
    for (int y = 0; y < H; y++) {
        float *ox = at(f->vx, y), *oy = at(f->vy, y);
        f4 px = {0, 1, 2, 3};
        const f4 py = all((float)y);
        for (int x = 0; x < W; x += 4, px = vaddq_f32(px, all(4))) {
            const f4 fx = clamp(vfmsq_f32(px, step, vld1q_f32(ux + y * ROW + x)), zero, right);
            const f4 fy = clamp(vfmsq_f32(py, step, vld1q_f32(uy + y * ROW + x)), zero, low);
            const int32x4_t ix = vcvtq_s32_f32(fx), iy = vcvtq_s32_f32(fy);
            const f4 tx = vsubq_f32(fx, vcvtq_f32_s32(ix)), ty = vsubq_f32(fy, vcvtq_f32_s32(iy));
            int32_t j[4];
            vst1q_s32(j, vmlaq_n_s32(ix, iy, ROW));
#define CELL(n) \
            const f4 a##n = vcombine_f32(vld1_f32(ux + j[n]), vld1_f32(uy + j[n])); \
            const f4 b##n = vcombine_f32(vld1_f32(ux + j[n] + ROW), vld1_f32(uy + j[n] + ROW)); \
            const f4 c##n = vfmaq_laneq_f32(a##n, vsubq_f32(b##n, a##n), ty, n);
            CELL(0) CELL(1) CELL(2) CELL(3)
#undef CELL
            // left x, left y, left x, left y ... of two cells each
            const f4 l01 = vuzp1q_f32(c0, c1), r01 = vuzp2q_f32(c0, c1), l23 = vuzp1q_f32(c2, c3), r23 = vuzp2q_f32(c2, c3);
            const f4 q01 = lerp(l01, r01, vzip1q_f32(tx, tx)), q23 = lerp(l23, r23, vzip2q_f32(tx, tx));
            vst1q_f32(ox + x, vmulq_f32(vuzp1q_f32(q01, q23), weaker));
            vst1q_f32(oy + x, vmulq_f32(vuzp2q_f32(q01, q23), weaker));
        }
    }
}

/// small swirls stay alive
static void swirl(FlowFluid *f) {
    const f4 half = all(0.5f), boost = all(0.73f / 30), tiny = all(0.0001f);
    for (int y = 0; y < H; y++) {
        const float *ux = at(f->ux, y), *uy = at(f->uy, y);
        float *c1 = at(f->c1, y), *c2 = at(f->c2, y);
        for (int x = 0; x < W; x += 4) {
            const f4 a = vsubq_f32(vld1q_f32(uy + x + 1), vld1q_f32(uy + x - 1));
            const f4 b = vsubq_f32(vld1q_f32(ux + x + ROW), vld1q_f32(ux + x - ROW));
            const f4 c = vmulq_f32(half, vsubq_f32(a, b));
            vst1q_f32(c1 + x, c);
            vst1q_f32(c2 + x, vabsq_f32(c));
        }
    }
    edges(f->c2);
    for (int y = 0; y < H; y++) {
        float *ux = at(f->ux, y), *uy = at(f->uy, y);
        const float *c1 = at(f->c1, y), *c2 = at(f->c2, y);
        for (int x = 0; x < W; x += 4) {
            const f4 gx = vmulq_f32(half, vsubq_f32(vld1q_f32(c2 + x + 1), vld1q_f32(c2 + x - 1)));
            const f4 gy = vmulq_f32(half, vsubq_f32(vld1q_f32(c2 + x + ROW), vld1q_f32(c2 + x - ROW)));
            const f4 size = vaddq_f32(vsqrtq_f32(vfmaq_f32(vmulq_f32(gx, gx), gy, gy)), tiny);
            const f4 k = vdivq_f32(vmulq_f32(boost, vld1q_f32(c1 + x)), size);
            vst1q_f32(ux + x, vfmaq_f32(vld1q_f32(ux + x), k, gx));
            vst1q_f32(uy + x, vfmsq_f32(vld1q_f32(uy + x), k, gy));
        }
    }
}

/// neighbours of four cells added up
static inline f4 around(const float *q) {
    return vaddq_f32(vaddq_f32(vld1q_f32(q - 1), vld1q_f32(q + 1)), vaddq_f32(vld1q_f32(q - ROW), vld1q_f32(q + ROW)));
}

/// Thickness: solves (4 + alpha) u - neighbours = alpha b. Apple repeats a simple averaging 20 times, which leaves an
/// error below a millionth. The same answer comes out of 8 rounds when each one also looks at the round before
/// (Chebyshev's method); its error is below 1 / 25000 of what the thickness changes.
static void thicken(float **u, float **old, const float *b, float alpha) {
    enum { ROUNDS = 8 };
    const float beta = 1 / (4 + alpha), reach = 4 * beta;
    float omega = 1;
    for (int k = 0; k < ROUNDS; k++) {
        if (k == 1) omega = 1 / (1 - reach * reach / 2);
        if (k > 1) omega = 1 / (1 - reach * reach * omega / 4);
        edges(*u);
        const f4 alphas = all(alpha), betas = all(beta), omegas = all(omega);
        for (int y = 0; y < H; y++) {
            const float *q = at(*u, y), *s = b + (y + 1) * ROW + FIRST;
            float *o = at(*old, y);
            if (k == 0) {
                for (int x = 0; x < W; x += 4) vst1q_f32(o + x, vmulq_f32(vfmaq_f32(around(q + x), alphas, vld1q_f32(s + x)), betas));
            } else {
                for (int x = 0; x < W; x += 4) {
                    const f4 next = vmulq_f32(vfmaq_f32(around(q + x), alphas, vld1q_f32(s + x)), betas);
                    vst1q_f32(o + x, lerp(vld1q_f32(o + x), next, omegas));
                }
            }
        }
        swap(u, old);
    }
}

/// the blobs push
static void stir(FlowFluid *f, const FlowBlob *blobs, int count) {
    for (int k = 0; k < count; k++) {
        const FlowBlob b = blobs[k];
        const float r2 = 1 / (b.radius * b.radius);
        const f4 inverse = all(r2), qx = all(b.push_x), qy = all(b.push_y);
        for (int y = 0; y < H; y++) {
            const float ey = (y + 0.5f) / H - b.y;
            if (fabsf(ey) >= b.radius) continue;
            const f4 eyy = all(ey * ey * r2);
            float *ux = at(f->ux, y), *uy = at(f->uy, y);
            const f4 first = {0.5f, 1.5f, 2.5f, 3.5f};
            f4 ex = vmulq_f32(vsubq_f32(vmulq_f32(first, all(1.0f / W)), all(b.x)), all(narrow));
            const f4 step = all(4 * narrow / W);
            for (int x = 0; x < W; x += 4, ex = vaddq_f32(ex, step)) {
                const f4 m = blob(ex, inverse, eyy);
                vst1q_f32(ux + x, vfmaq_f32(vld1q_f32(ux + x), m, qx));
                vst1q_f32(uy + x, vfmaq_f32(vld1q_f32(uy + x), m, qy));
            }
        }
    }
}

/// Nothing piles up: pressure evens the flow out. These 20 rounds do not reach the end result, so what they leave over
/// belongs to the look: they stay exactly as they are.
static void even(FlowFluid *f) {
    const f4 half = all(0.5f), quarter = all(0.25f);
    for (int y = 0; y < H; y++) {
        const float *ux = at(f->ux, y), *uy = at(f->uy, y);
        float *c1 = at(f->c1, y);
        for (int x = 0; x < W; x += 4) {
            const f4 a = vsubq_f32(vld1q_f32(ux + x + 1), vld1q_f32(ux + x - 1));
            const f4 b = vsubq_f32(vld1q_f32(uy + x + ROW), vld1q_f32(uy + x - ROW));
            vst1q_f32(c1 + x, vmulq_f32(half, vaddq_f32(a, b)));
        }
    }
    for (int k = 0; k < 20; k++) {
        edges(f->p);
        for (int y = 0; y < H; y++) {
            const float *q = at(f->p, y), *c = at(f->c1, y);
            float *o = at(f->p2, y);
            for (int x = 0; x < W; x += 4) vst1q_f32(o + x, vmulq_f32(vsubq_f32(around(q + x), vld1q_f32(c + x)), quarter));
        }
        swap(&f->p, &f->p2);
    }
    // the outer cells copy their inner neighbours: columns first, then rows
    float top[W], bottom[W];
    memcpy(top, at(f->p, 1), sizeof top);
    memcpy(bottom, at(f->p, H - 2), sizeof bottom);
    for (int y = 0; y < H; y++) {
        float *r = at(f->p, y);
        r[0] = r[1];
        r[W - 1] = r[W - 2];
    }
    memcpy(at(f->p, 0), top, sizeof top);
    memcpy(at(f->p, H - 1), bottom, sizeof bottom);
    edges(f->p);
    for (int y = 0; y < H; y++) {
        float *ux = at(f->ux, y), *uy = at(f->uy, y);
        const float *p = at(f->p, y);
        for (int x = 0; x < W; x += 4) {
            vst1q_f32(ux + x, vfmsq_f32(vld1q_f32(ux + x), half, vsubq_f32(vld1q_f32(p + x + 1), vld1q_f32(p + x - 1))));
            vst1q_f32(uy + x, vfmsq_f32(vld1q_f32(uy + x), half, vsubq_f32(vld1q_f32(p + x + ROW), vld1q_f32(p + x - ROW))));
        }
    }
}

/// the flow carries the colour along, and the first blob adds new colour
static void tint(FlowFluid *f, float dt, FlowBlob source, float red, float blue) {
    const float radius = 0.425f, r2 = 1 / (radius * radius);
    const f4 fade = all(1 / (1 + 0.75f * dt)), inverse = all(r2), zero = all(0);
    const f4 right = all(DW - 1), low = all(DH - 1);
    const int32x4_t lastX = vdupq_n_s32(DW - 2), lastY = vdupq_n_s32(DH - 2);
    const f4 kx = all(dt * DW / W), ky = all(dt * DH / H);
    const f4 added = {red, blue, red, blue};
    const float *q = f->colour;
    float tu[W + 7] = {0}, tv[W + 7] = {0}, u[DW + 6], v[DW + 6];
    for (int y = 0; y < DH; y++) {
        // the flow between its cells: first between two rows, then twice as many places along the row
        const float gy = clampf((y + 0.5f) * ((float)H / DH) - 0.5f, 0, H - 1);
        const int jy = (int)gy;
        const f4 sy = all(gy - jy);
        const float *ax = at(f->ux, jy) - 1, *ay = at(f->uy, jy) - 1;
        for (int x = 0; x < W + 2; x += 4) {
            vst1q_f32(tu + x, lerp(vld1q_f32(ax + x), vld1q_f32(ax + x + ROW), sy));
            vst1q_f32(tv + x, lerp(vld1q_f32(ay + x), vld1q_f32(ay + x + ROW), sy));
        }
        for (int x = 0; x < W; x += 4) {
            const f4 a = vmulq_f32(vld1q_f32(tu + x + 1), all(0.75f)), b = vmulq_f32(vld1q_f32(tv + x + 1), all(0.75f));
            const f4 al = vfmaq_f32(a, vld1q_f32(tu + x), all(0.25f)), ar = vfmaq_f32(a, vld1q_f32(tu + x + 2), all(0.25f));
            const f4 bl = vfmaq_f32(b, vld1q_f32(tv + x), all(0.25f)), br = vfmaq_f32(b, vld1q_f32(tv + x + 2), all(0.25f));
            vst1q_f32(u + 2 * x, vzip1q_f32(al, ar));
            vst1q_f32(v + 2 * x, vzip1q_f32(bl, br));
            if (2 * x + 4 < DW) {
                vst1q_f32(u + 2 * x + 4, vzip2q_f32(al, ar));
                vst1q_f32(v + 2 * x + 4, vzip2q_f32(bl, br));
            }
        }
        const float ey = (y + 0.5f) / DH - source.y;
        const int lit = fabsf(ey) < radius;
        const f4 eyy = all(ey * ey * r2), py = all((float)y);
        const f4 first = {0.5f, 1.5f, 2.5f, 3.5f};
        f4 px = {0, 1, 2, 3};
        f4 ex = vmulq_f32(vsubq_f32(vmulq_f32(first, all(1.0f / DW)), all(source.x)), all(narrow));
        const f4 step = all(4 * narrow / DW);
        float *o = f->colour2 + 2 * y * DROW;
        for (int x = 0; x < DW; x += 4, px = vaddq_f32(px, all(4)), ex = vaddq_f32(ex, step)) {
            const f4 fx = clamp(vfmsq_f32(px, kx, vld1q_f32(u + x)), zero, right);
            const f4 fy = clamp(vfmsq_f32(py, ky, vld1q_f32(v + x)), zero, low);
            const int32x4_t ix = vminq_s32(vcvtq_s32_f32(fx), lastX), iy = vminq_s32(vcvtq_s32_f32(fy), lastY);
            const f4 tx = vsubq_f32(fx, vcvtq_f32_s32(ix)), ty = vsubq_f32(fy, vcvtq_f32_s32(iy));
            int32_t j[4];
            vst1q_s32(j, vshlq_n_s32(vmlaq_n_s32(ix, iy, DROW), 1));
#define PLACE(n) \
            const f4 a##n = vld1q_f32(q + j[n]); \
            const f4 c##n = vfmaq_laneq_f32(a##n, vsubq_f32(vld1q_f32(q + j[n] + 2 * DROW), a##n), ty, n);
            PLACE(0) PLACE(1) PLACE(2) PLACE(3)
#undef PLACE
            const f4 l01 = vcombine_f32(vget_low_f32(c0), vget_low_f32(c1)), r01 = vcombine_f32(vget_high_f32(c0), vget_high_f32(c1));
            const f4 l23 = vcombine_f32(vget_low_f32(c2), vget_low_f32(c3)), r23 = vcombine_f32(vget_high_f32(c2), vget_high_f32(c3));
            f4 s01 = vmulq_f32(lerp(l01, r01, vzip1q_f32(tx, tx)), fade), s23 = vmulq_f32(lerp(l23, r23, vzip2q_f32(tx, tx)), fade);
            if (lit) {
                const f4 m = blob(ex, inverse, eyy);
                s01 = vfmaq_f32(s01, vzip1q_f32(m, m), added);
                s23 = vfmaq_f32(s23, vzip2q_f32(m, m), added);
            }
            vst1q_f32(o + 2 * x, s01);
            vst1q_f32(o + 2 * x + 4, s23);
        }
    }
    swap(&f->colour, &f->colour2);
}

void flow_fluid_step(FlowFluid *f, float dt, const FlowBlob *blobs, int count, float red, float blue) {
    edges(f->ux);
    edges(f->uy);
    carry(f, dt, 1 / (1 + 0.38f * dt));
    swap(&f->ux, &f->vx);
    swap(&f->uy, &f->vy);
    walls(f);

    edges(f->ux);
    edges(f->uy);
    swirl(f);
    walls(f);

    memcpy(f->bx, f->ux, CELLS * sizeof(float));
    memcpy(f->by, f->uy, CELLS * sizeof(float));
    const float alpha = 1 / (6.9f * dt);
    thicken(&f->ux, &f->vx, f->bx, alpha);
    thicken(&f->uy, &f->vy, f->by, alpha);
    walls(f);

    stir(f, blobs, count);
    walls(f);

    edges(f->ux);
    edges(f->uy);
    even(f);
    walls(f);
    edges(f->ux);
    edges(f->uy);

    tint(f, dt, blobs[0], red, blue);
}

// MARK: picture

enum {
    PW = 2 * DW, PH = 2 * DH,
    SHADES = 512,
    MOST = 16,            // samples of one pixel
    SCALE = 64            // colours seen through the glass are whole numbers, 64 steps per step of the screen
};

typedef struct { uint16_t cell; int16_t tx, ty; uint16_t unused; } Look;             // where a pixel looks
typedef struct { uint16_t cell; int16_t tx, ty, cover, rim; } Sample;
typedef struct { int32_t pixel; int32_t count; } Run;                                 // pixels side by side
typedef struct { int32_t pixel; int16_t samples; int16_t open; } Edge;                // `open`: what the glass leaves free

struct FlowPainter {
    uint32_t pixels[SHADES];
    int16_t glass[SHADES][4];
    int black;                          // all pixels are the same
    int16_t *through;                   // DW x DH x 4
    // where every column and row looks, and how strongly the colour fringe moves it
    int32_t column[PW];                 // place * 2
    float columnPart[PW], columnPlace[PW], columnBend[PW];
    Run *runs;
    Look *looks;
    Edge *edgePixels;
    Sample *samples;
    int runCount, lookCount, edgeCount, sampleCount;
    int runSpace, lookSpace, edgeSpace, sampleSpace;
    int next;                           // the pixel that would continue the last run
    int32_t from[DH], to[DH];           // the part of each row of `through` the glass looks at
};

FlowPainter *flow_painter_make(void) {
    FlowPainter *p = room(sizeof *p);
    p->through = room(DW * DH * 4 * sizeof(int16_t));
    for (int x = 0; x < PW; x++) {
        const float q = (x + 4.5f) / (PW + 8), s = q * DW - 0.5f, held = clampf(s, 0, DW - 1);
        const int i = held < DW - 2 ? (int)held : DW - 2;
        p->column[x] = 2 * i;
        p->columnPart[x] = held - i;
        p->columnPlace[x] = s;
        p->columnBend[x] = 5 * sqrtf(fmaxf(0, 1 - fabsf(2 * q - 1))) * DW;
    }
    return p;
}

void flow_painter_free(FlowPainter *p) {
    free(p->through);
    free(p->runs);
    free(p->looks);
    free(p->edgePixels);
    free(p->samples);
    free(p);
}

void flow_painter_colours(FlowPainter *p, const uint32_t *pixels, const float *glass) {
    memcpy(p->pixels, pixels, sizeof p->pixels);
    p->black = 1;
    for (int i = 0; i < SHADES; i++) {
        if (pixels[i] != pixels[0]) p->black = 0;
        // four of these added up are the average of four pixels in steps of 1 / SCALE
        for (int k = 0; k < 3; k++) p->glass[i][k] = (int16_t)lrintf(glass[4 * i + k] * (SCALE / 4));
        p->glass[i][3] = 255 * (SCALE / 4);
    }
}

static int16_t part(float x) { return (int16_t)clampf(x * 32768 + 0.5f, 0, 32767); }

typedef struct { float x, y, cover, rim; } Raw;

static void begin(FlowPainter *p) {
    p->runCount = p->lookCount = p->edgeCount = p->sampleCount = 0;
    p->next = -1;
    for (int r = 0; r < DH; r++) { p->from[r] = DW; p->to[r] = 0; }
}

static void *grown(void *q, int used, int *space, size_t size) {
    if (used < *space) return q;
    *space = used + used / 2 + 4096;
    q = realloc(q, (size_t)*space * size);
    if (!q) abort();
    return q;
}

/// adds one pixel of glass; pixels come in reading order
static inline void add(FlowPainter *p, int pixel, int count, const Raw *raw) {
    const int plain = count == 1 && raw->cover >= 0.999f && raw->rim <= 0;
    float covered = 0;
    p->samples = grown(p->samples, p->sampleCount + count, &p->sampleSpace, sizeof(Sample));
    for (int k = 0; k < count; k++) {
        const float fx = clampf(raw[k].x, 0, DW - 1), fy = clampf(raw[k].y, 0, DH - 1);
        const int ix = (int)fx < DW - 2 ? (int)fx : DW - 2, iy = (int)fy < DH - 2 ? (int)fy : DH - 2;
        for (int r = iy; r < iy + 2; r++) {
            if (ix < p->from[r]) p->from[r] = ix;
            if (ix + 2 > p->to[r]) p->to[r] = ix + 2;
        }
        const uint16_t cell = (uint16_t)(iy * DW + ix);
        if (plain) {
            p->looks = grown(p->looks, p->lookCount, &p->lookSpace, sizeof(Look));
            p->looks[p->lookCount++] = (Look){cell, part(fx - ix), part(fy - iy), 0};
        } else {
            p->samples[p->sampleCount++] = (Sample){cell, part(fx - ix), part(fy - iy), part(raw[k].cover), part(raw[k].rim)};
            covered += raw[k].cover;
        }
    }
    if (!plain) {
        p->edgePixels = grown(p->edgePixels, p->edgeCount, &p->edgeSpace, sizeof(Edge));
        p->edgePixels[p->edgeCount++] = (Edge){pixel, (int16_t)count, covered < 0.999f ? part(1 - covered) : 0};
    } else if (pixel == p->next) {
        p->runs[p->runCount - 1].count++;
        p->next++;
    } else {
        p->runs = grown(p->runs, p->runCount, &p->runSpace, sizeof(Run));
        p->runs[p->runCount++] = (Run){pixel, 1};
        p->next = pixel + 1;
    }
}

void flow_painter_glass(FlowPainter *p, int pixels, const int32_t *index, const int32_t *first,
                        const float *x, const float *y, const float *cover, const float *rim) {
    begin(p);
    for (int n = 0; n < pixels; n++) {
        Raw raw[MOST];
        int count = 0;
        for (int k = first[n]; k < first[n + 1] && count < MOST; k++) raw[count++] = (Raw){x[k], y[k], cover[k], rim[k]};
        add(p, index[n], count, raw);
    }
}

/// which of the 512 shades every pixel of one row shows
static void shades(const FlowPainter *p, const float *q, int y, uint16_t *out) {
    const float at = (y + 4.5f) / (PH + 8), place = at * DH - 0.5f, held = clampf(place, 0, DH - 1);
    const int iy = held < DH - 2 ? (int)held : DH - 2;
    const float *upper = q + 2 * iy * DROW, *lower = upper + 2 * DROW;
    float row[2 * DROW];
    for (int x = 0; x < 2 * DW; x += 4) vst1q_f32(row + x, lerp(vld1q_f32(upper + x), vld1q_f32(lower + x), all(held - iy)));

    const f4 bendY = all(-5 * sqrtf(fmaxf(0, 1 - fabsf(2 * at - 1))) * DH), placeY = all(place);
    const f4 zero = all(0), one = all(1), right = all(DW - 1), low = all(DH - 1), steps = all(SHADES - 1), half = all(0.5f);
    const int32x4_t lastX = vdupq_n_s32(DW - 2), lastY = vdupq_n_s32(DH - 2);
    for (int x = 0; x < PW; x += 4) {
        const f4 c0 = vld1q_f32(row + p->column[x]), c1 = vld1q_f32(row + p->column[x + 1]);
        const f4 c2 = vld1q_f32(row + p->column[x + 2]), c3 = vld1q_f32(row + p->column[x + 3]);
        // red left, red right, red left, red right ... and the same for blue
        const f4 r01 = vuzp1q_f32(c0, c1), r23 = vuzp1q_f32(c2, c3), b01 = vuzp2q_f32(c0, c1), b23 = vuzp2q_f32(c2, c3);
        const f4 part = vld1q_f32(p->columnPart + x);
        const f4 r = lerp(vuzp1q_f32(r01, r23), vuzp2q_f32(r01, r23), part), b = lerp(vuzp1q_f32(b01, b23), vuzp2q_f32(b01, b23), part);
        // the soft colour fringe: red is read again a little further on; not in full light
        const f4 k = clamp(vfmsq_f32(one, all(0.6001f), vaddq_f32(r, b)), zero, one);
        const f4 h = vmulq_f32(vmulq_f32(vsubq_f32(r, b), half), k);
        const f4 mx = vmulq_f32(vld1q_f32(p->columnBend + x), h), my = vmulq_f32(bendY, h);
        f4 v = r;
        if (vmaxvq_f32(vmaxq_f32(vabsq_f32(mx), vabsq_f32(my))) > 1.0f / 512) {
            const f4 fx = clamp(vaddq_f32(vld1q_f32(p->columnPlace + x), mx), zero, right), fy = clamp(vaddq_f32(placeY, my), zero, low);
            const int32x4_t ix = vminq_s32(vcvtq_s32_f32(fx), lastX), jy = vminq_s32(vcvtq_s32_f32(fy), lastY);
            const f4 tx = vsubq_f32(fx, vcvtq_f32_s32(ix)), ty = vsubq_f32(fy, vcvtq_f32_s32(jy));
            int32_t j[4];
            vst1q_s32(j, vshlq_n_s32(vmlaq_n_s32(ix, jy, DROW), 1));
#define PLACE(n) \
            const f4 u##n = vld1q_f32(q + j[n]); \
            const f4 s##n = vfmaq_laneq_f32(u##n, vsubq_f32(vld1q_f32(q + j[n] + 2 * DROW), u##n), ty, n);
            PLACE(0) PLACE(1) PLACE(2) PLACE(3)
#undef PLACE
            const f4 s01 = vuzp1q_f32(s0, s1), s23 = vuzp1q_f32(s2, s3);
            v = lerp(vuzp1q_f32(s01, s23), vuzp2q_f32(s01, s23), tx);
        }
        const uint32x4_t shade = vcvtq_u32_f32(vfmaq_f32(half, clamp(v, zero, one), steps));
        vst1_u16(out + x, vmovn_u32(shade));
    }
}

void flow_painter_background(FlowPainter *p, const float *colour, uint32_t *out) {
    uint16_t up[PW], down[PW];
    for (int y = 0; y < DH; y++) {
        const int from = p->from[y], to = p->to[y];
        uint32_t *o = out + 2 * y * PW;
        if (p->black) {
            for (int x = 0; x < 2 * PW; x++) o[x] = p->pixels[0];
            if (from >= to) continue;
        }
        shades(p, colour, 2 * y, up);
        shades(p, colour, 2 * y + 1, down);
        if (!p->black) {
            for (int x = 0; x < PW; x++) o[x] = p->pixels[up[x]];
            for (int x = 0; x < PW; x++) o[PW + x] = p->pixels[down[x]];
        }
        int16_t *t = p->through + 4 * y * DW;
        for (int x = from; x < to; x++) {
            const int16x4_t a = vadd_s16(vld1_s16(p->glass[up[2 * x]]), vld1_s16(p->glass[up[2 * x + 1]]));
            const int16x4_t b = vadd_s16(vld1_s16(p->glass[down[2 * x]]), vld1_s16(p->glass[down[2 * x + 1]]));
            vst1_s16(t + 4 * x, vadd_s16(a, b));
        }
    }
}

/// what the glass sees between four places; `w` holds the parts to the right (lane 1) and down (lane 2)
static inline int16x4_t seen(const int16_t *t, int16x4_t w) {
    const int16x8_t a = vld1q_s16(t), b = vld1q_s16(t + 4 * DW);
    const int16x8_t v = vaddq_s16(a, vqrdmulhq_lane_s16(vsubq_s16(b, a), w, 2));
    const int16x4_t l = vget_low_s16(v), r = vget_high_s16(v);
    return vadd_s16(l, vqrdmulh_lane_s16(vsub_s16(r, l), w, 1));
}

void flow_painter_digits(const FlowPainter *p, uint32_t *out) {
    const int16_t *through = p->through;
    const Look *look = p->looks;
    for (int n = 0; n < p->runCount; n++) {
        uint32_t *o = out + p->runs[n].pixel;
        int left = p->runs[n].count;
        for (; left >= 2; left -= 2, look += 2, o += 2) {
            const int16x4_t a = seen(through + 4 * look[0].cell, vld1_s16((const int16_t *)&look[0]));
            const int16x4_t b = seen(through + 4 * look[1].cell, vld1_s16((const int16_t *)&look[1]));
            vst1_u8((uint8_t *)o, vqrshrun_n_s16(vcombine_s16(a, b), 6));
        }
        if (left) {
            const int16x4_t a = seen(through + 4 * look->cell, vld1_s16((const int16_t *)look));
            vst1_lane_u32(o, vreinterpret_u32_u8(vqrshrun_n_s16(vcombine_s16(a, a), 6)), 0);
            look++;
        }
    }
    const int16x4_t white = vdup_n_s16(255 * SCALE), zero = vdup_n_s16(0);
    const Sample *s = p->samples;
    for (int n = 0; n < p->edgeCount; n++) {
        const Edge e = p->edgePixels[n];
        int32x4_t sum = vdupq_n_s32(0);
        for (int k = 0; k < e.samples; k++, s++) {
            const int16x4_t w = vld1_s16((const int16_t *)s);
            int16x4_t c = vmax_s16(vmin_s16(seen(through + 4 * s->cell, w), white), zero);
            c = vadd_s16(c, vqrdmulh_n_s16(vsub_s16(white, c), s->rim));
            sum = vmlal_lane_s16(sum, c, w, 3);
        }
        if (e.open) {
            const uint8x8_t under = vreinterpret_u8_u32(vdup_n_u32(out[e.pixel]));
            sum = vmlal_n_s16(sum, vget_low_s16(vreinterpretq_s16_u16(vshll_n_u8(under, 6))), e.open);
        }
        const int16x4_t c = vqrshrn_n_s32(sum, 15);
        vst1_lane_u32(out + e.pixel, vreinterpret_u32_u8(vqrshrun_n_s16(vcombine_s16(c, c), 6)), 0);
    }
}
