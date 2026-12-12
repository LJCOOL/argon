//! Rotates an upright logical frame a quarter turn into an fb page through the Rockchip RGA2
//! (`/dev/rga`, vendor 4.4 driver, legacy `struct rga_req` on RGA_BLIT_SYNC).
//! Source and destination are user virtual addresses with the RGA MMU on both channels; the
//! driver walks the page tables of the fb mmap. Request values copy the device-verified spike
//! (on-device spike, heap source to fb0 virtual address: 1.08 ms, pixel-exact against the CPU path).
//! Any failure returns false so the display falls back to its CPU copy; it is logged once.

const std = @import("std");
const builtin = @import("builtin");
const linux = std.os.linux;
const display = @import("../display/display.zig");
const rotate = display.rotate;

// drivers/video/rockchip/rga2/rga2.h (develop-4.4).
const RGA_BLIT_SYNC: u32 = 0x5017;
const RK_FORMAT_BGRA_8888: u32 = 0x3;

const ImgInfo = extern struct {
    yrgb_addr: c_ulong = 0,
    uv_addr: c_ulong = 0,
    v_addr: c_ulong = 0,
    format: u32 = 0,
    act_w: u16 = 0,
    act_h: u16 = 0,
    x_offset: u16 = 0,
    y_offset: u16 = 0,
    vir_w: u16 = 0,
    vir_h: u16 = 0,
    endian_mode: u16 = 0,
    alpha_swap: u16 = 0,
};

const Rect = extern struct { xmin: u16 = 0, xmax: u16 = 0, ymin: u16 = 0, ymax: u16 = 0 };
const ColorFill = extern struct { v: [8]i16 = @splat(0) };
const LineDraw = extern struct { start: [2]u16 = @splat(0), end: [2]u16 = @splat(0), color: u32 = 0, flag: u32 = 0, line_width: u32 = 0 };
const Mmu = extern struct { mmu_en: u8 = 0, base_addr: c_ulong = 0, mmu_flag: u32 = 0 };
const CscCoe = extern struct { r_v: i16 = 0, g_y: i16 = 0, b_u: i16 = 0, off: i32 = 0 };
const FullCsc = extern struct { flag: u8 = 0, coe_y: CscCoe = .{}, coe_u: CscCoe = .{}, coe_v: CscCoe = .{} };

/// Mirrors the kernel's `struct rga_req` (rga2.h:361-436).
pub const RgaReq = extern struct {
    render_mode: u8 = 0,
    src: ImgInfo = .{},
    dst: ImgInfo = .{},
    pat: ImgInfo = .{},
    rop_mask_addr: c_ulong = 0,
    LUT_addr: c_ulong = 0,
    clip: Rect = .{},
    sina: i32 = 0,
    cosa: i32 = 0,
    alpha_rop_flag: u16 = 0,
    scale_mode: u8 = 0,
    color_key_max: u32 = 0,
    color_key_min: u32 = 0,
    fg_color: u32 = 0,
    bg_color: u32 = 0,
    gr_color: ColorFill = .{},
    line_draw_info: LineDraw = .{},
    fading: [4]u8 = @splat(0),
    PD_mode: u8 = 0,
    alpha_global_value: u8 = 0,
    rop_code: u16 = 0,
    bsfilter_flag: u8 = 0,
    palette_mode: u8 = 0,
    yuv2rgb_mode: u8 = 0,
    endian_mode: u8 = 0,
    rotate_mode: u8 = 0,
    color_fill_mode: u8 = 0,
    mmu_info: Mmu = .{},
    alpha_rop_mode: u8 = 0,
    src_trans_mode: u8 = 0,
    dither_mode: u8 = 0,
    full_csc: FullCsc = .{},
};

/// Zeroed slack after the request, in case the kernel's struct is longer than this one.
const PaddedReq = extern struct { req: RgaReq, slack: [256]u8 = @splat(0) };

