//! Describes the XU Mini M's screen to the shared framebuffer presenters.

const display = @import("../display/display.zig");
const xu = @import("../xu_mini_m.zig");

/// Gives the logical screen width in pixels.
pub const width: u32 = xu.config.screen_width;
/// Gives the logical screen height in pixels.
pub const height: u32 = xu.config.screen_height;
/// Gives the UI scale the OSD layer is sized for.
pub const ui_scale: u8 = xu.config.default_ui_scale;
/// Prefixes presenter log lines.
pub const log_name = "xu";
/// Puts upright frames on the quarter-turned panel.
pub const Display = display.Display(xu.config.panel_orientation);
/// Reports that frames can be presented synchronously onto the one shown page when the framebuffer
/// cannot hold more (the XU's fb is a single 480x640 page): the RGA writes it in a few ms.
pub const presents_single_page = true;

/// Opens the process's DRM screen when it has one, else fbdev; the RGA turns and scales either way.
pub fn open() display.Error!Display {
    if (xu.shared_screen.current()) |shared| return Display.openFb(shared, xu.displayRotator());
    // display-owner-exception: the XU presenters open their own display-owner mapping through Display.open
    return Display.open(xu.config.fb_device, xu.displayRotator());
}

/// Checks RGA blending against the CPU; `scratch` holds one screen of pixels.
pub fn selfCheckBlend(scratch: []u32) void {
    _ = xu.display_rotator.selfCheckBlend(scratch);
}
