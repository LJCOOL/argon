//! Tests console-list navigation, drill-in, recents, and guarded actions.

const std = @import("std");
const testing = std.testing;
const dispatch_mod = @import("../../input_dispatch.zig");
const dispatch = dispatch_mod.dispatch;
const Ctx = dispatch_mod.Ctx;
const device = @import("device");
const argon_mod = @import("systems");
const browse = @import("browse");
const fixtures = @import("fixtures.zig");
const testCtx = fixtures.testCtx;
const testSystem = fixtures.testSystem;
const makeRoms = fixtures.makeRoms;
const makeConsoles = fixtures.makeConsoles;
const keyEvent = fixtures.keyEvent;

test "empty console list keeps guarded actions inert" {
    const system = testSystem();
    const systems = [_]argon_mod.System{system};
    var ctx = testCtx(&systems);
    defer ctx.deinit();
    ctx.screen = .{ .console_list = .{ .consoles = &.{}, .selected = 0, .scroll = 0 } };

    for ([_]u16{ device.config.KEY_UP, device.config.KEY_DOWN, device.config.KEY_A, device.config.KEY_B, device.config.KEY_Y }) |key| {
        try testing.expect(dispatch(&ctx, keyEvent(key)) == null);
        try testing.expectEqual(@as(usize, 0), ctx.screen.console_list.selected);
    }
    try testing.expect(dispatch(&ctx, keyEvent(device.config.KEY_MENU)) == null);
}

test "console_list: KEY_UP resets marquee" {
    const system = testSystem();
    const allocator = testing.allocator;
    const systems = [_]argon_mod.System{system};
    var ctx = testCtx(&systems);
    defer ctx.deinit();
    const consoles = try makeConsoles(allocator, &systems[0], 2);
    defer browse.freeConsoleList(allocator, consoles);
    ctx.screen = .{ .console_list = .{ .consoles = consoles, .selected = 1, .scroll = 0 } };
    ctx.settleTo(1);
    ctx.marquee_start_ns = 0;

    const intent = dispatch(&ctx, keyEvent(device.config.KEY_UP));

    try testing.expect(intent == null);
    try testing.expectEqual(@as(usize, 0), ctx.screen.console_list.selected);
    try testing.expect(ctx.animating);
    try testing.expectEqual(@as(f32, 1.0), ctx.anim_start_pos);
    try testing.expectEqual(@as(f32, 0.0), ctx.target_pos);

    try testing.expect(ctx.marquee_start_ns > 0);
}

test "console_list: KEY_DOWN resets marquee" {
    const system = testSystem();
    const allocator = testing.allocator;
    const systems = [_]argon_mod.System{system};
    var ctx = testCtx(&systems);
    defer ctx.deinit();
    const consoles = try makeConsoles(allocator, &systems[0], 2);
    defer browse.freeConsoleList(allocator, consoles);
    ctx.screen = .{ .console_list = .{ .consoles = consoles, .selected = 0, .scroll = 0 } };
    ctx.marquee_start_ns = 0;

    const intent = dispatch(&ctx, keyEvent(device.config.KEY_DOWN));

    try testing.expect(intent == null);
    try testing.expectEqual(@as(usize, 1), ctx.screen.console_list.selected);
    try testing.expect(ctx.animating);
    try testing.expectEqual(@as(f32, 1.0), ctx.target_pos);
    try testing.expect(ctx.marquee_start_ns > 0);
}

test "console_list: selection bar stays put when scrolling reveals the next row" {
    const system = testSystem();
    const allocator = testing.allocator;
    const systems = [_]argon_mod.System{system};
    var ctx = testCtx(&systems);
    defer ctx.deinit();
    ctx.max_visible = 2;
    const consoles = try makeConsoles(allocator, &systems[0], 3);
    defer browse.freeConsoleList(allocator, consoles);
    ctx.screen = .{ .console_list = .{ .consoles = consoles, .selected = 1, .scroll = 0 } };
    ctx.settleTo(1);

    _ = dispatch(&ctx, keyEvent(device.config.KEY_DOWN));

    try testing.expectEqual(@as(usize, 2), ctx.screen.console_list.selected);
    try testing.expectEqual(@as(usize, 1), ctx.screen.console_list.scroll);
    try testing.expect(!ctx.animating);
    try testing.expectEqual(@as(f32, 2.0), ctx.current_pos);
}

