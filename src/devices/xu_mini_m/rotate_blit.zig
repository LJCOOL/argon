//! Names the XU Mini M panel geometry; the rotate copy itself lives in the display module.

const PanelOrientation = @import("../config.zig").PanelOrientation;
const rotate = @import("../display/rotate.zig");

// The shared code sees an upright logical screen (device config `panel_orientation = .upright`);
// the quarter turn below is private to the XU presenters.
const xu_config = @import("../xu_mini_m.zig").config;

/// Gives the XU Mini M logical screen width in pixels.
pub const logical_width: u32 = xu_config.screen_width;
/// Gives the XU Mini M logical screen height in pixels.
pub const logical_height: u32 = xu_config.screen_height;
/// Gives the physical panel turn relative to the logical screen; used only by the XU presenters.
pub const panel_orientation: PanelOrientation = .rotated_90;

/// Copies a logical image into panel order; see `display/rotate.zig`.
pub const copy = rotate.copy;
