//! Merges a device's gamepad, volume keys and power key into one uinput device, "Argon Input".

const std = @import("std");
const linux = std.os.linux;
const log = @import("log");
const translate = @import("input_translate.zig");
const evdev = @import("evdev.zig");
const sticks = @import("sticks.zig");
const uinput = @import("uinput.zig");

/// Names the merged device's published path.
pub const merged_path = "/tmp/argon-input";
const staging_path = "/tmp/argon-input.new";
const merged_name = "Argon Input";

/// Bounds how long `start` waits for a late-attaching source: 20 lookups, 100 ms apart.
const source_wait_attempts = 20;
const source_poll_ms = 100;
const rescan_ms = 1000;
const logged_key_limit = 32;
const logged_volume_limit = 16;
const logged_stick_limit = 24;

/// Mirrors `struct input_event` on the running kernel.
const RawEvent = extern struct {
    sec: isize,
    usec: isize,
    type: u16,
    code: u16,
    value: i32,
};

const sources = std.enums.values(translate.Source);
var layout_sources: []const translate.SourceName = &.{};

var out_fd: i32 = -1;
var source_fds: [sources.len]i32 = @splat(-1);
var translator: translate.Translator = undefined;
var keys_logged: u32 = 0;
var volume_logged: u32 = 0;
var stick_logged: u32 = 0;
var stick_states: [4]sticks.AxisState = @splat(.{});
var stick_dirs: [4]i2 = @splat(0);

/// Looks up an evdev device path by name.
pub const LookupFn = *const fn ([]const u8, *[32]u8) ?[:0]const u8;
/// Sleeps for the given milliseconds.
pub const SleepFn = *const fn (u32) void;

/// Creates the merged device, publishes it at `/tmp/argon-input` and starts merging.
pub fn start(comptime layout: translate.Layout) error{InputUnavailable}!void {
    return startWith(layout, evdev.findByName, sleepMs);
}

/// Retries `lookup` for `name` every 100 ms, giving up after 20 attempts (2 s).
pub fn awaitSource(name: []const u8, path_buf: *[32]u8, lookup: LookupFn, sleep_ms: SleepFn) error{InputUnavailable}![:0]const u8 {
    var attempt: u32 = 0;
    while (true) {
        if (lookup(name, path_buf)) |path| return path;
        attempt += 1;
        if (attempt >= source_wait_attempts) return error.InputUnavailable;
        sleep_ms(source_poll_ms);
    }
}

/// Runs `start` with injected device lookup and sleep.
pub fn startWith(comptime layout: translate.Layout, lookup: LookupFn, sleep_ms: SleepFn) error{InputUnavailable}!void {
    if (out_fd >= 0) return;
    translator = translate.Translator.init(layout);
    layout_sources = layout.sources;
    out_fd = uinput.create(merged_name, layout.output_codes) orelse {
        log.err("input: uinput device creation failed");
        return error.InputUnavailable;
    };
    errdefer {
        _ = linux.close(out_fd);
        out_fd = -1;
    }
    try publish();

    // The gamepad may attach after boot; wait for it, then let the loop rescan for anything still missing.
    for (layout.sources) |s| {
        if (s.source != .player) continue;
        var path_buf: [32]u8 = undefined;
        _ = awaitSource(s.name, &path_buf, lookup, sleep_ms) catch {};
    }
    for (sources) |source| _ = openSource(source);
    for (sources) |source| {
        if (source_fds[@intFromEnum(source)] < 0) logSource(source, "missing", "");
    }

    const thread = std.Thread.spawn(.{}, loop, .{}) catch {
        log.err("input: merger thread failed to start");
        return error.InputUnavailable;
    };
    thread.detach();
}

fn publish() error{InputUnavailable}!void {
    var node_buf: [32]u8 = undefined;
    // UI_GET_SYSNAME exists from 3.15; fall back to a name lookup if it still fails.
    const node = uinput.eventPath(out_fd, &node_buf) orelse evdev.findByName(merged_name, &node_buf) orelse {
        log.err("input: merged device has no event node");
        return error.InputUnavailable;
    };
    // The kernel node may appear a moment after the device registers.
    var waited: u32 = 0;
    while (linux.access(node, 0) != 0 and waited < 1000) : (waited += 20) sleepMs(20);
    _ = linux.unlink(staging_path);
    if (!ok(linux.symlink(node, staging_path)) or !ok(linux.rename(staging_path, merged_path))) {
        log.err("input: could not publish " ++ merged_path);
        return error.InputUnavailable;
    }
    var msg: [96]u8 = undefined;
    log.info(std.fmt.bufPrint(&msg, "input: merged device at {s}", .{node}) catch "input: merged device");
}

fn openSource(source: translate.Source) bool {
    const s = @intFromEnum(source);
    if (source_fds[s] >= 0) return true;
    var path_buf: [32]u8 = undefined;
    const path = evdev.findByName(sourceName(source), &path_buf) orelse return false;
    const rc = linux.open(path, .{ .ACCMODE = .RDONLY, .NONBLOCK = true, .CLOEXEC = true }, 0);
    if (!ok(rc)) return false;
    source_fds[s] = @intCast(rc);
    logSource(source, "at ", path);
    resyncSource(source);
    if (source == .player) logStickRanges();
    return true;
}

fn resyncSource(source: translate.Source) void {
    const fd = source_fds[@intFromEnum(source)];
    // A lost or unreadable source counts as nothing held, so no key stays stuck.
    const state = if (fd >= 0) evdev.readState(fd, source, translator.layout.sticks) orelse translate.SourceState{} else translate.SourceState{};
    if (source == .player) {
        stick_states = state.sticks;
        stick_dirs = @splat(0);
    }
    var out: translate.Output = .{};
    translator.resync(source, state, &out);
    send(&out);
}