test "console_list: KEY_A drill-in emits Navigate with built rom list" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try std.Io.Dir.createDirPath(tmp.dir, std.testing.io, "Roms/GB (Game Boy)");
    try std.Io.Dir.writeFile(tmp.dir, std.testing.io, .{
        .sub_path = "Roms/GB (Game Boy)/Sonic.gb",
        .data = "x",
    });
    var abs_buf: [std.fs.max_path_bytes]u8 = undefined;
    const n = try tmp.dir.realPath(std.testing.io, &abs_buf);

    const allocator = testing.allocator;
    const system = testSystem();
    const systems = [_]argon_mod.System{system};
    var ctx = testCtx(&systems);
    defer ctx.deinit();

    const rom_dir = try std.fmt.allocPrint(allocator, "{s}/Roms/GB (Game Boy)", .{abs_buf[0..n]});
    const consoles = try allocator.alloc(browse.ConsoleEntry, 1);
    consoles[0] = .{
        .display_name = try allocator.dupe(u8, "Game Boy"),
        .system = &systems[0],
        .rom_path = rom_dir,
    };
    defer browse.freeConsoleList(allocator, consoles);
    ctx.screen = .{ .console_list = .{ .consoles = consoles, .selected = 0, .scroll = 0 } };

    const intent = dispatch(&ctx, keyEvent(device.config.KEY_A)) orelse return error.ExpectedIntent;

    try testing.expect(intent == .navigate);
    try testing.expectEqual(@as(usize, 1), intent.navigate.rom_browse.roms.len);
    try testing.expect(std.mem.endsWith(u8, intent.navigate.rom_browse.roms[0].file_path, "Sonic.gb"));
    try testing.expectEqual(@as(usize, 0), intent.navigate.rom_browse.selected);
    try testing.expectEqual(@as(usize, 0), intent.navigate.rom_browse.scroll);

    try testing.expect(!@hasField(Ctx, "art_cache"));

    try testing.expectEqual(@as(f32, 0.0), ctx.current_pos);
    try testing.expectEqual(@as(f32, 0.0), ctx.target_pos);

    defer browse.freeRomList(allocator, intent.navigate.rom_browse.roms);
}

test "console_list: KEY_A with empty roms still emits Navigate" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try std.Io.Dir.createDirPath(tmp.dir, std.testing.io, "Roms/GB (Game Boy)");
    var abs_buf: [std.fs.max_path_bytes]u8 = undefined;
    const n = try tmp.dir.realPath(std.testing.io, &abs_buf);

    const allocator = testing.allocator;
    const system = testSystem();
    const systems = [_]argon_mod.System{system};
    var ctx = testCtx(&systems);
    defer ctx.deinit();

    const rom_dir = try std.fmt.allocPrint(allocator, "{s}/Roms/GB (Game Boy)", .{abs_buf[0..n]});
    const consoles = try allocator.alloc(browse.ConsoleEntry, 1);
    consoles[0] = .{
        .display_name = try allocator.dupe(u8, "Game Boy"),
        .system = &systems[0],
        .rom_path = rom_dir,
    };
    defer browse.freeConsoleList(allocator, consoles);
    ctx.screen = .{ .console_list = .{ .consoles = consoles, .selected = 0, .scroll = 0 } };

    const intent = dispatch(&ctx, keyEvent(device.config.KEY_A)) orelse return error.ExpectedIntent;

    try testing.expect(intent == .navigate);
    try testing.expectEqual(@as(usize, 0), intent.navigate.rom_browse.roms.len);
    try testing.expectEqual(@as(usize, 0), intent.navigate.rom_browse.selected);
    defer browse.freeRomList(allocator, intent.navigate.rom_browse.roms);
}