/// Builds the 90-degree rotate request for `job`, or null when the geometry does not fit the ABI.
/// For ROT_90 the driver rewrites `dst.x_offset - act_h + 1` and swaps act_w/act_h, so userspace
/// passes act = logical size and x_offset = physical width - 1 (librga NormalRga.cpp ROT_90).
pub fn rotate90Request(job: *const display.Copy) ?RgaReq {
    if (job.orientation != .rotated_90) return null;
    const w = job.width; // logical width = physical rows
    const h = job.height; // logical height = physical columns
    if (w == 0 or h == 0 or job.dst_stride_px < h) return null;
    const rows: u32 = @intCast(job.dst.len / job.dst_stride_px);
    if (rows < w or job.src.len < @as(usize, w) * h) return null;
    const limit = std.math.maxInt(u16);
    if (w > limit or h > limit or job.dst_stride_px > limit or rows > limit) return null;
    const sv = @intFromPtr(job.src.ptr);
    const dv = @intFromPtr(job.dst.ptr);
    var r = RgaReq{};
    r.render_mode = 0; // bitblt
    r.src = .{
        .uv_addr = sv,
        .v_addr = sv + @as(usize, w) * h,
        .format = RK_FORMAT_BGRA_8888,
        .act_w = @intCast(w),
        .act_h = @intCast(h),
        .vir_w = @intCast(w),
        .vir_h = @intCast(h),
    };
    r.dst = .{
        .uv_addr = dv,
        .v_addr = dv + @as(usize, job.dst_stride_px) * rows,
        .format = RK_FORMAT_BGRA_8888,
        .act_w = @intCast(w),
        .act_h = @intCast(h),
        .x_offset = @intCast(h - 1),
        .vir_w = @intCast(job.dst_stride_px),
        .vir_h = @intCast(rows),
    };
    r.sina = 65536;
    r.cosa = 0;
    r.rotate_mode = 1;
    r.clip = .{ .xmax = @intCast(job.dst_stride_px - 1), .ymax = @intCast(rows - 1) };
    // NormalRgaMmuInfo(en=1, page_size=2) + NormalRgaMmuFlag(src=1, dst=1): 0x80000521.
    r.mmu_info = .{ .mmu_en = 1, .mmu_flag = (2 << 4) | 1 | (1 << 31) | (1 << 8) | (1 << 10) };
    return r;
}

/// Builds the scale-and-rotate request that stretches `job.src` into `job.rect` of a quarter-turned
/// page, or null when the geometry does not fit the ABI or RGA2's 1/16x..16x scale range.
/// Follows `rotate90Request`: act is the logical rect size and x_offset is the last physical column
/// the rect covers; the driver derives the scale from src act against the swapped dst act.
pub fn scale90Request(job: *const display.ScaledCopy) ?RgaReq {
    if (job.orientation != .rotated_90) return null;
    const r = job.rect;
    if (!display.rectFits(r, job.screen_width, job.screen_height)) return null;
    if (job.src_width == 0 or job.src_height == 0 or job.src_stride_px < job.src_width) return null;
    if (job.src.len < @as(usize, job.src_stride_px) * job.src_height) return null;
    if (job.dst_stride_px < job.screen_height) return null;
    const rows: u32 = @intCast(job.dst.len / job.dst_stride_px);
    if (rows < job.screen_width) return null;
    if (!ratioFits(job.src_width, r.width) or !ratioFits(job.src_height, r.height)) return null;
    const limit = std.math.maxInt(u16);
    if (job.src_stride_px > limit or job.src_height > limit or job.dst_stride_px > limit or rows > limit) return null;
    const sv = @intFromPtr(job.src.ptr);
    const dv = @intFromPtr(job.dst.ptr);
    var q = RgaReq{};
    q.render_mode = 0; // bitblt
    q.src = .{
        .uv_addr = sv,
        .v_addr = sv + @as(usize, job.src_stride_px) * job.src_height,
        .format = RK_FORMAT_BGRA_8888,
        .act_w = @intCast(job.src_width),
        .act_h = @intCast(job.src_height),
        .vir_w = @intCast(job.src_stride_px),
        .vir_h = @intCast(job.src_height),
    };
    q.dst = .{
        .uv_addr = dv,
        .v_addr = dv + @as(usize, job.dst_stride_px) * rows,
        .format = RK_FORMAT_BGRA_8888,
        .act_w = @intCast(r.width),
        .act_h = @intCast(r.height),
        .x_offset = @intCast(job.screen_height - 1 - r.y),
        .y_offset = @intCast(r.x),
        .vir_w = @intCast(job.dst_stride_px),
        .vir_h = @intCast(rows),
    };
    q.sina = 65536;
    q.cosa = 0;
    q.rotate_mode = 1;
    // scale_mode stays 0 as librga leaves it: RGA2 picks its filtered scaler from the act sizes.
    q.clip = .{ .xmax = @intCast(job.dst_stride_px - 1), .ymax = @intCast(rows - 1) };
    q.mmu_info = .{ .mmu_en = 1, .mmu_flag = (2 << 4) | 1 | (1 << 31) | (1 << 8) | (1 << 10) };
    return q;
}

