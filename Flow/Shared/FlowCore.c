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
    // The background in half and in quarter size: four numbers per place (blue, green, red, unused), 32 steps per
    // step of the screen. Two places of margin on every side.
    W1 = PW / 2, H1 = PH / 2, W2 = W1 / 2, H2 = H1 / 2,
    EDGE = 2, ROW1 = W1 + 2 * EDGE,
    FINE = 5, WHITE = 255 << FINE
};

/// where a pixel looks: in the half size, and in the full size (near the edge of the glass) or the quarter size (inside)
typedef struct { int32_t half, other; int16_t hx, hy, ox, oy; } Look;

/// pixels of the glass, in reading order; always a multiple of 8, the last one repeated
typedef struct {
    int count, space;
    Look *look;
    int32_t *pixel;
    int16_t *mix, *cover, *rim;         // how much of the half size, how much glass, how bright the rim: 0...32767
} Glass;

struct FlowPainter {
    uint32_t pixels[SHADES];
    // where every column looks, and how strongly the colour fringe moves it
    int32_t column[PW];                 // place * 2
    float columnPart[PW], columnPlace[PW], columnBend[PW];
    uint32_t *full;                     // the background in full light while the screen shows something darker
    const uint32_t *seen;               // what the glass looks at: `full` or the finished background itself
    int16_t *rough, *one, *two;
    float *shape;                       // digits in another size: distance, edge direction x, y
    Glass sharp, soft;
    uint32_t *done;
    int doneSpace;
};

FlowPainter *flow_painter_make(void) {
    FlowPainter *p = room(sizeof *p);
    const size_t level = (size_t)ROW1 * (H1 + 2 * EDGE) * 4 * sizeof(int16_t);
    p->rough = room(level);
    p->one = room(level);
    p->two = room(level);
    p->full = room(PW * PH * sizeof(uint32_t));
    p->seen = p->full;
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

static void drop(Glass *g) {
    free(g->look);
    free(g->pixel);
    free(g->mix);
    free(g->cover);
    free(g->rim);
}

void flow_painter_free(FlowPainter *p) {
    free(p->full);
    free(p->rough);
    free(p->one);
    free(p->two);
    free(p->shape);
    free(p->done);
    drop(&p->sharp);
    drop(&p->soft);
    free(p);
}

void flow_painter_colours(FlowPainter *p, const uint32_t *pixels) { memcpy(p->pixels, pixels, sizeof p->pixels); }

// MARK: where the glass looks

static void *longer(void *q, size_t bytes) {
    q = realloc(q, bytes);
    if (!q) abort();
    return q;
}

/// room for `more` pixels
static void grow(Glass *g, int more) {
    if (g->count + more <= g->space) return;
    g->space = 2 * g->count + more + 8192;
    const size_t n = (size_t)g->space;
    g->look = longer(g->look, n * sizeof(Look));
    g->pixel = longer(g->pixel, n * sizeof(int32_t));
    g->mix = longer(g->mix, n * sizeof(int16_t));
    g->cover = longer(g->cover, n * sizeof(int16_t));
    g->rim = longer(g->rim, n * sizeof(int16_t));
}

/// the number of pixels becomes a multiple of 8
static void fillUp(Glass *g) {
    if (g->count == 0) return;
    grow(g, 8);
    for (const int last = g->count - 1; g->count % 8; g->count++) {
        g->look[g->count] = g->look[last];
        g->pixel[g->count] = g->pixel[last];
        g->mix[g->count] = g->mix[last];
        g->cover[g->count] = g->cover[last];
        g->rim[g->count] = g->rim[last];
    }
}

/// places in a picture of w x h: which cell (in steps of `unit`), and which part of the way to the next one
static inline void cells(f4 x, f4 y, int w, int h, int row, int unit, int32_t *cell, int32_t *tx, int32_t *ty) {
    const f4 fx = clamp(x, all(0), all(w - 1)), fy = clamp(y, all(0), all(h - 1)), one = all(32768);
    const int32x4_t ix = vminq_s32(vcvtq_s32_f32(fx), vdupq_n_s32(w - 2)), iy = vminq_s32(vcvtq_s32_f32(fy), vdupq_n_s32(h - 2));
    const int32x4_t most = vdupq_n_s32(32767);
    vst1q_s32(cell, vmulq_n_s32(vmlaq_n_s32(ix, iy, row), unit));
    vst1q_s32(tx, vminq_s32(vcvtnq_s32_f32(vmulq_f32(vsubq_f32(fx, vcvtq_f32_s32(ix)), one)), most));
    vst1q_s32(ty, vminq_s32(vcvtnq_s32_f32(vmulq_f32(vsubq_f32(fy, vcvtq_f32_s32(iy)), one)), most));
}

/// 1...4 only
static inline f4 log2of(f4 x) {
    const uint32x4_t big = vcgeq_f32(x, all(2));
    x = vbslq_f32(big, vmulq_f32(x, all(0.5f)), x);
    const f4 s = vdivq_f32(vsubq_f32(x, all(1)), vaddq_f32(x, all(1))), q = vmulq_f32(s, s);
    f4 v = vfmaq_f32(all(1.0f / 7), q, all(1.0f / 9));
    v = vfmaq_f32(all(1.0f / 5), q, v);
    v = vfmaq_f32(all(1.0f / 3), q, v);
    v = vfmaq_f32(all(1), q, v);
    return vaddq_f32(vmulq_f32(vmulq_f32(s, all(2.8853901f)), v), vreinterpretq_f32_u32(vandq_u32(big, vreinterpretq_u32_f32(all(1)))));
}

static inline f4 unit(f4 x) { return clamp(x, all(0), all(1)); }

/// The same digits in another size: each row around its own middle, and in the light mode all of them around one corner.
static void resize(FlowPainter *p, const float *d, const float *nx, const float *ny, const FlowDigits *q) {
    float *od = p->shape, *ox = od + PW * PH, *oy = ox + PW * PH;
    const f4 first = {0.5f, 1.5f, 2.5f, 3.5f}, cx = all(PW / 2.0f), little = all(q->small);
    // how far from the glass the distance is needed: for its dark edge farther than for the glass itself
    const f4 reach = all(q->small < 1 ? 98 : 1.6f);
    for (int y = 0; y < PH; y++) {
        const float at = (y + 0.5f - q->to_y) / q->small + q->from_y;
        const int upper = q->single || at < PH / 2;
        const float size = upper ? q->upper : q->lower, middle = q->single ? PH / 2.0f : upper ? q->upper_middle : q->lower_middle;
        const f4 s = all(size);
        const float fy = (at - middle) / size + middle - 0.5f;
        const int iy = (int)floorf(fy);
        for (int x = 0; x < PW; x += 4) vst1q_f32(od + y * PW + x, all(99));
        if (iy < 0 || iy >= PH - 1) continue;
        const f4 ty = all(fy - iy);
        for (int x = 0; x < PW; x += 4) {
            const f4 there = vaddq_f32(vdivq_f32(vsubq_f32(vaddq_f32(all(x), first), all(q->to_x)), little), all(q->from_x));
            const f4 fx = vsubq_f32(vaddq_f32(vdivq_f32(vsubq_f32(there, cx), s), cx), all(0.5f));
            const f4 down = vrndmq_f32(fx), tx = vsubq_f32(fx, down);
            const int32x4_t wanted = vcvtq_s32_f32(down), ix = vmaxq_s32(vminq_s32(wanted, vdupq_n_s32(PW - 2)), vdupq_n_s32(0));
            int32_t j[4];
            vst1q_s32(j, vaddq_s32(ix, vdupq_n_s32(iy * PW)));
#define FOUR(q, v) f4 v; { \
            const f4 u01 = vcombine_f32(vld1_f32(q + j[0]), vld1_f32(q + j[1])), u23 = vcombine_f32(vld1_f32(q + j[2]), vld1_f32(q + j[3])); \
            const f4 l01 = vcombine_f32(vld1_f32(q + j[0] + PW), vld1_f32(q + j[1] + PW)), l23 = vcombine_f32(vld1_f32(q + j[2] + PW), vld1_f32(q + j[3] + PW)); \
            const f4 a = lerp(u01, l01, ty), b = lerp(u23, l23, ty); \
            v = lerp(vuzp1q_f32(a, b), vuzp2q_f32(a, b), tx); }
            FOUR(d, dist)
            dist = vmulq_f32(vmulq_f32(dist, s), little);
            const uint32x4_t near = vandq_u32(vcleq_f32(dist, reach), vceqq_s32(ix, wanted));
            if (vmaxvq_u32(near) == 0) continue;
            FOUR(nx, u)
            FOUR(ny, v)
#undef FOUR
            const f4 l = vmaxq_f32(vsqrtq_f32(vfmaq_f32(vmulq_f32(u, u), v, v)), all(1e-9f));
            const int o = y * PW + x;
            vst1q_f32(od + o, vbslq_f32(near, dist, all(99)));
            vst1q_f32(ox + o, vdivq_f32(u, l));
            vst1q_f32(oy + o, vdivq_f32(v, l));
        }
    }
}