test "console_list: KEY_B at root" {
    const system = testSystem();
    const allocator = testing.allocator;
    const systems = [_]argon_mod.System{system};
    var ctx = testCtx(&systems);
    defer ctx.deinit();
    const consoles = try makeConsoles(allocator, &systems[0], 2);
    defer browse.freeConsoleList(allocator, consoles);
    ctx.screen = .{ .console_list = .{ .consoles = consoles, .selected = 1, .scroll = 0 } };
    ctx.marquee_start_ns = 0;

    const intent = dispatch(&ctx, keyEvent(device.config.KEY_B));

    try testing.expect(intent == null);
    try testing.expectEqual(@as(usize, 1), ctx.screen.console_list.selected);
    try testing.expectEqual(@as(i64, 0), ctx.marquee_start_ns);
}

test "console_list: unknown keycode yields null intent" {
    const system = testSystem();
    const allocator = testing.allocator;
    const systems = [_]argon_mod.System{system};
    var ctx = testCtx(&systems);
    defer ctx.deinit();
    const consoles = try makeConsoles(allocator, &systems[0], 2);
    defer browse.freeConsoleList(allocator, consoles);
    ctx.screen = .{ .console_list = .{ .consoles = consoles, .selected = 1, .scroll = 0 } };
    ctx.marquee_start_ns = 0;

    const intent = dispatch(&ctx, keyEvent(0xFFFF));

    try testing.expect(intent == null);
    try testing.expectEqual(@as(usize, 1), ctx.screen.console_list.selected);
    try testing.expectEqual(@as(i64, 0), ctx.marquee_start_ns);
}

test "console_list: KEY_Y emits Navigate with recents copy" {
    const system = testSystem();
    const allocator = testing.allocator;
    const systems = [_]argon_mod.System{system};
    var ctx = testCtx(&systems);
    defer ctx.deinit();
    const consoles = try makeConsoles(allocator, &systems[0], 2);
    defer browse.freeConsoleList(allocator, consoles);
    ctx.screen = .{ .console_list = .{ .consoles = consoles, .selected = 1, .scroll = 0 } };

    ctx.recents_roms = try makeRoms(allocator, &systems[0], &.{ "Sonic.gb", "Zelda.gb" });

    const intent = dispatch(&ctx, keyEvent(device.config.KEY_Y)) orelse return error.ExpectedIntent;

    try testing.expect(intent == .navigate);
    try testing.expect(intent.navigate.rom_browse.is_recents);
    try testing.expectEqual(@as(usize, 2), intent.navigate.rom_browse.roms.len);
    try testing.expectEqual(@as(usize, 0), intent.navigate.rom_browse.selected);
    try testing.expectEqual(@as(usize, 0), intent.navigate.rom_browse.scroll);

    try testing.expectEqual(consoles.ptr, intent.navigate.rom_browse.consoles.ptr);
    try testing.expectEqual(@as(usize, 1), intent.navigate.rom_browse.console_selected);
    try testing.expectEqual(@as(usize, 0), intent.navigate.rom_browse.console_scroll);

    try testing.expectEqual(@as(f32, 0.0), ctx.current_pos);
    try testing.expectEqual(@as(f32, 0.0), ctx.target_pos);
    try testing.expect(!@hasField(Ctx, "art_cache"));

    try testing.expect(intent.navigate.rom_browse.roms.ptr != ctx.recents_roms.ptr);

    defer browse.freeRomList(allocator, intent.navigate.rom_browse.roms);
}

test "console_list: KEY_Y with empty recents_roms is a no-op" {
    const system = testSystem();
    const allocator = testing.allocator;
    const systems = [_]argon_mod.System{system};
    var ctx = testCtx(&systems);
    defer ctx.deinit();
    const consoles = try makeConsoles(allocator, &systems[0], 2);
    defer browse.freeConsoleList(allocator, consoles);
    ctx.screen = .{ .console_list = .{ .consoles = consoles, .selected = 1, .scroll = 0 } };
    ctx.recents_roms = &.{};
    ctx.banner_msg = null;

    const intent = dispatch(&ctx, keyEvent(device.config.KEY_Y));

    try testing.expect(intent == null);
    try testing.expect(ctx.banner_msg == null);
    try testing.expect(ctx.screen == .console_list);
    try testing.expectEqual(@as(usize, 1), ctx.screen.console_list.selected);
}
