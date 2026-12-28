






































#include <arm_neon.h>
#include <stdbool.h>
#include <stdint.h>
#include <string.h>

#include "scale_neon.h"

/* Scaled rows are built here and copied out, so repeated rows never read the
 * destination back: display staging can be uncached, where reads are slow. */
#define SCRATCH_ROW_PX 4096u
static _Thread_local uint32_t scratch_row[SCRATCH_ROW_PX];















static inline uint32x4_t rgb565x4_to_bgra(uint16x4_t px) {

    uint32x4_t wide = vmovl_u16(px);


    uint32x4_t r5 = vshrq_n_u32(wide, 11);
    uint32x4_t g6 = vandq_u32(vshrq_n_u32(wide, 5), vdupq_n_u32(0x3F));
    uint32x4_t b5 = vandq_u32(wide, vdupq_n_u32(0x1F));


    uint32x4_t r = vorrq_u32(vshlq_n_u32(r5, 3), vshrq_n_u32(r5, 2));
    uint32x4_t g = vorrq_u32(vshlq_n_u32(g6, 2), vshrq_n_u32(g6, 4));
    uint32x4_t b = vorrq_u32(vshlq_n_u32(b5, 3), vshrq_n_u32(b5, 2));


    return vorrq_u32(
        b,
        vorrq_u32(
            vshlq_n_u32(g, 8),
            vorrq_u32(vshlq_n_u32(r, 16), vdupq_n_u32(0xFF000000u))));
}

static inline void fill_black(uint32_t *dst, uint32_t count) {
    const uint32x4_t black = vdupq_n_u32(0xFF000000u);
    uint32_t index = 0;
    for (; index + 4 <= count; index += 4) vst1q_u32(dst + index, black);
    for (; index < count; index++) dst[index] = 0xFF000000u;
}

/* Blacken whole rows outside the picture; rows are contiguous because stride equals fb_w. */
static inline void clear_outside_rows(uint32_t *dst, uint32_t fb_w, uint32_t fb_h,
    uint32_t draw_h, uint32_t y_off, bool rows_reversed)
{
    const uint32_t first = rows_reversed ? fb_h - y_off - draw_h : y_off;
    fill_black(dst, first * fb_w);
    fill_black(dst + (uintptr_t)(first + draw_h) * fb_w, (fb_h - first - draw_h) * fb_w);
}

static inline void clear_row_margins(uint32_t *dst_row, uint32_t fb_w, uint32_t dst_col0, uint32_t draw_w) {
    fill_black(dst_row, dst_col0);
    fill_black(dst_row + dst_col0 + draw_w, fb_w - dst_col0 - draw_w);
}

static inline uint32x4_t xrgb8888_to_bgra32(uint32x4_t xrgb) {
    return vorrq_u32(xrgb, vdupq_n_u32(0xFF000000u));
}

/* Divide channel products by 255 exactly for values through 65025. */
static inline uint32x4_t divide_channels_255(uint32x4_t value) {
    const uint32x4_t biased = vaddq_u32(value, vdupq_n_u32(1));
    return vshrq_n_u32(vaddq_u32(biased, vshrq_n_u32(biased, 8)), 8);
}

static inline uint32x4_t attenuate_channels(uint32x4_t colors, uint32_t gain) {
    const uint32x4_t mask = vdupq_n_u32(255);
    const uint32x4_t blue = divide_channels_255(vmulq_n_u32(vandq_u32(colors, mask), gain));
    const uint32x4_t green = divide_channels_255(vmulq_n_u32(vandq_u32(vshrq_n_u32(colors, 8), mask), gain));
    const uint32x4_t red = divide_channels_255(vmulq_n_u32(vandq_u32(vshrq_n_u32(colors, 16), mask), gain));
    return vorrq_u32(vdupq_n_u32(0xff000000u), vorrq_u32(blue, vorrq_u32(vshlq_n_u32(green, 8), vshlq_n_u32(red, 16))));
}

/* Scale each colour channel by gain/255 with truncation, forcing opaque alpha. */
static inline uint32_t attenuate_pixel(uint32_t color, uint32_t gain) {
    return 0xff000000u
        | ((color & 255u) * gain / 255u)
        | ((((color >> 8) & 255u) * gain / 255u) << 8)
        | ((((color >> 16) & 255u) * gain / 255u) << 16);
}

