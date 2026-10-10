//! Native DS screen packing and the legacy layout used for captures.
const std = @import("std");
pub const screen_pixels = 256 * 192;
pub fn pack(out: []u32, top: [*]const u32, bottom: [*]const u32) void {
    @memcpy(out[0..screen_pixels], top[0..screen_pixels]);
    @memcpy(out[screen_pixels..][0..screen_pixels], bottom[0..screen_pixels]);
}
pub fn compose(out: []u32, pixels: []const u32) void {
    for (0..192) |y| for (0..256) |x| {
        const pixel = pixels[y * 256 + x] | 0xff000000;
        const offset = y * 2 * 512 + x * 2;
        out[offset] = pixel;
        out[offset + 1] = pixel;
        out[offset + 512] = pixel;
        out[offset + 513] = pixel;
    };
    for (0..192) |y| for (0..256) |x| {
        out[(192 + y) * 512 + 256 + x] = pixels[screen_pixels + y * 256 + x] | 0xff000000;
    };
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
    try std.testing.expectEqual(@as(u32, 0xff445566), out[192 * 512 + 256]);
    try std.testing.expectEqual(@as(u32, 0xff445566), out[out.len - 1]);
}

/// References runner-owned staging until it is overwritten or freed.
/// Callers hold the source lease while publishing or composing.
pub const StagedPreview = struct {
    pixels: ?[]const u32 = null,
    pub fn publish(self: *StagedPreview, pixels: []const u32) void {
        std.debug.assert(pixels.len == screen_pixels * 2);
        self.pixels = pixels;
    }
    pub fn clear(self: *StagedPreview) void {
        self.pixels = null;
    }
    pub fn composeInto(self: *const StagedPreview, out: []u32) bool {
        const pixels = self.pixels orelse return false;
        compose(out, pixels);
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
