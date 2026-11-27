//! SPIKE: times in-game menu frames by phase and logs windows and hitches.

const std = @import("std");
const monotonicNs = @import("clock").monotonicNs;

/// Names the timed phases of one menu frame.
pub const Phase = enum { input, render, wait, copy, submit, pace };

const window_frames = 120;
const hitch_ns: u64 = 25_000_000;

var phase_ns = [_]u64{0} ** @typeInfo(Phase).@"enum".fields.len;
var phase_sum = [_]u64{0} ** phase_ns.len;
var phase_max = [_]u64{0} ** phase_ns.len;
var last_start: u64 = 0;
var frames: u32 = 0;
var hitches: u32 = 0;
var period_sum: u64 = 0;
var period_max: u64 = 0;
var mark_ns: u64 = 0;
var kind: []const u8 = "";

/// Names the optional sub-parts a menu may report inside its render phase.
pub const Part = enum { chrome, bar, rows, rows_drawn, assemble, unpremultiply };
var part_frame = [_]u64{0} ** @typeInfo(Part).@"enum".fields.len;
var part_sum = [_]u64{0} ** part_frame.len;
var part_max = [_]u64{0} ** part_frame.len;
var parts_used = false;

/// Records a sub-part value (ns, or a count for `rows_drawn`) for this frame.
pub fn part(p: Part, value: u64) void {
    part_frame[@intFromEnum(p)] += value;
    parts_used = true;
}

/// Starts the clock for a phase.
pub fn begin() void {
    mark_ns = monotonicNs();
}

/// Adds the time since `begin` to a phase and restarts the clock.
pub fn end(phase: Phase) void {
    const now = monotonicNs();
    phase_ns[@intFromEnum(phase)] += now -| mark_ns;
    mark_ns = now;
}

/// Opens a menu frame of the named kind.
pub fn frameStart(menu_kind: []const u8) void {
    kind = menu_kind;
    phase_ns = @splat(0);
    part_frame = @splat(0);
    mark_ns = monotonicNs();
}

/// Closes a menu frame at its start-to-start period and logs hitches and windows.
pub fn frameEnd(log: anytype, frame_target_ns: u64) void {
    const now = monotonicNs();
    const period = if (last_start == 0) 0 else now -| last_start;
    last_start = now;
    if (period == 0 or period > 1_000_000_000) return;
    frames += 1;
    period_sum += period;
    period_max = @max(period_max, period);
    for (phase_ns, 0..) |v, i| {
        phase_sum[i] += v;
        phase_max[i] = @max(phase_max[i], v);
    }
    for (part_frame, 0..) |v, i| {
        part_sum[i] += v;
        part_max[i] = @max(part_max[i], v);
    }
    var buf: [320]u8 = undefined;
    if (period > hitch_ns) {
        hitches += 1;
        log.info(std.fmt.bufPrint(&buf, "menuperf hitch {s}: period_us={d} input={d} render={d} wait={d} copy={d} submit={d} pace={d}", .{ kind, period / 1000, phase_ns[0] / 1000, phase_ns[1] / 1000, phase_ns[2] / 1000, phase_ns[3] / 1000, phase_ns[4] / 1000, phase_ns[5] / 1000 }) catch "menuperf hitch");
        if (parts_used) log.info(std.fmt.bufPrint(&buf, "menuperf hitch {s} parts: chrome={d} bar={d} rows={d} rows_drawn={d} assemble={d} unpremultiply={d}", .{ kind, part_frame[0] / 1000, part_frame[1] / 1000, part_frame[2] / 1000, part_frame[3], part_frame[4] / 1000, part_frame[5] / 1000 }) catch "menuperf hitch parts");
    }
    if (frames < window_frames) return;
    const n: u64 = frames;
    log.info(std.fmt.bufPrint(&buf, "menuperf {s}: target_us={d} period avg={d} max={d} hitches={d}/{d} | avg/max us input={d}/{d} render={d}/{d} wait={d}/{d} copy={d}/{d} submit={d}/{d} pace={d}/{d}", .{
        kind,                    frame_target_ns / 1000, period_sum / n / 1000,   period_max / 1000,   hitches,                 frames,
        phase_sum[0] / n / 1000, phase_max[0] / 1000,    phase_sum[1] / n / 1000, phase_max[1] / 1000, phase_sum[2] / n / 1000, phase_max[2] / 1000,
        phase_sum[3] / n / 1000, phase_max[3] / 1000,    phase_sum[4] / n / 1000, phase_max[4] / 1000, phase_sum[5] / n / 1000, phase_max[5] / 1000,
    }) catch "menuperf window");
    if (parts_used) log.info(std.fmt.bufPrint(&buf, "menuperf {s} parts avg/max us: chrome={d}/{d} bar={d}/{d} rows={d}/{d} rows_drawn={d}/{d} assemble={d}/{d} unpremultiply={d}/{d}", .{
        kind,
        part_sum[0] / n / 1000,
        part_max[0] / 1000,
        part_sum[1] / n / 1000,
        part_max[1] / 1000,
        part_sum[2] / n / 1000,
        part_max[2] / 1000,
        part_sum[3] / n,
        part_max[3],
        part_sum[4] / n / 1000,
        part_max[4] / 1000,
        part_sum[5] / n / 1000,
        part_max[5] / 1000,
    }) catch "menuperf parts");
    part_sum = @splat(0);
    part_max = @splat(0);
    parts_used = false;
    frames = 0;
    hitches = 0;
    period_sum = 0;
    period_max = 0;
    phase_sum = @splat(0);
    phase_max = @splat(0);
}

/// Forgets the previous frame so the first frame after a menu opens is not a hitch.
pub fn reset() void {
    last_start = 0;
}