static inline uint32_t beam_gain(const uint8_t *beam_rows, uint32_t row) {
    return beam_rows ? 255u - ((uint32_t)beam_rows[row] * 2u < 255u ? (uint32_t)beam_rows[row] * 2u : 255u) : 255u;
}

/* Convert one gathered row; constant `attenuate` specialises the loop so unattenuated rows stay lean. */
static inline __attribute__((always_inline)) void rgb565_row(uint32_t *out, const uint16_t *src_row,
    const uint32_t *col_lut_rev, uint32_t draw_w, uint32_t gain, bool attenuate)
{
    const uint32_t *lut = col_lut_rev;
    const uint32_t *const wide_end = col_lut_rev + (draw_w & ~7u);
    const uint32_t *const vector_end = col_lut_rev + (draw_w & ~3u);
    const uint32_t *const end = col_lut_rev + draw_w;
    /* Issue every index and pixel load before lane inserts so the in-order core overlaps them. */
    for (; lut != wide_end; lut += 8, out += 8) {
        const uint32_t i0 = lut[0], i1 = lut[1], i2 = lut[2], i3 = lut[3];
        const uint32_t i4 = lut[4], i5 = lut[5], i6 = lut[6], i7 = lut[7];
        const uint16_t p0 = src_row[i0], p1 = src_row[i1], p2 = src_row[i2], p3 = src_row[i3];
        const uint16_t p4 = src_row[i4], p5 = src_row[i5], p6 = src_row[i6], p7 = src_row[i7];
        const uint16x4_t lo = vcreate_u16((uint64_t)p0 | ((uint64_t)p1 << 16) | ((uint64_t)p2 << 32) | ((uint64_t)p3 << 48));
        const uint16x4_t hi = vcreate_u16((uint64_t)p4 | ((uint64_t)p5 << 16) | ((uint64_t)p6 << 32) | ((uint64_t)p7 << 48));
        uint32x4_t first = rgb565x4_to_bgra(lo);
        uint32x4_t second = rgb565x4_to_bgra(hi);
        if (attenuate) {
            first = attenuate_channels(first, gain);
            second = attenuate_channels(second, gain);
        }
        vst1q_u32(out, first);
        vst1q_u32(out + 4, second);
    }
    for (; lut != vector_end; lut += 4, out += 4) {
        uint16x4_t px = vdup_n_u16(0);
        px = vset_lane_u16(src_row[lut[0]], px, 0);
        px = vset_lane_u16(src_row[lut[1]], px, 1);
        px = vset_lane_u16(src_row[lut[2]], px, 2);
        px = vset_lane_u16(src_row[lut[3]], px, 3);
        uint32x4_t bgra = rgb565x4_to_bgra(px);
        if (attenuate) bgra = attenuate_channels(bgra, gain);
        vst1q_u32(out, bgra);
    }
    for (; lut != end; lut++, out++) {
        const uint16_t s = src_row[*lut];
        const uint32_t r5 = (s >> 11) & 0x1F;
        const uint32_t g6 = (s >> 5) & 0x3F;
        const uint32_t b5 = s & 0x1F;
        const uint32_t color = ((b5 << 3) | (b5 >> 2)) | (((g6 << 2) | (g6 >> 4)) << 8)
            | (((r5 << 3) | (r5 >> 2)) << 16) | 0xFF000000u;
        *out = attenuate ? attenuate_pixel(color, gain) : color;
    }
}

static inline __attribute__((always_inline)) void xrgb8888_row(uint32_t *out, const uint32_t *src_row,
    const uint32_t *col_lut_rev, uint32_t draw_w, uint32_t gain, bool attenuate)
{
    const uint32_t *lut = col_lut_rev;
    const uint32_t *const vector_end = col_lut_rev + (draw_w & ~3u);
    const uint32_t *const end = col_lut_rev + draw_w;
    for (; lut != vector_end; lut += 4, out += 4) {
        uint32x2_t lo = vdup_n_u32(0);
        lo = vset_lane_u32(src_row[lut[0]], lo, 0);
        lo = vset_lane_u32(src_row[lut[1]], lo, 1);
        uint32x2_t hi = vdup_n_u32(0);
        hi = vset_lane_u32(src_row[lut[2]], hi, 0);
        hi = vset_lane_u32(src_row[lut[3]], hi, 1);
        uint32x4_t colors = xrgb8888_to_bgra32(vcombine_u32(lo, hi));
        if (attenuate) colors = attenuate_channels(colors, gain);
        vst1q_u32(out, colors);
    }
    for (; lut != end; lut++, out++) {
        const uint32_t color = src_row[*lut] | 0xff000000u;
        *out = attenuate ? attenuate_pixel(color, gain) : color;
    }
}

