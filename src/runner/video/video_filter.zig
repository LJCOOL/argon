//! Selects integer prescales, blends flat CRT pixels, and caches software interpolation weights.

const std = @import("std");
const osd = @import("osd");
const device = @import("device");
const SoftwareFrame = @import("video_frame.zig").SoftwareFrame;

const Tap = struct {
    first: u32,
    last: u32,
    last_weight: u32,
};

/// Describes the integer enlargement sent to the hardware scaler.
pub const PrescaleGeometry = struct {
    /// Stores the intermediate width in pixels.
    width: u32,
    /// Stores the intermediate height in pixels.
    height: u32,
};

fn prescaleFactor(source: u32, output: u32, limit: u32) u32 {
    return @max(1, @min(output, limit) / source);
}

/// Chooses per-axis integer factors within staging bounds; rejects empty geometry or sources exceeding staging capacity.
pub fn prescaleGeometry(sw: u32, sh: u32, dw: u32, dh: u32) ?PrescaleGeometry {
    if (sw == 0 or sh == 0 or dw == 0 or dh == 0 or sw > device.config.screen_width or sh > device.config.screen_height) return null;
    return .{
        .width = sw * prescaleFactor(sw, dw, device.config.screen_width),
        .height = sh * prescaleFactor(sh, dh, device.config.screen_height),
    };
}

fn axisTap(source: u32, output: u32, index: u32, filter: osd.ScalingFilter, limit: u32) Tap {
    if (filter == .nearest) {
        const first: u32 = @intCast(@as(u64, index) * source / output);
        return .{ .first = first, .last = first, .last_weight = 0 };
    }
    const factor = if (filter == .sharp_bilinear) prescaleFactor(source, output, limit) else 1;
    const enlarged = source * factor;
    const coordinate = (@as(f64, @floatFromInt(index)) + 0.5) * @as(f64, @floatFromInt(enlarged)) / @as(f64, @floatFromInt(output)) - 0.5;
    const bounded = std.math.clamp(coordinate, 0, @as(f64, @floatFromInt(enlarged - 1)));
    const first: u32 = @intFromFloat(@floor(bounded));
    const weight: u32 = @intFromFloat(@round((bounded - @floor(bounded)) * 256));
    return .{ .first = first / factor, .last = @min(first + 1, enlarged - 1) / factor, .last_weight = weight };
}

/// Reads one opaque ARGB pixel; assume validated frame storage and bounded coordinates.
pub fn pixel(frame: SoftwareFrame, x: u32, y: u32) u32 {
    const offset = @as(usize, y) * frame.pitch + @as(usize, x) * frame.bytes_per_pixel;
    if (frame.format == .xrgb8888) return std.mem.readInt(u32, frame.bytes[offset..][0..4], .little) | 0xff000000;
    const value = std.mem.readInt(u16, frame.bytes[offset..][0..2], .little);
    const red: u32 = (value >> 11) & 31;
    const green: u32 = (value >> 5) & 63;
    const blue: u32 = value & 31;
    return 0xff000000 | (((red << 3) | (red >> 2)) << 16) | (((green << 2) | (green >> 4)) << 8) | (blue << 3) | (blue >> 2);
}

/// Blends horizontal neighbors with 1-2-1 weights; assume validated storage and bounded coordinates.
pub fn crtPixel(frame: SoftwareFrame, x: u32, y: u32) u32 {
    const left = pixel(frame, x -| 1, y);
    const center = pixel(frame, x, y);
    const right = pixel(frame, @min(x + 1, frame.width - 1), y);
    return crtColor(left, center, right);
}

fn crtColor(left: u32, center: u32, right: u32) u32 {
    var result: u32 = 0xff000000;
    inline for (.{ 0, 8, 16 }) |shift| {
        const sum = ((left >> shift) & 255) + 2 * ((center >> shift) & 255) + ((right >> shift) & 255) + 2;
        result |= (sum >> 2) << shift;
    }
    return result;
}

/// Filters native rows into caller storage; rejects invalid frames or insufficient capacity. Assume source and destination do not overlap.
pub fn prefilterCrtFrame(destination: []u32, frame: SoftwareFrame) ?SoftwareFrame {
    if (!@import("video_frame.zig").validateSoftwareFrameSpan(frame, null)) return null;
    const required = std.math.mul(usize, frame.width, frame.height) catch return null;
    if (required > destination.len) return null;
    for (0..frame.height) |y| {
        filterCrtRow(destination[y * frame.width ..][0..frame.width], frame, @intCast(y));
    }
    return .{
        .bytes = @ptrCast(destination.ptr),
        .width = frame.width,
        .height = frame.height,
        .pitch = @as(usize, frame.width) * @sizeOf(u32),
        .bytes_per_pixel = @sizeOf(u32),
        .format = .xrgb8888,
    };
}

const blend_pixels = 8;
const PixelVec = @Vector(blend_pixels, u32);
const ByteVec = @Vector(blend_pixels * 4, u8);
const WideVec = @Vector(blend_pixels * 4, u16);

