//! Compares the target NEON scalers with scalar references and times realistic geometries.
const std = @import("std");
const c_neon = @cImport(@cInclude("scale_neon.h"));

const max_fb_w: u32 = 640;
const max_fb_h: u32 = 480;
const max_src_w: u32 = 320;
const max_src_h: u32 = 240;
const stride_padding: u32 = 3;
const poison: u32 = 0xA5A5A5A5;
const black: u32 = 0xFF000000;

const effect_off: u32 = @intCast(c_neon.SCALE_EFFECT_OFF);
const effect_scanlines: u32 = @intCast(c_neon.SCALE_EFFECT_SCANLINES);

const Format = enum { rgb565, xrgb8888 };

const Case = struct {
    name: []const u8,
    format: Format,
    src_w: u32,
    src_h: u32,
    fb_w: u32,
    fb_h: u32,
    draw_w: u32,
    draw_h: u32,
    dst_col0: u32,
    y_off: u32,
    beam: bool = false,
    bench: bool = false,
    cols: ?[]const u32 = null,
    rows: ?[]const u32 = null,
    beam_rows: ?[]const u8 = null,
};

const cases = [_]Case{
    .{ .name = "tiny", .format = .rgb565, .src_w = 6, .src_h = 3, .fb_w = 11, .fb_h = 7, .draw_w = 7, .draw_h = 4, .dst_col0 = 2, .y_off = 1, .cols = &.{ 5, 4, 3, 2, 1, 0, 3 }, .rows = &.{ 0, 0, 1, 2 } },
    .{ .name = "tiny-xrgb", .format = .xrgb8888, .src_w = 3, .src_h = 2, .fb_w = 9, .fb_h = 5, .draw_w = 6, .draw_h = 3, .dst_col0 = 1, .y_off = 1, .cols = &.{ 2, 2, 1, 1, 0, 0 }, .rows = &.{ 0, 1, 1 } },
    .{ .name = "tail13", .format = .rgb565, .src_w = 9, .src_h = 5, .fb_w = 20, .fb_h = 9, .draw_w = 13, .draw_h = 6, .dst_col0 = 3, .y_off = 2 },
    .{ .name = "tail13-xrgb", .format = .xrgb8888, .src_w = 9, .src_h = 5, .fb_w = 20, .fb_h = 9, .draw_w = 13, .draw_h = 6, .dst_col0 = 3, .y_off = 2, .beam = true },
    .{ .name = "full-width", .format = .rgb565, .src_w = 8, .src_h = 4, .fb_w = 16, .fb_h = 8, .draw_w = 16, .draw_h = 8, .dst_col0 = 0, .y_off = 0 },
    .{ .name = "full-width-xrgb", .format = .xrgb8888, .src_w = 8, .src_h = 4, .fb_w = 16, .fb_h = 8, .draw_w = 16, .draw_h = 8, .dst_col0 = 0, .y_off = 0 },
    .{ .name = "dup-beam", .format = .rgb565, .src_w = 4, .src_h = 3, .fb_w = 12, .fb_h = 10, .draw_w = 8, .draw_h = 9, .dst_col0 = 2, .y_off = 0, .beam = true, .rows = &.{ 0, 0, 0, 1, 1, 2, 2, 2, 2 }, .beam_rows = &.{ 0, 0, 90, 90, 90, 0, 0, 30, 30 } },
    .{ .name = "dup-beam-xrgb", .format = .xrgb8888, .src_w = 4, .src_h = 3, .fb_w = 12, .fb_h = 10, .draw_w = 8, .draw_h = 9, .dst_col0 = 2, .y_off = 0, .beam = true, .rows = &.{ 0, 0, 0, 1, 1, 2, 2, 2, 2 }, .beam_rows = &.{ 0, 0, 90, 90, 90, 0, 0, 30, 30 } },
    .{ .name = "dup-scanlines", .format = .rgb565, .src_w = 4, .src_h = 3, .fb_w = 12, .fb_h = 10, .draw_w = 8, .draw_h = 9, .dst_col0 = 2, .y_off = 1, .rows = &.{ 0, 0, 1, 1, 1, 2, 2, 0, 0 } },
    .{ .name = "int1", .format = .rgb565, .src_w = 50, .src_h = 5, .fb_w = 56, .fb_h = 9, .draw_w = 50, .draw_h = 7, .dst_col0 = 3, .y_off = 1 },
    .{ .name = "int1-xrgb", .format = .xrgb8888, .src_w = 50, .src_h = 5, .fb_w = 56, .fb_h = 9, .draw_w = 50, .draw_h = 7, .dst_col0 = 3, .y_off = 1 },
    .{ .name = "int3", .format = .rgb565, .src_w = 33, .src_h = 5, .fb_w = 104, .fb_h = 9, .draw_w = 99, .draw_h = 7, .dst_col0 = 2, .y_off = 1, .beam = true },
    .{ .name = "int3-xrgb", .format = .xrgb8888, .src_w = 33, .src_h = 5, .fb_w = 104, .fb_h = 9, .draw_w = 99, .draw_h = 7, .dst_col0 = 2, .y_off = 1, .beam = true },
    .{ .name = "int4-tail", .format = .rgb565, .src_w = 37, .src_h = 5, .fb_w = 160, .fb_h = 9, .draw_w = 148, .draw_h = 7, .dst_col0 = 5, .y_off = 1 },
    .{ .name = "int4-tail-xrgb", .format = .xrgb8888, .src_w = 37, .src_h = 5, .fb_w = 160, .fb_h = 9, .draw_w = 148, .draw_h = 7, .dst_col0 = 5, .y_off = 1 },
    .{ .name = "clamped-tail", .format = .rgb565, .src_w = 4, .src_h = 5, .fb_w = 12, .fb_h = 9, .draw_w = 9, .draw_h = 7, .dst_col0 = 1, .y_off = 1, .cols = &.{ 0, 0, 1, 1, 2, 2, 3, 3, 3 } },
    .{ .name = "clamped-tail-xrgb", .format = .xrgb8888, .src_w = 4, .src_h = 5, .fb_w = 12, .fb_h = 9, .draw_w = 9, .draw_h = 7, .dst_col0 = 1, .y_off = 1, .cols = &.{ 0, 0, 1, 1, 2, 2, 3, 3, 3 } },
    .{ .name = "descending-off", .format = .rgb565, .src_w = 7, .src_h = 5, .fb_w = 16, .fb_h = 9, .draw_w = 12, .draw_h = 7, .dst_col0 = 2, .y_off = 1, .cols = &.{ 6, 5, 5, 4, 4, 3, 3, 2, 2, 1, 1, 0 } },
    .{ .name = "descending-off-xrgb", .format = .xrgb8888, .src_w = 7, .src_h = 5, .fb_w = 16, .fb_h = 9, .draw_w = 12, .draw_h = 7, .dst_col0 = 2, .y_off = 1, .cols = &.{ 6, 5, 5, 4, 4, 3, 3, 2, 2, 1, 1, 0 } },
    .{ .name = "snes2x", .format = .rgb565, .src_w = 256, .src_h = 224, .fb_w = 640, .fb_h = 480, .draw_w = 512, .draw_h = 448, .dst_col0 = 64, .y_off = 16, .bench = true },
    .{ .name = "qvga", .format = .rgb565, .src_w = 320, .src_h = 240, .fb_w = 640, .fb_h = 480, .draw_w = 640, .draw_h = 480, .dst_col0 = 0, .y_off = 0, .bench = true },
    .{ .name = "xrgb-fit", .format = .xrgb8888, .src_w = 320, .src_h = 240, .fb_w = 640, .fb_h = 480, .draw_w = 600, .draw_h = 450, .dst_col0 = 20, .y_off = 15, .bench = true },
    .{ .name = "gb", .format = .rgb565, .src_w = 160, .src_h = 144, .fb_w = 640, .fb_h = 480, .draw_w = 533, .draw_h = 480, .dst_col0 = 53, .y_off = 0, .bench = true },
    .{ .name = "qvga-beam", .format = .rgb565, .src_w = 320, .src_h = 240, .fb_w = 640, .fb_h = 480, .draw_w = 640, .draw_h = 480, .dst_col0 = 0, .y_off = 0, .beam = true, .bench = true },
    .{ .name = "snes2x-beam", .format = .rgb565, .src_w = 256, .src_h = 224, .fb_w = 640, .fb_h = 480, .draw_w = 512, .draw_h = 448, .dst_col0 = 64, .y_off = 16, .beam = true, .bench = true },
    .{ .name = "xrgb-fit-beam", .format = .xrgb8888, .src_w = 320, .src_h = 240, .fb_w = 640, .fb_h = 480, .draw_w = 600, .draw_h = 450, .dst_col0 = 20, .y_off = 15, .beam = true, .bench = true },
};

