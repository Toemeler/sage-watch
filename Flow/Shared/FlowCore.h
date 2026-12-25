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

/// the colours for 512 amounts of light: ready pixels, and what the glass makes of them (blue, green, red, unused; 0...255)
void flow_painter_colours(FlowPainter *_Nonnull painter, const uint32_t *_Nonnull pixels, const float *_Nonnull glass);

/// the glass: `index` pixels, the samples of pixel n are first[n]..<first[n + 1]
void flow_painter_glass(FlowPainter *_Nonnull painter, int pixels, const int32_t *_Nonnull index, const int32_t *_Nonnull first,
                        const float *_Nonnull x, const float *_Nonnull y, const float *_Nonnull cover, const float *_Nonnull rim);

/// the light behind the glass (into `out`), and what the glass sees of it
void flow_painter_background(FlowPainter *_Nonnull painter, const float *_Nonnull colour, uint32_t *_Nonnull out);

/// the digits, over the background in `out`
void flow_painter_digits(const FlowPainter *_Nonnull painter, uint32_t *_Nonnull out);

#ifdef __cplusplus
}
#endif

#endif
