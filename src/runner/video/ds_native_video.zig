//! Native DS screen packing and the legacy layout used for captures.
const std = @import("std");

test "PiP blends the inset equally over the enlarged screen" {
    const pixels = try std.testing.allocator.alloc(u32, 256 * 192 * 2);
    defer std.testing.allocator.free(pixels);
    const out = try std.testing.allocator.alloc(u32, 512 * 384);
    defer std.testing.allocator.free(out);
    @memset(pixels[0 .. 256 * 192], 0xff000000);
    @memset(pixels[256 * 192 ..], 0xffffffff);
    composeLayout(out, pixels, false);
    try std.testing.expectEqual(@as(u32, 0xff808080), out[192 * 512 + 256]);
    try std.testing.expectEqual(@as(u32, 0xff000000), out[0]);
}

test "packOpaqueMain makes only the main screen opaque" {
    const top = try std.testing.allocator.alloc(u32, screen_pixels);
    defer std.testing.allocator.free(top);
    const bottom = try std.testing.allocator.alloc(u32, screen_pixels);
    defer std.testing.allocator.free(bottom);
    const out = try std.testing.allocator.alloc(u32, screen_pixels * 2);
    defer std.testing.allocator.free(out);
    @memset(top, 0x00112233);
    @memset(bottom, 0x00445566);
    packOpaqueMain(out, top.ptr, bottom.ptr, false);
    try std.testing.expectEqual(@as(u32, 0xff112233), out[0]);
    try std.testing.expectEqual(@as(u32, 0x00445566), out[screen_pixels]);
    packOpaqueMain(out, top.ptr, bottom.ptr, true);
    try std.testing.expectEqual(@as(u32, 0x00112233), out[0]);
    try std.testing.expectEqual(@as(u32, 0xff445566), out[screen_pixels]);
}

test "single screen hides the inset and follows screen swapping in captures" {
    const pixels = try std.testing.allocator.alloc(u32, screen_pixels * 2);
    defer std.testing.allocator.free(pixels);
    const out = try std.testing.allocator.alloc(u32, 512 * 384);
    defer std.testing.allocator.free(out);
    @memset(pixels[0..screen_pixels], 0xff112233);
    @memset(pixels[screen_pixels..], 0xff445566);
    var preview: StagedPreview = .{ .single_screen = true };
    preview.publish(pixels);
    try std.testing.expect(preview.composeInto(out));
    try std.testing.expectEqual(@as(u32, 0xff112233), out[out.len - 1]);
    preview.swapped = true;
    try std.testing.expect(preview.composeInto(out));
    try std.testing.expectEqual(@as(u32, 0xff445566), out[0]);
    try std.testing.expectEqual(@as(u32, 0xff445566), out[out.len - 1]);
}
/// Counts pixels in one native DS screen.
pub const screen_pixels = 256 * 192;
/// Copies both borrowed screens into contiguous runner storage.
pub fn pack(out: []u32, top: [*]const u32, bottom: [*]const u32) void {
    @memcpy(out[0..screen_pixels], top[0..screen_pixels]);
    @memcpy(out[screen_pixels..][0..screen_pixels], bottom[0..screen_pixels]);
}
/// Packs both screens, forcing opaque alpha on the main screen during the copy.
pub fn packOpaqueMain(out: []u32, top: [*]const u32, bottom: [*]const u32, swapped: bool) void {
    const main_src = if (swapped) bottom else top;
    const inset_src = if (swapped) top else bottom;
    const main_offset: usize = if (swapped) screen_pixels else 0;
    const inset_offset: usize = if (swapped) 0 else screen_pixels;
    for (out[main_offset..][0..screen_pixels], main_src[0..screen_pixels]) |*dst, pixel| dst.* = pixel | 0xff000000;
    @memcpy(out[inset_offset..][0..screen_pixels], inset_src[0..screen_pixels]);
}
/// Composes packed screens into the 512×384 display layout.
pub fn compose(out: []u32, pixels: []const u32) void {
    composeLayout(out, pixels, false);
}

