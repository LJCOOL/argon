//! Records development-only screen takes as numbered raw RGB565 frames.
//!
//! A take lives in `recordings/take-NNNN/` and survives process hand-offs between launcher and
//! runner through a small state file that is only valid for the current boot.

const std = @import("std");
const device = @import("device");

/// Describes how captured pixels are arranged (same meaning as `dev_screenshot.CaptureOrientation`).
pub const Orientation = enum { logical, panel_reversed };

/// Identifies which process or stage supplies frames for a segment.
pub const Producer = enum { launcher, runner_core, runner_menu };

const frame_width = 752;
const frame_height = 560;
const max_segments = 256;
const default_root = device.data_path ++ "/recordings";
const default_boot_id_path = "/proc/sys/kernel/random/boot_id";

const Segment = struct {
    start: u32,
    producer: Producer,
    fps: f64,
    orientation: Orientation,
};

var is_active = std.atomic.Value(bool).init(false);
var root: []const u8 = default_root;
var boot_id_path: []const u8 = default_boot_id_path;

var boot_id_buf: [64]u8 = undefined;
var boot_id_len: usize = 0;
var take_buf: [std.fs.max_path_bytes]u8 = undefined;
var take_len: usize = 0;
var next_index: u32 = 0;

var segments: [max_segments]Segment = undefined;
var segment_count: usize = 0;
var current: ?Segment = null;

var packed_frame: [frame_width * frame_height]u16 = undefined;
var packed_len: usize = 0;

/// Returns whether a take is currently recording (cheap cached flag).
pub fn active() bool {
    return is_active.load(.acquire);
}

/// Packs an ARGB8888 pixel into RGB565.
pub fn argbToRgb565(px: u32) u16 {
    const r: u16 = @truncate((px >> 19) & 0x1F);
    const g: u16 = @truncate((px >> 10) & 0x3F);
    const b: u16 = @truncate((px >> 3) & 0x1F);
    return (r << 11) | (g << 5) | b;
}

/// Resumes a take left by a previous process when its state file matches this boot.
pub fn resumeAtStartup(io: std.Io) void {
    resumeImpl(io) catch abort(io);
}

fn resumeImpl(io: std.Io) !void {
    var path_buf: [std.fs.max_path_bytes]u8 = undefined;
    const state_path = try statePath(&path_buf);
    var buf: [std.fs.max_path_bytes + 128]u8 = undefined;
    const data = std.Io.Dir.cwd().readFile(io, state_path, &buf) catch |err| switch (err) {
        error.FileNotFound => return,
        else => return err,
    };

    var boot: ?[]const u8 = null;
    var take: ?[]const u8 = null;
    var next: ?u32 = null;
    var lines = std.mem.splitScalar(u8, data, '\n');
    while (lines.next()) |line| {
        if (std.mem.startsWith(u8, line, "boot=")) boot = line[5..];
        if (std.mem.startsWith(u8, line, "take=")) take = line[5..];
        if (std.mem.startsWith(u8, line, "next=")) next = std.fmt.parseInt(u32, line[5..], 10) catch null;
    }

    loadBootId(io);
    const valid = boot != null and take != null and next != null and
        std.mem.eql(u8, boot.?, boot_id_buf[0..boot_id_len]) and take.?.len <= take_buf.len;
    if (!valid) {
        deleteState(io);
        return;
    }
    @memcpy(take_buf[0..take.?.len], take.?);
    take_len = take.?.len;
    next_index = next.?;
    segment_count = 0;
    current = null;
    packed_len = 0;
    loadSegments(io);
    is_active.store(true, .release);
}

/// Starts a new take, or stops the current one.
pub fn toggle(io: std.Io) void {
    if (active()) {
        stop(io);
    } else {
        start(io) catch abort(io);
    }
}

fn start(io: std.Io) !void {
    try makeDir(io, root);
    var index: u32 = 1;
    while (true) : (index += 1) {
        const dir = try std.fmt.bufPrint(&take_buf, "{s}/take-{d:0>4}", .{ root, index });
        std.Io.Dir.accessAbsolute(io, dir, .{}) catch |err| switch (err) {
            error.FileNotFound => {
                take_len = dir.len;
                break;
            },
            else => return err,
        };
    }
    try makeDir(io, take_buf[0..take_len]);
    loadBootId(io);
    next_index = 0;
    segment_count = 0;
    current = null;
    packed_len = 0;
    try writeTakeJson(io);
    try persistState(io);
    is_active.store(true, .release);
}

fn makeDir(io: std.Io, path: []const u8) !void {
    std.Io.Dir.createDirAbsolute(io, path, .default_dir) catch |err| switch (err) {
        error.PathAlreadyExists => {},
        else => return err,
    };
}

fn stop(io: std.Io) void {
    writeTakeJson(io) catch {};
    deleteState(io);
    is_active.store(false, .release);
    current = null;
}

/// Opens a new segment unless the producer, frame rate and orientation are unchanged.
pub fn beginSegment(io: std.Io, producer: Producer, fps: f64, orientation: Orientation) void {
    if (!active()) return;
    if (current) |c| {
        if (c.producer == producer and c.fps == fps and c.orientation == orientation) return;
    }
    if (segment_count == max_segments) {
        stop(io);
        return;
    }
    const seg: Segment = .{ .start = next_index, .producer = producer, .fps = fps, .orientation = orientation };
    current = seg;
    segments[segment_count] = seg;
    segment_count += 1;
    writeTakeJson(io) catch abort(io);
}