void flow_painter_glass(FlowPainter *p, const float *d, const float *nx, const float *ny, FlowDigits s) {
    if (s.upper != 1 || s.lower != 1 || s.small != 1) {
        if (!p->shape) p->shape = room(3 * PW * PH * sizeof(float));
        resize(p, d, nx, ny, &s);
        d = p->shape;
        nx = d + PW * PH;
        ny = nx + PW * PH;
    }
    p->sharp.count = p->soft.count = 0;
    const f4 first = {0, 1, 2, 3};
    for (int y = 0; y < PH; y++) {
        const float *r = d + y * PW, *a = d + (y & ~1) * PW, *b = a + PW;
        for (int x = 0; x < PW; x += 4) {
            const f4 e = vld1q_f32(r + x);
            const uint32x4_t near = vcleq_f32(e, all(0.8f));
            if (vmaxvq_u32(near) == 0) continue;
            // how much the distance changes inside each block of 2 x 2 pixels
            const f4 across = vabsq_f32(vsubq_f32(vtrn2q_f32(e, e), vtrn1q_f32(e, e)));
            const f4 down = vabsq_f32(vsubq_f32(vld1q_f32(b + x), vld1q_f32(a + x)));
            const f4 soft = vmaxq_f32(vaddq_f32(across, down), all(1e-4f));
            const f4 cover = unit(vsubq_f32(all(0.5f), vdivq_f32(e, soft)));
            const uint32x4_t in = vandq_u32(near, vcgtq_f32(cover, all(0)));
            if (vmaxvq_u32(in) == 0) continue;
            const f4 u = vld1q_f32(nx + y * PW + x), v = vld1q_f32(ny + y * PW + x);
            const f4 t = unit(vmulq_f32(e, all(-1 / s.depth)));
            const f4 shift = vmulq_f32(all(-s.lens), vsubq_f32(all(1), vsqrtq_f32(vmulq_f32(t, vsubq_f32(all(2), t)))));
            // the farther the lens reaches, the sharper the picture
            const f4 place = vaddq_f32(shift, e);
            const f4 wide = unit(vmulq_f32(vsubq_f32(all(100), place), all(1.0f / 180))), deep = unit(vmulq_f32(vaddq_f32(place, all(80)), all(1.0f / 89)));
            const f4 radius = vfmaq_f32(all(2), all(1.5f), vsubq_f32(deep, wide));
            const f4 level = log2of(vbslq_f32(vcltq_f32(radius, all(2)), vfmaq_f32(all(1), radius, all(0.5f)), radius));
            const float side = 1 / (1 - s.spread);
            const f4 lit = vaddq_f32(unit(vmulq_f32(vsubq_f32(vnegq_f32(v), all(s.spread)), all(side))), unit(vmulq_f32(vsubq_f32(v, all(s.spread)), all(side))));
            f4 rim = unit(vmulq_f32(unit(vaddq_f32(vdivq_f32(vaddq_f32(e, all(s.rim)), soft), all(0.5f))), lit));
            if (s.haze > 0) rim = lerp(rim, all(1), all(s.haze));
            const f4 px = vfmaq_f32(vaddq_f32(all(x), first), vmulq_f32(all(2), shift), u), py = vfmaq_f32(all(y), vmulq_f32(all(2), shift), v);

            const uint32x4_t blurred = vcgeq_f32(level, all(1));
            int32_t h[4], hx[4], hy[4], f[4], fx[4], fy[4], q[4], qx[4], qy[4], mix[4], covers[4], rims[4];
            uint32_t inside[4], inner[4];
            const f4 half = all(0.5f), quarter = all(0.25f), scale = all(32767);
            const f4 cx = vaddq_f32(px, half), cy = vaddq_f32(py, half);
            cells(vsubq_f32(vmulq_f32(cx, half), half), vsubq_f32(vmulq_f32(cy, half), half), W1, H1, ROW1, 4, h, hx, hy);
            cells(px, py, PW, PH, PW, 1, f, fx, fy);
            cells(vsubq_f32(vmulq_f32(cx, quarter), half), vsubq_f32(vmulq_f32(cy, quarter), half), W2, H2, ROW1, 4, q, qx, qy);
            // sharp: level 0...1 from the full to the half size. blurred: 1...2 from the half to the quarter size
            vst1q_s32(mix, vcvtnq_s32_f32(vmulq_f32(unit(vbslq_f32(blurred, vsubq_f32(all(2), level), level)), scale)));
            vst1q_s32(covers, vcvtnq_s32_f32(vmulq_f32(cover, scale)));
            vst1q_s32(rims, vcvtnq_s32_f32(vmulq_f32(rim, scale)));
            vst1q_u32(inside, in);
            vst1q_u32(inner, blurred);
            for (int k = 0; k < 4; k++) {
                if (!inside[k]) continue;
                Glass *g = inner[k] ? &p->soft : &p->sharp;
                grow(g, 1);
                const int n = g->count++;
                g->pixel[n] = y * PW + x + k;
                g->look[n] = inner[k] ? (Look){h[k], q[k], (int16_t)hx[k], (int16_t)hy[k], (int16_t)qx[k], (int16_t)qy[k]}
                                      : (Look){h[k], f[k], (int16_t)hx[k], (int16_t)hy[k], (int16_t)fx[k], (int16_t)fy[k]};
                g->mix[n] = (int16_t)mix[k];
                g->cover[n] = (int16_t)covers[k];
                g->rim[n] = (int16_t)rims[k];
            }
        }
    }
    fillUp(&p->sharp);
    fillUp(&p->soft);
}

