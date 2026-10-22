//! Renders the charging screen until exit.

const std = @import("std");
const z2d = @import("z2d");
const input = @import("input");
const buttons = input.buttons;
const tmpfs = @import("tmpfs");
const daemon = @import("daemon");
const fb_mod = @import("fb");
const linux = std.os.linux;
const idle = @import("idle");

const Layout = @import("ui_layout");
const charging_render = @import("charging_render.zig");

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
    theme_accent: u32,
    buf_size: u64,
    power_worker: *daemon.PowerWorker,
    layout: Layout,
) RunError!RunResult {
    if (!tmpfs.readCharging()) return .normal;

    var ch_pct: u8 = tmpfs.readBattery();

    var idle_last_activity_ns: i64 = 0;
    var idle_warning_active = false;
    var idle_warning_started_ns: i64 = 0;
    idle_last_activity_ns = @as(i64, @intCast(monotonicNs()));

    while (true) {
        if (try pollPoweroff(power_worker)) |result| return result;
        const now: i64 = @as(i64, @intCast(monotonicNs()));

        charging_render.drawFrame(allocator, io, sfc, layout, ch_pct, idle_warning_active, theme_bg, theme_fg, theme_accent) catch return .normal;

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
                if (ch_ev.type == input.EV_KEY and ch_ev.value == input.EV_KEY_DOWN and buttons.fromKeycode(ch_ev.code) == .power) {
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

const ModuleTestOwner = @This();

/// Exposes required internals only to regression test builds.
pub const TestAccess = if (@import("builtin").is_test) struct {
    /// Provides the original declaration for regression tests.
    pub const chargingPoweroffResult = ModuleTestOwner.chargingPoweroffResult;
} else struct {};
