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

/// Names a logical rectangle on the screen.
pub const Rect = @import("../frame_request.zig").Rect;

/// Describes one scaled copy: a small upright image stretched into a logical rectangle of a panel-order page.
pub const ScaledCopy = struct {
    /// Gives the panel turn to apply.
    orientation: PanelOrientation,
    /// Holds the source image, `src_stride_px * src_height` pixels.
    src: []const u32,
    /// Gives the source width in pixels.
    src_width: u32,
    /// Gives the source height in pixels.
    src_height: u32,
    /// Gives the source row stride in pixels.
    src_stride_px: u32,
    /// Places the scaled image in upright logical screen pixels.
    rect: Rect,
    /// Gives the logical screen width in pixels.
    screen_width: u32,
    /// Gives the logical screen height in pixels.
    screen_height: u32,
    /// Holds the destination fb page.
    dst: []u32,
    /// Gives the destination row stride in pixels.
    dst_stride_px: u32,
    /// Gives the page's byte offset from the start of the framebuffer, for physical addressing.
    dst_offset_bytes: usize,
};

/// Says whether a layer's colour channels are already multiplied by its alpha.
pub const Alpha = enum { straight, premultiplied };

/// Describes one layer blended src-over onto a logical rectangle of a panel-order page.
pub const Blend = struct {
    /// Gives the panel turn to apply.
    orientation: PanelOrientation,
    /// Holds the layer's upright pixels for exactly `rect`; row 0 is the rect's top row.
    src: []const u32,
    /// Gives the layer's row stride in pixels.
    src_stride_px: u32,
    /// Says how the layer's colours relate to its alpha.
    alpha: Alpha,
    /// Places the layer in upright logical screen pixels.
    rect: Rect,
    /// Gives the logical screen width in pixels.
    screen_width: u32,
    /// Gives the logical screen height in pixels.
    screen_height: u32,
    /// Holds the destination fb page, which is also the blend's background.
    dst: []u32,
    /// Gives the destination row stride in pixels.
    dst_stride_px: u32,
    /// Gives the page's byte offset from the start of the framebuffer, for physical addressing.
    dst_offset_bytes: usize,
};

/// Copies a logical frame into a panel-order fb page in hardware; `copyFn` returns false to fall back to CPU.
/// `scaleFn`, when set, also scales; it returns false to fall back to the CPU's nearest-neighbour copy.
pub const Rotator = struct {
    ctx: *anyopaque,
    copyFn: *const fn (ctx: *anyopaque, job: *const Copy) bool,
    scaleFn: ?*const fn (ctx: *anyopaque, job: *const ScaledCopy) bool = null,
    /// Blends a layer onto the page in hardware; returns false to fall back to the CPU blend.
    blendFn: ?*const fn (ctx: *anyopaque, job: *const Blend) bool = null,
};

/// Reports whether `rect` lies inside a `width` by `height` screen and is not empty.
pub fn rectFits(rect: Rect, width: u32, height: u32) bool {
    return rect.width != 0 and rect.height != 0 and rect.x <= width and rect.width <= width - rect.x and
        rect.y <= height and rect.height <= height - rect.y;
}

/// Scales `job.src` into `job.rect` of the page: through `rotator` when it takes the job, otherwise with
/// nearest-neighbour sampling on the CPU. Pixels outside the rectangle stay untouched. Returns whether
/// the hardware did it.
pub fn writeScaledPage(comptime o: PanelOrientation, rotator: ?Rotator, job: *const ScaledCopy) bool {
    if (rotator) |r| if (r.scaleFn) |scale| if (scale(r.ctx, job)) return true;
    const rect = job.rect;
    for (0..rect.height) |y| {
        const sy = y * job.src_height / rect.height;
        const row = job.src[sy * job.src_stride_px ..];
        for (0..rect.width) |x| {
            const sx = x * job.src_width / rect.width;
            const p = panel_order.point(o, rect.x + @as(u32, @intCast(x)), rect.y + @as(u32, @intCast(y)), job.screen_width, job.screen_height);
            job.dst[@as(usize, p.y) * job.dst_stride_px + p.x] = row[sx];
        }
    }
    return false;
}