// MARK: background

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

/// `part` of the light, 0...1
static void darken(const uint32_t *q, float part, uint32_t *o, int count) {
    const uint8x16_t black = vreinterpretq_u8_u32(vdupq_n_u32(0xFF000000));
    const uint8x8_t k = vdup_n_u8((uint8_t)clampf(part * 256 + 0.5f, 0, 255));
    for (int x = 0; x < count; x += 4) {
        const uint8x16_t c = vld1q_u8((const uint8_t *)(q + x));
        const uint8x16_t v = vcombine_u8(vrshrn_n_u16(vmull_u8(vget_low_u8(c), k), 8), vrshrn_n_u16(vmull_u8(vget_high_u8(c), k), 8));
        vst1q_u8((uint8_t *)(o + x), vorrq_u8(v, black));
    }
}

void flow_painter_background(FlowPainter *p, const float *colour, float part, uint32_t *out) {
    uint32_t *full = part < 1 ? p->full : out;
    p->seen = full;
    uint16_t shade[PW];
    for (int y = 0; y < PH; y++) {
        uint32_t *o = full + y * PW;
        shades(p, colour, y, shade);
        for (int x = 0; x < PW; x++) o[x] = p->pixels[shade[x]];
        if (part <= 0) {
            for (int x = 0; x < PW; x += 4) vst1q_u32(out + y * PW + x, vdupq_n_u32(0xFF000000));
        } else if (part < 1) {
            darken(o, part, out + y * PW, PW);
        }
    }
}

const uint32_t *flow_painter_seen(const FlowPainter *p) { return p->seen; }

// MARK: the background as the glass sees it, softer and softer

static inline int16_t *place(int16_t *q, int y) { return q + 4 * ((y + EDGE) * ROW1 + EDGE); }

/// 13 neighbours in the shape of a diamond
static void soften(int16_t *a, int16_t *o, int w, int h) {
    for (int y = 0; y < h; y++) {
        int16_t *r = place(a, y);
        const int16x4_t left = vld1_s16(r), right = vld1_s16(r + 4 * (w - 1));
        vst1q_s16(r - 8, vcombine_s16(left, left));
        vst1q_s16(r + 4 * w, vcombine_s16(right, right));
    }
    const size_t row = (size_t)ROW1 * 4 * sizeof(int16_t);
    for (int k = 1; k <= EDGE; k++) {
        memcpy(place(a, -k) - 8, place(a, 0) - 8, row);
        memcpy(place(a, h - 1 + k) - 8, place(a, h - 1) - 8, row);
    }
    enum { N = 4 * ROW1 };
    for (int y = 0; y < h; y++) {
        const int16_t *r = place(a, y);
        int16_t *t = place(o, y);
        for (int x = 0; x < 4 * w; x += 8, r += 8) {
            const int16x8_t near = vaddq_s16(vaddq_s16(vld1q_s16(r - 4), vld1q_s16(r + 4)), vaddq_s16(vld1q_s16(r - N), vld1q_s16(r + N)));
            const int16x8_t corner = vaddq_s16(vaddq_s16(vld1q_s16(r - N - 4), vld1q_s16(r - N + 4)), vaddq_s16(vld1q_s16(r + N - 4), vld1q_s16(r + N + 4)));
            const int16x8_t far = vaddq_s16(vaddq_s16(vld1q_s16(r - 8), vld1q_s16(r + 8)), vaddq_s16(vld1q_s16(r - 2 * N), vld1q_s16(r + 2 * N)));
            int16x8_t v = vqrdmulhq_n_s16(vld1q_s16(r), 3456);                 // 0.105469
            v = vaddq_s16(v, vqrdmulhq_n_s16(near, 2956));                     // 0.0902099
            v = vaddq_s16(v, vqrdmulhq_n_s16(corner, 2526));                   // 0.0770874
            v = vaddq_s16(v, vqrdmulhq_n_s16(far, 1846));                      // 0.0563354
            vst1q_s16(t + x, v);
        }
    }
}