/* Columns repeating each source pixel `factor` times, walking forward or backward from `first`. */
typedef struct {
    uint32_t factor;
    uint32_t first;
    bool descending;
} column_run;

/* Accept factors 1-4 only when every lookup entry matches the uniform pattern exactly. */
static column_run detect_column_run(const uint32_t *col_lut_rev, uint32_t draw_w) {
    const column_run none = { 0, 0, false };
    if (draw_w < 2) return none;
    const uint32_t first = col_lut_rev[0];
    bool descending = false;
    uint32_t factor = 1;
    while (factor < draw_w && col_lut_rev[factor] == first) factor++;
    if (factor > 4 || factor >= draw_w) return none;
    if (col_lut_rev[factor] == first - 1u) descending = true;
    else if (col_lut_rev[factor] != first + 1u) return none;
    if (descending && (draw_w - 1u) / factor > first) return none;
    for (uint32_t i = 0; i < draw_w; i++) {
        const uint32_t step = i / factor;
        if (col_lut_rev[i] != (descending ? first - step : first + step)) return none;
    }
    const column_run run = { factor, first, descending };
    return run;
}

static inline __attribute__((always_inline)) void store_replicated(uint32_t *out, uint32x4_t colors, uint32_t factor) {
    switch (factor) {
        case 1: vst1q_u32(out, colors); break;
        case 2: {
            const uint32x4x2_t doubled = vzipq_u32(colors, colors);
            vst1q_u32(out, doubled.val[0]);
            vst1q_u32(out + 4, doubled.val[1]);
            break;
        }
        case 3: {
            const uint32x4x3_t tripled = { { colors, colors, colors } };
            vst3q_u32(out, tripled);
            break;
        }
        default: {
            const uint32x4x4_t quadrupled = { { colors, colors, colors, colors } };
            vst4q_u32(out, quadrupled);
            break;
        }
    }
}

/* Emit whole groups of four source pixels; returns output pixels written so a gather finishes the row. */
static inline __attribute__((always_inline)) uint32_t rgb565_run_row(uint32_t *out, const uint16_t *src_row,
    column_run run, uint32_t draw_w, uint32_t gain, bool attenuate)
{
    const uint32_t span = run.factor * 4u;
    const uint32_t groups = draw_w / span;
    for (uint32_t group = 0; group < groups; group++) {
        uint16x4_t px;
        if (run.descending) px = vrev64_u16(vld1_u16(src_row + run.first - group * 4u - 3u));
        else px = vld1_u16(src_row + run.first + group * 4u);
        uint32x4_t colors = rgb565x4_to_bgra(px);
        if (attenuate) colors = attenuate_channels(colors, gain);
        store_replicated(out + group * span, colors, run.factor);
    }
    return groups * span;
}

static inline __attribute__((always_inline)) uint32_t xrgb8888_run_row(uint32_t *out, const uint32_t *src_row,
    column_run run, uint32_t draw_w, uint32_t gain, bool attenuate)
{
    const uint32_t span = run.factor * 4u;
    const uint32_t groups = draw_w / span;
    for (uint32_t group = 0; group < groups; group++) {
        uint32x4_t px;
        if (run.descending) {
            const uint32x4_t loaded = vrev64q_u32(vld1q_u32(src_row + run.first - group * 4u - 3u));
            px = vextq_u32(loaded, loaded, 2);
        } else {
            px = vld1q_u32(src_row + run.first + group * 4u);
        }
        uint32x4_t colors = xrgb8888_to_bgra32(px);
        if (attenuate) colors = attenuate_channels(colors, gain);
        store_replicated(out + group * span, colors, run.factor);
    }
    return groups * span;
}

