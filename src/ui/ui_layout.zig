//! Shared integer UI geometry and minimum display fit.

const Layout = @This();

screen_width: u32,
screen_height: u32,
scale: u8,
viewport_width: u32,
viewport_height: u32,
origin_x: u32,
origin_y: u32,

/// Content states have the same header and footer. A dialog replaces the row.
pub const ContentState = enum { row, dialog };
/// Defines header height in design units.
pub const header_height: u32 = 32;
/// Defines footer height in design units.
pub const footer_height: u32 = 28;
/// Defines minimum row height in design units.
pub const content_row_height: u32 = 22;
/// Defines required dialog height in design units.
pub const largest_dialog_height: u32 = 180;
/// Defines minimum content width in design units.
pub const min_viewport_width: u32 = 320;
/// Defines viewport height required by the largest content state.
pub const min_viewport_height: u32 = header_height + footer_height + @max(content_row_height, largest_dialog_height);
/// List row pitch and body font size, in 1× units.
pub const row_pitch: u32 = 22;
/// Defines body font size in design units.
pub const body_font: u32 = 16;

/// Chooses a fitting scale and centers any remaining physical pixels.
pub fn init(screen_width: u32, screen_height: u32, requested: ?u8, default_scale: u8) Layout {
    const base = Layout{
        .screen_width = screen_width,
        .screen_height = screen_height,
        .scale = 1,
        .viewport_width = screen_width,
        .viewport_height = screen_height,
        .origin_x = 0,
        .origin_y = 0,
    };
    const chosen = if (requested) |candidate|
        (if (base.fits(candidate)) candidate else default_scale)
    else
        default_scale;
    // Device defaults must fit their panels. Keep division defined for malformed configs.
    const scale = if (base.fits(chosen)) chosen else @as(u8, 1);
    const width = screen_width / scale;
    const height = screen_height / scale;
    return .{
        .screen_width = screen_width,
        .screen_height = screen_height,
        .scale = scale,
        .viewport_width = width,
        .viewport_height = height,
        .origin_x = (screen_width - width * scale) / 2,
        .origin_y = (screen_height - height * scale) / 2,
    };
}

/// Reports whether both row and dialog layouts fit at the requested scale.
pub fn fits(self: Layout, scale: u8) bool {
    return self.fitsState(scale, .row) and self.fitsState(scale, .dialog);
}

/// Checks one active content state in design units. Dialogs replace list rows.
pub fn fitsState(self: Layout, scale: u8, state: ContentState) bool {
    if (scale == 0) return false;
    const content_height = switch (state) {
        .row => content_row_height,
        .dialog => largest_dialog_height,
    };
    return self.screen_width / scale >= min_viewport_width and
        self.screen_height / scale >= header_height + content_height + footer_height;
}

/// Converts design units to physical pixels at the selected scale.
pub fn px(self: Layout, units: u32) u32 {
    return units * @as(u32, self.scale);
}

const ModuleTestOwner = @This();

/// Exposes required internals only to regression test builds.
pub const TestAccess = if (@import("builtin").is_test) struct {
    /// Provides the original declaration for regression tests.
    pub const Layout = ModuleTestOwner.Layout;
} else struct {};