static inline uint16x8_t beside(uint16x8_t a, uint16x8_t b) {
    const uint64x2_t p = vreinterpretq_u64_u16(a), q = vreinterpretq_u64_u16(b);
    return vaddq_u16(vreinterpretq_u16_u64(vtrn1q_u64(p, q)), vreinterpretq_u16_u64(vtrn2q_u64(p, q)));
}

void flow_painter_levels(FlowPainter *p) {
    for (int y = 0; y < H1; y++) {
        const uint8_t *a = (const uint8_t *)(p->seen + 2 * y * PW), *b = a + 4 * PW;
        int16_t *o = place(p->rough, y);
        for (int x = 0; x < W1; x += 2, a += 16, b += 16, o += 8) {
            const uint8x16_t u = vld1q_u8(a), l = vld1q_u8(b);
            const uint16x8_t sum = beside(vaddl_u8(vget_low_u8(u), vget_low_u8(l)), vaddl_high_u8(u, l));
            vst1q_s16(o, vreinterpretq_s16_u16(vshlq_n_u16(sum, FINE - 2)));
        }
    }
    soften(p->rough, p->one, W1, H1);
    for (int y = 0; y < H2; y++) {
        const uint16_t *a = (const uint16_t *)place(p->one, 2 * y), *b = a + 4 * ROW1;
        int16_t *o = place(p->rough, y);
        for (int x = 0; x < W2; x += 2, a += 16, b += 16, o += 8) {
            const uint16x8_t sum = beside(vaddq_u16(vld1q_u16(a), vld1q_u16(b)), vaddq_u16(vld1q_u16(a + 8), vld1q_u16(b + 8)));
            vst1q_s16(o, vreinterpretq_s16_u16(vrshrq_n_u16(sum, 2)));
        }
    }
    soften(p->rough, p->two, W2, H2);
}

// MARK: digits

/// between four places: `a` upper two, `b` lower two; tx and ty are lanes of `w`
#define BETWEEN(a, b, w, tx, ty) ({ \
    const int16x8_t v_ = vaddq_s16(a, vqrdmulhq_lane_s16(vsubq_s16(b, a), w, ty)); \
    const int16x4_t l_ = vget_low_s16(v_); \
    vadd_s16(l_, vqrdmulh_lane_s16(vsub_s16(vget_high_s16(v_), l_), w, tx)); })

static inline int16x8_t bright(const uint32_t *q) { return vreinterpretq_s16_u16(vshll_n_u8(vld1_u8((const uint8_t *)q), FINE)); }

/// colours of the pixels of `g` into `done`
static void glaze(const FlowPainter *p, const Glass *g, int sharp, float ink, const uint32_t *out, uint32_t *done) {
    const int16_t *one = place(p->one, 0), *two = place(p->two, 0);
    const uint32_t *full = p->seen;
    const int16x8_t white = vdupq_n_s16(WHITE), zero = vdupq_n_s16(0);
    const int16_t solid = (int16_t)clampf(ink * 32767 + 0.5f, 0, 32767);
    for (int n = 0; n < g->count; n += 8) {
        int16_t halves[32], others[32];
        for (int k = 0; k < 8; k++) {
            const Look *q = g->look + n + k;
            const int16x4_t w = vld1_s16(&q->hx);
            const int16_t *h = one + q->half;
            vst1_s16(halves + 4 * k, BETWEEN(vld1q_s16(h), vld1q_s16(h + 4 * ROW1), w, 0, 1));
            if (sharp) {
                vst1_s16(others + 4 * k, BETWEEN(bright(full + q->other), bright(full + q->other + PW), w, 2, 3));
            } else {
                const int16_t *t = two + q->other;
                vst1_s16(others + 4 * k, BETWEEN(vld1q_s16(t), vld1q_s16(t + 4 * ROW1), w, 2, 3));
            }
        }
        const int16x8x4_t h = vld4q_s16(halves), o = vld4q_s16(others);
        const int16x8_t mix = vld1q_s16(g->mix + n), rim = vld1q_s16(g->rim + n);
        int16x8_t c[3];
        for (int i = 0; i < 3; i++) c[i] = vaddq_s16(o.val[i], vqrdmulhq_s16(vsubq_s16(h.val[i], o.val[i]), mix));
        // the glass lifts dark light to 0.1, stretches bright light to 1.2 and makes colours stronger
        const int16x8_t grey = vaddq_s16(vaddq_s16(vqrdmulhq_n_s16(c[2], 6966), vqrdmulhq_n_s16(c[1], 23436)), vqrdmulhq_n_s16(c[0], 2366));
        const int16x8_t base = vsubq_s16(vdupq_n_s16(WHITE / 10), vqrdmulhq_n_s16(grey, 3277));
        for (int i = 0; i < 3; i++) {
            c[i] = vaddq_s16(vaddq_s16(c[i], vqrdmulhq_n_s16(c[i], 6554)), base);
            c[i] = vmaxq_s16(vminq_s16(c[i], white), zero);
            c[i] = vaddq_s16(c[i], vqrdmulhq_s16(vsubq_s16(white, c[i]), rim));
        }
        const int16x8_t cover = vqrdmulhq_n_s16(vld1q_s16(g->cover + n), solid);
        if (vminvq_s16(cover) < 32735) {
            uint32_t under[8];
            for (int k = 0; k < 8; k++) under[k] = out[g->pixel[n + k]];
            const uint8x8x4_t u = vld4_u8((const uint8_t *)under);
            for (int i = 0; i < 3; i++) {
                const int16x8_t b = vreinterpretq_s16_u16(vshll_n_u8(u.val[i], FINE));
                c[i] = vaddq_s16(b, vqrdmulhq_s16(vsubq_s16(c[i], b), cover));
            }
        }
        const uint8x8x4_t v = {{vqrshrun_n_s16(c[0], FINE), vqrshrun_n_s16(c[1], FINE), vqrshrun_n_s16(c[2], FINE), vdup_n_u8(255)}};
        vst4_u8((uint8_t *)(done + n), v);
    }
}