var source16: [(max_src_w + stride_padding) * max_src_h]u16 align(64) = undefined;
var source32: [(max_src_w + stride_padding) * max_src_h]u32 align(64) = undefined;
var expected: [max_fb_w * max_fb_h]u32 align(64) = undefined;
var actual: [max_fb_w * max_fb_h]u32 align(64) = undefined;
var col_lut: [max_fb_w]u32 = undefined;
var row_lut: [max_fb_h]u32 = undefined;
var beam_lut: [max_fb_h]u8 = undefined;

/// Checks every case in both orientations; `bench` additionally prints mean microseconds per frame.
pub fn main(init: std.process.Init) !void {
    if (effect_off != 0 or effect_scanlines != 1) return error.InvalidEffectAbi;
    fillSources();
    for (cases) |case| {
        inline for (.{ true, false }) |reversed| try checkCase(reversed, case);
    }
    const args = init.minimal.args.vector;
    const bench = args.len > 1 and std.mem.eql(u8, std.mem.span(args[1]), "bench");
    if (!bench) return;
    for (cases) |case| {
        if (case.bench) benchCase(case);
    }
}

fn fillSources() void {
    var state: u32 = 0x12345678;
    for (&source16, &source32) |*narrow, *wide| {
        state = state *% 1664525 +% 1013904223;
        narrow.* = @truncate(state >> 8);
        wide.* = state;
    }
}