static inline __attribute__((always_inline)) void scale_neon_rgb565_impl(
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
    const uint8_t  *beam_rows,
    bool            rows_reversed)
{
    if (src == 0 || dst == 0 || col_lut_rev == 0 || row_lut == 0 ||
        src_stride_u16 == 0 || fb_w == 0 || fb_h == 0 || draw_w == 0 || draw_h == 0 ||
        draw_w > fb_w || draw_w > SCRATCH_ROW_PX || draw_h > fb_h || (uint64_t)dst_col0 + draw_w > fb_w ||
        (uint64_t)y_off + draw_h > fb_h) return;
    clear_outside_rows(dst, fb_w, fb_h, draw_h, y_off, rows_reversed);

    const bool effect_active = effect_mode == SCALE_EFFECT_SCANLINES;
    if (!effect_active) {
    const column_run run = detect_column_run(col_lut_rev, draw_w);
    bool have_prev = false;
    uint32_t prev_row = 0;
    for (uint32_t dr = 0; dr < draw_h; dr++) {

        uint32_t py = rows_reversed ? (fb_h - 1) - (y_off + dr) : (y_off + dr);


        uint32_t sr = row_lut[dr];
        const uint16_t *src_row = src + (uintptr_t)sr * src_stride_u16;


        uint32_t *dst_row = dst + (uintptr_t)py * fb_w;
        clear_row_margins(dst_row, fb_w, dst_col0, draw_w);
        const uint32_t gain = beam_gain(beam_rows, dr);
        if (have_prev && beam_rows == 0 && sr == prev_row) {
            memcpy(dst_row + dst_col0, scratch_row, (size_t)draw_w * sizeof(uint32_t));
            continue;
        }
        have_prev = true;
        prev_row = sr;
        uint32_t *out = scratch_row;
        uint32_t done = 0;
        if (gain != 255u) {
            if (run.factor) done = rgb565_run_row(out, src_row, run, draw_w, gain, true);
            rgb565_row(out + done, src_row, col_lut_rev + done, draw_w - done, gain, true);
        } else {
            if (run.factor) done = rgb565_run_row(out, src_row, run, draw_w, 255u, false);
            rgb565_row(out + done, src_row, col_lut_rev + done, draw_w - done, 255u, false);
        }
        memcpy(dst_row + dst_col0, scratch_row, (size_t)draw_w * sizeof(uint32_t));
    }
        return;
    }

    bool have_prev = false;
    uint32_t prev_row = 0;
    for (uint32_t dr = 0; dr < draw_h; dr++) {
        uint32_t py = rows_reversed ? (fb_h - 1) - (y_off + dr) : (y_off + dr);
        const uint32_t source_row = row_lut[dr];
        const bool dim_scanline = (source_row & 1u) != 0;
        const uint16_t *src_row = src + (uintptr_t)source_row * src_stride_u16;
        uint32_t *dst_row = dst + (uintptr_t)py * fb_w;
        clear_row_margins(dst_row, fb_w, dst_col0, draw_w);
        const uint32_t gain = beam_gain(beam_rows, dr);
        if (have_prev && beam_rows == 0 && source_row == prev_row) {
            memcpy(dst_row + dst_col0, scratch_row, (size_t)draw_w * sizeof(uint32_t));
            continue;
        }
        have_prev = true;
        prev_row = source_row;
        uint32_t *out = scratch_row;
        if (!dim_scanline) {
            if (gain != 255u) rgb565_row(out, src_row, col_lut_rev, draw_w, gain, true);
            else rgb565_row(out, src_row, col_lut_rev, draw_w, 255u, false);
            memcpy(dst_row + dst_col0, scratch_row, (size_t)draw_w * sizeof(uint32_t));
            continue;
        }
        uint32_t dc = 0;

        for (; dc + 3 < draw_w; dc += 4) {
            uint16x4_t px = vdup_n_u16(0);
            px = vset_lane_u16(src_row[col_lut_rev[dc + 0]], px, 0);
            px = vset_lane_u16(src_row[col_lut_rev[dc + 1]], px, 1);
            px = vset_lane_u16(src_row[col_lut_rev[dc + 2]], px, 2);
            px = vset_lane_u16(src_row[col_lut_rev[dc + 3]], px, 3);

            uint32x4_t bgra = rgb565x4_to_bgra(px);
            const uint32x4_t rgb_mask = vdupq_n_u32(0x00FFFFFFu);

            uint8x16_t bytes = vreinterpretq_u8_u32(bgra);
            uint16x8_t lo = vmovl_u8(vget_low_u8(bytes));
            uint16x8_t hi = vmovl_u8(vget_high_u8(bytes));
            uint8x16_t dimmed_bytes = vcombine_u8(
                vshrn_n_u16(vmulq_n_u16(lo, 3), 2),
                vshrn_n_u16(vmulq_n_u16(hi, 3), 2));
            const uint32x4_t dimmed = vreinterpretq_u32_u8(dimmed_bytes);
            uint32x4_t selected = vbslq_u32(rgb_mask, dimmed, bgra);
            if (gain != 255u) selected = attenuate_channels(selected, gain);
            vst1q_u32(out + dc, selected);
        }

        for (; dc < draw_w; dc++) {
            const uint32_t source_col = col_lut_rev[dc];
            uint16_t s = src_row[source_col];
            uint32_t r5 = (s >> 11) & 0x1F;
            uint32_t g6 = (s >> 5) & 0x3F;
            uint32_t b5 = s & 0x1F;
            uint32_t r = (r5 << 3) | (r5 >> 2);
            uint32_t g = (g6 << 2) | (g6 >> 4);
            uint32_t b = (b5 << 3) | (b5 >> 2);
            r = (r * 3) / 4;
            g = (g * 3) / 4;
            b = (b * 3) / 4;
            const uint32_t color = b | (g << 8) | (r << 16) | 0xFF000000u;
            out[dc] = gain != 255u ? attenuate_pixel(color, gain) : color;
        }
        memcpy(dst_row + dst_col0, scratch_row, (size_t)draw_w * sizeof(uint32_t));
    }
}