void flow_painter_digits(FlowPainter *p, float ink, uint32_t *out) {
    if (ink <= 0) return;
    const int count = p->sharp.count + p->soft.count;
    if (count > p->doneSpace) {
        p->doneSpace = count + 8192;
        p->done = longer(p->done, (size_t)p->doneSpace * sizeof(uint32_t));
    }
    // the glass near the edge looks at the picture itself, so nothing is written into it before all of it is known
    uint32_t *q = p->done, *r = q + p->sharp.count;
    glaze(p, &p->sharp, 1, ink, out, q);
    glaze(p, &p->soft, 0, ink, out, r);
    for (int n = 0; n < p->sharp.count; n++) out[p->sharp.pixel[n]] = q[n];
    for (int n = 0; n < p->soft.count; n++) out[p->soft.pixel[n]] = r[n];
}

// MARK: light mode
//
// Four pixels at once, 0...1 like the graphics card. The same glass as the digits; the knob looks through its own glass at
// the glass of the switch.

typedef struct { f4 blue, green, red; } Four;
/// distance to an edge in points, negative inside, and the direction outwards
typedef struct { f4 d, x, y; } Side;

static inline f4 pick(uint32x4_t which, f4 a, f4 b) { return vbslq_f32(which, a, b); }
static inline Four mixed(Four a, Four b, f4 t) { return (Four){lerp(a.blue, b.blue, t), lerp(a.green, b.green, t), lerp(a.red, b.red, t)}; }
static inline Four plain(FlowTint c) { return (Four){all(c.blue), all(c.green), all(c.red)}; }
static inline Four whiter(Four c, f4 t) { return mixed(c, (Four){all(1), all(1), all(1)}, t); }
static inline Four times(Four c, f4 t) { return (Four){c.blue * t, c.green * t, c.red * t}; }
static inline Four held(Four c) { return (Four){unit(c.blue), unit(c.green), unit(c.red)}; }
static inline f4 grey(Four c) { return all(0.0722f) * c.blue + all(0.7152f) * c.green + all(0.2126f) * c.red; }

/// e^-x for x from 0 on; below a millionth it is nothing
static inline f4 fading(f4 x) {
    const f4 y = vmaxq_f32(x * all(-1.4426950f), all(-20)), whole = vrndmq_f32(y), r = y - whole;
    f4 v = all(0.00133336f) * r + all(0.00961813f);
    v = v * r + all(0.0555041f);
    v = v * r + all(0.2402265f);
    v = v * r + all(0.6931472f);
    v = v * r + all(1);
    return vreinterpretq_f32_s32(vaddq_s32(vreinterpretq_s32_f32(v), vshlq_n_s32(vcvtq_s32_f32(whole), 23)));
}

static inline Four load(const uint32_t *q) {
    const uint32x4_t v = vld1q_u32(q), low = vdupq_n_u32(255);
    const f4 one = all(1.0f / 255);
    return (Four){vcvtq_f32_u32(vandq_u32(v, low)) * one, vcvtq_f32_u32(vandq_u32(vshrq_n_u32(v, 8), low)) * one,
                  vcvtq_f32_u32(vandq_u32(vshrq_n_u32(v, 16), low)) * one};
}

static inline void store(uint32_t *q, Four c) {
    const f4 most = all(255), half = all(0.5f);
    const uint32x4_t b = vcvtq_u32_f32(unit(c.blue) * most + half), g = vcvtq_u32_f32(unit(c.green) * most + half), r = vcvtq_u32_f32(unit(c.red) * most + half);
    vst1q_u32(q, vorrq_u32(vorrq_u32(b, vshlq_n_u32(g, 8)), vorrq_u32(vshlq_n_u32(r, 16), vdupq_n_u32(0xFF000000))));
}

static inline f4 between(f4 a, f4 b, f4 c, f4 d, float tx, float ty) { return lerp(lerp(a, b, all(tx)), lerp(c, d, all(tx)), all(ty)); }

/// one place in the full picture, 0...255
static inline f4 sharpAt(const uint32_t *q, float x, float y) {
    x = clampf(x, 0, PW - 1);
    y = clampf(y, 0, PH - 1);
    const int ix = x < PW - 2 ? (int)x : PW - 2, iy = y < PH - 2 ? (int)y : PH - 2;
    q += iy * PW + ix;
    const uint16x8_t a = vmovl_u8(vld1_u8((const uint8_t *)q)), b = vmovl_u8(vld1_u8((const uint8_t *)(q + PW)));
#define NUMBERS(v) vcvtq_f32_u32(vmovl_u16(v))
    return between(NUMBERS(vget_low_u16(a)), NUMBERS(vget_high_u16(a)), NUMBERS(vget_low_u16(b)), NUMBERS(vget_high_u16(b)), x - ix, y - iy);
#undef NUMBERS
}

