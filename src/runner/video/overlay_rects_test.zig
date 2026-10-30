//! Exercises overlay blend-region partitioning against span sets.

const std = @import("std");
const device = @import("device");
const subject = @import("overlay_rects.zig");
const video_state = @import("video_state.zig");

const OverlaySpan = video_state.OverlaySpan;
const Rect = device.frame_request.Rect;
const screen_width: u32 = device.config.screen_width;
const screen_height: u32 = device.config.screen_height;

fn span(x: u32, y: u32, len: u32) OverlaySpan {
    return .{ .dst_offset = y * screen_width + x, .len = len };
}

fn contains(rect: Rect, x: u32, y: u32) bool {
    return x >= rect.x and x < rect.x + rect.width and y >= rect.y and y < rect.y + rect.height;
}

fn overlapsViewport(rect: Rect, other: Rect) bool {
    return rect.x < other.x + other.width and other.x < rect.x + rect.width and
        rect.y < other.y + other.height and other.y < rect.y + rect.height;
}

const test_viewport = Rect{ .x = 56, .y = 40, .width = 528, .height = 480 };

test "a bezel outside the viewport yields border rects only" {
    const spans = [_]OverlaySpan{ span(0, 100, 56), span(584, 100, 168) };
    const result = subject.overlayRects(&spans, screen_width, test_viewport);
    try std.testing.expectEqual(@as(u8, 2), result.len);
    for (result.rects[0..result.len]) |rect| try std.testing.expect(!overlapsViewport(rect, test_viewport));
}

test "spans inside the viewport add the viewport rect" {
    const spans = [_]OverlaySpan{span(100, 200, 8)};
    const result = subject.overlayRects(&spans, screen_width, test_viewport);
    try std.testing.expectEqual(@as(u8, 1), result.len);
    try std.testing.expectEqual(@as(u32, 100), result.rects[0].x);
    try std.testing.expectEqual(@as(u32, 200), result.rects[0].y);
    try std.testing.expectEqual(@as(u32, 8), result.rects[0].width);
    try std.testing.expectEqual(@as(u32, 1), result.rects[0].height);
}

test "rects cover every visible span" {
    var spans: [64]OverlaySpan = undefined;
    var seed: u32 = 12345;
    for (&spans) |*item| {
        seed = seed *% 1664525 +% 1013904223;
        const y = (seed >> 8) % screen_height;
        seed = seed *% 1664525 +% 1013904223;
        const x = (seed >> 8) % (screen_width - 1);
        seed = seed *% 1664525 +% 1013904223;
        const len = 1 + (seed >> 8) % (screen_width - x);
        item.* = span(x, y, len);
    }
    std.mem.sort(OverlaySpan, &spans, {}, struct {
        fn less(_: void, a: OverlaySpan, b: OverlaySpan) bool {
            return a.dst_offset < b.dst_offset;
        }
    }.less);
    const result = subject.overlayRects(&spans, screen_width, test_viewport);
    try std.testing.expect(result.len <= 5);
    for (spans) |item| {
        const y = item.dst_offset / screen_width;
        const x0 = item.dst_offset % screen_width;
        var x = x0;
        while (x < x0 + item.len) : (x += 1) {
            var covered: u32 = 0;
            for (result.rects[0..result.len]) |rect| {
                if (contains(rect, x, y)) covered += 1;
            }
            try std.testing.expectEqual(@as(u32, 1), covered);
        }
    }
}

test "rect x origins are 4-pixel aligned" {
    const spans = [_]OverlaySpan{span(57, 100, 3)};
    const result = subject.overlayRects(&spans, screen_width, .{ .x = 57, .y = 40, .width = 520, .height = 480 });
    try std.testing.expectEqual(@as(u8, 1), result.len);
    try std.testing.expectEqual(@as(u32, 56), result.rects[0].x);
    for (result.rects[0..result.len]) |rect| try std.testing.expectEqual(@as(u32, 0), rect.x % 4);
}

test "no spans yields no rects" {
    const result = subject.overlayRects(&.{}, screen_width, test_viewport);
    try std.testing.expectEqual(@as(u8, 0), result.len);
}

test "overlayRectsFor recomputes when the viewport or overlay changes" {
    const layers = @import("video_layers.zig");
    const framebuffer = &video_state.current().framebuffer;
    const previous = framebuffer.overlay_spans;
    defer framebuffer.overlay_spans = previous;

    var spans = [_]OverlaySpan{span(0, 0, 8)};
    framebuffer.overlay_spans = spans[0..];
    var cache = video_state.OverlayRectsCache{};

    const first = layers.overlayRectsFor(&cache, test_viewport).?;
    try std.testing.expect(cache.valid);
    try std.testing.expectEqual(first.len, layers.overlayRectsFor(&cache, test_viewport).?.len);

    // A changed viewport replaces the cached key.
    const moved = Rect{ .x = 0, .y = 0, .width = 8, .height = 4 };
    _ = layers.overlayRectsFor(&cache, moved).?;
    try std.testing.expect(std.meta.eql(cache.viewport, moved));

    // Invalidating the cache after a reload recomputes against the new spans.
    spans[0] = span(16, 2, 4);
    cache.valid = false;
    const third = layers.overlayRectsFor(&cache, moved).?;
    try std.testing.expectEqual(@as(u32, 2), third.rects[0].y);

    framebuffer.overlay_spans = &.{};
    try std.testing.expect(layers.overlayRectsFor(&cache, moved) == null);
}