fn sourceStride(case: Case) u32 {
    return case.src_w + stride_padding;
}

fn prepareLuts(comptime reversed: bool, case: Case) void {
    for (0..case.draw_w) |c| {
        col_lut[c] = if (case.cols) |cols| cols[c] else blk: {
            const index: u32 = if (reversed) case.draw_w - 1 - @as(u32, @intCast(c)) else @intCast(c);
            break :blk @min(index * case.src_w / case.draw_w, case.src_w - 1);
        };
    }
    for (0..case.draw_h) |r| {
        row_lut[r] = if (case.rows) |rows| rows[r] else @min(@as(u32, @intCast(r)) * case.src_h / case.draw_h, case.src_h - 1);
        beam_lut[r] = if (case.beam_rows) |beam| beam[r] else @intCast((r % 3) * 60);
    }
}

fn beamRows(case: Case) ?[*]const u8 {
    return if (case.beam) &beam_lut else null;
}

fn runKernel(comptime reversed: bool, case: Case, mode: u32) void {
    const frame = actual[0 .. case.fb_w * case.fb_h];
    switch (case.format) {
        .rgb565 => (if (reversed) &c_neon.scale_neon_rgb565_to_bgra32 else &c_neon.scale_neon_rgb565_to_bgra32_upright)(
            &source16,
            sourceStride(case),
            frame.ptr,
            case.fb_w,
            case.fb_h,
            case.draw_w,
            case.draw_h,
            &col_lut,
            &row_lut,
            case.dst_col0,
            case.y_off,
            mode,
            beamRows(case),
        ),
        .xrgb8888 => (if (reversed) &c_neon.scale_neon_xrgb8888_beam_to_bgra32 else &c_neon.scale_neon_xrgb8888_beam_to_bgra32_upright)(
            &source32,
            sourceStride(case),
            frame.ptr,
            case.fb_w,
            case.fb_h,
            case.draw_w,
            case.draw_h,
            &col_lut,
            &row_lut,
            case.dst_col0,
            case.y_off,
            beamRows(case),
        ),
    }
}

