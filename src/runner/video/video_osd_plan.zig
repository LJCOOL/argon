//! Plans which on-screen display tile is visible and where it sits.

const device = @import("device");
const z2d = @import("z2d");
const osd = @import("osd");
const UiLayout = @import("ui_layout");
const video_state = @import("video_state.zig");

const request_types = device.frame_request;

/// Describes an OSD tile and its logical position.
pub const OsdTile = struct {
    /// Borrows ARGB tile pixels.
    pixels: []const z2d.pixel.ARGB,
    /// Gives the tile width in pixels.
    width: u32,
    /// Gives the visible tile height in pixels.
    height: u32,
    /// Gives the left edge in logical pixels.
    logical_x: u32,
    /// Gives the top edge in logical pixels.
    logical_y: u32,
};

/// Classifies the OSD for the current frame.
pub const OsdState = union(enum) {
    /// No OSD is active.
    inactive,
    /// The tile sits below the screen.
    offscreen: OsdTile,
    /// The tile is drawn, clipped to the screen.
    visible: OsdTile,
    /// The tile could not be rendered.
    unavailable,
};

/// Classifies a tile as offscreen or clips it to the visible screen.
pub fn osdStateForTile(tile: OsdTile) OsdState {
    if (tile.logical_y >= device.config.screen_height) return .{ .offscreen = tile };

    var visible_tile = tile;
    visible_tile.height = @min(tile.height, device.config.screen_height - tile.logical_y);
    return .{ .visible = visible_tile };
}

/// Returns the active OSD plan, rendering missing tiles; `requested_ui_scale` selects layout.
pub fn activeOsdState(requested_ui_scale: ?u8) OsdState {
    const framebuffer = &video_state.current().framebuffer;
    if (!osd.osdShouldRender()) return .inactive;
    const ui_layout = UiLayout.init(device.config.screen_width, device.config.screen_height, requested_ui_scale, device.config.default_ui_scale);
    osd.ensureLayout(ui_layout);
    if (!osd.usesLegacyFlipTiles(ui_layout)) {
        if (osd.get().active_osd == .none) return .inactive;
        const kind = osd.getActiveCardType();
        const level = if (kind == .disc) osd.get().disc_num_cache else osd.get().osd_level_cache;
        const tile = osd.renderLayoutTile(framebuffer.g_io, framebuffer.g_allocator, ui_layout, kind, level, framebuffer.g_osd_bg, framebuffer.g_osd_fg, framebuffer.g_osd_accent);
        const pos = osd.layoutTilePosition(ui_layout, kind, osd.get().anim_t, osd.get().anim_state != .dismissing);
        return osdStateForTile(.{
            .pixels = tile.pixels,
            .width = tile.width,
            .height = tile.height,
            .logical_x = pos.x,
            .logical_y = pos.y,
        });
    }
    switch (osd.get().active_osd) {
        .volume, .brightness, .disc, .warning, .control_layout => {
            if (!osd.get().strip_tile_ready) {
                const card_type = osd.getActiveCardType();
                const level = if (card_type == .disc) osd.get().disc_num_cache else osd.get().osd_level_cache;
                osd.renderStripTile(framebuffer.g_io, framebuffer.g_allocator, card_type, level, framebuffer.g_osd_bg, framebuffer.g_osd_fg, framebuffer.g_osd_accent);
            }
            if (!osd.get().strip_tile_ready) return .unavailable;
            const logical_y = osd.getAnimatedStripY(osd.get().anim_t, osd.get().anim_state != .dismissing);
            const tile = OsdTile{
                .pixels = osd.strip_tile[0..],
                .width = osd.STRIP_W,
                .height = osd.STRIP_H,
                .logical_x = 0,
                .logical_y = logical_y,
            };
            return osdStateForTile(tile);
        },
        .hints => {
            if (!osd.get().hints_card_tile_ready) {
                osd.renderCardTile(framebuffer.g_io, framebuffer.g_allocator, .hints, 0, framebuffer.g_osd_bg, framebuffer.g_osd_fg, framebuffer.g_osd_accent);
            }
            if (!osd.get().hints_card_tile_ready) return .unavailable;
            const logical_y = osd.getAnimatedHintsCardY(osd.get().anim_t, osd.get().anim_state != .dismissing);
            const tile = OsdTile{
                .pixels = osd.hints_card_tile[0..],
                .width = osd.HINTS_CARD_TILE_W,
                .height = osd.HINTS_CARD_TILE_H,
                .logical_x = HINTS_CARD_X_LOGICAL,
                .logical_y = logical_y,
            };
            return osdStateForTile(tile);
        },
        .settings => {
            if (!osd.get().settings_card_tile_ready) {
                osd.renderCardTile(framebuffer.g_io, framebuffer.g_allocator, .settings, 0, framebuffer.g_osd_bg, framebuffer.g_osd_fg, framebuffer.g_osd_accent);
            }
            if (!osd.get().settings_card_tile_ready) return .unavailable;
            const logical_y = osd.getAnimatedSettingsCardY(osd.get().anim_t, osd.get().anim_state != .dismissing);
            const tile = OsdTile{
                .pixels = osd.settings_card_tile[0..],
                .width = osd.SETTINGS_CARD_TILE_W,
                .height = osd.SETTINGS_CARD_TILE_H,
                .logical_x = SETTINGS_CARD_X_LOGICAL,
                .logical_y = logical_y,
            };
            return osdStateForTile(tile);
        },
        .none => return .inactive,
    }
}

/// Reports whether the OSD plan needs a presenter layer.
pub fn osdLayerRequired(state: OsdState) bool {
    return switch (state) {
        .inactive, .offscreen => false,
        .visible, .unavailable => true,
    };
}

/// Returns the tile when the plan is visible.
pub fn visibleOsdTile(state: OsdState) ?OsdTile {
    return switch (state) {
        .visible => |tile| tile,
        .inactive, .offscreen, .unavailable => null,
    };
}

/// Returns the logical rectangle for a tile, or null.
pub fn tileRect(tile: ?OsdTile) ?request_types.Rect {
    const visible = tile orelse return null;
    return .{ .x = visible.logical_x, .y = visible.logical_y, .width = visible.width, .height = visible.height };
}

/// Returns the logical rectangle of the fast-forward badge.
pub fn badgeRect() request_types.Rect {
    return .{ .x = FF_BADGE_X, .y = FF_BADGE_Y, .width = osd.FF_BADGE_W, .height = osd.BADGE_H };
}

/// Gives the hints card left edge in logical pixels.
pub const HINTS_CARD_X_LOGICAL: u32 = (device.config.screen_width - osd.HINTS_CARD_TILE_W) / 2;

/// Gives the settings card left edge in logical pixels.
pub const SETTINGS_CARD_X_LOGICAL: u32 = (device.config.screen_width - osd.SETTINGS_CARD_W) / 2;

/// Gives the card top edge in logical pixels.
pub const CARD_Y_LOGICAL: u32 = device.config.screen_height - osd.CARD_MARGIN_BOTTOM - osd.CARD_H;

/// Places the badge's left edge 8 px in from the right of a `screen_width` screen, but no further
/// right than 664, where it sits on Flip and Brick.
pub fn badgeX(screen_width: u32) u32 {
    return @min(664, screen_width - osd.FF_BADGE_W - 8);
}

/// Gives the badge left edge in logical pixels.
pub const FF_BADGE_X: u32 = badgeX(device.config.screen_width);

/// Gives the badge top edge in logical pixels.
pub const FF_BADGE_Y: u32 = 8;