/// Composes packed screens, optionally enlarging the bottom screen and insetting the top screen.
pub fn composeLayout(out: []u32, pixels: []const u32, swapped: bool) void {
    composeSelectedLayout(out, pixels, swapped, false);
}

/// Enlarges the selected screen and optionally blends the other screen as a half-opacity inset.
pub fn composeSelectedLayout(out: []u32, pixels: []const u32, swapped: bool, single_screen: bool) void {
    const main_offset: usize = if (swapped) screen_pixels else 0;
    const inset_offset: usize = if (swapped) 0 else screen_pixels;
    for (0..192) |y| for (0..256) |x| {
        const pixel = pixels[main_offset + y * 256 + x] | 0xff000000;
        const offset = y * 2 * 512 + x * 2;
        out[offset] = pixel;
        out[offset + 1] = pixel;
        out[offset + 512] = pixel;
        out[offset + 513] = pixel;
    };
    if (single_screen) return;
    for (0..192) |y| for (0..256) |x| {
        const offset = (192 + y) * 512 + 256 + x;
        const foreground = pixels[inset_offset + y * 256 + x];
        const background = out[offset];
        var blended: u32 = 0xff000000;
        inline for (.{ 0, 8, 16 }) |shift| {
            const channel = (((foreground >> shift) & 0xff) * 128 + ((background >> shift) & 0xff) * 127 + 127) / 255;
            blended |= channel << shift;
        }
        out[offset] = blended;
    };
}
/// Draws a theme crosshair clipped to a 256×192 screen; assume the supplied stride and storage fit.
pub fn drawPointer(pixels: []u32, stride: usize, x: u8, y: u8, background: u32, accent: u32) void {
    var dy: i32 = -5;
    while (dy <= 5) : (dy += 1) {
        var dx: i32 = -5;
        while (dx <= 5) : (dx += 1) {
            const px = @as(i32, x) + dx;
            const py = @as(i32, y) + dy;
            if (px < 0 or px >= 256 or py < 0 or py >= 192) continue;
            const ax = @abs(dx);
            const ay = @abs(dy);
            if ((ax <= 1 and ay <= 5) or (ay <= 1 and ax <= 5)) {
                const foreground = (dx == 0 and ay <= 4) or (dy == 0 and ax <= 4);
                pixels[@as(usize, @intCast(py)) * stride + @as(usize, @intCast(px))] =
                    (if (foreground) accent else background) | 0xff000000;
            }
        }
    }
}

test "native packing and legacy captures preserve layout" {
    const a = try std.testing.allocator.alloc(u32, screen_pixels);
    defer std.testing.allocator.free(a);
    const b = try std.testing.allocator.alloc(u32, screen_pixels);
    defer std.testing.allocator.free(b);
    const p = try std.testing.allocator.alloc(u32, screen_pixels * 2);
    defer std.testing.allocator.free(p);
    const out = try std.testing.allocator.alloc(u32, 512 * 384);
    defer std.testing.allocator.free(out);
    @memset(a, 0x112233);
    @memset(b, 0x445566);
    pack(p, a.ptr, b.ptr);
    compose(out, p);
    try std.testing.expectEqual(@as(u32, 0xff112233), out[0]);
    try std.testing.expectEqual(@as(u32, 0xff112233), out[383 * 512]);
    try std.testing.expectEqual(@as(u32, 0xff2b3c4d), out[192 * 512 + 256]);
    try std.testing.expectEqual(@as(u32, 0xff2b3c4d), out[out.len - 1]);
}

/// References runner-owned staging until it is overwritten or freed.
/// Callers hold the source lease while publishing or composing.
pub const StagedPreview = struct {
    pixels: ?[]const u32 = null,
    swapped: bool = false,
    single_screen: bool = false,
    /// Retains the packed screens until staging is reused.
    pub fn publish(self: *StagedPreview, pixels: []const u32) void {
        std.debug.assert(pixels.len == screen_pixels * 2);
        self.pixels = pixels;
    }
    /// Invalidates the retained staging reference.
    pub fn clear(self: *StagedPreview) void {
        self.pixels = null;
    }
    /// Composes retained screens, returning false when none exist.
    pub fn composeInto(self: *const StagedPreview, out: []u32) bool {
        const pixels = self.pixels orelse return false;
        composeSelectedLayout(out, pixels, self.swapped, self.single_screen);
        return true;
    }
};