/// Builds the src-over blend that rotates the upright layer `job.src` onto `job.rect` of a quarter-turned
/// page in one op, or null when the geometry does not fit the ABI. The page is both background and
/// destination. Offsets follow `scale90Request` at a 1:1 scale.
pub fn blend90Request(job: *const display.Blend) ?RgaReq {
    if (job.orientation != .rotated_90) return null;
    const r = job.rect;
    if (!display.rectFits(r, job.screen_width, job.screen_height)) return null;
    if (job.src_stride_px < r.width) return null;
    if (job.src.len < @as(usize, job.src_stride_px) * (r.height - 1) + r.width) return null;
    if (job.dst_stride_px < job.screen_height) return null;
    const rows: u32 = @intCast(job.dst.len / job.dst_stride_px);
    if (rows < job.screen_width) return null;
    const limit = std.math.maxInt(u16);
    if (job.src_stride_px > limit or r.height > limit or job.dst_stride_px > limit or rows > limit) return null;
    const sv = @intFromPtr(job.src.ptr);
    const dv = @intFromPtr(job.dst.ptr);
    var q = RgaReq{};
    q.render_mode = 0; // bitblt
    q.src = .{
        .uv_addr = sv,
        .v_addr = sv + @as(usize, job.src_stride_px) * r.height,
        .format = RK_FORMAT_BGRA_8888,
        .act_w = @intCast(r.width),
        .act_h = @intCast(r.height),
        .vir_w = @intCast(job.src_stride_px),
        .vir_h = @intCast(r.height),
    };
    q.dst = .{
        .uv_addr = dv,
        .v_addr = dv + @as(usize, job.dst_stride_px) * rows,
        .format = RK_FORMAT_BGRA_8888,
        .act_w = @intCast(r.width),
        .act_h = @intCast(r.height),
        .x_offset = @intCast(job.screen_height - 1 - r.y),
        .y_offset = @intCast(r.x),
        .vir_w = @intCast(job.dst_stride_px),
        .vir_h = @intCast(rows),
    };
    q.sina = 65536;
    q.cosa = 0;
    q.rotate_mode = 1;
    // librga NormalRga.cpp RgaBlit, per-pixel alpha with plane alpha 255, through
    // NormalRgaSetAlphaEnInfo(alpha_cal_mode=1, alpha_mode=1, global=0, PD_en, PD_mode, dst_alpha_en=0):
    //   alpha_rop_flag = 1 (enable) | PD_en << 3 | alpha_cal_mode << 4; alpha_rop_mode = alpha_mode.
    switch (job.alpha) {
        // blend 0x0105, SRC_OVER premultiplied: PD_en = 1, PD_mode = 3 (Porter-Duff src-over).
        .premultiplied => {
            q.alpha_rop_flag = 1 | (1 << 3) | (1 << 4);
            q.PD_mode = 3;
        },
        // blend 0x0405, SRC_OVER with coverage (src colour x src alpha): PD_en = 0, PD_mode = 0.
        .straight => {
            q.alpha_rop_flag = 1 | (1 << 4);
            q.PD_mode = 0;
        },
    }
    q.alpha_rop_mode = 1;
    q.clip = .{ .xmax = @intCast(job.dst_stride_px - 1), .ymax = @intCast(rows - 1) };
    q.mmu_info = .{ .mmu_en = 1, .mmu_flag = (2 << 4) | 1 | (1 << 31) | (1 << 8) | (1 << 10) };
    return q;
}

fn ratioFits(source: u32, output: u32) bool {
    return output <= source * 16 and source <= output * 16;
}