fn loseSource(source: translate.Source) void {
    const s = @intFromEnum(source);
    _ = linux.close(source_fds[s]);
    source_fds[s] = -1;
    logSource(source, "lost", "");
    resyncSource(source);
}

fn loop() void {
    var last_scan = nowMs();
    while (true) {
        var pfds: [sources.len]linux.pollfd = undefined;
        var owners: [sources.len]translate.Source = undefined;
        var count: usize = 0;
        for (sources) |source| {
            const fd = source_fds[@intFromEnum(source)];
            if (fd < 0) continue;
            pfds[count] = .{ .fd = fd, .events = linux.POLL.IN, .revents = 0 };
            owners[count] = source;
            count += 1;
        }
        _ = linux.poll(&pfds, count, rescan_ms);
        for (pfds[0..count], owners[0..count]) |pfd, source| {
            if (pfd.revents & (linux.POLL.HUP | linux.POLL.ERR | linux.POLL.NVAL) != 0) {
                loseSource(source);
            } else if (pfd.revents & linux.POLL.IN != 0) {
                drain(source, pfd.fd);
            }
        }
        const now = nowMs();
        if (now - last_scan >= rescan_ms) {
            last_scan = now;
            for (sources) |source| _ = openSource(source);
        }
    }
}

fn drain(source: translate.Source, fd: i32) void {
    var events: [16]RawEvent = undefined;
    const rc: isize = @bitCast(linux.read(fd, @ptrCast(&events), @sizeOf(@TypeOf(events))));
    if (rc < 0) {
        const errno: linux.E = @enumFromInt(-rc);
        if (errno == .AGAIN or errno == .INTR) return;
        loseSource(source);
        return;
    }
    if (rc == 0) {
        loseSource(source);
        return;
    }
    const n: usize = @as(usize, @intCast(rc)) / @sizeOf(RawEvent);
    var out: translate.Output = .{};
    for (events[0..n]) |e| {
        logVolumeSource(source, e);
        logStickPush(source, e);
        translator.feed(source, .{ .type = e.type, .code = e.code, .value = e.value }, &out);
    }
    send(&out);
    if (translator.needsResync(source)) resyncSource(source);
}

fn send(out: *const translate.Output) void {
    const events = out.slice();
    if (events.len == 0) return;
    var raw: [translate.Output.max_events]RawEvent = undefined;
    for (events, 0..) |e, i| {
        raw[i] = .{ .sec = 0, .usec = 0, .type = e.type, .code = e.code, .value = e.value };
        if (e.type == 1 and keys_logged < logged_key_limit) {
            keys_logged += 1;
            var msg: [48]u8 = undefined;
            log.info(std.fmt.bufPrint(&msg, "input: key {d} {d}", .{ e.code, e.value }) catch "input: key");
        }
    }
    _ = linux.write(out_fd, @ptrCast(&raw), events.len * @sizeOf(RawEvent));
}

// Records which device delivers volume, since trimui_inputd may mirror or take the keyboard.
fn logVolumeSource(source: translate.Source, e: RawEvent) void {
    if (e.type != 1 or (e.code != 114 and e.code != 115) or volume_logged >= logged_volume_limit) return;
    volume_logged += 1;
    var msg: [80]u8 = undefined;
    log.info(std.fmt.bufPrint(&msg, "input: volume {d} {d} from {s}", .{ e.code, e.value, sourceName(source) }) catch "input: volume");
}

// Records each stick axis's resting value and limits, which the device tree does not document.
fn logStickRanges() void {
    const layout = translator.layout.sticks orelse return;
    for (layout.axes(), stick_states) |axis, state| {
        var msg: [96]u8 = undefined;
        log.info(std.fmt.bufPrint(&msg, "input: stick axis {d} value {d} range {d}..{d}", .{ axis.code, state.value, state.range.min, state.range.max }) catch "input: stick axis");
    }
}

// Records the raw value of the first pushes past half travel, so a reversed axis shows in the log.
fn logStickPush(source: translate.Source, e: RawEvent) void {
    if (source != .player or e.type != 3 or stick_logged >= logged_stick_limit) return;
    const layout = translator.layout.sticks orelse return;
    for (layout.axes(), stick_states, &stick_dirs) |axis, state, *dir| {
        if (axis.code != e.code) continue;
        const now = sticks.direction(sticks.scale(.{ .value = e.value, .range = state.range }, false), dir.*);
        if (now == dir.*) return;
        dir.* = now;
        if (now == 0) return;
        stick_logged += 1;
        var msg: [64]u8 = undefined;
        log.info(std.fmt.bufPrint(&msg, "input: stick axis {d} value {d}", .{ e.code, e.value }) catch "input: stick axis");
    }
}

fn logSource(source: translate.Source, what: []const u8, path: []const u8) void {
    var msg: [96]u8 = undefined;
    log.info(std.fmt.bufPrint(&msg, "input: source {s} {s}{s}", .{ sourceName(source), what, path }) catch "input: source");
}

fn sourceName(source: translate.Source) []const u8 {
    for (layout_sources) |s| if (s.source == source) return s.name;
    return "unnamed";
}

fn ok(rc: usize) bool {
    return @as(isize, @bitCast(rc)) >= 0;
}

fn nowMs() i64 {
    var ts: linux.timespec = undefined;
    _ = linux.clock_gettime(.MONOTONIC, &ts);
    return @as(i64, ts.sec) * 1000 + @divTrunc(@as(i64, ts.nsec), 1_000_000);
}

fn sleepMs(ms: u32) void {
    const ts: linux.timespec = .{ .sec = @intCast(ms / 1000), .nsec = @intCast(@as(u64, ms % 1000) * 1_000_000) };
    _ = linux.nanosleep(&ts, null);
}
