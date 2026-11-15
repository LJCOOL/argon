//! Checks how the Brick maps runner frames onto display-engine layer positions.

const std = @import("std");
const lp = @import("brick/layer_plan.zig");
const fr = @import("frame_request.zig");

const limits: lp.Limits = .{ .screen_width = 1024, .screen_height = 768, .osd_rows = 468, .badge_width = 80, .badge_rows = 32 };

fn rect(x: u32, y: u32, w: u32, h: u32) fr.Rect {
    return .{ .x = x, .y = y, .width = w, .height = h };
}

fn cpuCore() fr.CoreFrame {
    return .{
        .source_width = 256,
        .source_height = 224,
        .source_format = .rgb565,
        .staged = .{ .width = 1024, .height = 768, .stride_bytes = 4096 },
        .staging = .cpu_scaled,
        .viewport = .{ .x_offset = 128, .y_offset = 48, .draw_width = 768, .draw_height = 672, .safe_width = 768, .safe_height = 672 },
        .effect = .none,
    };
}

fn deviceCore(staged_width: u32) fr.CoreFrame {
    var core = cpuCore();
    core.staging = .device_scaled;
    core.staged = .{ .width = staged_width, .height = 224, .stride_bytes = lp.stagingStrideBytes(staged_width, 1024).? };
    return core;
}

fn coreRequest(core: fr.CoreFrame) fr.FrameRequest {
    return .{ .content = .{ .core = core } };
}

fn at(p: lp.Plan, position: lp.Position) ?lp.Layer {
    return p.layers[@intFromEnum(position)];
}

fn dualRequest(swapped: bool, inset: bool) fr.FrameRequest {
    return .{ .content = .{ .dual_screen = .{
        .placement = rect(0, 0, 1024, 768),
        .screen = .{ .width = 256, .height = 192, .stride_bytes = 256 * 4 },
        .swapped = swapped,
        .inset = inset,
        .full_display = true,
    } } };
}

test "positions sit on channels 0, 2 and 3 in rising z order" {
    try std.testing.expectEqual(@as(u32, 0), lp.placements[@intFromEnum(lp.Position.game)].channel);
    try std.testing.expectEqual(@as(u32, 2), lp.placements[@intFromEnum(lp.Position.effect)].channel);
    const badge = lp.placements[@intFromEnum(lp.Position.badge)];
    try std.testing.expectEqual(@as(u32, 3), badge.channel);
    try std.testing.expectEqual(@as(u32, 2), badge.layer_id);
    try std.testing.expectEqual(@as(u8, 14), badge.zorder);
    for (lp.placements) |placement| try std.testing.expect(placement.channel != 1);
}

test "cpu-scaled core frame fills the screen from staging" {
    const request = coreRequest(cpuCore());
    const p = lp.plan(&request, limits).?;
    const game = at(p, .game).?;
    try std.testing.expectEqual(lp.BufferKind.staging, game.buffer);
    try std.testing.expectEqual(rect(0, 0, 1024, 768), game.crop);
    try std.testing.expectEqual(rect(0, 0, 1024, 768), game.screen);
    try std.testing.expectEqual(@as(u32, 1024), game.buffer_width);
    try std.testing.expectEqual(lp.PixelFormat.xrgb8888, game.format);
    try std.testing.expect(!game.per_pixel_alpha);
    for ([_]lp.Position{ .effect, .overlay, .osd, .badge }) |position| try std.testing.expectEqual(@as(?lp.Layer, null), at(p, position));
}

test "device-scaled core frame scales the staged size into the viewport" {
    const request = coreRequest(deviceCore(256));
    const game = at(lp.plan(&request, limits).?, .game).?;
    try std.testing.expectEqual(rect(0, 0, 256, 224), game.crop);
    try std.testing.expectEqual(rect(128, 48, 768, 672), game.screen);
    try std.testing.expectEqual(@as(u32, 256), game.buffer_width);
    try std.testing.expectEqual(@as(u32, 224), game.buffer_height);
}

test "an odd staged width pads the buffer and crops to the width" {
    const request = coreRequest(deviceCore(239));
    const game = at(lp.plan(&request, limits).?, .game).?;
    try std.testing.expectEqual(@as(u32, 240), game.buffer_width);
    try std.testing.expectEqual(@as(u32, 239), game.crop.width);
}

test "staging stride pads to 64 bytes and refuses widths off the screen" {
    try std.testing.expectEqual(@as(?u32, 960), lp.stagingStrideBytes(239, 1024));
    try std.testing.expectEqual(@as(?u32, 4096), lp.stagingStrideBytes(1024, 1024));
    try std.testing.expectEqual(@as(?u32, null), lp.stagingStrideBytes(0, 1024));
    try std.testing.expectEqual(@as(?u32, null), lp.stagingStrideBytes(1025, 1024));
}

test "a staged stride the presenter did not hand out is declined" {
    var core = deviceCore(256);
    core.staged.stride_bytes = 256 * 4 + 64;
    const request = coreRequest(core);
    try std.testing.expectEqual(@as(?lp.Plan, null), lp.plan(&request, limits));
}

test "device-scaled frame with a clipped viewport is declined" {
    var core = deviceCore(256);
    core.viewport.draw_width = 1100;
    core.viewport.safe_width = 1024;
    core.viewport.x_offset = 0;
    const request = coreRequest(core);
    try std.testing.expectEqual(@as(?lp.Plan, null), lp.plan(&request, limits));
}

test "a viewport off the screen is declined" {
    var core = cpuCore();
    core.viewport.x_offset = 400;
    const request = coreRequest(core);
    try std.testing.expectEqual(@as(?lp.Plan, null), lp.plan(&request, limits));
}

