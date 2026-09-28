//! Renders the charging screen until exit.

const std = @import("std");
const device = @import("device");
const z2d = @import("z2d");
const atlas = @import("atlas");
const input = @import("input");
const tmpfs = @import("tmpfs");
const daemon = @import("daemon");
const fb_mod = @import("fb");
const linux = std.os.linux;
const idle = @import("idle");

const Layout = @import("ui_layout");
const charging_layout = @import("charging_layout.zig");

/// Describes how the charging screen ended.
pub const RunResult = enum {
    /// Continues launcher startup without requesting poweroff.
    normal,
    /// Requests the retained worker to complete poweroff.
    poweroff_requested,
};

fn monotonicNs() u64 {
    var ts: linux.timespec = undefined;
    _ = linux.clock_gettime(.MONOTONIC, &ts);
    return @as(u64, @intCast(ts.sec)) * 1_000_000_000 + @as(u64, @intCast(ts.nsec));
}

fn requestChargingPowerOff() daemon.PowerOffRequestError!RunResult {
    try daemon.requestPowerOff();
    return .poweroff_requested;
}

const RunError = daemon.PowerOffRequestError || daemon.PoweroffWaitError;

fn chargingPoweroffResult(result: daemon.PowerWorkerPollResult) ?RunResult {
    return switch (result) {
        .running => null,
        .poweroff_started => .poweroff_requested,
    };
}

fn pollPoweroff(worker: *daemon.PowerWorker) RunError!?RunResult {
    return chargingPoweroffResult(try worker.pollPoweroff());
}

