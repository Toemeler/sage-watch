// The arithmetic of the moving light and of the picture, for the processor's vector unit.
// Swift decides what is drawn (FlowLight, FlowRenderer); this file only calculates.
#ifndef FLOW_CORE_H
#define FLOW_CORE_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

// MARK: light

typedef struct FlowFluid FlowFluid;

typedef struct {
    float x, y;            // 0...1
    float push_x, push_y;  // added to the flow in the middle of the blob
    float radius;
} FlowBlob;

FlowFluid *_Nonnull flow_fluid_make(void);
void flow_fluid_free(FlowFluid *_Nonnull fluid);

/// one step; the first blob also carries the colour
void flow_fluid_step(FlowFluid *_Nonnull fluid, float dt, const FlowBlob *_Nonnull blobs, int count, float red, float blue);

/// amount of red and blue light, alternating, 162 x 197 places, `flow_fluid_stride` places per row
const float *_Nonnull flow_fluid_colour(const FlowFluid *_Nonnull fluid);
extern const int flow_fluid_stride;

// MARK: picture, 324 x 394 pixels

typedef struct FlowPainter FlowPainter;

FlowPainter *_Nonnull flow_painter_make(void);
void flow_painter_free(FlowPainter *_Nonnull painter);

/// the colours for 512 amounts of light: ready pixels (blue, green, red, unused)
void flow_painter_colours(FlowPainter *_Nonnull painter, const uint32_t *_Nonnull pixels);

typedef struct {
    float upper, lower;                  // size of the two rows of digits, 1 = awake
    float upper_middle, lower_middle;    // their middles, in pixels
    int single;                          // one large number instead of two rows
    float rim, lens, depth, spread;      // as in FlowGlass
    // light mode: the point `from` of the digits moves to `to`, and around it they become `small` times as large, 1 = as always
    float small, from_x, from_y, to_x, to_y;
    float haze;                          // how milky the small glass is
} FlowDigits;

/// Where every pixel of the glass looks. `d`, `nx`, `ny`: distance to the edge and its direction, 324 x 394.
/// The same as FlowGlass.build; `testQuickPicture` compares the two.
void flow_painter_glass(FlowPainter *_Nonnull painter, const float *_Nonnull d, const float *_Nonnull nx, const float *_Nonnull ny,
                        FlowDigits digits);

/// the light behind the glass into `out`; `part` of its brightness (0 = black). The glass always sees all of it.
void flow_painter_background(FlowPainter *_Nonnull painter, const float *_Nonnull colour, float part, uint32_t *_Nonnull out);

/// what the glass sees: the last background in full light
const uint32_t *_Nonnull flow_painter_seen(const FlowPainter *_Nonnull painter);

/// the same picture in half and quarter size, for the glass
void flow_painter_levels(FlowPainter *_Nonnull painter);

/// the digits, over the background in `out`; `ink`: how solid they are (0...1)
void flow_painter_digits(FlowPainter *_Nonnull painter, float ink, uint32_t *_Nonnull out);

// MARK: light mode, all lengths in pixels where nothing else is said

typedef struct { float x, y, w, h; } FlowBar;        // a rounded bar: its middle and half its size
typedef struct { float red, green, blue; } FlowTint; // 0...1
typedef struct {
    float x, y, radius;
    float seen, ring;                    // how far it is there, and the ring around the chosen one
    FlowTint tint;
} FlowDot;

/// The glass switch, the colours below it and the level bar beside the crown.
typedef struct {
    float shown;                         // brightness of what is behind, 1 = awake
    float seen, lit, milky;              // the switch is there, is on, its knob is fogged
    FlowBar body, knob;
    FlowTint fill, halo;                 // light in the switch and around it
    float bar, level;                    // the level bar is there, is so full
    // the same all the time
    float lens, depth, spread;           // as in FlowDigits, for the large digits
    float rim, milk, shade, reach;       // reach of the light around the switch, points
    float grey, dark;                    // the glass of the switch: less colour, less light
    float core_size, core_white, core_part, core_edge;
    float knob_rim, knob_side, knob_shade;
    FlowBar crown;
    FlowTint crown_on, crown_off;
} FlowSwitch;

/// Between background and digits: the glass keeps looking at the clean background from here on, and the light of the
/// switch falls on what the screen shows.
void flow_painter_glow(FlowPainter *_Nonnull painter, const FlowSwitch *_Nonnull look, uint32_t *_Nonnull out);
/// the soft dark edge around the small digits, after `flow_painter_glass`
void flow_painter_shade(const FlowPainter *_Nonnull painter, float haze, float small, uint32_t *_Nonnull out);
/// after the digits
void flow_painter_switch(const FlowPainter *_Nonnull painter, const FlowSwitch *_Nonnull look, const FlowDot *_Nullable dots, int count,
                         uint32_t *_Nonnull out);

/// The nearest of `n` short straight pieces to (x, y). `start` and `way` hold x and y alternating, `inverse` is
/// 1 / length^2 of each piece. Returns the number of the piece, how far along it (0...1) and the squared distance.
int flow_nearest(const float *_Nonnull start, const float *_Nonnull way, const float *_Nonnull inverse, int n,
                 float x, float y, float *_Nonnull along, float *_Nonnull squared);

#ifdef __cplusplus
}
#endif

#endif
