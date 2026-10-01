//! Exercises row cache behavior and regression cases.

const subject = @import("row_cache.zig");
const Key = subject.Key;
const MAX_LABEL_BYTES = subject.MAX_LABEL_BYTES;
const RenderInputs = subject.RenderInputs;
const RowCache = subject.RowCache;
const std = @import("std");

test "row cache keys include exact text, foreground, dimensions, and font size" {
    const render: RenderInputs = .{
        .foreground = 0xFFFFFFFF,
        .width = 800,
        .height = 44,
        .clip_left = 0,
        .clip_right = 800,
        .origin_x = 48,
        .origin_y = 12,
        .selected = false,
        .font_style = .regular,
        .font_size = 32,
    };
    const first = Key.make("A title", render).?;
    const same = Key.make("A title", render).?;
    var changed_render = render;
    changed_render.foreground = 0xFF00FFFF;
    const changed = Key.make("A title", changed_render).?;
    try std.testing.expect(first.eql(same));
    try std.testing.expect(!first.eql(changed));
    changed_render = render;
    changed_render.clip_right -= 1;
    try std.testing.expect(!first.eql(Key.make("A title", changed_render).?));
    changed_render = render;
    changed_render.origin_x += 1;
    try std.testing.expect(!first.eql(Key.make("A title", changed_render).?));
    changed_render = render;
    changed_render.selected = true;
    try std.testing.expect(!first.eql(Key.make("A title", changed_render).?));
    changed_render = render;
    changed_render.height -= 1;
    try std.testing.expect(!first.eql(Key.make("A title", changed_render).?));
    changed_render = render;
    changed_render.font_size -= 1;
    try std.testing.expect(!first.eql(Key.make("A title", changed_render).?));
    try std.testing.expect(!first.eql(Key.make("A title!", render).?));
    try std.testing.expect(Key.make(&([_]u8{'x'} ** (MAX_LABEL_BYTES + 1)), render) == null);
}

test "row cache returns hits and does not rewrite sources retained by submitted frames" {
    var cache = try RowCache.init(std.testing.allocator, 1, 8, 2, false);
    defer cache.deinit();

    const key_render: RenderInputs = .{
        .foreground = 0xFFFFFFFF,
        .width = 8,
        .height = 2,
        .clip_left = 0,
        .clip_right = 8,
        .origin_x = 1,
        .origin_y = 1,
        .selected = false,
        .font_style = .regular,
        .font_size = 32,
    };
    const first_key = Key.make("first", key_render).?;
    const first_entry = switch (cache.lookup(first_key)) {
        .render => |entry| entry,
        else => return error.ExpectedRenderSlot,
    };
    cache.commit(first_entry, first_key);
    const source = switch (cache.lookup(first_key)) {
        .hit => |source| source,
        else => return error.ExpectedCacheHit,
    };

    source.retain();
    const next_key = Key.make("next", key_render).?;
    try std.testing.expect(cache.lookup(next_key) == .unavailable);

    source.release();
    try std.testing.expect(cache.lookup(next_key) == .render);
}
