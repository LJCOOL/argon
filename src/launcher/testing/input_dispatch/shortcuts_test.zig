//! Tests global launcher shortcuts and resumable autosave validation.

const std = @import("std");
const testing = std.testing;
const dispatch_mod = @import("../../input_dispatch.zig");
const dispatch = dispatch_mod.dispatch;
const Ctx = dispatch_mod.Ctx;
const applyIntent = dispatch_mod.applyIntent;
const device = @import("device");
const z2d = @import("z2d");
const autosave = @import("autosave");
const argon_mod = @import("systems");
const screen_mod = @import("screen");
const fixtures = @import("fixtures.zig");
const testCtx = fixtures.testCtx;
const testSystem = fixtures.testSystem;
const keyEvent = fixtures.keyEvent;

const AutosaveFixture = struct {
    allocator: std.mem.Allocator,
    rom_path: []u8,
    state_root: []u8,

    fn deinit(self: *AutosaveFixture) void {
        self.allocator.free(self.rom_path);
        self.allocator.free(self.state_root);
    }
};

fn makeResumableAutosave(allocator: std.mem.Allocator, tmp: anytype) !AutosaveFixture {
    try std.Io.Dir.createDirPath(tmp.dir, testing.io, "Roms");
    try std.Io.Dir.writeFile(tmp.dir, testing.io, .{ .sub_path = "Roms/Metroid.gb", .data = "rom" });
    try std.Io.Dir.createDirPath(tmp.dir, testing.io, "states/GB");
    try std.Io.Dir.writeFile(tmp.dir, testing.io, .{ .sub_path = "states/GB/Metroid.auto", .data = "state" });

    var root_buf: [std.fs.max_path_bytes]u8 = undefined;
    const root_len = try tmp.dir.realPath(testing.io, &root_buf);
    const rom_path = try std.fmt.allocPrint(allocator, "{s}/Roms/Metroid.gb", .{root_buf[0..root_len]});
    errdefer allocator.free(rom_path);
    const state_root = try std.fmt.allocPrint(allocator, "{s}/states", .{root_buf[0..root_len]});
    return .{ .allocator = allocator, .rom_path = rom_path, .state_root = state_root };
}

fn installResumableAutosave(ctx: *Ctx, allocator: std.mem.Allocator, fixture: AutosaveFixture) !void {
    ctx.autosave_state_path = fixture.state_root;
    ctx.latest_autosave = .{
        .system_tag = try allocator.dupe(u8, "GB"),
        .rom_path = try allocator.dupe(u8, fixture.rom_path),
    };
}

fn expectLatestResume(ctx: *Ctx, expected_rom_path: []const u8) !void {
    const screen_before = std.meta.activeTag(ctx.screen);
    const intent = dispatch(ctx, keyEvent(device.config.KEY_MENU)) orelse return error.ExpectedIntent;

    try testing.expect(intent == .launch);
    try testing.expectEqualStrings("GB", intent.launch.autosave.system_tag);
    try testing.expectEqualStrings(expected_rom_path, intent.launch.autosave.rom_path);
    try testing.expectEqual(screen_before, std.meta.activeTag(ctx.screen));
}

test "global Menu resumes the latest autosave from every launcher screen" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var fixture = try makeResumableAutosave(testing.allocator, &tmp);
    defer fixture.deinit();

    const system = testSystem();
    const systems = [_]argon_mod.System{system};
    const screens = [_]screen_mod.Screen{
        .{ .console_list = .{ .consoles = &.{}, .selected = 0, .scroll = 0 } },
        .{ .rom_browse = .{
            .consoles = &.{},
            .console_selected = 0,
            .console_scroll = 0,
            .roms = &.{},
            .selected = 0,
            .scroll = 0,
        } },
        .{ .system_settings = .{ .selected = 0, .scroll = 0 } },
        .{ .theme_browser = .{
            .selected = 0,
            .scroll = 0,
            .themes = &.{},
            .load_result = .missing,
        } },
    };

    for (screens) |initial_screen| {
        var ctx = testCtx(&systems);
        defer ctx.deinit();
        try installResumableAutosave(&ctx, testing.allocator, fixture);
        ctx.screen = initial_screen;
        try expectLatestResume(&ctx, fixture.rom_path);
    }
}

