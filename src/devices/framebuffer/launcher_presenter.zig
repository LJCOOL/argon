//! Presents launcher frames: composes heap surfaces on the CPU, then hands the logical frame to the display,
//! which turns it into a framebuffer page (with the device's rotator when it has one) and pans.
//! Every call is synchronous and belongs to the launcher's render thread.

const std = @import("std");
const presenter_types = @import("presenter_types");
const builtin = @import("builtin");
const linux = std.os.linux;
const fb_mod = @import("fb");
const z2d = @import("z2d");
const art_frame_plan = @import("art_frame_plan");
const log = @import("log");
const display = @import("../display/display.zig");

const COMPLETION_CAPACITY: usize = 4;

/// Carries the frame timestamps and screen identity associated with a lease.
pub const SubmitInfo = presenter_types.SubmitInfo;

/// Gives the writable heap surfaces for one frame.
pub const Lease = presenter_types.Lease;

/// Records timestamps for one presented frame.
pub const Completion = presenter_types.Completion;

/// Reports frames that were coalesced or failed.
pub const Counters = presenter_types.Counters;

const PresenterCounters = Counters;

fn nowNs() i64 {
    if (comptime builtin.os.tag != .linux) {
        var ts: std.c.timespec = undefined;
        _ = std.c.clock_gettime(.MONOTONIC, &ts);
        return @as(i64, ts.sec) * 1_000_000_000 + ts.nsec;
    }
    var ts: linux.timespec = undefined;
    _ = linux.clock_gettime(.MONOTONIC, &ts);
    return @as(i64, ts.sec) * 1_000_000_000 + ts.nsec;
}

fn since(end_ns: i64, start_ns: i64) u64 {
    return if (end_ns > start_ns) @intCast(end_ns - start_ns) else 0;
}

/// Blends a straight-alpha ARGB pixel over an opaque destination with opacity and brightness from 0 to 255.
pub fn blendStraight(dst: *u32, src: u32, opacity: u8, brightness: u8) void {
    const alpha = ((src >> 24) * opacity + 127) / 255;
    if (alpha == 0) return;
    const inverse = 255 - alpha;
    const d = dst.*;
    var out: u32 = 0xff000000;
    inline for (.{ 0, 8, 16 }) |shift| {
        const s = (((src >> shift) & 0xff) * brightness + 127) / 255;
        const c = (s * alpha + ((d >> shift) & 0xff) * inverse + 127) / 255;
        out |= c << shift;
    }
    dst.* = out;
}

/// Blends a premultiplied ARGB pixel over an opaque destination.
pub fn blendPremultiplied(dst: *u32, src: u32) void {
    const alpha = src >> 24;
    if (alpha == 0) return;
    if (alpha == 255) {
        dst.* = src;
        return;
    }
    const inverse = 255 - alpha;
    const d = dst.*;
    var out: u32 = 0xff000000;
    inline for (.{ 0, 8, 16 }) |shift| {
        const c: u32 = @min(@as(u32, 255), ((src >> shift) & 0xff) + (((d >> shift) & 0xff) * inverse + 127) / 255);
        out |= c << shift;
    }
    dst.* = out;
}