test "lcd effect adds the mask over the game" {
    var core = cpuCore();
    core.effect = .{ .lcd = .{ .source_columns = &.{}, .source_rows = &.{} } };
    const request = coreRequest(core);
    const effect = at(lp.plan(&request, limits).?, .effect).?;
    try std.testing.expectEqual(lp.BufferKind.lcd, effect.buffer);
    try std.testing.expectEqual(rect(0, 0, 1024, 768), effect.screen);
    try std.testing.expectEqual(rect(0, 0, 1024, 768), effect.crop);
    try std.testing.expectEqual(lp.PixelFormat.argb8888, effect.format);
    try std.testing.expect(effect.per_pixel_alpha);
}

test "display image fills the screen from staging" {
    const request: fr.FrameRequest = .{ .content = .display_image };
    const game = at(lp.plan(&request, limits).?, .game).?;
    try std.testing.expectEqual(rect(0, 0, 1024, 768), game.crop);
    try std.testing.expectEqual(rect(0, 0, 1024, 768), game.screen);
    try std.testing.expectEqual(@as(u32, 1024), game.buffer_width);
}

test "dual screen swaps main and inset halves" {
    const request = dualRequest(true, true);
    const p = lp.plan(&request, limits).?;
    const game = at(p, .game).?;
    const inset = at(p, .effect).?;
    try std.testing.expectEqual(@as(u32, 256), game.buffer_width);
    try std.testing.expectEqual(@as(u32, 384), game.buffer_height);
    try std.testing.expectEqual(rect(0, 192, 256, 192), game.crop);
    try std.testing.expectEqual(rect(0, 0, 1024, 768), game.screen);
    try std.testing.expect(!game.per_pixel_alpha);
    try std.testing.expectEqual(rect(0, 0, 256, 192), inset.crop);
    try std.testing.expectEqual(rect(512, 384, 512, 384), inset.screen);
    try std.testing.expectEqual(lp.BufferKind.staging, inset.buffer);
    try std.testing.expect(inset.per_pixel_alpha);
}

test "dual screen without inset leaves the effect position empty" {
    const request = dualRequest(false, false);
    const p = lp.plan(&request, limits).?;
    try std.testing.expectEqual(rect(0, 0, 256, 192), at(p, .game).?.crop);
    try std.testing.expectEqual(@as(?lp.Layer, null), at(p, .effect));
}

test "dual screen placement off the screen is declined" {
    var request = dualRequest(false, true);
    request.content.dual_screen.placement = rect(512, 0, 1024, 768);
    try std.testing.expectEqual(@as(?lp.Plan, null), lp.plan(&request, limits));
}

test "overlay shows full screen whatever its rects" {
    var request = coreRequest(cpuCore());
    request.overlay = .{ .rects = @splat(rect(0, 0, 10, 10)), .len = 1 };
    const overlay = at(lp.plan(&request, limits).?, .overlay).?;
    try std.testing.expectEqual(lp.BufferKind.overlay, overlay.buffer);
    try std.testing.expectEqual(rect(0, 0, 1024, 768), overlay.screen);
    try std.testing.expect(overlay.per_pixel_alpha);
}

test "osd tile crops its rows from the osd buffer onto its rect" {
    var request = coreRequest(cpuCore());
    request.osd = rect(100, 600, 824, 156);
    const osd = at(lp.plan(&request, limits).?, .osd).?;
    try std.testing.expectEqual(lp.BufferKind.osd, osd.buffer);
    try std.testing.expectEqual(@as(u32, 1024), osd.buffer_width);
    try std.testing.expectEqual(@as(u32, 468), osd.buffer_height);
    try std.testing.expectEqual(rect(0, 0, 824, 156), osd.crop);
    try std.testing.expectEqual(rect(100, 600, 824, 156), osd.screen);
}

test "a hidden OSD slide position leaves the OSD empty" {
    var request = coreRequest(cpuCore());
    request.osd = rect(100, 768, 824, 156);
    const p = lp.plan(&request, limits).?;
    try std.testing.expectEqual(@as(?lp.Layer, null), at(p, .osd));
}

test "an OSD taller than its layer is declined" {
    var request = coreRequest(cpuCore());
    request.osd = rect(0, 0, 1024, 469);
    try std.testing.expectEqual(@as(?lp.Plan, null), lp.plan(&request, limits));
}

test "a partly visible OSD past the bottom edge is declined" {
    var request = coreRequest(cpuCore());
    request.osd = rect(0, 700, 1024, 156);
    try std.testing.expectEqual(@as(?lp.Plan, null), lp.plan(&request, limits));
}

test "badge shows its buffer at its rect" {
    var request = coreRequest(cpuCore());
    request.badge = rect(930, 14, 80, 32);
    const badge = at(lp.plan(&request, limits).?, .badge).?;
    try std.testing.expectEqual(lp.BufferKind.badge, badge.buffer);
    try std.testing.expectEqual(@as(u32, 80), badge.buffer_width);
    try std.testing.expectEqual(rect(0, 0, 80, 32), badge.crop);
    try std.testing.expectEqual(rect(930, 14, 80, 32), badge.screen);
}

test "a badge outside the screen is declined" {
    var request = coreRequest(cpuCore());
    request.badge = rect(1000, 14, 80, 32);
    try std.testing.expectEqual(@as(?lp.Plan, null), lp.plan(&request, limits));
}

test "changed flags only positions whose layer differs" {
    var request = coreRequest(cpuCore());
    request.osd = rect(100, 600, 824, 156);
    const a = lp.plan(&request, limits).?;
    request.osd = rect(100, 590, 824, 156);
    const b = lp.plan(&request, limits).?;
    try std.testing.expectEqual([5]bool{ false, false, false, true, false }, lp.changed(a, b));
    try std.testing.expectEqual([5]bool{ false, false, false, false, false }, lp.changed(a, a));
}