test "staged preview composes on demand and invalidates before reuse" {
    const pixels = try std.testing.allocator.alloc(u32, screen_pixels * 2);
    defer std.testing.allocator.free(pixels);
    const out = try std.testing.allocator.alloc(u32, 512 * 384);
    defer std.testing.allocator.free(out);
    @memset(pixels, 0x123456);
    var preview: StagedPreview = .{};
    try std.testing.expect(!preview.composeInto(out));
    preview.publish(pixels);
    // Publishing retains staging, not a copied snapshot.
    pixels[0] = 0xabcdef;
    try std.testing.expect(preview.composeInto(out));
    try std.testing.expectEqual(@as(u32, 0xffabcdef), out[0]);
    try std.testing.expectEqual(@as(u32, 0xff123456), out[out.len - 1]);
    preview.clear();
    try std.testing.expect(!preview.composeInto(out));
}

test "stylus crosshair uses theme colours and clips to the bottom screen" {
    var pixels: [256 * 192]u32 = @splat(0x123456);
    drawPointer(&pixels, 256, 128, 96, 0xff112233, 0xffabcdef);
    try std.testing.expectEqual(@as(u32, 0xffabcdef), pixels[96 * 256 + 128]);
    try std.testing.expectEqual(@as(u32, 0xff112233), pixels[97 * 256 + 129]);
    try std.testing.expectEqual(@as(u32, 0x123456), pixels[0]);
    @memset(&pixels, 0x123456);
    drawPointer(&pixels, 256, 0, 0, 0xff112233, 0xffabcdef);
    try std.testing.expectEqual(@as(u32, 0xffabcdef), pixels[0]);
    try std.testing.expectEqual(@as(u32, 0x123456), pixels[255]);
    drawPointer(&pixels, 256, 255, 191, 0xff112233, 0xffabcdef);
    try std.testing.expectEqual(@as(u32, 0xffabcdef), pixels[pixels.len - 1]);
}

test "legacy crosshair stays inside the inset bottom screen" {
    const pixels = try std.testing.allocator.alloc(u32, 512 * 384);
    defer std.testing.allocator.free(pixels);
    @memset(pixels, 0x123456);
    drawPointer(pixels[192 * 512 + 256 ..], 512, 0, 0, 0xff112233, 0xffabcdef);
    try std.testing.expectEqual(@as(u32, 0xffabcdef), pixels[192 * 512 + 256]);
    try std.testing.expectEqual(@as(u32, 0xff112233), pixels[193 * 512 + 257]);
    try std.testing.expectEqual(@as(u32, 0x123456), pixels[191 * 512 + 256]);
    try std.testing.expectEqual(@as(u32, 0x123456), pixels[192 * 512 + 255]);
    try std.testing.expectEqual(@as(u32, 0x123456), pixels[193 * 512]);
}

test "swapped layout enlarges the bottom screen and moves its pointer" {
    const pixels = try std.testing.allocator.alloc(u32, screen_pixels * 2);
    defer std.testing.allocator.free(pixels);
    const out = try std.testing.allocator.alloc(u32, 512 * 384);
    defer std.testing.allocator.free(out);
    @memset(pixels[0..screen_pixels], 0xff112233);
    @memset(pixels[screen_pixels..], 0xff445566);
    drawPointer(pixels[screen_pixels..], 256, 32, 24, 0xff000000, 0xffabcdef);
    composeLayout(out, pixels, true);
    try std.testing.expectEqual(@as(u32, 0xff445566), out[0]);
    try std.testing.expectEqual(@as(u32, 0xff2a3b4c), out[192 * 512 + 256]);
    try std.testing.expectEqual(@as(u32, 0xffabcdef), out[48 * 512 + 64]);
    composeLayout(out, pixels, false);
    try std.testing.expectEqual(@as(u32, 0xff112233), out[0]);
    try std.testing.expectEqual(@as(u32, 0xff5e7891), out[216 * 512 + 288]);
}