/// Runs charging UI and updates framebuffer.
pub fn run(
    allocator: std.mem.Allocator,
    io: std.Io,
    sfc: *z2d.Surface,
    fd_int: i32,
    in_fd_int: i32,
    db_enabled: bool,
    db_page: *u1,
    db_var_info: *fb_mod.FbVarScreenInfo,
    theme_bg: u32,
    theme_fg: u32,
    buf_size: u64,
    power_worker: *daemon.PowerWorker,
    layout: Layout,
) RunError!RunResult {
    if (!tmpfs.readCharging()) return .normal;

    const geometry = charging_layout.geometry(layout);
    const scale: f64 = @floatFromInt(layout.scale);
    const ch_body_w = geometry.body_width;
    const ch_body_h = geometry.body_height;
    const ch_body_r = geometry.body_radius;
    const ch_cx = geometry.center_x;
    const ch_body_left = geometry.body_left;
    const ch_body_right = ch_body_left + ch_body_w;
    const ch_icon_top = geometry.body_top;
    const ch_body_bottom = ch_icon_top + ch_body_h;
    const ch_pct_y = geometry.pct_y;
    const ch_bolt_cx = geometry.bolt_x;
    const ch_bolt_top = geometry.bolt_top;
    const ch_bolt_bot = ch_icon_top + 21.0 * scale;
    const ch_bolt_mid = ch_icon_top + 12.0 * scale;

    var ch_pct: u8 = tmpfs.readBattery();

    var idle_last_activity_ns: i64 = 0;
    var idle_warning_active = false;
    var idle_warning_started_ns: i64 = 0;
    idle_last_activity_ns = @as(i64, @intCast(monotonicNs()));

    while (true) {
        if (try pollPoweroff(power_worker)) |result| return result;
        const now: i64 = @as(i64, @intCast(monotonicNs()));

        var ch_ctx = z2d.Context.init(io, allocator, sfc);
        defer ch_ctx.deinit();
        ch_ctx.translate(
            @as(f64, @floatFromInt(device.config.screen_width)),
            @as(f64, @floatFromInt(device.config.screen_height)),
        );
        ch_ctx.rotate(std.math.pi);

        const ch_bg_argb: z2d.pixel.ARGB = .{
            .b = @truncate(theme_bg),
            .g = @truncate(theme_bg >> 8),
            .r = @truncate(theme_bg >> 16),
            .a = @truncate(theme_bg >> 24),
        };
        @memset(sfc.image_surface_argb.buf, @bitCast(ch_bg_argb));

        const ch_fg_argb: z2d.pixel.ARGB = .{
            .b = @truncate(theme_fg),
            .g = @truncate(theme_fg >> 8),
            .r = @truncate(theme_fg >> 16),
            .a = @truncate(theme_fg >> 24),
        };
        ch_ctx.resetPath();
        ch_ctx.setLineWidth(1.0 * scale);
        ch_ctx.setSourceToPixel(.{ .argb = ch_fg_argb });
        ch_ctx.moveTo(ch_body_left + ch_body_r, ch_icon_top) catch return .normal;
        ch_ctx.lineTo(ch_body_right - ch_body_r, ch_icon_top) catch return .normal;
        ch_ctx.arc(ch_body_right - ch_body_r, ch_icon_top + ch_body_r, ch_body_r, 3.0 * std.math.pi / 2.0, 0.0) catch return .normal;
        ch_ctx.lineTo(ch_body_right, ch_body_bottom - ch_body_r) catch return .normal;
        ch_ctx.arc(ch_body_right - ch_body_r, ch_body_bottom - ch_body_r, ch_body_r, 0.0, std.math.pi / 2.0) catch return .normal;
        ch_ctx.lineTo(ch_body_left + ch_body_r, ch_body_bottom) catch return .normal;
        ch_ctx.arc(ch_body_left + ch_body_r, ch_body_bottom - ch_body_r, ch_body_r, std.math.pi / 2.0, std.math.pi) catch return .normal;
        ch_ctx.lineTo(ch_body_left, ch_icon_top + ch_body_r) catch return .normal;
        ch_ctx.arc(ch_body_left + ch_body_r, ch_icon_top + ch_body_r, ch_body_r, std.math.pi, 3.0 * std.math.pi / 2.0) catch return .normal;
        ch_ctx.closePath() catch return .normal;
        ch_ctx.stroke() catch return .normal;

        if (ch_pct > 0) {
            const ch_fill_w: f64 = (@as(f64, @floatFromInt(ch_pct)) / 100.0) * ch_body_w;
            ch_ctx.resetPath();
            ch_ctx.setSourceToPixel(.{ .argb = ch_fg_argb });
            ch_ctx.moveTo(ch_body_left, ch_icon_top) catch return .normal;
            ch_ctx.lineTo(ch_body_left + ch_fill_w, ch_icon_top) catch return .normal;
            ch_ctx.lineTo(ch_body_left + ch_fill_w, ch_body_bottom) catch return .normal;
            ch_ctx.lineTo(ch_body_left, ch_body_bottom) catch return .normal;
            ch_ctx.closePath() catch return .normal;
            ch_ctx.fill() catch return .normal;
        }

        ch_ctx.resetPath();
        ch_ctx.setSourceToPixel(.{ .argb = ch_fg_argb });
        ch_ctx.moveTo(ch_bolt_cx + 7.0 * scale, ch_bolt_top) catch return .normal;
        ch_ctx.lineTo(ch_bolt_cx - 6.0 * scale, ch_bolt_mid) catch return .normal;
        ch_ctx.lineTo(ch_bolt_cx + 6.0 * scale, ch_bolt_mid) catch return .normal;
        ch_ctx.lineTo(ch_bolt_cx - 7.0 * scale, ch_bolt_bot) catch return .normal;
        ch_ctx.closePath() catch return .normal;
        ch_ctx.fill() catch return .normal;

        var ch_pct_buf: [8]u8 = undefined;
        const ch_pct_str = std.fmt.bufPrint(&ch_pct_buf, "{d}%", .{ch_pct}) catch "?%";
        const ch_pixels = std.mem.bytesAsSlice(u32, std.mem.sliceAsBytes(sfc.image_surface_argb.buf));
        const ch_atl = atlas.getAtlas(.regular, geometry.font_size);
        atlas.drawTextClipped(ch_atl, ch_pixels, layout.screen_width, ch_pct_str, @floatCast(ch_cx - atlas.measureText(ch_atl, ch_pct_str) / 2.0), @floatCast(ch_pct_y), 0xFFFFFFFF, geometry.clip_left, geometry.clip_right);

        if (idle_warning_active) {
            const ch_warn_text: []const u8 = "POWERING OFF SOON";
            const ch_warn_w = atlas.measureText(ch_atl, ch_warn_text);
            atlas.drawTextClipped(
                ch_atl,
                ch_pixels,
                layout.screen_width,
                ch_warn_text,
                @floatCast(ch_cx - ch_warn_w / 2.0),
                @floatCast(geometry.center_y + 6.0 * scale),
                0xFFFFFFFF,
                geometry.clip_left,
                geometry.clip_right,
            );
        }

        {
            const ch_raw = std.mem.sliceAsBytes(sfc.image_surface_argb.buf);
            const ch_offset: u64 = if (db_enabled) @as(u64, db_page.* ^ 1) * @as(u64, buf_size) else 0;
            if (!db_enabled) input.waitForVsync(fd_int);
            const ch_w = write_ch: while (true) {
                const ww = linux.pwrite(fd_int, ch_raw.ptr, @intCast(buf_size), @intCast(ch_offset));
                const ww_i: isize = @bitCast(ww);
                if (ww_i < 0) {
                    const werr: linux.E = @enumFromInt(-ww_i);
                    if (werr == linux.E.INTR) continue :write_ch;
                }
                break :write_ch ww;
            };
            const ch_w_i: isize = @bitCast(ch_w);
            if (ch_w_i < 0 or @as(usize, @bitCast(ch_w_i)) != buf_size) {}
            if (db_enabled) {
                fb_mod.panToPage(fd_int, db_var_info, db_page.* ^ 1);
                db_page.* = db_page.* ^ 1;
            }
        }

        {
            const ch_action = idle.checkIdleTimerState(idle_last_activity_ns, idle_warning_active, idle_warning_started_ns, now);
            switch (ch_action) {
                .noop => {},
                .enter_warning => {
                    idle_warning_active = true;
                    idle_warning_started_ns = now;
                },
                .cancel_warning => {
                    idle_warning_active = false;
                    idle_warning_started_ns = 0;
                },
                .power_off => return requestChargingPowerOff(),
            }
        }

        const ch_pr = input.pollInput(in_fd_int, 250);
        if (ch_pr > 0) {
            var ch_ev: input.InputEvent = undefined;
            const ch_n: isize = @bitCast(linux.read(in_fd_int, @ptrCast(&ch_ev), @sizeOf(input.InputEvent)));
            if (ch_n == @as(isize, @intCast(@sizeOf(input.InputEvent)))) {
                if (ch_ev.type == input.EV_KEY) {
                    idle_last_activity_ns = now;
                }
                if (ch_ev.type == input.EV_KEY and ch_ev.value == input.EV_KEY_DOWN and ch_ev.code == device.config.KEY_POWER) {
                    input.drainInput(in_fd_int);
                    break;
                }
            }
        }

        if (!tmpfs.readCharging()) {
            return requestChargingPowerOff();
        }
        ch_pct = tmpfs.readBattery();
    }

    return .normal;
}

test "charging worker completion becomes a waitable result" {
    try std.testing.expectEqual(RunResult.poweroff_requested, chargingPoweroffResult(.poweroff_started).?);
    try std.testing.expect(chargingPoweroffResult(.running) == null);
}

comptime {
    if (!@hasDecl(@This(), "requestChargingPowerOff")) {
        @compileError("charging screen must route poweroff through the daemon worker");
    }
    const return_type = @typeInfo(@TypeOf(run)).@"fn".return_type.?;
    switch (@typeInfo(return_type)) {
        .error_union => |info| if (info.payload != RunResult) {
            @compileError("charging screen must return RunResult");
        },
        else => @compileError("charging screen must propagate poweroff request errors"),
    }
}
