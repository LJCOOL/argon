//! Owns the framebuffer: takes upright 32 bpp logical frames and puts them on the panel in its orientation.
//! Rotation prefers a supplied hardware rotator and falls back to one tiled CPU pass into the fb page.
//! Pans between two pages only when `yres_virtual >= 2 * yres`; otherwise writes the shown page.

const std = @import("std");
const builtin = @import("builtin");
const linux = std.os.linux;
const fb_mod = @import("fb");
const PanelOrientation = @import("../config.zig").PanelOrientation;
const panel_order = @import("../panel_order.zig");
/// Re-exports the one-pass logical-to-panel copies, for frame owners that fill fb pages themselves.
pub const rotate = @import("rotate.zig");
const pages = @import("pages.zig");

/// Re-exports the framebuffer seam so tests can supply memory.
pub const Fb = pages.Fb;
/// Names the screen-info type the seam reads, for test seams.
pub const VarScreenInfo = fb_mod.FbVarScreenInfo;

/// Describes one logical-to-panel copy handed to a hardware rotator.
pub const Copy = struct {
    /// Gives the panel turn to apply.
    orientation: PanelOrientation,
    /// Holds the upright logical frame, `width * height` pixels.
    src: []const u32,
    /// Gives the logical frame width in pixels.
    width: u32,
    /// Gives the logical frame height in pixels.
    height: u32,
    /// Holds the destination fb page.
    dst: []u32,
    /// Gives the destination row stride in pixels.
    dst_stride_px: u32,
    /// Gives the page's byte offset from the start of the framebuffer, for physical addressing.
    dst_offset_bytes: usize,
};

/// Copies a logical frame into a panel-order fb page in hardware; `copyFn` returns false to fall back to CPU.
pub const Rotator = struct {
    ctx: *anyopaque,
    copyFn: *const fn (ctx: *anyopaque, job: *const Copy) bool,
};

/// Writes an upright `width` by `height` logical frame into one panel-order page: through `rotator`
/// when it takes the job, otherwise in one CPU pass. Frame owners that pan pages themselves (the
/// runner's blit worker) call this so the panel turn still happens in the display module.
pub fn writePage(
    comptime o: PanelOrientation,
    rotator: ?Rotator,
    logical: []const u32,
    width: u32,
    height: u32,
    dst: []u32,
    dst_stride_px: u32,
    dst_offset_bytes: usize,
) void {
    if (rotator) |r| {
        const job: Copy = .{
            .orientation = o,
            .src = logical,
            .width = width,
            .height = height,
            .dst = dst,
            .dst_stride_px = dst_stride_px,
            .dst_offset_bytes = dst_offset_bytes,
        };
        if (r.copyFn(r.ctx, &job)) return;
    }
    rotate.copy(o, logical, width, height, dst, dst_stride_px);
}

/// Lists the failures a display reports.
pub const Error = error{ OpenFailed, FrameSize, WriteFailed };

/// Returns the display type for a build-time panel orientation.
pub fn Display(comptime o: PanelOrientation) type {
    return struct {
        const Self = @This();

        /// Gives the panel turn this display applies.
        pub const orientation = o;

        source: union(enum) {
            system: pages.System,
            injected: Fb,
            closed,
        },
        line_length: u32 = 0,
        layout: pages.Pages,
        rotator: ?Rotator,
        /// Gives the logical frame width in pixels.
        width: u32,
        /// Gives the logical frame height in pixels.
        height: u32,

        /// Asks the driver for `page_count` pages (best effort; a driver that refuses keeps its layout), then opens.
        pub fn openPaged(path: [*:0]const u8, rotator: ?Rotator, page_count: u32) Error!Self {
            if (comptime builtin.os.tag != .linux) return error.OpenFailed;
            const fd_raw = linux.open(path, .{ .ACCMODE = .RDWR, .CLOEXEC = true }, 0);
            if (@as(isize, @bitCast(fd_raw)) < 0) return error.OpenFailed;
            const fd: i32 = @intCast(fd_raw);
            var var_info: fb_mod.FbVarScreenInfo = undefined;
            _ = fb_mod.setupMultiBuffer(fd, &var_info, page_count);
            _ = linux.close(fd);
            return open(path, rotator);
        }

        /// Opens and maps the framebuffer device at `path`.
        pub fn open(path: [*:0]const u8, rotator: ?Rotator) Error!Self {
            if (comptime builtin.os.tag != .linux) return error.OpenFailed;
            const fd_raw = linux.open(path, .{ .ACCMODE = .RDWR, .CLOEXEC = true }, 0);
            if (@as(isize, @bitCast(fd_raw)) < 0) return error.OpenFailed;
            const fd: i32 = @intCast(fd_raw);
            var system: pages.System = .{};
            const mapped = system.open(fd) orelse {
                system.close();
                _ = linux.close(fd);
                return error.OpenFailed;
            };
            var self: Self = .{ .source = .{ .system = system }, .line_length = mapped.line_length, .layout = undefined, .rotator = rotator, .width = 0, .height = 0 };
            errdefer self.close();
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

        /// Builds the seam on each use so it points at this display wherever it now lives.
        fn seam(self: *Self) ?Fb {
            return switch (self.source) {
                .injected => |view| view,
                .system => |*s| s.view(self.line_length),
                .closed => null,
            };
        }

        fn pixels(self: *const Self) usize {
            return @as(usize, self.width) * self.height;
        }

        const Writer = struct {
            display: *const Self,
            logical: []const u32,

            pub fn write(self: Writer, dst: []u32, stride_px: u32, offset_bytes: usize) void {
                writePage(o, self.display.rotator, self.logical, self.display.width, self.display.height, dst, stride_px, offset_bytes);
            }
        };

        /// Puts an upright `width * height` logical frame on the panel; a short frame writes nothing.
        pub fn present(self: *Self, logical: []const u32) Error!void {
            if (logical.len < self.pixels()) return error.FrameSize;
            const view = self.seam() orelse return error.WriteFailed;
            _ = self.layout.present(view, Writer{ .display = self, .logical = logical[0..self.pixels()] });
        }

        /// Presents like `present`, first taking the shown page from a co-owner (a GPU presenter
        /// panning the same framebuffer) and then reporting the page now shown back to it.
        pub fn presentShared(self: *Self, logical: []const u32, shown: *u1) Error!void {
            self.layout.displayed = shown.*;
            try self.present(logical);
            shown.* = self.layout.displayed;
        }

        /// Gives how many whole pages the mapping holds.
        pub fn pageCount(self: *Self) u32 {
            const view = self.seam() orelse return 0;
            return @intCast(@min(view.mapped.len / self.layout.page_bytes, std.math.maxInt(u32)));
        }

        /// Turns a logical frame into page `index` without panning, for a co-owner that pans the
        /// framebuffer itself (the runner's blit worker).
        pub fn fillPage(self: *Self, index: u32, logical: []const u32) Error!void {
            if (logical.len < self.pixels()) return error.FrameSize;
            if (index >= self.pageCount()) return error.WriteFailed;
            const view = self.seam() orelse return error.WriteFailed;
            self.layout.fill(view, index, Writer{ .display = self, .logical = logical[0..self.pixels()] });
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
                .system => |*s| {
                    s.close();
                    if (comptime builtin.os.tag == .linux) _ = linux.close(s.fd);
                },
                else => {},
            }
            self.source = .closed;
        }
    };
}