test "global Menu is a silent no-op without an autosave identity" {
    const system = testSystem();
    const systems = [_]argon_mod.System{system};
    var ctx = testCtx(&systems);
    defer ctx.deinit();
    var background: [1]z2d.pixel.ARGB = undefined;
    ctx.bg_pixels = background[0..];
    ctx.banner_msg = "preserved";

    const intent = dispatch(&ctx, keyEvent(device.config.KEY_MENU));

    try testing.expect(intent == null);
    try testing.expect(ctx.screen == .console_list);
    try testing.expect(ctx.return_stack.items.len == 0);
    try testing.expectEqualStrings("preserved", ctx.banner_msg.?);
    try testing.expect(ctx.bg_pixels.?.ptr == background[0..].ptr);
}

test "global Menu rejects malformed or stale autosave identities silently" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var fixture = try makeResumableAutosave(testing.allocator, &tmp);
    defer fixture.deinit();

    const system = testSystem();
    const systems = [_]argon_mod.System{system};
    var ctx = testCtx(&systems);
    defer ctx.deinit();
    var background: [1]z2d.pixel.ARGB = undefined;
    ctx.bg_pixels = background[0..];
    ctx.banner_msg = "preserved";

    ctx.latest_autosave = .{
        .system_tag = try testing.allocator.dupe(u8, "GB\n"),
        .rom_path = try testing.allocator.dupe(u8, fixture.rom_path),
    };
    try testing.expect(dispatch(&ctx, keyEvent(device.config.KEY_MENU)) == null);
    try testing.expect(ctx.return_stack.items.len == 0);
    try testing.expectEqualStrings("preserved", ctx.banner_msg.?);
    try testing.expect(ctx.bg_pixels.?.ptr == background[0..].ptr);
}

test "global Menu rejects a missing autosave state silently" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var fixture = try makeResumableAutosave(testing.allocator, &tmp);
    defer fixture.deinit();

    const system = testSystem();
    const systems = [_]argon_mod.System{system};
    var ctx = testCtx(&systems);
    defer ctx.deinit();
    try installResumableAutosave(&ctx, testing.allocator, fixture);
    const missing_root = try std.fmt.allocPrint(testing.allocator, "{s}/missing", .{fixture.state_root});
    defer testing.allocator.free(missing_root);
    ctx.autosave_state_path = missing_root;
    ctx.banner_msg = "preserved";
    const intent = dispatch(&ctx, keyEvent(device.config.KEY_MENU));

    try testing.expect(intent == null);
    try testing.expect(ctx.return_stack.items.len == 0);
    try testing.expectEqualStrings("preserved", ctx.banner_msg.?);
}

test "global Select pushes settings from every non-settings screen" {
    const screens = [_]screen_mod.Screen{
        .{ .console_list = .{ .consoles = &.{}, .selected = 0, .scroll = 0 } },
        .{ .rom_browse = .{
            .consoles = &.{},
            .console_selected = 0,
            .console_scroll = 0,
            .roms = &.{},
            .selected = 0,
            .scroll = 0,
        } },
        .{ .theme_browser = .{
            .selected = 0,
            .scroll = 0,
            .themes = &.{},
            .load_result = .empty,
        } },
    };

    for (screens) |initial_screen| {
        var ctx = testCtx(&.{});
        defer ctx.deinit();
        ctx.screen = initial_screen;
        const before = std.meta.activeTag(ctx.screen);

        const intent = dispatch(&ctx, keyEvent(device.config.KEY_SELECT)) orelse return error.ExpectedIntent;
        try testing.expect(intent == .push);
        try testing.expect(intent.push == .system_settings);
        try testing.expectEqual(@as(usize, 0), intent.push.system_settings.selected);
        try testing.expectEqual(@as(usize, 0), intent.push.system_settings.scroll);
        try testing.expectEqual(before, std.meta.activeTag(ctx.screen));

        ctx.applyIntent(intent);
        try testing.expect(ctx.screen == .system_settings);
        try testing.expectEqual(@as(usize, 1), ctx.return_stack.items.len);

        const back = dispatch(&ctx, keyEvent(device.config.KEY_B)) orelse return error.ExpectedIntent;
        try testing.expect(back == .pop);
        ctx.applyIntent(back);
        try testing.expectEqual(before, std.meta.activeTag(ctx.screen));
    }
}

test "global Select is inert while system settings is active" {
    var ctx = testCtx(&.{});
    defer ctx.deinit();
    ctx.screen = .{ .system_settings = .{ .selected = 0, .scroll = 0 } };

    const intent = dispatch(&ctx, keyEvent(device.config.KEY_SELECT));

    try testing.expect(intent == null);
    try testing.expect(ctx.screen == .system_settings);
    try testing.expect(ctx.return_stack.items.len == 0);
}
