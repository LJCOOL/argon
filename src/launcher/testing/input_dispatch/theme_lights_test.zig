//! Tests theme browser accent previews and the lights toggle.

const std = @import("std");
const testing = std.testing;
const dispatch_mod = @import("../../input_dispatch.zig");
const dispatch = dispatch_mod.dispatch;
const handler = @import("../../screens/theme_browser/handler.zig");
const device = @import("device");
const vol_brt = @import("vol_brt");
const TestBackend = @import("backend");
const fixtures = @import("fixtures.zig");
const testCtx = fixtures.testCtx;
const makeThemes = fixtures.makeThemes;
const keyEvent = fixtures.keyEvent;
const Ctx = @import("../../ctx.zig").Ctx;

fn freshLights() void {
    TestBackend.reset();
    vol_brt.lights.reset();
    vol_brt.lights.setBrightnessDuty(50);
}

fn openBrowser(ctx: *Ctx) !void {
    const themes = try makeThemes(testing.allocator, &.{ "Dark", "Light" }, 0xff101010, 0xffeeeeee, &.{ 0xffe94560, 0xff0099cc });
    ctx.saved_theme = .{ .background = 0xff101010, .foreground = 0xffeeeeee, .accent = 0xffe94560 };
    ctx.theme = ctx.saved_theme;
    ctx.applyIntent(.{ .push = .{ .theme_browser = .{
        .selected = 0,
        .scroll = 0,
        .themes = themes,
        .themes_owned = true,
        .load_result = .loaded,
    } } });
}

test "down previews accent on the lights" {
    freshLights();
    var ctx = testCtx(&.{});
    defer ctx.deinit();
    try openBrowser(&ctx);
    _ = dispatch(&ctx, keyEvent(device.config.KEY_DOWN));
    try testing.expectEqual(@as(u24, 0x0099cc), TestBackend.lights.last_rgb);
}

test "B restores saved accent and keeps the toggle" {
    freshLights();
    var ctx = testCtx(&.{});
    defer ctx.deinit();
    try openBrowser(&ctx);
    _ = dispatch(&ctx, keyEvent(device.config.KEY_DOWN));
    handler.toggleLights(&ctx);
    const leave = dispatch(&ctx, keyEvent(device.config.KEY_B)) orelse return error.ExpectedIntent;
    ctx.applyIntent(leave);
    try testing.expectEqual(@as(u24, 0xe94560), TestBackend.lights.last_rgb);
    try testing.expect(!vol_brt.lights.isEnabled());
    try testing.expectEqual(@as(u32, 0), TestBackend.lights.last_scale);
}

test "A keeps preview accent" {
    freshLights();
    var ctx = testCtx(&.{});
    defer ctx.deinit();
    try openBrowser(&ctx);
    _ = dispatch(&ctx, keyEvent(device.config.KEY_DOWN));
    const leave = dispatch(&ctx, keyEvent(device.config.KEY_A)) orelse return error.ExpectedIntent;
    ctx.applyIntent(leave);
    try testing.expectEqual(@as(u24, 0x0099cc), TestBackend.lights.last_rgb);
    vol_brt.lights.setBrightnessDuty(100);
    try testing.expectEqual(@as(u24, 0x0099cc), TestBackend.lights.last_rgb);
}

test "toggleLights flips the lights" {
    freshLights();
    var ctx = testCtx(&.{});
    defer ctx.deinit();
    handler.toggleLights(&ctx);
    try testing.expect(!vol_brt.lights.isEnabled());
    handler.toggleLights(&ctx);
    try testing.expect(vol_brt.lights.isEnabled());
}

test "Y ignored without RGB lights" {
    freshLights();
    var ctx = testCtx(&.{});
    defer ctx.deinit();
    try openBrowser(&ctx);
    try testing.expect(!device.config.capabilities.rgb_lights);
    try testing.expectEqual(@as(?dispatch_mod.Intent, null), dispatch(&ctx, keyEvent(device.config.KEY_Y)));
    try testing.expect(vol_brt.lights.isEnabled());
}
