//! Binds the display module's framebuffer pages to the XU panel geometry for the XU CPU presenters.

const rotate_blit = @import("rotate_blit.zig");
const panel_order = @import("../panel_order.zig");
const pages_mod = @import("../display/pages.zig");

const physical = panel_order.physicalSize(rotate_blit.panel_orientation, rotate_blit.logical_width, rotate_blit.logical_height);

/// Reads screen info, pans, and exposes the mapped framebuffer memory.
pub const Fb = pages_mod.Fb;
/// Owns a real `/dev/fb0` mapping for production use.
pub const System = pages_mod.System;

/// Tracks the XU framebuffer pages; `present` and `blit` rotate logical frames into them.
pub const Pages = struct {
    layout: pages_mod.Pages,

    /// Reports where `present` put a frame.
    pub const Presented = pages_mod.Pages.Presented;

    /// Validates the panel geometry, or returns null when it does not match the XU panel.
    pub fn probe(fb: Fb) ?Pages {
        return .{ .layout = pages_mod.Pages.probe(fb, physical.w, physical.h) orelse return null };
    }

    /// Reports whether two pages exist and panning is still trusted.
    pub fn isDouble(self: *const Pages) bool {
        return self.layout.double;
    }

    /// Stops panning for the rest of this layout's life.
    pub fn forceSingle(self: *Pages) void {
        self.layout.double = false;
    }

    /// Gives the bytes of one page.
    pub fn pageBytes(self: *const Pages) usize {
        return self.layout.page_bytes;
    }

    /// Returns one page's pixels as 32-bit words.
    pub fn page(self: *const Pages, fb: Fb, index: u32) []u32 {
        return self.layout.page(fb, index);
    }

    /// Rotates a logical frame into the back page and pans to it, or into the shown page when single-buffered.
    pub fn present(self: *Pages, fb: Fb, logical: []const u32) Presented {
        return self.layout.present(fb, Rotate{ .logical = logical });
    }

    /// Rotates a logical frame into one page.
    pub fn blit(self: *const Pages, fb: Fb, index: u32, logical: []const u32) void {
        self.layout.fill(fb, index, Rotate{ .logical = logical });
    }
};

const Rotate = struct {
    logical: []const u32,

    pub fn write(self: Rotate, dst: []u32, stride_px: u32, _: usize) void {
        rotate_blit.copy(rotate_blit.panel_orientation, self.logical, rotate_blit.logical_width, rotate_blit.logical_height, dst, stride_px);
    }
};