void scale_neon_rgb565_to_bgra32(
    const uint16_t *src, uint32_t src_stride_u16, uint32_t *dst,
    uint32_t fb_w, uint32_t fb_h, uint32_t draw_w, uint32_t draw_h,
    const uint32_t *col_lut_rev, const uint32_t *row_lut,
    uint32_t dst_col0, uint32_t y_off, uint32_t effect_mode, const uint8_t *beam_rows)
{
    scale_neon_rgb565_impl(src, src_stride_u16, dst, fb_w, fb_h, draw_w, draw_h,
        col_lut_rev, row_lut, dst_col0, y_off, effect_mode, beam_rows, true);
}

void scale_neon_rgb565_to_bgra32_upright(
    const uint16_t *src, uint32_t src_stride_u16, uint32_t *dst,
    uint32_t fb_w, uint32_t fb_h, uint32_t draw_w, uint32_t draw_h,
    const uint32_t *col_lut_rev, const uint32_t *row_lut,
    uint32_t dst_col0, uint32_t y_off, uint32_t effect_mode, const uint8_t *beam_rows)
{
    scale_neon_rgb565_impl(src, src_stride_u16, dst, fb_w, fb_h, draw_w, draw_h,
        col_lut_rev, row_lut, dst_col0, y_off, effect_mode, beam_rows, false);
}

static inline __attribute__((always_inline)) void scale_neon_xrgb8888_beam_impl(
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
    uint32_t        y_off,
    const uint8_t  *beam_rows,
    bool            rows_reversed)
{
    if (src == 0 || dst == 0 || col_lut_rev == 0 || row_lut == 0 ||
        src_stride_u32 == 0 || fb_w == 0 || fb_h == 0 || draw_w == 0 || draw_h == 0 ||
        draw_w > fb_w || draw_w > SCRATCH_ROW_PX || draw_h > fb_h || (uint64_t)dst_col0 + draw_w > fb_w ||
        (uint64_t)y_off + draw_h > fb_h) return;

    clear_outside_rows(dst, fb_w, fb_h, draw_h, y_off, rows_reversed);

    const column_run run = detect_column_run(col_lut_rev, draw_w);
    bool have_prev = false;
    uint32_t prev_row = 0;
    for (uint32_t dr = 0; dr < draw_h; dr++) {
        const uint32_t py = rows_reversed ? (fb_h - 1u) - (y_off + dr) : (y_off + dr);
        const uint32_t source_row = row_lut[dr];
        const uint32_t *src_row = src + (uintptr_t)source_row * src_stride_u32;
        uint32_t *dst_row = dst + (uintptr_t)py * fb_w;
        clear_row_margins(dst_row, fb_w, dst_col0, draw_w);
        const uint32_t gain = beam_gain(beam_rows, dr);
        if (have_prev && beam_rows == 0 && source_row == prev_row) {
            memcpy(dst_row + dst_col0, scratch_row, (size_t)draw_w * sizeof(uint32_t));
            continue;
        }
        have_prev = true;
        prev_row = source_row;
        uint32_t *out = scratch_row;
        uint32_t done = 0;
        if (gain != 255u) {
            if (run.factor) done = xrgb8888_run_row(out, src_row, run, draw_w, gain, true);
            xrgb8888_row(out + done, src_row, col_lut_rev + done, draw_w - done, gain, true);
        } else {
            if (run.factor) done = xrgb8888_run_row(out, src_row, run, draw_w, 255u, false);
            xrgb8888_row(out + done, src_row, col_lut_rev + done, draw_w - done, 255u, false);
        }
        memcpy(dst_row + dst_col0, scratch_row, (size_t)draw_w * sizeof(uint32_t));
    }
}

