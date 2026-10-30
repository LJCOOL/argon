#ifndef SCALE_NEON_H
#define SCALE_NEON_H

#include <stdint.h>

enum {
    SCALE_EFFECT_OFF = 0,
    SCALE_EFFECT_SCANLINES = 1,
};





























/* Every scaler writes the whole fb_w x fb_h frame: picture plus black borders. Null beam_rows disables attenuation. */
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
    uint32_t        effect_mode,
    const uint8_t  *beam_rows);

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

/* Scale opaque pixels with exact optional per-row beam attenuation; callers provide bounded lookups and storage. */
void scale_neon_xrgb8888_beam_to_bgra32(
    const uint32_t *src, uint32_t src_stride_u32, uint32_t *dst,
    uint32_t fb_w, uint32_t fb_h, uint32_t draw_w, uint32_t draw_h,
    const uint32_t *col_lut_rev, const uint32_t *row_lut,
    uint32_t dst_col0, uint32_t y_off, const uint8_t *beam_rows);

/* Upright-panel variants of the scalers above: identical except destination rows run top to bottom. */
void scale_neon_rgb565_to_bgra32_upright(
    const uint16_t *src, uint32_t src_stride_u16, uint32_t *dst,
    uint32_t fb_w, uint32_t fb_h, uint32_t draw_w, uint32_t draw_h,
    const uint32_t *col_lut_rev, const uint32_t *row_lut,
    uint32_t dst_col0, uint32_t y_off, uint32_t effect_mode, const uint8_t *beam_rows);

void scale_neon_xrgb8888_to_bgra32_upright(
    const uint32_t *src, uint32_t src_stride_u32, uint32_t *dst,
    uint32_t fb_w, uint32_t fb_h, uint32_t draw_w, uint32_t draw_h,
    const uint32_t *col_lut_rev, const uint32_t *row_lut,
    uint32_t dst_col0, uint32_t y_off);

void scale_neon_xrgb8888_beam_to_bgra32_upright(
    const uint32_t *src, uint32_t src_stride_u32, uint32_t *dst,
    uint32_t fb_w, uint32_t fb_h, uint32_t draw_w, uint32_t draw_h,
    const uint32_t *col_lut_rev, const uint32_t *row_lut,
    uint32_t dst_col0, uint32_t y_off, const uint8_t *beam_rows);

/* Convert RGB565 or XRGB8888 into opaque ARGB with exact integer replication; callers validate storage and alignment. */
void prescale_neon_to_bgra32(
    const void *source, uint32_t source_stride_bytes,
    uint32_t source_width, uint32_t source_height, uint32_t bytes_per_pixel,
    uint32_t *destination, uint32_t destination_stride,
    uint32_t factor_x, uint32_t factor_y);

/* Stage draw_h rows from blurred XRGB8888 source rows chosen by row_lut, attenuated by beam_rows; null beam_rows copies. */
void crt_rows_neon_to_bgra32(
    const uint32_t *src, uint32_t src_pitch_px, uint32_t width,
    uint32_t *dst, uint32_t dst_stride_px, uint32_t draw_h,
    const uint32_t *row_lut, const uint8_t *beam_rows);

#endif
