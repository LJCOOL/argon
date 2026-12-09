//! Owns the framebuffer: takes upright 32 bpp logical frames and puts them on the panel in its orientation.
//! Rotation prefers a supplied hardware rotator and falls back to one tiled CPU pass into the fb page.
//! Pans between two pages only when `yres_virtual >= 2 * yres`; otherwise writes the shown page.

const std = @import("std");
const builtin = @import("builtin");
const linux = std.os.linux;
const fb_mod = @import("fb");
const PanelOrientation = @import("../config.zig").PanelOrientation;
const panel_order = @import("../panel_order.zig");
const rotate = @import("rotate.zig");
const pages = @import("pages.zig");

/// Re-exports the framebuffer seam so tests can supply memory.
pub const Fb = pages.Fb;

/// Copies a logical frame into a panel-order fb page in hardware; `copyFn` returns false to fall back to CPU.
pub const Rotator = struct {
    ctx: *anyopaque,
    copyFn: *const fn (ctx: *anyopaque, o: PanelOrientation, src: []const u32, dst: []u32, dst_stride_px: u32) bool,
};

/// Lists the failures a display reports.
pub const Error = error{ OpenFailed, FrameSize, WriteFailed };

/// Returns the display type for a build-time panel orientation.
pub fn Display(comptime o: PanelOrientation) type {
    return struct {
        const Self = @This();

        /// Gives the panel turn this display applies.
        pub const orientation = o;

        source: union(enum) {
            system: struct { fd: i32, mapped: []u8, line_length: u32 },
            injected: Fb,
            closed,
        },
        layout: pages.Pages,
        rotator: ?Rotator,
        /// Gives the logical frame width in pixels.
        width: u32,
        /// Gives the logical frame height in pixels.
        height: u32,

        /// Opens and maps the framebuffer device at `path`.
        pub fn open(path: [*:0]const u8, rotator: ?Rotator) Error!Self {
            if (comptime builtin.os.tag != .linux) return error.OpenFailed;
            const fd_raw = linux.open(path, .{ .ACCMODE = .RDWR, .CLOEXEC = true }, 0);
            if (@as(isize, @bitCast(fd_raw)) < 0) return error.OpenFailed;
            const fd: i32 = @intCast(fd_raw);
            errdefer _ = linux.close(fd);
            var fixed: fb_mod.FbFixScreenInfo = undefined;
            const fixed_result = linux.ioctl(fd, fb_mod.FBIOGET_FSCREENINFO, @intFromPtr(&fixed));
            if (@as(isize, @bitCast(fixed_result)) < 0 or fixed.smem_len == 0) return error.OpenFailed;
            const raw = linux.mmap(null, fixed.smem_len, .{ .READ = true, .WRITE = true }, .{ .TYPE = .SHARED }, fd, 0);
            if (raw >= std.math.maxInt(usize) - 4095) return error.OpenFailed;
            const mapped = @as([*]u8, @ptrFromInt(raw))[0..fixed.smem_len];
            errdefer _ = linux.munmap(mapped.ptr, mapped.len);
            var self: Self = .{
                .source = .{ .system = .{ .fd = fd, .mapped = mapped, .line_length = fixed.line_length } },
                .layout = undefined,
                .rotator = rotator,
                .width = 0,
                .height = 0,
            };
            try self.probe();
            return self;
        }

        /// Wraps a supplied framebuffer seam; used by host tests.
        pub fn openFb(fb: Fb, rotator: ?Rotator) Error!Self {
            var self: Self = .{ .source = .{ .injected = fb }, .layout = undefined, .rotator = rotator, .width = 0, .height = 0 };
            try self.probe();
            return self;
        }

        fn probe(self: *Self) Error!void {
            const view = self.seam() orelse return error.OpenFailed;
            var info: fb_mod.FbVarScreenInfo = undefined;
            if (!view.getVar(&info)) return error.OpenFailed;
            self.layout = pages.Pages.probe(view, info.xres, info.yres) orelse return error.OpenFailed;
            const logical = panel_order.physicalSize(o, info.xres, info.yres);
            self.width = logical.w;
            self.height = logical.h;
        }

        fn seam(self: *Self) ?Fb {
            return switch (self.source) {
                .injected => |view| view,
                .system => |s| .{ .context = self, .getVarFn = systemGetVar, .panFn = systemPan, .mapped = s.mapped, .line_length = s.line_length },
                .closed => null,
            };
        }

        fn systemGetVar(context: *anyopaque, out: *fb_mod.FbVarScreenInfo) bool {
            if (comptime builtin.os.tag != .linux) return false;
            const self: *Self = @ptrCast(@alignCast(context));
            const result = linux.ioctl(self.source.system.fd, fb_mod.FBIOGET_VSCREENINFO, @intFromPtr(out));
            return @as(isize, @bitCast(result)) >= 0;
        }

        fn systemPan(context: *anyopaque, info: *const fb_mod.FbVarScreenInfo) bool {
            if (comptime builtin.os.tag != .linux) return false;
            const self: *Self = @ptrCast(@alignCast(context));
            var request = info.*;
            request.activate = fb_mod.FB_ACTIVATE_VBL;
            const result = linux.ioctl(self.source.system.fd, fb_mod.FBIOPAN_DISPLAY, @intFromPtr(&request));
            return @as(isize, @bitCast(result)) >= 0;
        }

        fn pixels(self: *const Self) usize {
            return @as(usize, self.width) * self.height;
        }

        const Writer = struct {
            display: *const Self,
            logical: []const u32,

            pub fn write(self: Writer, dst: []u32, stride_px: u32) void {
                if (self.display.rotator) |r| {
                    if (r.copyFn(r.ctx, o, self.logical, dst, stride_px)) return;
                }
                rotate.copy(o, self.logical, self.display.width, self.display.height, dst, stride_px);
            }
        };

        /// Puts an upright `width * height` logical frame on the panel; a short frame writes nothing.
        pub fn present(self: *Self, logical: []const u32) Error!void {
            if (logical.len < self.pixels()) return error.FrameSize;
            const view = self.seam() orelse return error.WriteFailed;
            _ = self.layout.present(view, Writer{ .display = self, .logical = logical[0..self.pixels()] });
        }

        /// Reads the shown page back into an upright logical frame.
        pub fn readShown(self: *Self, out: []u32) Error!void {
            if (out.len < self.pixels()) return error.FrameSize;
            const view = self.seam() orelse return error.WriteFailed;
            rotate.copyBack(o, self.layout.page(view, self.layout.displayed), view.line_length / 4, out, self.width, self.height);
        }

        /// Clears the shown page to black.
        pub fn presentBlack(self: *Self) Error!void {
            const view = self.seam() orelse return error.WriteFailed;
            @memset(self.layout.page(view, self.layout.displayed), 0);
            pages.barrier();
        }

        /// Unmaps and closes a framebuffer this display opened; an injected seam is left to its owner.
        pub fn close(self: *Self) void {
            switch (self.source) {
                .system => |s| if (comptime builtin.os.tag == .linux) {
                    _ = linux.munmap(s.mapped.ptr, s.mapped.len);
                    _ = linux.close(s.fd);
                },
                else => {},
            }
            self.source = .closed;
        }
    };
}
