//! Wraps the framebuffer operations the XU CPU presenters use, so host tests can supply memory.

const std = @import("std");
const builtin = @import("builtin");
const linux = std.os.linux;
const fb_mod = @import("fb");
const rotate_blit = @import("rotate_blit.zig");
const panel_order = @import("../panel_order.zig");

const physical = panel_order.physicalSize(rotate_blit.panel_orientation, rotate_blit.logical_width, rotate_blit.logical_height);

/// Reads screen info, pans, and exposes the mapped framebuffer memory.
pub const Fb = struct {
    context: *anyopaque,
    getVarFn: *const fn (context: *anyopaque, out: *fb_mod.FbVarScreenInfo) bool,
    panFn: *const fn (context: *anyopaque, info: *const fb_mod.FbVarScreenInfo) bool,
    /// Holds every mapped page.
    mapped: []u8,
    /// Gives the row stride in bytes.
    line_length: u32,

    /// Reads the variable screen info; returns false when the ioctl fails.
    pub fn getVar(self: Fb, out: *fb_mod.FbVarScreenInfo) bool {
        return self.getVarFn(self.context, out);
    }

    /// Requests a pan to `info.yoffset`; returns false when the driver refuses.
    pub fn pan(self: Fb, info: *const fb_mod.FbVarScreenInfo) bool {
        return self.panFn(self.context, info);
    }
};

/// Describes how frames reach the panel for one presenter session.
pub const Pages = struct {
    /// Gives the bytes of one page.
    page_bytes: usize,
    /// Reports whether two pages exist and panning is still trusted.
    double: bool,
    /// Gives the page currently on screen.
    displayed: u1,
    /// Keeps the screen info used for pan requests.
    info: fb_mod.FbVarScreenInfo,

    /// Validates the panel geometry and returns the page layout, or null when it does not match the XU panel.
    pub fn probe(fb: Fb) ?Pages {
        var info: fb_mod.FbVarScreenInfo = undefined;
        if (!fb.getVar(&info)) return null;
        if (info.xres != physical.w or info.yres != physical.h or info.bits_per_pixel != 32) return null;
        if (fb.line_length < physical.w * 4 or fb.line_length % 4 != 0) return null;
        const page_bytes = @as(usize, fb.line_length) * info.yres;
        if (fb.mapped.len < page_bytes) return null;
        const double = info.yres_virtual >= 2 * info.yres and fb.mapped.len >= 2 * page_bytes;
        const displayed: u1 = if (double and info.yoffset == info.yres) 1 else 0;
        return .{ .page_bytes = page_bytes, .double = double, .displayed = displayed, .info = info };
    }

    /// Returns one page's pixels as 32-bit words.
    pub fn page(self: *const Pages, fb: Fb, index: u32) []u32 {
        const bytes = fb.mapped[@as(usize, index) * self.page_bytes ..][0..self.page_bytes];
        return @alignCast(std.mem.bytesAsSlice(u32, bytes));
    }

    /// Reports where `present` put a frame.
    pub const Presented = struct {
        /// Gives the page now on screen.
        page: u1,
        /// Reports that this call switched to single buffering after a failed pan.
        fell_back: bool = false,
    };

    /// Rotates a logical frame into the back page and pans to it, or into the shown page when single-buffered.
    /// A failed pan switches this layout to single buffering and rewrites the shown page.
    pub fn present(self: *Pages, fb: Fb, logical: []const u32) Presented {
        if (!self.double) {
            self.blit(fb, self.displayed, logical);
            return .{ .page = self.displayed };
        }
        const target = self.displayed ^ 1;
        self.blit(fb, target, logical);
        self.info.yoffset = @as(u32, target) * self.info.yres;
        if (fb.pan(&self.info)) {
            self.displayed = target;
            return .{ .page = target };
        }
        self.double = false;
        self.blit(fb, self.displayed, logical);
        return .{ .page = self.displayed, .fell_back = true };
    }

    /// Rotates a logical frame into one page.
    pub fn blit(self: *const Pages, fb: Fb, index: u32, logical: []const u32) void {
        rotate_blit.copy(rotate_blit.panel_orientation, logical, rotate_blit.logical_width, rotate_blit.logical_height, self.page(fb, index), fb.line_length / 4);
        if (comptime builtin.cpu.arch == .arm or builtin.cpu.arch == .aarch64) {
            asm volatile ("dsb sy" ::: .{ .memory = true });
        }
    }
};

/// Owns a real `/dev/fb0` mapping for production use.
pub const System = struct {
    fd: i32 = -1,
    mapped: ?[]u8 = null,

    fn getVar(context: *anyopaque, out: *fb_mod.FbVarScreenInfo) bool {
        const self: *System = @ptrCast(@alignCast(context));
        if (comptime builtin.os.tag != .linux) return false;
        const result = linux.ioctl(self.fd, fb_mod.FBIOGET_VSCREENINFO, @intFromPtr(out));
        return @as(isize, @bitCast(result)) >= 0;
    }

    fn pan(context: *anyopaque, info: *const fb_mod.FbVarScreenInfo) bool {
        const self: *System = @ptrCast(@alignCast(context));
        if (comptime builtin.os.tag != .linux) return false;
        var request = info.*;
        request.activate = fb_mod.FB_ACTIVATE_VBL;
        const result = linux.ioctl(self.fd, fb_mod.FBIOPAN_DISPLAY, @intFromPtr(&request));
        return @as(isize, @bitCast(result)) >= 0;
    }

    /// Maps the whole framebuffer behind `fd`; `self` must not move while the returned `Fb` is in use.
    pub fn open(self: *System, fd: i32) ?Fb {
        if (comptime builtin.os.tag != .linux) return null;
        if (fd < 0) return null;
        self.close();
        self.fd = fd;
        var fixed: fb_mod.FbFixScreenInfo = undefined;
        const fixed_result = linux.ioctl(fd, fb_mod.FBIOGET_FSCREENINFO, @intFromPtr(&fixed));
        if (@as(isize, @bitCast(fixed_result)) < 0 or fixed.smem_len == 0) return null;
        const raw = linux.mmap(null, fixed.smem_len, .{ .READ = true, .WRITE = true }, .{ .TYPE = .SHARED }, fd, 0);
        if (raw >= std.math.maxInt(usize) - 4095) return null;
        const pointer: [*]u8 = @ptrFromInt(raw);
        self.mapped = pointer[0..fixed.smem_len];
        return .{ .context = self, .getVarFn = getVar, .panFn = pan, .mapped = self.mapped.?, .line_length = fixed.line_length };
    }

    /// Unmaps the framebuffer; leaves the descriptor open because the caller owns it.
    pub fn close(self: *System) void {
        if (self.mapped) |bytes| {
            if (comptime builtin.os.tag == .linux) _ = linux.munmap(bytes.ptr, bytes.len);
        }
        self.mapped = null;
    }
};