fn blendVector(left: PixelVec, center: PixelVec, right: PixelVec) PixelVec {
    const l: WideVec = @as(ByteVec, @bitCast(left));
    const c: WideVec = @as(ByteVec, @bitCast(center));
    const r: WideVec = @as(ByteVec, @bitCast(right));
    const sum = l + c + c + r + @as(WideVec, @splat(2));
    const bytes: ByteVec = @truncate(sum >> @as(WideVec, @splat(2)));
    return @as(PixelVec, @bitCast(bytes)) | @as(PixelVec, @splat(0xff000000));
}

fn filterCrtRow(destination: []u32, frame: SoftwareFrame, y: u32) void {
    const width = frame.width;
    const row = destination[0..width];
    for (row, 0..) |*value, x| value.* = pixel(frame, @intCast(x), y);
    var previous = row[0];
    var x: usize = 0;
    while (x + blend_pixels + 1 <= width) : (x += blend_pixels) {
        const center: PixelVec = row[x..][0..blend_pixels].*;
        const right: PixelVec = row[x + 1 ..][0..blend_pixels].*;
        const left = @shuffle(u32, center, @as(PixelVec, @splat(previous)), std.simd.join(@Vector(1, i32){-1}, std.simd.iota(i32, blend_pixels - 1)));
        previous = center[blend_pixels - 1];
        row[x..][0..blend_pixels].* = blendVector(left, center, right);
    }
    while (x < width) : (x += 1) {
        const center = row[x];
        const right = if (x + 1 < width) row[x + 1] else center;
        row[x] = crtColor(previous, center, right);
        previous = center;
    }
}

/// Filters one native row; rejects invalid frames, row indices, or capacity. Assume source and destination do not overlap.
pub fn prefilterCrtRow(destination: []u32, frame: SoftwareFrame, y: u32) bool {
    if (!@import("video_frame.zig").validateSoftwareFrameSpan(frame, null) or y >= frame.height or destination.len < frame.width) return false;
    filterCrtRow(destination, frame, y);
    return true;
}

fn mix(a: u32, b: u32, weight: u32) u32 {
    const inverse = 256 - weight;
    const rb = (((a & 0x00ff00ff) * inverse + (b & 0x00ff00ff) * weight + 0x00800080) >> 8) & 0x00ff00ff;
    const g = (((a & 0x0000ff00) * inverse + (b & 0x0000ff00) * weight + 0x00008000) >> 8) & 0x0000ff00;
    return 0xff000000 | rb | g;
}

/// Retains interpolation tables until dimensions or the filter change.
pub const Plan = struct {
    /// Stores the cached source width.
    source_w: u32 = 0,
    /// Stores the cached source height.
    source_h: u32 = 0,
    /// Stores the cached output width.
    output_w: u32 = 0,
    /// Stores the cached output height.
    output_h: u32 = 0,
    /// Stores the filter used to compute cached weights.
    filter: osd.ScalingFilter = .nearest,
    /// Maps output columns to weighted source spans.
    columns: [device.config.screen_width]Tap = undefined,
    /// Maps output rows to weighted source spans.
    rows: [device.config.screen_height]Tap = undefined,

    /// Refreshes weights when geometry changes; rejects empty dimensions or oversized output.
    pub fn prepare(self: *Plan, sw: u32, sh: u32, dw: u32, dh: u32, filter: osd.ScalingFilter) bool {
        if (sw == 0 or sh == 0 or dw == 0 or dh == 0 or dw > self.columns.len or dh > self.rows.len) return false;
        if (self.source_w == sw and self.source_h == sh and self.output_w == dw and self.output_h == dh and self.filter == filter) return true;
        self.source_w = sw;
        self.source_h = sh;
        self.output_w = dw;
        self.output_h = dh;
        self.filter = filter;
        for (self.columns[0..dw], 0..) |*tap, index| tap.* = axisTap(sw, dw, @intCast(index), filter, device.config.screen_width);
        for (self.rows[0..dh], 0..) |*tap, index| tap.* = axisTap(sh, dh, @intCast(index), filter, device.config.screen_height);
        return true;
    }

    /// Samples prepared output coordinates; assume the frame matches the prepared source geometry.
    pub fn sample(self: *const Plan, frame: SoftwareFrame, x: u32, y: u32) u32 {
        const column = self.columns[x];
        const row = self.rows[y];
        const a = pixel(frame, column.first, row.first);
        const top = if (column.last_weight == 0 or column.first == column.last) a else mix(a, pixel(frame, column.last, row.first), column.last_weight);
        if (row.last_weight == 0 or row.first == row.last) return top;
        const b = pixel(frame, column.first, row.last);
        const bottom = if (column.last_weight == 0 or column.first == column.last) b else mix(b, pixel(frame, column.last, row.last), column.last_weight);
        return mix(top, bottom, row.last_weight);
    }
};
