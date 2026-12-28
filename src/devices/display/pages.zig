//! Maps the framebuffer and tracks which page is shown, panning only when the driver has room for two pages.

const std = @import("std");
const builtin = @import("builtin");
const linux = std.os.linux;
const fb_mod = @import("fb");

/// Reads screen info, pans, and exposes the mapped framebuffer memory; host tests supply their own.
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

/// Describes how frames reach the panel for one session.
pub const Pages = struct {
    /// Gives the bytes of one page.
    page_bytes: usize,
    /// Reports whether two pages exist and panning is still trusted.
    double: bool,
    /// Gives the page currently on screen; another process may have left a third page shown.
    displayed: u32,
    /// Keeps the screen info used for pan requests.
    info: fb_mod.FbVarScreenInfo,
    /// Rewrites the shown page instead of flipping; see `Display.writeInPlace`.
    in_place: bool = false,

    /// Validates a `phys_w` by `phys_h` 32 bpp panel and returns the page layout, or null on mismatch.
    /// Two pages are used only when `yres_virtual >= 2 * yres` and both are mapped.
    pub fn probe(fb: Fb, phys_w: u32, phys_h: u32) ?Pages {
        var info: fb_mod.FbVarScreenInfo = undefined;
        if (!fb.getVar(&info)) return null;
        if (info.xres != phys_w or info.yres != phys_h or info.bits_per_pixel != 32) return null;
        if (fb.line_length < phys_w * 4 or fb.line_length % 4 != 0) return null;
        const page_bytes = @as(usize, fb.line_length) * info.yres;
        if (fb.mapped.len < page_bytes) return null;
        const double = info.yres_virtual >= 2 * info.yres and fb.mapped.len >= 2 * page_bytes;
        const offset_page = if (info.yres != 0 and info.yoffset % info.yres == 0) info.yoffset / info.yres else 0;
        const displayed = if (double and (@as(usize, offset_page) + 1) * page_bytes <= fb.mapped.len) offset_page else 0;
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
        page: u32,
        /// Reports that this call switched to single buffering after a failed pan.
        fell_back: bool = false,
    };

    /// Writes a frame with `writer.write(page_pixels, stride_px)` into the back page and pans to it,
    /// or into the shown page when single-buffered. A failed pan switches to single buffering and
    /// rewrites the shown page.
    pub fn present(self: *Pages, fb: Fb, writer: anytype) Presented {
        if (self.in_place) {
            self.fill(fb, self.displayed, writer);
            return .{ .page = self.displayed };
        }
        if (!self.double) {
            self.fill(fb, self.displayed, writer);
            return .{ .page = self.displayed };
        }
        const target: u32 = if (self.displayed == 0) 1 else 0;
        self.fill(fb, target, writer);
        self.info.yoffset = target * self.info.yres;
        if (fb.pan(&self.info)) {
            self.displayed = target;
            return .{ .page = target };
        }
        self.double = false;
        self.fill(fb, self.displayed, writer);
        return .{ .page = self.displayed, .fell_back = true };
    }

    /// Writes one page through `writer` and orders the stores before any pan.
    pub fn fill(self: *const Pages, fb: Fb, index: u32, writer: anytype) void {
        writer.write(self.page(fb, index), fb.line_length / 4, @as(usize, index) * self.page_bytes);
        barrier();
    }
};

/// Orders framebuffer stores ahead of a pan or hardware scanout on ARM.
pub fn barrier() void {
    if (comptime builtin.cpu.arch == .arm or builtin.cpu.arch == .aarch64) {
        asm volatile ("dsb sy" ::: .{ .memory = true });
    }
}

/// Owns a real framebuffer mapping for production use.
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
        return self.view(fixed.line_length);
    }

    /// Returns the seam over the current mapping; null before `open` succeeds.
    pub fn view(self: *System, line_length: u32) ?Fb {
        const bytes = self.mapped orelse return null;
        return .{ .context = self, .getVarFn = getVar, .panFn = pan, .mapped = bytes, .line_length = line_length };
    }

    /// Unmaps the framebuffer; leaves the descriptor open because the caller owns it.
    pub fn close(self: *System) void {
        if (self.mapped) |bytes| {
            if (comptime builtin.os.tag == .linux) _ = linux.munmap(bytes.ptr, bytes.len);
        }
        self.mapped = null;
    }
};