/// Returns a presenter that composes launcher frames on the CPU and presents them through `Screen`'s display.
/// `Screen` declares `width`, `height`, `ui_scale`, `log_name`, `Display`, `presents_single_page`, `open` and
/// `selfCheckBlend`, as `xu_mini_m/screen.zig` does.
pub fn Presenter(comptime Screen: type) type {
    return struct {
        const Self = @This();
        const WIDTH: u32 = Screen.width;
        const HEIGHT: u32 = Screen.height;
        const PIXELS: usize = @as(usize, WIDTH) * HEIGHT;
        const log_prefix = Screen.log_name ++ " presenter: ";

        /// Reports frames that were coalesced or failed.
        pub const Counters = PresenterCounters;

        allocator: std.mem.Allocator,
        io: std.Io,
        fd: i32,
        db_page: ?*u1,
        injected: ?display.Fb = null,
        screen: ?Screen.Display = null,
        buffers: ?[]u32 = null,
        surface: z2d.Surface = undefined,
        foreground_surface: z2d.Surface = undefined,
        leased: bool = false,
        logged_single: bool = false,
        counters: PresenterCounters = .{},
        completions: [COMPLETION_CAPACITY]Completion = undefined,
        completion_head: usize = 0,
        completion_len: usize = 0,

        /// Creates an inactive presenter for the framebuffer behind `fd`; `var_info` is not borrowed.
        pub fn init(
            allocator: std.mem.Allocator,
            io: std.Io,
            fd: i32,
            db_enabled: bool,
            var_info: *fb_mod.FbVarScreenInfo,
            db_page: *u1,
        ) Self {
            _ = .{ db_enabled, var_info };
            return .{ .allocator = allocator, .io = io, .fd = fd, .db_page = db_page };
        }

        /// Creates an inactive presenter over a supplied framebuffer; for tests.
        pub fn initWithFb(allocator: std.mem.Allocator, io: std.Io, fb: display.Fb) Self {
            return .{ .allocator = allocator, .io = io, .fd = -1, .db_page = null, .injected = fb };
        }

        /// Opens the display, checks the panel geometry, and allocates heap surfaces; stays disabled on failure.
        pub fn start(self: *Self) void {
            if (self.screen != null) return;
            var opened = (if (self.injected) |fb| Screen.Display.openFb(fb, null) else Screen.open()) catch {
                log.warn(log_prefix ++ "framebuffer unavailable; using software presentation");
                return;
            };
            if (opened.width != WIDTH or opened.height != HEIGHT) {
                log.warn(log_prefix ++ "unexpected framebuffer geometry; using software presentation");
                opened.close();
                return;
            }
            const buffers = self.allocator.alloc(u32, PIXELS * 3) catch {
                log.warn(log_prefix ++ "surface allocation failed; using software presentation");
                opened.close();
                return;
            };
            @memset(buffers, 0);
            self.buffers = buffers;
            self.surface = surfaceOver(buffers[0..PIXELS]);
            self.foreground_surface = surfaceOver(buffers[PIXELS .. 2 * PIXELS]);
            self.screen = opened;
            self.leased = false;
            if (!opened.layout.double) self.noteSingle(log_prefix ++ "framebuffer cannot pan; writing a single buffer");
        }

        fn surfaceOver(pixels: []u32) z2d.Surface {
            const argb: []z2d.pixel.ARGB = @ptrCast(pixels);
            return .{ .image_surface_argb = .{ .buf = argb, .width = @intCast(WIDTH), .height = @intCast(HEIGHT) } };
        }

        fn noteSingle(self: *Self, message: []const u8) void {
            if (self.logged_single) return;
            self.logged_single = true;
            log.info(message);
        }

        /// Reports whether the presenter can accept frames.
        pub fn enabled(self: *const Self) bool {
            return self.screen != null;
        }

        /// Leases the heap surfaces, or returns null when disabled or already leased.
        pub fn acquire(self: *Self) ?Lease {
            const buffers = self.buffers orelse return null;
            if (self.screen == null or self.leased) return null;
            self.leased = true;
            return .{
                .slot = 0,
                .surface = &self.surface,
                .pixels = buffers[0..PIXELS],
                .source_padd = 0,
                .foreground_surface = &self.foreground_surface,
                .foreground_pixels = buffers[PIXELS .. 2 * PIXELS],
                .foreground_padd = 0,
            };
        }

        /// Returns an unsubmitted lease.
        pub fn cancel(self: *Self, lease: Lease) void {
            _ = lease;
            self.leased = false;
        }

        /// Presents the primary surface alone.
        pub fn submit(self: *Self, lease: Lease, info: SubmitInfo) bool {
            if (!self.leased or self.screen == null) return self.fail();
            const start_ns = nowNs();
            return self.show(lease.pixels, info, start_ns);
        }

        /// Composes the plan's background and layers around the foreground, presents it, and releases the plan.
        pub fn submitLayered(self: *Self, lease: Lease, plan: *art_frame_plan.Plan, info: SubmitInfo) bool {
            if (!self.leased or self.screen == null) return self.fail();
            // An invalid plan stays with the caller, which releases it.
            if (!plan.valid or plan.len > art_frame_plan.MAX_LAYER_OPS) return false;
            const start_ns = nowNs();
            const scratch = self.buffers.?[2 * PIXELS ..][0..PIXELS];
            const has_background = if (plan.background) |background| copyBackground(scratch, background) else false;
            if (!has_background) @memcpy(scratch, lease.pixels);
            const ops = plan.ops[0..plan.len];
            for (ops) |op| if (op.phase == .before_foreground) drawOp(scratch, op);
            for (scratch, lease.foreground_pixels) |*pixel, fg| blendPremultiplied(pixel, fg);
            for (ops) |op| if (op.phase == .after_foreground) drawOp(scratch, op);
            plan.release();
            return self.show(scratch, info, start_ns);
        }

        fn fail(self: *Self) bool {
            self.counters.failed += 1;
            self.leased = false;
            return false;
        }

        fn show(self: *Self, logical: []const u32, info: SubmitInfo, start_ns: i64) bool {
            const screen = &self.screen.?;
            const was_double = screen.layout.double;
            // Shares the shown page with the launcher's software fallback, which pans the same framebuffer.
            const presented = if (self.db_page) |db_page| screen.presentShared(logical, db_page) else screen.present(logical);
            presented catch {
                self.leased = false;
                self.counters.failed += 1;
                return false;
            };
            if (was_double and !screen.layout.double) self.noteSingle(log_prefix ++ "framebuffer pan failed; writing a single buffer");
            const end_ns = nowNs();
            self.leased = false;
            self.pushCompletion(.{
                .frame_start_ns = info.frame_start_ns,
                .screen_kind = info.screen_kind,
                .acquire_wait_ns = info.acquire_wait_ns,
                .render_ns = since(info.render_done_ns, info.frame_start_ns),
                .hardware_submit_ns = since(end_ns, start_ns),
                .fence_ns = 0,
                .pan_ns = 0,
                .frame_end_ns = end_ns,
            });
            return true;
        }

        fn pushCompletion(self: *Self, completion: Completion) void {
            if (self.completion_len == COMPLETION_CAPACITY) {
                self.completion_head = (self.completion_head + 1) % COMPLETION_CAPACITY;
                self.completion_len -= 1;
            }
            self.completions[(self.completion_head + self.completion_len) % COMPLETION_CAPACITY] = completion;
            self.completion_len += 1;
        }

        /// Copies recorded frame samples into `out` and returns how many were copied.
        pub fn drainCompletions(self: *Self, out: []Completion) usize {
            const count = @min(out.len, self.completion_len);
            for (out[0..count], 0..) |*completion, index| {
                completion.* = self.completions[(self.completion_head + index) % COMPLETION_CAPACITY];
            }
            self.completion_head = (self.completion_head + count) % COMPLETION_CAPACITY;
            self.completion_len -= count;
            return count;
        }

        /// Returns and clears the counters.
        pub fn takeCounters(self: *Self) PresenterCounters {
            const counters = self.counters;
            self.counters = .{};
            return counters;
        }

        /// Returns immediately: every submission finishes before it returns.
        pub fn waitForIdle(self: *Self) void {
            _ = self;
        }

        /// Releases the surfaces and the framebuffer mapping.
        pub fn stop(self: *Self) void {
            if (self.buffers) |buffers| self.allocator.free(buffers);
            self.buffers = null;
            if (self.screen) |*screen| screen.close();
            self.screen = null;
            self.leased = false;
        }

        /// Starts again after `stop`.
        pub fn @"resume"(self: *Self) void {
            self.start();
        }

        /// Reports false: nothing here can be lost to a sleep.
        pub fn needsWakeRecovery(self: *Self) bool {
            _ = self;
            return false;
        }

        /// Does nothing: a sleep leaves no state to clear.
        pub fn clearForWake(self: *Self) void {
            _ = self;
        }

        /// Releases every presenter resource.
        pub fn deinit(self: *Self) void {
            self.stop();
        }

        fn drawOp(dst: []u32, op: art_frame_plan.LayerOp) void {
            // Both source orientations are upright logical pixels here; the panel turn happens in the final copy.
            const source = op.source;
            const r = op.logical_rect;
            if (op.opacity == 0 or r.width == 0 or r.height == 0 or source.width == 0 or source.height == 0) return;
            if (source.stride_bytes < source.width * 4) return;
            const needed = @as(usize, source.stride_bytes) * (source.height - 1) + @as(usize, source.width) * 4;
            if (source.pixels.len < needed) return;
            const x0: i64 = @max(0, @as(i64, r.x));
            const y0: i64 = @max(0, @as(i64, r.y));
            const x1: i64 = @min(@as(i64, WIDTH), @as(i64, r.x) + r.width);
            const y1: i64 = @min(@as(i64, HEIGHT), @as(i64, r.y) + r.height);
            if (x0 >= x1 or y0 >= y1) return;
            var y = y0;
            while (y < y1) : (y += 1) {
                const sy: usize = @intCast(@divTrunc((y - r.y) * source.height, r.height));
                const row = source.pixels[sy * source.stride_bytes ..];
                const out = dst[@as(usize, @intCast(y)) * WIDTH ..];
                var x = x0;
                while (x < x1) : (x += 1) {
                    const sx: usize = @intCast(@divTrunc((x - r.x) * source.width, r.width));
                    const pixel = std.mem.readInt(u32, row[sx * 4 ..][0..4], .little);
                    blendStraight(&out[@intCast(x)], pixel, op.opacity, op.brightness);
                }
            }
        }

        fn copyBackground(dst: []u32, background: anytype) bool {
            if (background.width != WIDTH or background.height != HEIGHT or background.stride_bytes < WIDTH * 4) return false;
            if (background.pixels.len < @as(usize, background.stride_bytes) * (HEIGHT - 1) + WIDTH * 4) return false;
            for (0..HEIGHT) |y| {
                const row = background.pixels[y * background.stride_bytes ..][0 .. WIDTH * 4];
                @memcpy(std.mem.sliceAsBytes(dst[y * WIDTH ..][0..WIDTH]), row);
            }
            return true;
        }
    };
}
