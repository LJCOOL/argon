






































#include <arm_neon.h>
#include <stdint.h>

#include "scale_neon.h"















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
    uint32_t        y_off)
{
    for (uint32_t dr = 0; dr < draw_h; dr++) {

        uint32_t py = (fb_h - 1) - (y_off + dr);


        uint32_t sr = row_lut[dr];
        const uint16_t *src_row = src + (uintptr_t)sr * src_stride_u16;


        uint32_t *dst_row = dst + (uintptr_t)py * fb_w;

        uint32_t dc = 0;








        for (; dc + 3 < draw_w; dc += 4) {






            uint16x4_t px = vdup_n_u16(0);
            px = vset_lane_u16(src_row[col_lut_rev[dc + 0]], px, 0);
            px = vset_lane_u16(src_row[col_lut_rev[dc + 1]], px, 1);
            px = vset_lane_u16(src_row[col_lut_rev[dc + 2]], px, 2);
            px = vset_lane_u16(src_row[col_lut_rev[dc + 3]], px, 3);

            uint32x4_t bgra = rgb565x4_to_bgra(px);








            vst1q_u32(dst_row + dst_col0 + dc, bgra);
        }


        for (; dc < draw_w; dc++) {
            uint16_t s   = src_row[col_lut_rev[dc]];

            uint32_t r5 = (s >> 11) & 0x1F;
            uint32_t g6 = (s >>  5) & 0x3F;
            uint32_t b5 =  s        & 0x1F;
            uint32_t r  = (r5 << 3) | (r5 >> 2);
            uint32_t g  = (g6 << 2) | (g6 >> 4);
            uint32_t b  = (b5 << 3) | (b5 >> 2);
            dst_row[dst_col0 + dc] = b | (g << 8) | (r << 16) | 0xFF000000u;
        }
    }
}