/// one place in the half or quarter size, 0...255
static inline f4 softAt(const int16_t *q, int w, int h, float size, float x, float y) {
    x = clampf((x + 0.5f) * size - 0.5f, 0, w - 1);
    y = clampf((y + 0.5f) * size - 0.5f, 0, h - 1);
    const int ix = x < w - 2 ? (int)x : w - 2, iy = y < h - 2 ? (int)y : h - 2;
    q += 4 * (iy * ROW1 + ix);
    const int16x8_t a = vld1q_s16(q), b = vld1q_s16(q + 4 * ROW1);
#define NUMBERS(v) vcvtq_f32_s32(vmovl_s16(v))
    return between(NUMBERS(vget_low_s16(a)), NUMBERS(vget_high_s16(a)), NUMBERS(vget_low_s16(b)), NUMBERS(vget_high_s16(b)), x - ix, y - iy) * all(1.0f / (1 << FINE));
#undef NUMBERS
}

/// the background at four places, so blurred: 0 = sharp, 1 = half size, 2 = quarter size
static Four seenAt(const FlowPainter *p, f4 x, f4 y, f4 level, float shown) {
    float fx[4], fy[4], l[4], out[16];
    vst1q_f32(fx, x);
    vst1q_f32(fy, y);
    vst1q_f32(l, level);
    for (int k = 0; k < 4; k++) {
        f4 c = l[k] < 1 ? sharpAt(p->seen, fx[k], fy[k]) : softAt(place(p->two, 0), W2, H2, 0.25f, fx[k], fy[k]);
        const float half = l[k] < 1 ? l[k] : 2 - l[k];
        if (half > 0) c = lerp(c, softAt(place(p->one, 0), W1, H1, 0.5f, fx[k], fy[k]), all(half));
        vst1q_f32(out + 4 * k, c);
    }
    const float32x4x4_t v = vld4q_f32(out);
    const f4 part = all(shown / 255);
    return (Four){v.val[0] * part, v.val[1] * part, v.val[2] * part};
}

/// the glass lifts dark light to 0.1, stretches bright light to 1.2 and makes colours stronger
static inline Four tone(Four c) {
    const f4 base = all(0.1f) - all(0.1f) * grey(c), more = all(1.2f);
    return held((Four){c.blue * more + base, c.green * more + base, c.red * more + base});
}

/// how far the lens of the digits moves the view, points; `size`: 1 = a form as large as the digits
static inline f4 bent(f4 d, const FlowSwitch *s, float size) {
    const f4 t = unit(d * all(-1 / (s->depth * size)));
    return all(-s->lens * size) * (all(1) - vsqrtq_f32(t * (all(2) - t)));
}

static Four glassAt(const FlowPainter *p, f4 x, f4 y, Side e, const FlowSwitch *s, float size) {
    const f4 shift = bent(e.d, s, size), at = shift + e.d;
    const f4 wide = unit((all(100) - at) * all(1.0f / 180)), deep = unit((at + all(80)) * all(1.0f / 89));
    const f4 radius = all(2) + all(1.5f) * (deep - wide);
    const f4 level = log2of(pick(vcltq_f32(radius, all(2)), radius * all(0.5f) + all(1), radius));
    // on the way to always-on only the background gets dark, the glass keeps the full light, as with the digits
    return tone(seenAt(p, x + all(2) * shift * e.x, y + all(2) * shift * e.y, level, 1));
}

/// light from above and from below
static inline f4 shine(Side e, const FlowSwitch *s) {
    const f4 spread = all(s->spread), side = all(1 / (1 - s->spread));
    return unit((vnegq_f32(e.y) - spread) * side) + unit((e.y - spread) * side);
}

/// how much the distance changes inside a pixel
static inline f4 width(Side e) { return vmaxq_f32((vabsq_f32(e.x) + vabsq_f32(e.y)) * all(0.5f), all(1e-4f)); }

static inline Side sideOf(f4 x, f4 y, FlowBar q) {
    const float r = q.w < q.h ? q.w : q.h;
    const f4 half = all(0.5f), ex = x + half - all(q.x), ey = y + half - all(q.y), none = all(0);
    const f4 kx = vmaxq_f32(vabsq_f32(ex) - all(q.w - r), none), ky = vmaxq_f32(vabsq_f32(ey) - all(q.h - r), none);
    const f4 l = vsqrtq_f32(kx * kx + ky * ky), n = vmaxq_f32(l, all(1e-6f));
    const uint32x4_t some = vcgtq_f32(l, none);
    return (Side){(l - all(r)) * half, pick(some, pick(vcltq_f32(ex, none), vnegq_f32(kx), kx) / n, none),
                  pick(some, pick(vcltq_f32(ey, none), vnegq_f32(ky), ky) / n, all(-1))};
}

static inline f4 square(f4 x) { return x * x; }
static inline f4 outside(Side e) { return vmaxq_f32(e.d, all(0)); }

/// the switch without its rim, and around it the background with the light of the lamp: also seen through the knob
static Four track(const FlowPainter *p, f4 x, f4 y, const FlowSwitch *s) {
    const Side e = sideOf(x, y, s->body);
    const uint32x4_t in = vcleq_f32(e.d, all(0));
    Four c = {all(0), all(0), all(0)}, o = c;
    if (vmaxvq_u32(in)) {
        c = glassAt(p, x, y, e, s, s->seen);
        const f4 g = grey(c);
        c = times(mixed(c, (Four){g, g, g}, all(s->grey)), all(s->dark));
        c = (Four){c.blue + all(s->milk), c.green + all(s->milk), c.red + all(s->milk)};
        const f4 half = all(0.5f), size = all(1 / s->body.h);
        const f4 near = fading((square((x + half - all(s->body.x)) * size) + square((y + half - all(s->body.y)) * size)) * all(1 / s->core_size));
        const Four light = whiter(times(plain(s->fill), all(s->core_edge) + all(1 - s->core_edge) * near), all(s->core_white) * near);
        c = mixed(c, light, all(s->lit * s->core_part));
    }
    if (vminvq_u32(in) == 0) {
        const f4 near = fading(e.d * all(1 / s->reach));
        o = seenAt(p, x, y, all(0), s->shown);
        o = (Four){lerp(o.blue, all(1), near * all(s->halo.blue)), lerp(o.green, all(1), near * all(s->halo.green)), lerp(o.red, all(1), near * all(s->halo.red))};
    }
    return (Four){pick(in, c.blue, o.blue), pick(in, c.green, o.green), pick(in, c.red, o.red)};
}

