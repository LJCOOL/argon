//! Defines coverflow geometry and card rendering.

const z2d = @import("z2d");
const art_mod = @import("art");
const art_placeholder = @import("art_placeholder");
const atlas = @import("atlas");

const SCREEN_W: u32 = 752;
const SCREEN_H: u32 = 560;

/// Sets vertical cover panel origin.
pub const VERT_PANEL_X: i32 = 452;

/// Sets vertical cover panel width.
pub const VERT_PANEL_W: u32 = 300;

/// Sets vertical cover panel height.
pub const VERT_PANEL_H: u32 = 560;

/// Matches vertical artwork width.
pub const VERT_CARD_W: u32 = art_mod.CARD_SEL_W;
/// Matches vertical artwork height.
pub const VERT_CARD_H: u32 = art_mod.CARD_SEL_H;

const VERT_GAP: i32 = 16;

/// Sets vertical selected-card position.
pub const VERT_SEL_Y: i32 = 100;

/// Sets vertical preceding-card position.
pub const VERT_ABOVE_Y: i32 = VERT_SEL_Y - VERT_GAP - @as(i32, @intCast(VERT_CARD_H));

/// Sets vertical following-card position.
pub const VERT_BELOW_Y: i32 = VERT_SEL_Y + @as(i32, @intCast(VERT_CARD_H)) + VERT_GAP;

/// Gives vertical card movement distance.
pub const VERT_CARD_STEP: i32 = VERT_BELOW_Y - VERT_SEL_Y;

/// Gives vertical interpolation speed.
pub const VERT_LERP_SPEED: f32 = 40.0;

/// Sets save-browser panel origin.
pub const SS_PANEL_X: i32 = 300;

/// Sets save-browser panel width.
pub const SS_PANEL_W: u32 = 452;

/// Sets save-browser panel height.
pub const SS_PANEL_H: u32 = 560;

/// Sets save-browser card width.
pub const SS_CARD_W: u32 = 412;

/// Sets save-browser card height.
pub const SS_CARD_H: u32 = 307;

const SS_GAP: i32 = 16;

/// Sets save-browser selected-card position.
pub const SS_SEL_Y: i32 = 126;

/// Sets save-browser preceding-card position.
pub const SS_ABOVE_Y: i32 = SS_SEL_Y - SS_GAP - @as(i32, @intCast(SS_CARD_H));

/// Sets save-browser following-card position.
pub const SS_BELOW_Y: i32 = SS_SEL_Y + @as(i32, @intCast(SS_CARD_H)) + SS_GAP;

/// Gives save-browser card movement distance.
pub const SS_CARD_STEP: i32 = SS_BELOW_Y - SS_SEL_Y;

fn blitCard(
    dst_sfc: *z2d.Surface,
    art_pixels: []const u8,
    card_w: u32,
    card_h: u32,
    source_is_software_rotated: bool,
    dest_x: i32,
    dest_y: i32,
) void {
    const expected_byte_len = @as(usize, card_w) * @as(usize, card_h) * 4;
    if (art_pixels.len != expected_byte_len) return;

    const art_argb_aligned = @as([*]const z2d.pixel.ARGB, @ptrCast(@alignCast(art_pixels.ptr)))[0 .. art_pixels.len / @sizeOf(z2d.pixel.ARGB)];

    var art_sfc: z2d.Surface = .{ .image_surface_argb = .{
        .buf = @constCast(art_argb_aligned),
        .width = @intCast(card_w),
        .height = @intCast(card_h),
    } };

    if (atlas.pixelTarget() == .hardware and source_is_software_rotated) {
        const source = @as([*]const z2d.pixel.ARGB, @ptrCast(@alignCast(art_pixels.ptr)))[0 .. art_pixels.len / @sizeOf(z2d.pixel.ARGB)];
        const dst_buf = dst_sfc.image_surface_argb.buf;
        for (0..card_h) |logical_y| {
            for (0..card_w) |logical_x| {
                const dst_x = dest_x + @as(i32, @intCast(logical_x));
                const dst_y = dest_y + @as(i32, @intCast(logical_y));
                if (dst_x < 0 or dst_y < 0 or dst_x >= @as(i32, @intCast(SCREEN_W)) or dst_y >= @as(i32, @intCast(SCREEN_H))) continue;

                const source_x = card_w - 1 - @as(u32, @intCast(logical_x));
                const source_y = card_h - 1 - @as(u32, @intCast(logical_y));
                const src = source[@as(usize, source_y) * card_w + source_x];
                if (src.a == 0) continue;
                const dst_index = @as(usize, @intCast(dst_y)) * SCREEN_W + @as(usize, @intCast(dst_x));
                if (src.a == 0xFF) {
                    dst_buf[dst_index] = src;
                } else {
                    dst_sfc.compositeStride(dst_x, dst_y, 1, src.asPixel(), .src_over, 255);
                }
            }
        }
        return;
    }

    const destination = atlas.sourceRectOrigin(atlas.pixelTarget(), SCREEN_W, SCREEN_H, dest_x, dest_y, card_w, card_h);
    dst_sfc.composite(&art_sfc, .src_over, destination.x, destination.y, .{});
}

