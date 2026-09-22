#ifndef SCALE_NEON_H
#define SCALE_NEON_H

#include <stdint.h>

enum {
    SCALE_EFFECT_OFF = 0,
    SCALE_EFFECT_SCANLINES = 1,
};





























void scale_neon_rgb565_to_bgra32(
    const uint16_t *src,
    uint32_t        src_stride_u16,
    uint32_t       *dst,
    uint32_t        fb_w,
    uint32_t        fb_h,
    uint32_t        draw_w,
    uint32_t        draw_h,
    const uint32_t *col_lut_rev,
    const uint32_t *row_lut,
    uint32_t        dst_col0,
    uint32_t        y_off,
    uint32_t        effect_mode);

void scale_neon_xrgb8888_to_bgra32(
    const uint32_t *src,
    uint32_t        src_stride_u32,
    uint32_t       *dst,
    uint32_t        fb_w,
    uint32_t        fb_h,
    uint32_t        draw_w,
    uint32_t        draw_h,
    const uint32_t *col_lut_rev,
    const uint32_t *row_lut,
    uint32_t        dst_col0,
    uint32_t        y_off);

#endif