fn checkCase(comptime reversed: bool, case: Case) !void {
    prepareLuts(reversed, case);
    const modes: []const u32 = if (case.format == .rgb565 and !case.beam) &.{ effect_off, effect_scanlines } else &.{effect_off};
    for (modes) |mode| {
        const count = case.fb_w * case.fb_h;
        @memset(actual[0..count], poison);
        reference(reversed, case, mode);
        runKernel(reversed, case, mode);
        for (actual[0..count], expected[0..count], 0..) |got, want, index| {
            if (got != want) {
                std.debug.print("NEON mismatch case={s} reversed={} mode={d} x={d} y={d} got=0x{x} want=0x{x}\n", .{ case.name, reversed, mode, index % case.fb_w, index / case.fb_w, got, want });
                return error.NEONMismatch;
            }
        }
    }
}

fn benchCase(case: Case) void {
    const iterations = 200;
    prepareLuts(true, case);
    runKernel(true, case, effect_off);
    var start: std.c.timespec = undefined;
    var end: std.c.timespec = undefined;
    _ = std.c.clock_gettime(.MONOTONIC, &start);
    for (0..iterations) |_| runKernel(true, case, effect_off);
    _ = std.c.clock_gettime(.MONOTONIC, &end);
    const elapsed_ns = (@as(i64, end.sec) - start.sec) * std.time.ns_per_s + (@as(i64, end.nsec) - start.nsec);
    std.debug.print("{s} {d}\n", .{ case.name, @divTrunc(elapsed_ns, iterations * std.time.ns_per_us) });
}

fn physicalRow(comptime reversed: bool, case: Case, row: u32) u32 {
    return if (reversed) case.fb_h - 1 - (case.y_off + row) else case.y_off + row;
}

fn reference(comptime reversed: bool, case: Case, mode: u32) void {
    @memset(expected[0 .. case.fb_w * case.fb_h], black);
    for (0..case.draw_h) |r| {
        const source_row = row_lut[r];
        const destination = physicalRow(reversed, case, @intCast(r)) * case.fb_w + case.dst_col0;
        for (0..case.draw_w) |c| {
            const offset = source_row * sourceStride(case) + col_lut[c];
            var pixel = switch (case.format) {
                .rgb565 => rgb565ToBgra(source16[offset]),
                .xrgb8888 => source32[offset] | black,
            };
            if (mode == effect_scanlines and (source_row & 1) != 0) pixel = attenuateRgb(pixel, 3, 4);
            if (case.beam) pixel = attenuateCoverage(pixel, beam_lut[r]);
            expected[destination + c] = pixel;
        }
    }
}

fn rgb565ToBgra(pixel: u16) u32 {
    const r5: u32 = (pixel >> 11) & 0x1F;
    const g6: u32 = (pixel >> 5) & 0x3F;
    const b5: u32 = pixel & 0x1F;
    const r: u32 = (r5 << 3) | (r5 >> 2);
    const g: u32 = (g6 << 2) | (g6 >> 4);
    const b: u32 = (b5 << 3) | (b5 >> 2);
    return b | (g << 8) | (r << 16) | black;
}

fn attenuateRgb(pixel: u32, numerator: u32, denominator: u32) u32 {
    const b = ((pixel >> 0) & 0xFF) * numerator / denominator;
    const g = ((pixel >> 8) & 0xFF) * numerator / denominator;
    const r = ((pixel >> 16) & 0xFF) * numerator / denominator;
    return b | (g << 8) | (r << 16) | black;
}

/// Mirrors display_effect.attenuatePixelCoverage exactly.
fn attenuateCoverage(pixel: u32, coverage: u8) u32 {
    if (coverage == 0) return pixel | black;
    const gain = 255 - @min(255, @as(u32, coverage) * 2);
    return attenuateRgb(pixel, gain, 255);
}