/// Converts a rendered frame to RGB565, writes it under the next index and keeps the packed copy.
pub fn writeFrame(io: std.Io, pixels: []const u32, width: u32, height: u32, stride_px: u32) void {
    if (!active()) return;
    const count = @as(usize, width) * height;
    if (count == 0 or count > packed_frame.len or stride_px < width or
        pixels.len < @as(usize, stride_px) * (height - 1) + width)
    {
        abort(io);
        return;
    }
    var y: usize = 0;
    while (y < height) : (y += 1) {
        const src = pixels[y * stride_px ..][0..width];
        const dst = packed_frame[y * width ..][0..width];
        for (src, dst) |s, *d| d.* = argbToRgb565(s);
    }
    packed_len = count;
    emit(io) catch abort(io);
}

/// Re-writes the kept packed frame under the next index; no-op before the first frame.
pub fn writeRepeat(io: std.Io) void {
    if (!active() or packed_len == 0) return;
    emit(io) catch abort(io);
}

fn emit(io: std.Io) !void {
    var path_buf: [std.fs.max_path_bytes]u8 = undefined;
    const path = try std.fmt.bufPrint(&path_buf, "{s}/frame-{d:0>6}.raw", .{ take_buf[0..take_len], next_index });
    try std.Io.Dir.cwd().writeFile(io, .{
        .sub_path = path,
        .data = std.mem.sliceAsBytes(packed_frame[0..packed_len]),
    });
    next_index += 1;
    try persistState(io);
}

fn statePath(buf: []u8) ![]const u8 {
    return std.fmt.bufPrint(buf, "{s}/active", .{root});
}

fn persistState(io: std.Io) !void {
    var path_buf: [std.fs.max_path_bytes]u8 = undefined;
    var body_buf: [std.fs.max_path_bytes + 128]u8 = undefined;
    const path = try statePath(&path_buf);
    const body = try std.fmt.bufPrint(&body_buf, "boot={s}\ntake={s}\nnext={d}\n", .{
        boot_id_buf[0..boot_id_len],
        take_buf[0..take_len],
        next_index,
    });
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = path, .data = body });
}

fn deleteState(io: std.Io) void {
    var path_buf: [std.fs.max_path_bytes]u8 = undefined;
    const path = statePath(&path_buf) catch return;
    std.Io.Dir.cwd().deleteFile(io, path) catch {};
}

fn abort(io: std.Io) void {
    deleteState(io);
    is_active.store(false, .release);
    current = null;
}

fn loadBootId(io: std.Io) void {
    var buf: [boot_id_buf.len]u8 = undefined;
    const data = std.Io.Dir.cwd().readFile(io, boot_id_path, &buf) catch {
        boot_id_len = 0;
        return;
    };
    const trimmed = std.mem.trim(u8, data, " \t\r\n");
    @memcpy(boot_id_buf[0..trimmed.len], trimmed);
    boot_id_len = trimmed.len;
}

fn writeTakeJson(io: std.Io) !void {
    var path_buf: [std.fs.max_path_bytes]u8 = undefined;
    const path = try std.fmt.bufPrint(&path_buf, "{s}/take.json", .{take_buf[0..take_len]});
    var json_buf: [max_segments * 128 + 256]u8 = undefined;
    var w: std.Io.Writer = .fixed(&json_buf);
    try w.print("{{\"width\":{d},\"height\":{d},\"format\":\"rgb565le\",\"segments\":[", .{ frame_width, frame_height });
    for (segments[0..segment_count], 0..) |s, i| {
        if (i != 0) try w.writeAll(",");
        try w.print("{{\"start\":{d},\"producer\":\"{s}\",\"fps\":{d},\"orientation\":\"{s}\"}}", .{
            s.start, @tagName(s.producer), s.fps, @tagName(s.orientation),
        });
    }
    try w.writeAll("]}");
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = path, .data = w.buffered() });
}

fn loadSegments(io: std.Io) void {
    var path_buf: [std.fs.max_path_bytes]u8 = undefined;
    const path = std.fmt.bufPrint(&path_buf, "{s}/take.json", .{take_buf[0..take_len]}) catch return;
    var buf: [max_segments * 128 + 256]u8 = undefined;
    const data = std.Io.Dir.cwd().readFile(io, path, &buf) catch return;
    var arena_buf: [max_segments * 256 + 4096]u8 = undefined;
    var fba = std.heap.FixedBufferAllocator.init(&arena_buf);
    const Doc = struct { segments: []const Segment = &.{} };
    const parsed = std.json.parseFromSliceLeaky(Doc, fba.allocator(), data, .{ .ignore_unknown_fields = true }) catch return;
    const n = @min(parsed.segments.len, max_segments);
    @memcpy(segments[0..n], parsed.segments[0..n]);
    segment_count = n;
}

const ModuleTestOwner = @This();

/// Exposes required internals only to regression test builds.
pub const TestAccess = if (@import("builtin").is_test) struct {
    /// Redirects the recordings root directory.
    pub fn setRoot(dir: []const u8) void {
        root = dir;
    }

    /// Redirects the boot ID file.
    pub fn setBootIdPath(path: []const u8) void {
        boot_id_path = path;
    }

    /// Clears all module statics, simulating a fresh process.
    pub fn reset() void {
        is_active.store(false, .release);
        segment_count = 0;
        current = null;
        packed_len = 0;
        next_index = 0;
        take_len = 0;
        boot_id_len = 0;
    }

    /// Provides the original declaration for regression tests.
    pub const default_root_path = ModuleTestOwner.default_root;
} else struct {};