static inline f4 covered(f4 d, f4 w) { return unit(all(0.5f) - d / w); }
static inline float most(f4 x) { return vmaxvq_f32(x); }
static inline float least(f4 x) { return vminvq_f32(x); }
static const f4 firstFour = {0, 1, 2, 3};

/// pixels around a bar, in steps of four
typedef struct { int left, right, top, bottom; } Area;
static Area areaOf(float x, float y, float w, float h, float more) {
    const int left = (int)clampf(floorf(x - w - more), 0, PW), right = (int)clampf(ceilf(x + w + more), 0, PW);
    return (Area){left & ~3, (right + 3) & ~3, (int)clampf(floorf(y - h - more), 0, PH), (int)clampf(ceilf(y + h + more), 0, PH)};
}
#define AREA(a) for (int y = a.top; y < a.bottom; y++) for (int x = a.left; x < a.right; x += 4)

void flow_painter_glow(FlowPainter *p, const FlowSwitch *s, uint32_t *out) {
    if (p->seen == out) {
        memcpy(p->full, out, PW * PH * sizeof(uint32_t));
        p->seen = p->full;
    }
    if (s->seen <= 0) return;
    const float dark = s->shade * s->seen * (1 - s->lit), light = fmaxf(s->halo.red, fmaxf(s->halo.green, s->halo.blue));
    // farther away it is less than half a step of the screen
    const float reach = fmaxf(dark > 0.002f ? sqrtf(60 * logf(dark * 510)) : 0, light > 0.002f ? s->reach * logf(light * 510) : 0);
    if (reach <= 0) return;
    // the switch itself covers what is under it as soon as it is solid
    const float inside = s->seen > 0.65f ? -1 : -1e9f;
    const Area a = areaOf(s->body.x, s->body.y, s->body.w, s->body.h, 2 * reach);
    AREA(a) {
        const Side e = sideOf(all(x) + firstFour, all(y), s->body);
        if (most(e.d) < inside || least(e.d) > reach) continue;
        const f4 d = outside(e), near = fading(d * all(1 / s->reach));
        const Four c = times(load(out + y * PW + x), all(1) - all(dark) * fading(d * d * all(1.0f / 60)));
        store(out + y * PW + x, (Four){lerp(c.blue, all(1), near * all(s->halo.blue)), lerp(c.green, all(1), near * all(s->halo.green)),
                                       lerp(c.red, all(1), near * all(s->halo.red))});
    }
}

void flow_painter_shade(const FlowPainter *p, float haze, float small, uint32_t *out) {
    if (haze <= 0 || small >= 1) return;
    const f4 far = all(14 * small);
    for (int i = 0; i < PW * PH; i += 4) {
        const f4 d = vld1q_f32(p->shape + i);
        const uint32x4_t near = vcltq_f32(d, far);
        if (vmaxvq_u32(near) == 0) continue;
        const f4 k = pick(near, all(1) - all(haze * 0.45f) * fading(square(vmaxq_f32(d, all(0))) * all(1.0f / 9)), all(1));
        store(out + i, times(load(out + i), k));
    }
}

static void paintBody(const FlowPainter *p, const FlowSwitch *s, uint32_t *out) {
    const f4 there = all(clampf(s->seen * 1.6f, 0, 1));
    const Area a = areaOf(s->body.x, s->body.y, s->body.w, s->body.h, 3);
    AREA(a) {
        const f4 fx = all(x) + firstFour, fy = all(y);
        const Side e = sideOf(fx, fy, s->body);
        const f4 w = width(e), cover = covered(e.d, w) * there;
        if (most(cover) <= 0) continue;
        const Side k = sideOf(fx, fy, s->knob);
        if (s->seen > 0.65f && most(k.d) < -1) continue;            // under the knob
        Four c = track(p, fx, fy, s);
        c = whiter(c, all(s->rim * (1 - 0.45f * s->lit)) * unit((e.d + all(1)) / w + all(0.5f)) * shine(e, s));
        c = times(c, all(1) - all(s->knob_shade) * fading(square(outside(k)) * all(1.0f / 20)));
        store(out + y * PW + x, mixed(load(out + y * PW + x), c, cover));
    }
}

static void paintKnob(const FlowPainter *p, const FlowSwitch *s, uint32_t *out) {
    const f4 there = all(clampf(s->seen * 1.6f, 0, 1));
    const Area a = areaOf(s->knob.x, s->knob.y, s->knob.w, s->knob.h, 3);
    AREA(a) {
        const f4 fx = all(x) + firstFour, fy = all(y);
        const Side e = sideOf(fx, fy, s->knob);
        const f4 w = width(e), cover = covered(e.d, w) * there;
        if (most(cover) <= 0) continue;
        const f4 t = unit(e.d * all(-1 / s->depth)), shift = all(-2 * s->lens * s->seen) * (all(1) - vsqrtq_f32(t * (all(2) - t)));
        Four c = whiter(tone(track(p, fx + shift * e.x, fy + shift * e.y, s)), all(s->milky));
        c = whiter(c, unit(unit((e.d + all(s->knob_rim)) / w + all(0.5f)) * (all(s->knob_side) + all(1 - s->knob_side) * shine(e, s))));
        store(out + y * PW + x, mixed(load(out + y * PW + x), c, cover));
    }
}