void scale_neon_xrgb8888_beam_to_bgra32(
    const uint32_t *src, uint32_t src_stride_u32, uint32_t *dst,
    uint32_t fb_w, uint32_t fb_h, uint32_t draw_w, uint32_t draw_h,
    const uint32_t *col_lut_rev, const uint32_t *row_lut,
    uint32_t dst_col0, uint32_t y_off, const uint8_t *beam_rows)
{
    scale_neon_xrgb8888_beam_impl(src, src_stride_u32, dst, fb_w, fb_h, draw_w, draw_h,
        col_lut_rev, row_lut, dst_col0, y_off, beam_rows, true);
}

void scale_neon_xrgb8888_beam_to_bgra32_upright(
    const uint32_t *src, uint32_t src_stride_u32, uint32_t *dst,
    uint32_t fb_w, uint32_t fb_h, uint32_t draw_w, uint32_t draw_h,
    const uint32_t *col_lut_rev, const uint32_t *row_lut,
    uint32_t dst_col0, uint32_t y_off, const uint8_t *beam_rows)
{
    scale_neon_xrgb8888_beam_impl(src, src_stride_u32, dst, fb_w, fb_h, draw_w, draw_h,
        col_lut_rev, row_lut, dst_col0, y_off, beam_rows, false);
}

void scale_neon_xrgb8888_to_bgra32(
    const uint32_t *src, uint32_t src_stride_u32, uint32_t *dst,
    uint32_t fb_w, uint32_t fb_h, uint32_t draw_w, uint32_t draw_h,
    const uint32_t *col_lut_rev, const uint32_t *row_lut,
    uint32_t dst_col0, uint32_t y_off)
{
    scale_neon_xrgb8888_beam_impl(src, src_stride_u32, dst, fb_w, fb_h,
        draw_w, draw_h, col_lut_rev, row_lut, dst_col0, y_off, 0, true);
}

void scale_neon_xrgb8888_to_bgra32_upright(
    const uint32_t *src, uint32_t src_stride_u32, uint32_t *dst,
    uint32_t fb_w, uint32_t fb_h, uint32_t draw_w, uint32_t draw_h,
    const uint32_t *col_lut_rev, const uint32_t *row_lut,
    uint32_t dst_col0, uint32_t y_off)
{
    scale_neon_xrgb8888_beam_impl(src, src_stride_u32, dst, fb_w, fb_h,
        draw_w, draw_h, col_lut_rev, row_lut, dst_col0, y_off, 0, false);
}

static inline void repeat_pixel(uint32_t *destination, uint32_t pixel, uint32_t count) {
    uint32_t index = 0;
    const uint32x4_t repeated = vdupq_n_u32(pixel);
    for (; index + 4 <= count; index += 4) vst1q_u32(destination + index, repeated);
    for (; index < count; index++) destination[index] = pixel;
}

