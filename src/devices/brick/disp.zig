//! Sets the Brick backlight through the sunxi display engine (`/dev/disp`).

const std = @import("std");
const linux = std.os.linux;

/// Sets the LCD backlight level (0..255) of screen 0.
pub const DISP_LCD_SET_BRIGHTNESS = 0x102;

/// Sets screen 0's backlight to `level`.
pub fn setBrightness(fd: i32, level: u32) error{Ioctl}!void {
    // The BSP reads a four-word argument array: screen, value, unused, unused.
    var args = [4]usize{ 0, level, 0, 0 };
    if (@as(isize, @bitCast(linux.ioctl(fd, DISP_LCD_SET_BRIGHTNESS, @intFromPtr(&args)))) < 0) return error.Ioctl;
}