/// Blends `job.src` onto `job.rect` of the page: through `rotator` when it takes the job, otherwise
/// on the CPU, so the layer is never dropped. Returns whether the hardware did it.
pub fn writeBlendPage(comptime o: PanelOrientation, rotator: ?Rotator, job: *const Blend) bool {
    if (rotator) |r| if (r.blendFn) |blendFn| if (blendFn(r.ctx, job)) return true;
    rotate.blend(o, job);
    return false;
}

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

        /// Makes later presents rewrite the shown page without panning.
        /// A pan blocks for about three refreshes on the Brick, too slow for a short animation.
        pub fn writeInPlace(self: *Self) void {
            self.layout.in_place = true;
        }

        /// Presents like `present`, first taking the shown page from a co-owner (a GPU presenter
        /// panning the same framebuffer) and then reporting the page now shown back to it.
        pub fn presentShared(self: *Self, logical: []const u32, shown: *u1) Error!void {
            self.layout.displayed = shown.*;
            try self.present(logical);
            shown.* = @intCast(self.layout.displayed);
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

        /// Clears page `index` to opaque black without panning.
        pub fn clearPage(self: *Self, index: u32) Error!void {
            if (index >= self.pageCount()) return error.WriteFailed;
            const view = self.seam() orelse return error.WriteFailed;
            @memset(self.layout.page(view, index), 0xff000000);
        }

        /// Scales a `src_width` by `src_height` image (rows `src_stride_px` apart) into `rect` of page
        /// `index` without panning; pixels outside `rect` keep their contents. Returns whether the
        /// hardware scaler did it (false means the CPU fallback ran).
        pub fn fillPageScaled(self: *Self, index: u32, src: []const u32, src_width: u32, src_height: u32, src_stride_px: u32, rect: Rect) Error!bool {
            if (src_width == 0 or src_height == 0 or src_stride_px < src_width) return error.FrameSize;
            if (src.len < @as(usize, src_stride_px) * (src_height - 1) + src_width) return error.FrameSize;
            if (!rectFits(rect, self.width, self.height)) return error.FrameSize;
            if (index >= self.pageCount()) return error.WriteFailed;
            const view = self.seam() orelse return error.WriteFailed;
            const job: ScaledCopy = .{
                .orientation = o,
                .src = src,
                .src_width = src_width,
                .src_height = src_height,
                .src_stride_px = src_stride_px,
                .rect = rect,
                .screen_width = self.width,
                .screen_height = self.height,
                .dst = self.layout.page(view, index),
                .dst_stride_px = view.line_length / 4,
                .dst_offset_bytes = @as(usize, index) * self.layout.page_bytes,
            };
            const hardware = writeScaledPage(o, self.rotator, &job);
            pages.barrier();
            return hardware;
        }

        /// Blends an upright layer (rows `src_stride_px` apart, row 0 at the rect's top) src-over onto
        /// `rect` of page `index` without panning.
        pub fn blendPage(self: *Self, index: u32, src: []const u32, src_stride_px: u32, alpha: Alpha, rect: Rect) Error!void {
            if (!rectFits(rect, self.width, self.height) or src_stride_px < rect.width) return error.FrameSize;
            if (src.len < @as(usize, src_stride_px) * (rect.height - 1) + rect.width) return error.FrameSize;
            if (index >= self.pageCount()) return error.WriteFailed;
            const view = self.seam() orelse return error.WriteFailed;
            const job: Blend = .{
                .orientation = o,
                .src = src,
                .src_stride_px = src_stride_px,
                .alpha = alpha,
                .rect = rect,
                .screen_width = self.width,
                .screen_height = self.height,
                .dst = self.layout.page(view, index),
                .dst_stride_px = view.line_length / 4,
                .dst_offset_bytes = @as(usize, index) * self.layout.page_bytes,
            };
            _ = writeBlendPage(o, self.rotator, &job);
            pages.barrier();
        }

        /// Reads the shown page back into an upright logical frame.
        pub fn readShown(self: *Self, out: []u32) Error!void {
            if (out.len < self.pixels()) return error.FrameSize;
            const view = self.seam() orelse return error.WriteFailed;
            rotate.copyBack(o, self.layout.page(view, self.layout.displayed), view.line_length / 4, out, self.width, self.height);
        }

        /// Clears the shown page to opaque black; zero alpha would show the Brick's layers underneath.
        pub fn presentBlack(self: *Self) Error!void {
            const view = self.seam() orelse return error.WriteFailed;
            @memset(self.layout.page(view, self.layout.displayed), 0xff000000);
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