static void paintDot(const FlowPainter *p, const FlowSwitch *s, const FlowDot *q, uint32_t *out) {
    if (q->seen <= 0 || q->radius <= 0) return;
    const f4 seen = all(q->seen), half = all(0.5f), radius = all(q->radius);
    const Area a = areaOf(q->x, q->y, q->radius, q->radius, 13);
    AREA(a) {
        const f4 fx = all(x) + firstFour, fy = all(y), ex = fx + half - all(q->x), ey = fy + half - all(q->y);
        const f4 l = vsqrtq_f32(ex * ex + ey * ey), n = vmaxq_f32(l, all(1e-6f)), d = (l - radius) * half;
        const uint32x4_t in = vcleq_f32(l, radius + all(12));
        if (vmaxvq_u32(in) == 0) continue;
        const uint32x4_t some = vcgtq_f32(l, all(0));
        const Side e = {d, pick(some, ex / n, all(0)), pick(some, ey / n, all(-1))};
        const f4 w = width(e), cover = covered(d, w) * seen;
        const Four before = load(out + y * PW + x);
        Four b = times(before, pick(vcgtq_f32(d, all(0)), all(1) - all(s->shade) * seen * fading(d * d * all(1.0f / 16)), all(1)));
        if (most(cover) > 0) {
            const Four tint = times(plain(q->tint), all(1.05f) - all(0.14f) * l * l / (radius * radius));
            Four c = mixed(glassAt(p, fx, fy, e, s, 0.5f), tint, all(0.9f));
            c = whiter(c, all(s->rim) * unit((d + all(1)) / w + half) * shine(e, s));
            b = mixed(b, c, cover);
        }
        b = whiter(b, covered(vabsq_f32(d - all(2.75f)) - all(0.75f), w) * all(q->ring) * seen);
        store(out + y * PW + x, (Four){pick(in, b.blue, before.blue), pick(in, b.green, before.green), pick(in, b.red, before.red)});
    }
}

/// Apple's green level bar beside the crown
static void paintBar(const FlowPainter *p, const FlowSwitch *s, uint32_t *out) {
    if (s->bar <= 0) return;
    const float tall = s->crown.w + (s->crown.h - s->crown.w) * clampf(s->level, 0, 1);
    const FlowBar full = {s->crown.x, s->crown.y + s->crown.h - tall, s->crown.w, tall};
    const Area a = areaOf(s->crown.x, s->crown.y, s->crown.w, s->crown.h, 3);
    AREA(a) {
        const f4 fx = all(x) + firstFour, fy = all(y);
        const Side e = sideOf(fx, fy, s->crown), f = sideOf(fx, fy, full);
        const f4 cover = covered(e.d, width(e)) * all(s->bar);
        if (most(cover) <= 0) continue;
        const Four v = seenAt(p, fx, fy, all(2), s->shown), under = {all(0.16f) + all(0.68f) * v.blue, all(0.16f) + all(0.68f) * v.green, all(0.16f) + all(0.68f) * v.red};
#define COLOUR(part, c) held((Four){all(part) * under.blue + all(c.blue), all(part) * under.green + all(c.green), all(part) * under.red + all(c.red)})
        const Four c = mixed(COLOUR(0.74f, s->crown_off), COLOUR(0.25f, s->crown_on), covered(f.d, width(f)));
#undef COLOUR
        store(out + y * PW + x, mixed(load(out + y * PW + x), c, cover));
    }
}

void flow_painter_switch(const FlowPainter *p, const FlowSwitch *s, const FlowDot *dots, int count, uint32_t *out) {
    if (s->seen > 0) {
        paintBody(p, s, out);
        paintKnob(p, s, out);
    }
    for (int k = 0; k < count; k++) paintDot(p, s, dots + k, out);
    paintBar(p, s, out);
}

// MARK: digit shapes

int flow_nearest(const float *start, const float *way, const float *inverse, int n, float x, float y, float *along, float *squared) {
    f4 best = all(3e38f), where = all(0);
    int32x4_t which = vdupq_n_s32(0), number = {0, 1, 2, 3};
    const f4 px = all(x), py = all(y);
    int i = 0;
    for (; i + 4 <= n; i += 4, number = vaddq_s32(number, vdupq_n_s32(4))) {
        const float32x4x2_t a = vld2q_f32(start + 2 * i), s = vld2q_f32(way + 2 * i);
        const f4 qx = vsubq_f32(px, a.val[0]), qy = vsubq_f32(py, a.val[1]);
        const f4 u = clamp(vmulq_f32(vfmaq_f32(vmulq_f32(qx, s.val[0]), qy, s.val[1]), vld1q_f32(inverse + i)), all(0), all(1));
        const f4 ex = vfmsq_f32(qx, s.val[0], u), ey = vfmsq_f32(qy, s.val[1], u);
        const f4 e = vfmaq_f32(vmulq_f32(ex, ex), ey, ey);
        const uint32x4_t closer = vcltq_f32(e, best);
        best = vbslq_f32(closer, e, best);
        where = vbslq_f32(closer, u, where);
        which = vbslq_s32(closer, number, which);
    }
    float b[4], w[4];
    int32_t k[4];
    vst1q_f32(b, best);
    vst1q_f32(w, where);
    vst1q_s32(k, which);
    int found = k[0];
    *squared = b[0];
    *along = w[0];
    for (int l = 1; l < 4; l++) {
        // equal distance: the first piece counts, as in a simple loop
        if (b[l] < *squared || (b[l] == *squared && k[l] < found)) { *squared = b[l]; *along = w[l]; found = k[l]; }
    }
    for (; i < n; i++) {
        const float qx = x - start[2 * i], qy = y - start[2 * i + 1], sx = way[2 * i], sy = way[2 * i + 1];
        const float u = clampf((qx * sx + qy * sy) * inverse[i], 0, 1), ex = qx - sx * u, ey = qy - sy * u, e = ex * ex + ey * ey;
        if (e < *squared) { *squared = e; *along = u; found = i; }
    }
    return found;
}