/// Holds the lazily opened RGA device; one instance per process, shared by the blit worker and the main thread.
pub const RgaRotator = struct {
    path: [*:0]const u8 = "/dev/rga",
    /// Holds the device fd once `open_state` is `opened`; read only after that.
    fd: i32 = -1,
    /// Set once the device failed to open or a blit failed; later frames go straight to the CPU.
    disabled: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),
    /// Moves `closed` to `opening` to `opened` exactly once, so the device is opened by one thread only.
    open_state: std.atomic.Value(u8) = std.atomic.Value(u8).init(@intFromEnum(OpenState.closed)),
    /// Set once a scaled blit failed; later scaled frames go to the CPU while rotation keeps the RGA.
    scale_disabled: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),
    /// Counts scale failure log lines; at most one is written.
    scale_logged: std.atomic.Value(u32) = std.atomic.Value(u32).init(0),
    /// Set once a blend failed; later layers are blended on the CPU while rotation keeps the RGA.
    blend_disabled: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),
    /// Counts blend failure log lines; at most one is written.
    blend_logged: std.atomic.Value(u32) = std.atomic.Value(u32).init(0),
    /// Counts open attempts; used by host tests.
    opens: std.atomic.Value(u32) = std.atomic.Value(u32).init(0),
    /// Counts failure log lines; at most one is written.
    logged: std.atomic.Value(u32) = std.atomic.Value(u32).init(0),
    logFn: *const fn (message: []const u8) void = defaultLog,

    const OpenState = enum(u8) { closed, opening, opened };

    fn defaultLog(message: []const u8) void {
        std.log.warn("{s}", .{message});
    }

    fn fail(self: *RgaRotator, message: []const u8) bool {
        self.disabled.store(true, .release);
        if (self.logged.fetchAdd(1, .acq_rel) == 0) self.logFn(message);
        return false;
    }

    /// Opens the device on the first call from any thread. A thread that loses the race, or arrives while
    /// the winner is still opening, returns false for that frame and falls back to the CPU.
    fn ensureOpen(self: *RgaRotator) bool {
        const opened = @intFromEnum(OpenState.opened);
        if (self.open_state.load(.acquire) == opened) return true;
        if (self.open_state.cmpxchgStrong(@intFromEnum(OpenState.closed), @intFromEnum(OpenState.opening), .acq_rel, .acquire) != null) return false;
        _ = self.opens.fetchAdd(1, .monotonic);
        const rc = linux.open(self.path, .{ .ACCMODE = .RDWR, .CLOEXEC = true }, 0);
        if (@as(isize, @bitCast(rc)) < 0) {
            _ = self.fail("rga: open /dev/rga failed; CPU rotate");
            return false;
        }
        self.fd = @intCast(rc);
        self.open_state.store(opened, .release);
        return true;
    }

    fn copy(ctx: *anyopaque, job: *const display.Copy) bool {
        const self: *RgaRotator = @ptrCast(@alignCast(ctx));
        if (self.disabled.load(.acquire)) return false;
        const request = rotate90Request(job) orelse return false;
        if (comptime builtin.os.tag != .linux) return self.fail("rga: unavailable on this host; CPU rotate");
        if (!self.ensureOpen()) return false;
        var padded = PaddedReq{ .req = request };
        const rc = linux.ioctl(self.fd, RGA_BLIT_SYNC, @intFromPtr(&padded));
        if (@as(isize, @bitCast(rc)) < 0) return self.fail("rga: RGA_BLIT_SYNC failed; CPU rotate");
        return true;
    }

    fn failScale(self: *RgaRotator, message: []const u8) bool {
        self.scale_disabled.store(true, .release);
        if (self.scale_logged.fetchAdd(1, .acq_rel) == 0) self.logFn(message);
        return false;
    }

    /// Marks scaling failed, as a failed scaled blit does; for host tests.
    pub fn failScaleForTest(self: *RgaRotator) bool {
        return self.failScale("rga: scale test failure");
    }

    fn scale(ctx: *anyopaque, job: *const display.ScaledCopy) bool {
        const self: *RgaRotator = @ptrCast(@alignCast(ctx));
        if (self.disabled.load(.acquire) or self.scale_disabled.load(.acquire)) return false;
        const request = scale90Request(job) orelse return false;
        if (comptime builtin.os.tag != .linux) return self.failScale("rga: unavailable on this host; CPU scale");
        if (!self.ensureOpen()) return false;
        var padded = PaddedReq{ .req = request };
        const rc = linux.ioctl(self.fd, RGA_BLIT_SYNC, @intFromPtr(&padded));
        if (@as(isize, @bitCast(rc)) < 0) return self.failScale("rga: scaled RGA_BLIT_SYNC failed; CPU scale");
        return true;
    }

    fn failBlend(self: *RgaRotator, message: []const u8) bool {
        self.blend_disabled.store(true, .release);
        if (self.blend_logged.fetchAdd(1, .acq_rel) == 0) self.logFn(message);
        return false;
    }

    /// Marks blending failed, as a failed blend does; for host tests.
    pub fn failBlendForTest(self: *RgaRotator) bool {
        return self.failBlend("rga: blend test failure");
    }

    fn blend(ctx: *anyopaque, job: *const display.Blend) bool {
        const self: *RgaRotator = @ptrCast(@alignCast(ctx));
        if (self.disabled.load(.acquire) or self.blend_disabled.load(.acquire)) return false;
        const request = blend90Request(job) orelse return false;
        if (comptime builtin.os.tag != .linux) return self.failBlend("rga: unavailable on this host; CPU blend");
        if (!self.ensureOpen()) return false;
        var padded = PaddedReq{ .req = request };
        const rc = linux.ioctl(self.fd, RGA_BLIT_SYNC, @intFromPtr(&padded));
        if (@as(isize, @bitCast(rc)) < 0) return self.failBlend("rga: blend RGA_BLIT_SYNC failed; CPU blend");
        return true;
    }

    /// Blends a fixed 4x4 layer in each alpha mode through the RGA into `scratch` (one 640x480 rotated page)
    /// and compares each pixel to the CPU blend, within 1 per channel. Logs one line per mode
    /// (`rga: blend self-check <mode> ok|mismatch ...|unavailable`); a mismatch disables RGA blending.
    /// Returns whether both modes matched.
    pub fn selfCheckBlend(self: *RgaRotator, scratch: []u32) bool {
        const sw: u32 = 640;
        const sh: u32 = 480;
        if (comptime builtin.os.tag != .linux) {
            self.logFn("rga: blend self-check unavailable on this host");
            return false;
        }
        if (scratch.len < @as(usize, sw) * sh) {
            self.logFn("rga: blend self-check unavailable: no scratch page");
            return false;
        }
        const background: u32 = 0xff2040c0;
        const rect: display.Rect = .{ .x = 101, .y = 53, .width = 4, .height = 4 };
        var all_ok = true;
        inline for (.{ display.Alpha.straight, display.Alpha.premultiplied }) |mode| {
            var layer: [16]u32 = undefined;
            for (&layer, 0..) |*p, i| {
                const a: u32 = @intCast(i * 17); // 0..255 across the tile
                const c: u32 = if (mode == .premultiplied) a * 0xe0 / 0xff else 0xe0;
                p.* = (a << 24) | (c << 16) | (((0xff - c) & 0xff) << 8) | (c / 2);
            }
            @memset(scratch[0 .. @as(usize, sw) * sh], background);
            const job: display.Blend = .{
                .orientation = .rotated_90,
                .src = &layer,
                .src_stride_px = 4,
                .alpha = mode,
                .rect = rect,
                .screen_width = sw,
                .screen_height = sh,
                .dst = scratch[0 .. @as(usize, sw) * sh],
                .dst_stride_px = sh,
                .dst_offset_bytes = 0,
            };
            var line: [160]u8 = undefined;
            if (!blend(self, &job)) {
                self.logFn(std.fmt.bufPrint(&line, "rga: blend self-check {s} unavailable", .{@tagName(mode)}) catch "rga: blend self-check unavailable");
                all_ok = false;
            } else {
                var bad: ?struct { i: usize, got: u32, want: u32 } = null;
                for (layer, 0..) |over, i| {
                    const x = rect.x + @as(u32, @intCast(i % 4));
                    const y = rect.y + @as(u32, @intCast(i / 4));
                    const want = switch (mode) {
                        .straight => rotate.blendStraight(background, over),
                        .premultiplied => rotate.blendPremultiplied(background, over),
                    };
                    const got = scratch[@as(usize, x) * sh + (sh - 1 - y)];
                    if (!near(got, want) and bad == null) bad = .{ .i = i, .got = got, .want = want };
                }
                if (bad) |b| {
                    self.blend_disabled.store(true, .release);
                    all_ok = false;
                    self.logFn(std.fmt.bufPrint(&line, "rga: blend self-check {s} mismatch at {d}: got {x:0>8} want {x:0>8}", .{ @tagName(mode), b.i, b.got, b.want }) catch "rga: blend self-check mismatch");
                } else {
                    self.logFn(std.fmt.bufPrint(&line, "rga: blend self-check {s} ok", .{@tagName(mode)}) catch "rga: blend self-check ok");
                }
            }
        }
        return all_ok;
    }

    fn near(a: u32, b: u32) bool {
        var shift: u5 = 0;
        while (shift < 24) : (shift += 8) {
            const x: i32 = @intCast((a >> shift) & 0xff);
            const y: i32 = @intCast((b >> shift) & 0xff);
            if (@abs(x - y) > 1) return false;
        }
        return true;
    }

    /// Returns the display rotator over this instance; `self` must outlive the display.
    pub fn rotator(self: *RgaRotator) display.Rotator {
        return .{ .ctx = self, .copyFn = copy, .scaleFn = scale, .blendFn = blend };
    }
};