/* Replicate converted pixels horizontally, then copy each enlarged row vertically. */
void prescale_neon_to_bgra32(
    const void *source, uint32_t source_stride_bytes,
    uint32_t source_width, uint32_t source_height, uint32_t bytes_per_pixel,
    uint32_t *destination, uint32_t destination_stride,
    uint32_t factor_x, uint32_t factor_y)
{
    if ((uint64_t)source_width * factor_x > SCRATCH_ROW_PX) return;
    for (uint32_t y = 0; y < source_height; y++) {
        const uint8_t *row = (const uint8_t *)source + (uintptr_t)y * source_stride_bytes;
        uint32_t *const target_row = destination + (uintptr_t)y * factor_y * destination_stride;
        uint32_t *output = scratch_row;
        uint32_t x = 0;
        for (; x + 4 <= source_width; x += 4) {
            const uint32x4_t colors = bytes_per_pixel == 2
                ? rgb565x4_to_bgra(vld1_u16((const uint16_t *)row + x))
                : vorrq_u32(vld1q_u32((const uint32_t *)row + x), vdupq_n_u32(0xff000000u));
            uint32_t *target = output + (uintptr_t)x * factor_x;
            switch (factor_x) {
                case 1: vst1q_u32(target, colors); break;
                case 2: {
                    const uint32x4x2_t doubled = vzipq_u32(colors, colors);
                    vst1q_u32(target, doubled.val[0]);
                    vst1q_u32(target + 4, doubled.val[1]);
                    break;
                }
                case 3: {
                    const uint32x4x3_t tripled = { { colors, colors, colors } };
                    vst3q_u32(target, tripled);
                    break;
                }
                case 4: {
                    const uint32x4x4_t quadrupled = { { colors, colors, colors, colors } };
                    vst4q_u32(target, quadrupled);
                    break;
                }
                default: {
                    uint32_t pixels[4];
                    vst1q_u32(pixels, colors);
                    for (uint32_t lane = 0; lane < 4; lane++) repeat_pixel(target + lane * factor_x, pixels[lane], factor_x);
                    break;
                }
            }
        }
        for (; x < source_width; x++) {
            uint32_t color;
            if (bytes_per_pixel == 2) {
                const uint16_t pixel = ((const uint16_t *)row)[x];
                const uint32_t r = (pixel >> 11) & 31;
                const uint32_t g = (pixel >> 5) & 63;
                const uint32_t b = pixel & 31;
                color = 0xff000000u | (((r << 3) | (r >> 2)) << 16)
                    | (((g << 2) | (g >> 4)) << 8) | (b << 3) | (b >> 2);
            } else {
                color = ((const uint32_t *)row)[x] | 0xff000000u;
            }
            repeat_pixel(output + x * factor_x, color, factor_x);
        }
        for (uint32_t copy = 0; copy < factor_y; copy++) {
            memcpy(target_row + (uintptr_t)copy * destination_stride, scratch_row, (size_t)source_width * factor_x * sizeof(uint32_t));
        }
    }
}

/* Scale eight interleaved channel bytes by gain/255 with truncation. */
static inline uint8x8_t scale_channel_bytes(uint8x8_t channel, uint8x8_t gain) {
    const uint16x8_t product = vmull_u8(channel, gain);
    const uint16x8_t biased = vaddq_u16(vaddq_u16(product, vdupq_n_u16(1)), vshrq_n_u16(product, 8));
    return vshrn_n_u16(biased, 8);
}

/* Copy rows from blurred source width into opaque, beam-attenuated destination rows. */
void crt_rows_neon_to_bgra32(
    const uint32_t *src, uint32_t src_pitch_px, uint32_t width,
    uint32_t *dst, uint32_t dst_stride_px, uint32_t draw_h,
    const uint32_t *row_lut, const uint8_t *beam_rows)
{
    for (uint32_t y = 0; y < draw_h; y++) {
        const uint32_t *in = src + (uintptr_t)row_lut[y] * src_pitch_px;
        uint32_t *out = dst + (uintptr_t)y * dst_stride_px;
        const uint32_t gain = beam_gain(beam_rows, y);
        uint32_t x = 0;
        if (gain == 255u) {
            const uint32x4_t opaque = vdupq_n_u32(0xff000000u);
            for (; x + 4 <= width; x += 4) vst1q_u32(out + x, vorrq_u32(vld1q_u32(in + x), opaque));
            for (; x < width; x++) out[x] = in[x] | 0xff000000u;
            continue;
        }
        const uint8x8_t gain_bytes = vdup_n_u8((uint8_t)gain);
        for (; x + 8 <= width; x += 8) {
            const uint8x8x4_t px = vld4_u8((const uint8_t *)(in + x));
            uint8x8x4_t result;
            result.val[0] = scale_channel_bytes(px.val[0], gain_bytes);
            result.val[1] = scale_channel_bytes(px.val[1], gain_bytes);
            result.val[2] = scale_channel_bytes(px.val[2], gain_bytes);
            result.val[3] = vdup_n_u8(0xff);
            vst4_u8((uint8_t *)(out + x), result);
        }
        for (; x < width; x++) out[x] = attenuate_pixel(in[x], gain);
    }
}