/// Renders artwork and optionally fills cache misses with title placeholders.
pub fn renderVerticalCoverPanel(
    sfc: *z2d.Surface,
    pixels: []u32,
    screen_width: u32,
    roms: anytype,
    current_pos: f32,
    selected: usize,
    art_cache: ?*const art_mod.ArtCache,
    placeholder_style: art_placeholder.Style,
    allow_placeholders: bool,
    media_x: f64,
) void {
    if (roms.len == 0) return;
    const sel: usize = @min(selected, roms.len - 1);

    const offset: f32 = current_pos - @as(f32, @floatFromInt(sel));
    const pixel_offset_y: i32 = @intFromFloat(offset * @as(f32, @floatFromInt(VERT_CARD_STEP)));

    const dest_x: i32 = @intFromFloat(@as(f64, @floatFromInt(VERT_PANEL_X + @as(i32, @intCast((VERT_PANEL_W - VERT_CARD_W) / 2)))) + media_x);

    if (sel > 0) {
        const above_idx = sel - 1;
        const dest_y = VERT_ABOVE_Y - pixel_offset_y;
        renderVerticalCard(sfc, pixels, screen_width, roms[above_idx], above_idx, dest_x, dest_y, art_cache, placeholder_style, allow_placeholders);
    }

    if (sel + 1 < roms.len) {
        const below_idx = sel + 1;
        const dest_y = VERT_BELOW_Y - pixel_offset_y;
        renderVerticalCard(sfc, pixels, screen_width, roms[below_idx], below_idx, dest_x, dest_y, art_cache, placeholder_style, allow_placeholders);
    }

    {
        const dest_y = VERT_SEL_Y - pixel_offset_y;
        renderVerticalCard(sfc, pixels, screen_width, roms[sel], sel, dest_x, dest_y, art_cache, placeholder_style, allow_placeholders);
    }
}

fn renderVerticalCard(
    sfc: *z2d.Surface,
    pixels: []u32,
    screen_width: u32,
    rom: anytype,
    rom_index: usize,
    dest_x: i32,
    dest_y: i32,
    art_cache: ?*const art_mod.ArtCache,
    placeholder_style: art_placeholder.Style,
    allow_placeholder: bool,
) void {
    if (art_cache) |cache| {
        if (cache.getPixels(rom_index, rom.file_path)) |art_pixels| {
            blitCard(sfc, art_pixels, VERT_CARD_W, VERT_CARD_H, true, dest_x, dest_y);
            return;
        }
        if (cache.hasEntry(rom_index, rom.file_path)) {
            art_placeholder.render(pixels, screen_width, SCREEN_H, rom.display_name, dest_x, dest_y, placeholder_style);
            return;
        }
    }

    if (allow_placeholder) {
        art_placeholder.render(pixels, screen_width, SCREEN_H, rom.display_name, dest_x, dest_y, placeholder_style);
    }
}

/// Renders neighboring screenshot cards around selection.
pub fn renderSaveBrowserCoverflow(
    sfc: *z2d.Surface,
    slots: anytype,
    current_pos: f32,
    selected: usize,
    getPixelsFn: *const fn (usize) ?[]const u8,
    media_x: f64,
) void {
    if (slots.len == 0) return;
    const sel: usize = @min(selected, slots.len - 1);

    const offset: f32 = current_pos - @as(f32, @floatFromInt(sel));
    const pixel_offset_y: i32 = @intFromFloat(offset * @as(f32, @floatFromInt(SS_CARD_STEP)));

    const dest_x: i32 = @intFromFloat(@as(f64, @floatFromInt(SS_PANEL_X + @as(i32, @intCast((SS_PANEL_W - SS_CARD_W) / 2)))) + media_x);

    if (sel > 0) {
        const dest_y = SS_ABOVE_Y - pixel_offset_y;
        if (getPixelsFn(sel - 1)) |pixels| {
            blitCard(sfc, pixels, SS_CARD_W, SS_CARD_H, false, dest_x, dest_y);
        }
    }

    if (sel + 1 < slots.len) {
        const dest_y = SS_BELOW_Y - pixel_offset_y;
        if (getPixelsFn(sel + 1)) |pixels| {
            blitCard(sfc, pixels, SS_CARD_W, SS_CARD_H, false, dest_x, dest_y);
        }
    }

    {
        const dest_y = SS_SEL_Y - pixel_offset_y;
        if (getPixelsFn(sel)) |pixels| {
            blitCard(sfc, pixels, SS_CARD_W, SS_CARD_H, false, dest_x, dest_y);
        }
    }
}
