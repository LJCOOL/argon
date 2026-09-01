//! Provides deterministic framebuffer ABI values.

const std = @import("std");

/// Mirrors framebuffer information for host tests.
pub const FbVarScreenInfo = extern struct {
    /// Stores visible framebuffer width in pixels.
    xres: u32 = 0,
    /// Stores visible framebuffer height in pixels.
    yres: u32 = 0,
    /// Stores virtual framebuffer width in pixels.
    xres_virtual: u32 = 0,
    /// Stores virtual framebuffer height in pixels.
    yres_virtual: u32 = 0,
    /// Stores horizontal display offset in pixels.
    xoffset: u32 = 0,
    /// Stores vertical display offset in pixels.
    yoffset: u32 = 0,
    /// Stores color depth in pixel bits.
    bits_per_pixel: u32 = 0,
    /// Preserves Linux framebuffer ABI padding bytes.
    _pad: [28]u8 = undefined,
};

/// Provides host-test variable-screen-info ioctl number.
pub const FBIOGET_VSCREENINFO: u32 = 0;
/// Provides host-test framebuffer-pan ioctl number.
pub const FBIOPAN_DISPLAY: u32 = 0;
/// Provides host-test immediate-activation flag.
pub const FB_ACTIVATE_NOW: u32 = 0;
