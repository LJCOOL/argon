//! Tests ROM browser navigation, normalized controls, and launch requests.

const std = @import("std");
const testing = std.testing;
const dispatch_mod = @import("../../input_dispatch.zig");
const dispatch = dispatch_mod.dispatch;
const Ctx = dispatch_mod.Ctx;
const Intent = dispatch_mod.Intent;
const device = @import("device");
const input_mod = @import("input");
const argon_mod = @import("systems");
const browse = @import("browse");
const fixtures = @import("fixtures.zig");
const testCtx = fixtures.testCtx;
const testSystem = fixtures.testSystem;
const makeRoms = fixtures.makeRoms;
const makeConsoles = fixtures.makeConsoles;
const keyEvent = fixtures.keyEvent;

test "PlayStation auxiliary button stays inert in the ROM browser" {
    const system = testSystem();
    const systems = [_]argon_mod.System{system};
    const roms = try makeRoms(testing.allocator, &systems[0], &.{"Metroid.gb"});
    defer browse.freeRomList(testing.allocator, roms);
    var ctx = testCtx(&systems);
    defer ctx.deinit();
    ctx.button_layout = .playstation;
    ctx.screen = .{ .rom_browse = .{
        .consoles = &.{},
        .console_selected = 0,
        .console_scroll = 0,
        .roms = roms,
        .selected = 0,
        .scroll = 0,
        .is_recents = false,
    } };

    const secondary = dispatch(&ctx, keyEvent(device.config.KEY_X)) orelse return error.ExpectedIntent;
    try testing.expect(secondary == .launch);
    try testing.expect(!secondary.launch.explicit.autoload);

    try testing.expect(dispatch(&ctx, keyEvent(device.config.KEY_Y)) == null);
}

test "rom_browse: KEY_B from recents restores console_list verbatim" {
    const system = testSystem();
    const allocator = testing.allocator;
    const systems = [_]argon_mod.System{system};
    var ctx = testCtx(&systems);
    defer ctx.deinit();
    const consoles = try makeConsoles(allocator, &systems[0], 2);
    const roms = try makeRoms(allocator, &systems[0], &.{ "Sonic.gb", "Zelda.gb" });
    defer browse.freeRomList(allocator, roms);
    ctx.screen = .{ .rom_browse = .{
        .consoles = consoles,
        .console_selected = 1,
        .console_scroll = 1,
        .roms = roms,
        .selected = 0,
        .scroll = 0,
        .is_recents = true,
    } };

    const intent = dispatch(&ctx, keyEvent(device.config.KEY_B)) orelse return error.ExpectedIntent;

    try testing.expect(intent == .navigate);
    try testing.expect(intent.navigate == .console_list);
    try testing.expectEqual(@as(usize, 1), intent.navigate.console_list.selected);
    try testing.expectEqual(@as(usize, 1), intent.navigate.console_list.scroll);
    try testing.expectEqual(@as(usize, 2), intent.navigate.console_list.consoles.len);

    try testing.expect(!@hasField(Ctx, "art_cache"));

    defer browse.freeConsoleList(allocator, consoles);
}

test "rom_browse: KEY_B from recents with empty consoles still restores" {
    const system = testSystem();
    const allocator = testing.allocator;
    const systems = [_]argon_mod.System{system};
    var ctx = testCtx(&systems);
    defer ctx.deinit();
    const roms = try makeRoms(allocator, &systems[0], &.{"Sonic.gb"});
    defer browse.freeRomList(allocator, roms);
    ctx.screen = .{ .rom_browse = .{
        .consoles = &.{},
        .console_selected = 0,
        .console_scroll = 0,
        .roms = roms,
        .selected = 0,
        .scroll = 0,
        .is_recents = true,
    } };

    const intent = dispatch(&ctx, keyEvent(device.config.KEY_B)) orelse return error.ExpectedIntent;

    try testing.expect(intent == .navigate);
    try testing.expect(intent.navigate == .console_list);
    try testing.expectEqual(@as(usize, 0), intent.navigate.console_list.consoles.len);
}

test "rom_browse: KEY_UP starts lerp" {
    const system = testSystem();
    const allocator = testing.allocator;
    const systems = [_]argon_mod.System{system};
    var ctx = testCtx(&systems);
    defer ctx.deinit();
    const roms = try makeRoms(allocator, &systems[0], &.{ "Sonic.gb", "Zelda.gb" });
    defer browse.freeRomList(allocator, roms);
    ctx.screen = .{ .rom_browse = .{
        .consoles = &.{},
        .console_selected = 0,
        .console_scroll = 0,
        .roms = roms,
        .selected = 1,
        .scroll = 0,
        .is_recents = false,
    } };
    ctx.current_pos = 1.0;
    ctx.anim_t = 0.5;
    ctx.animating = false;
    ctx.frame_deadline = 1000;
    ctx.marquee_start_ns = 0;

    const intent = dispatch(&ctx, keyEvent(device.config.KEY_UP));

    try testing.expect(intent == null);
    try testing.expectEqual(@as(usize, 0), ctx.screen.rom_browse.selected);

    try testing.expectEqual(@as(f32, 1.0), ctx.anim_start_pos);
    try testing.expectEqual(@as(f32, 0.0), ctx.target_pos);
    try testing.expectEqual(@as(f32, 0.0), ctx.anim_t);
    try testing.expect(ctx.animating);
    try testing.expect(ctx.frame_deadline >= 1000);
    try testing.expect(ctx.marquee_start_ns > 0);
}

test "rom_browse: KEY_DOWN starts lerp + marquee" {
    const system = testSystem();
    const allocator = testing.allocator;
    const systems = [_]argon_mod.System{system};
    var ctx = testCtx(&systems);
    defer ctx.deinit();
    const roms = try makeRoms(allocator, &systems[0], &.{ "Sonic.gb", "Zelda.gb" });
    defer browse.freeRomList(allocator, roms);
    ctx.screen = .{ .rom_browse = .{
        .consoles = &.{},
        .console_selected = 0,
        .console_scroll = 0,
        .roms = roms,
        .selected = 0,
        .scroll = 0,
        .is_recents = false,
    } };
    ctx.current_pos = 0.0;
    ctx.marquee_start_ns = 0;

    const intent = dispatch(&ctx, keyEvent(device.config.KEY_DOWN));

    try testing.expect(intent == null);
    try testing.expectEqual(@as(usize, 1), ctx.screen.rom_browse.selected);
    try testing.expectEqual(@as(f32, 1.0), ctx.target_pos);
    try testing.expect(ctx.animating);
    try testing.expect(ctx.marquee_start_ns > 0);
}

test "rom_browse list: viewport movement animates from the previous selection" {
    const system = testSystem();
    const allocator = testing.allocator;
    const systems = [_]argon_mod.System{system};
    var ctx = testCtx(&systems);
    defer ctx.deinit();
    ctx.max_visible = 2;
    ctx.view_mode = .list;
    const roms = try makeRoms(allocator, &systems[0], &.{ "Sonic.gb", "Zelda.gb", "Mario.gb" });
    defer browse.freeRomList(allocator, roms);
    ctx.screen = .{ .rom_browse = .{
        .consoles = &.{},
        .console_selected = 0,
        .console_scroll = 0,
        .roms = roms,
        .selected = 1,
        .scroll = 0,
        .is_recents = false,
    } };
    ctx.settleTo(1);

    _ = dispatch(&ctx, keyEvent(device.config.KEY_DOWN));

    try testing.expectEqual(@as(usize, 2), ctx.screen.rom_browse.selected);
    try testing.expectEqual(@as(usize, 1), ctx.screen.rom_browse.scroll);
    try testing.expect(ctx.animating);
    try testing.expectEqual(@as(f32, 1.0), ctx.current_pos);
}

test "rom_browse: horizontal Left and Right navigate only in coverflow" {
    const system = testSystem();
    const allocator = testing.allocator;
    const systems = [_]argon_mod.System{system};
    const roms = try makeRoms(allocator, &systems[0], &.{ "Sonic.gb", "Zelda.gb", "Mario.gb" });
    defer browse.freeRomList(allocator, roms);

    var ctx = testCtx(&systems);
    defer ctx.deinit();
    ctx.view_mode = .horizontal_coverflow;
    ctx.screen = .{ .rom_browse = .{
        .consoles = &.{},
        .console_selected = 0,
        .console_scroll = 0,
        .roms = roms,
        .selected = 1,
        .scroll = 0,
        .is_recents = false,
    } };

    _ = dispatch(&ctx, keyEvent(device.config.KEY_LEFT));
    try testing.expectEqual(@as(usize, 0), ctx.screen.rom_browse.selected);

    _ = dispatch(&ctx, keyEvent(device.config.KEY_RIGHT));
    _ = dispatch(&ctx, keyEvent(device.config.KEY_RIGHT));
    _ = dispatch(&ctx, keyEvent(device.config.KEY_RIGHT));
    try testing.expectEqual(@as(usize, 2), ctx.screen.rom_browse.selected);

    ctx.view_mode = .list;
    _ = dispatch(&ctx, keyEvent(device.config.KEY_LEFT));
    try testing.expectEqual(@as(usize, 2), ctx.screen.rom_browse.selected);
    _ = dispatch(&ctx, keyEvent(device.config.KEY_UP));
    try testing.expectEqual(@as(usize, 1), ctx.screen.rom_browse.selected);
    _ = dispatch(&ctx, keyEvent(device.config.KEY_DOWN));
    try testing.expectEqual(@as(usize, 2), ctx.screen.rom_browse.selected);
}

test "rom_browse: Up and Down do not navigate in horizontal coverflow" {
    const system = testSystem();
    const allocator = testing.allocator;
    const systems = [_]argon_mod.System{system};
    const roms = try makeRoms(allocator, &systems[0], &.{ "Sonic.gb", "Zelda.gb", "Mario.gb" });
    defer browse.freeRomList(allocator, roms);

    var ctx = testCtx(&systems);
    defer ctx.deinit();
    ctx.view_mode = .horizontal_coverflow;
    ctx.current_pos = 1.25;
    ctx.target_pos = 2.0;
    ctx.anim_start_pos = 1.0;
    ctx.anim_t = 0.4;
    ctx.animating = true;
    ctx.frame_deadline = 4321;
    ctx.marquee_start_ns = 8765;
    ctx.screen = .{ .rom_browse = .{
        .consoles = &.{},
        .console_selected = 0,
        .console_scroll = 1,
        .roms = roms,
        .selected = 1,
        .scroll = 1,
        .is_recents = false,
    } };

    const selected = ctx.screen.rom_browse.selected;
    const scroll = ctx.screen.rom_browse.scroll;
    const current_pos = ctx.current_pos;
    const target_pos = ctx.target_pos;
    const anim_start_pos = ctx.anim_start_pos;
    const anim_t = ctx.anim_t;
    const animating = ctx.animating;
    const frame_deadline = ctx.frame_deadline;
    const marquee_start_ns = ctx.marquee_start_ns;

    for ([_]u16{ device.config.KEY_UP, device.config.KEY_DOWN }) |key| {
        try testing.expectEqual(@as(?Intent, null), dispatch(&ctx, keyEvent(key)));
        try testing.expectEqual(selected, ctx.screen.rom_browse.selected);
        try testing.expectEqual(scroll, ctx.screen.rom_browse.scroll);
        try testing.expectEqual(current_pos, ctx.current_pos);
        try testing.expectEqual(target_pos, ctx.target_pos);
        try testing.expectEqual(anim_start_pos, ctx.anim_start_pos);
        try testing.expectEqual(anim_t, ctx.anim_t);
        try testing.expectEqual(animating, ctx.animating);
        try testing.expectEqual(frame_deadline, ctx.frame_deadline);
        try testing.expectEqual(marquee_start_ns, ctx.marquee_start_ns);
    }
}

test "rom_browse: KEY_UP while animating retargets from current position" {
    const system = testSystem();
    const allocator = testing.allocator;
    const systems = [_]argon_mod.System{system};
    var ctx = testCtx(&systems);
    defer ctx.deinit();
    const roms = try makeRoms(allocator, &systems[0], &.{ "Sonic.gb", "Zelda.gb" });
    defer browse.freeRomList(allocator, roms);
    ctx.screen = .{ .rom_browse = .{
        .consoles = &.{},
        .console_selected = 0,
        .console_scroll = 0,
        .roms = roms,
        .selected = 1,
        .scroll = 0,
        .is_recents = false,
    } };

    ctx.animating = true;
    ctx.current_pos = 0.5;
    ctx.target_pos = 1.0;
    ctx.anim_t = 0.5;
    ctx.frame_deadline = 1000;

    const intent = dispatch(&ctx, keyEvent(device.config.KEY_UP));

    try testing.expect(intent == null);
    try testing.expectEqual(@as(usize, 0), ctx.screen.rom_browse.selected);

    try testing.expectEqual(@as(f32, 0.5), ctx.current_pos);
    try testing.expectEqual(@as(f32, 0.0), ctx.target_pos);
    try testing.expectEqual(@as(f32, 0.0), ctx.anim_t);
    try testing.expect(ctx.animating);

    try testing.expect(ctx.frame_deadline >= 1000);
}

test "rom_browse: value==2 KEY_DOWN identical to value==1 (dispatch cannot distinguish kernel repeats)" {
    const system = testSystem();
    const allocator = testing.allocator;
    const systems = [_]argon_mod.System{system};
    const roms = try makeRoms(allocator, &systems[0], &.{ "Sonic.gb", "Zelda.gb", "Mario.gb" });
    defer browse.freeRomList(allocator, roms);

    var ctx_one = testCtx(&systems);
    defer ctx_one.deinit();
    ctx_one.screen = .{ .rom_browse = .{
        .consoles = &.{},
        .console_selected = 0,
        .console_scroll = 0,
        .roms = roms,
        .selected = 0,
        .scroll = 0,
        .is_recents = false,
    } };
    ctx_one.animating = false;
    ctx_one.current_pos = 0.0;
    const intent_one = dispatch(&ctx_one, keyEvent(device.config.KEY_DOWN));

    var ctx_two = testCtx(&systems);
    defer ctx_two.deinit();
    ctx_two.screen = .{ .rom_browse = .{
        .consoles = &.{},
        .console_selected = 0,
        .console_scroll = 0,
        .roms = roms,
        .selected = 0,
        .scroll = 0,
        .is_recents = false,
    } };
    ctx_two.animating = false;
    ctx_two.current_pos = 0.0;
    const repeat_ev = input_mod.InputEvent{
        .time_sec = 0,
        .time_usec = 0,
        .type = input_mod.EV_KEY,
        .code = device.config.KEY_DOWN,
        .value = 2,
    };
    const intent_two = dispatch(&ctx_two, repeat_ev);

    try testing.expect(intent_one == null);
    try testing.expect(intent_two == null);
    try testing.expectEqual(@as(usize, 1), ctx_one.screen.rom_browse.selected);
    try testing.expectEqual(@as(usize, 1), ctx_two.screen.rom_browse.selected);
    try testing.expectEqual(ctx_one.target_pos, ctx_two.target_pos);
    try testing.expectEqual(ctx_one.anim_t, ctx_two.anim_t);
    try testing.expectEqual(ctx_one.anim_start_pos, ctx_two.anim_start_pos);
    try testing.expectEqual(ctx_one.animating, ctx_two.animating);
}

test "rom_browse: KEY_A emits explicit launch request" {
    const system = testSystem();
    const allocator = testing.allocator;
    const systems = [_]argon_mod.System{system};
    var ctx = testCtx(&systems);
    defer ctx.deinit();
    ctx.theme.accent = 0xffe94560;
    const roms = try makeRoms(allocator, &systems[0], &.{ "Sonic.gb", "Zelda.gb" });
    defer browse.freeRomList(allocator, roms);
    ctx.screen = .{ .rom_browse = .{
        .consoles = &.{},
        .console_selected = 0,
        .console_scroll = 0,
        .roms = roms,
        .selected = 1,
        .scroll = 0,
        .is_recents = false,
    } };
    const intent = dispatch(&ctx, keyEvent(device.config.KEY_A)) orelse return error.ExpectedIntent;

    try testing.expect(intent == .launch);
    try testing.expectEqual(&systems[0], intent.launch.explicit.system);
    try testing.expectEqualStrings("Zelda.gb", intent.launch.explicit.rom_path);
    try testing.expect(intent.launch.explicit.autoload);

    try testing.expect(ctx.banner_msg == null);
}

test "rom_browse: flat tagged root entries launch directly" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try std.Io.Dir.createDirPath(tmp.dir, std.testing.io, "Game Boy (GB)");
    try std.Io.Dir.writeFile(tmp.dir, std.testing.io, .{
        .sub_path = "Game Boy (GB)/Sonic.gb",
        .data = "x",
    });

    var abs_buf: [std.fs.max_path_bytes]u8 = undefined;
    const n = try tmp.dir.realPath(std.testing.io, &abs_buf);

    const allocator = testing.allocator;
    const system = testSystem();
    const systems = [_]argon_mod.System{system};
    const root_roms = try browse.buildRomList(allocator, std.testing.io, abs_buf[0..n], &systems, null);
    defer browse.freeRomList(allocator, root_roms);
    try testing.expectEqual(@as(usize, 1), root_roms.len);
    try testing.expect(!root_roms[0].is_bundle);

    var ctx = testCtx(&systems);
    defer ctx.deinit();
    ctx.screen = .{ .rom_browse = .{
        .consoles = &.{},
        .console_selected = 0,
        .console_scroll = 0,
        .roms = root_roms,
        .selected = 0,
        .scroll = 0,
        .is_recents = false,
    } };
    const enter = dispatch(&ctx, keyEvent(device.config.KEY_A)) orelse return error.ExpectedIntent;
    try testing.expect(enter == .launch);
    try testing.expectEqual(&systems[0], enter.launch.explicit.system);
    try testing.expect(std.mem.endsWith(u8, enter.launch.explicit.rom_path, "/Sonic.gb"));
    try testing.expect(enter.launch.explicit.autoload);
}

test "rom_browse: KEY_Y emits explicit request with Restore capture" {
    const system = testSystem();
    const allocator = testing.allocator;
    const systems = [_]argon_mod.System{system};
    var ctx = testCtx(&systems);
    defer ctx.deinit();
    const roms = try makeRoms(allocator, &systems[0], &.{ "Sonic.gb", "Zelda.gb" });
    defer browse.freeRomList(allocator, roms);
    ctx.screen = .{ .rom_browse = .{
        .consoles = &.{},
        .console_selected = 0,
        .console_scroll = 0,
        .roms = roms,
        .selected = 0,
        .scroll = 0,
        .is_recents = false,
    } };
    const intent = dispatch(&ctx, keyEvent(device.config.KEY_Y)) orelse return error.ExpectedIntent;

    try testing.expect(intent == .launch);
    try testing.expectEqual(&systems[0], intent.launch.explicit.system);
    try testing.expectEqualStrings("Sonic.gb", intent.launch.explicit.rom_path);
    try testing.expect(!intent.launch.explicit.autoload);
    try testing.expect(intent.launch.explicit.capture_restore);
    try testing.expect(ctx.banner_msg == null);
}

test "rom_browse: KEY_A emits a bundle path launch request" {
    const system = testSystem();
    const allocator = testing.allocator;
    const systems = [_]argon_mod.System{system};
    var ctx = testCtx(&systems);
    defer ctx.deinit();
    const roms = try makeRoms(allocator, &systems[0], &.{ "/Roms/PSX/Final Fantasy.m3u", "Zelda.gb" });
    defer browse.freeRomList(allocator, roms);
    roms[0].is_bundle = true;
    ctx.screen = .{ .rom_browse = .{
        .consoles = &.{},
        .console_selected = 0,
        .console_scroll = 0,
        .roms = roms,
        .selected = 0,
        .scroll = 0,
        .is_recents = false,
    } };
    const intent = dispatch(&ctx, keyEvent(device.config.KEY_A)) orelse return error.ExpectedIntent;

    try testing.expect(intent == .launch);
    try testing.expectEqual(&systems[0], intent.launch.explicit.system);
    try testing.expectEqualStrings("/Roms/PSX/Final Fantasy.m3u", intent.launch.explicit.rom_path);
    try testing.expect(intent.launch.explicit.autoload);
}

test "rom_browse: KEY_B restores console_list" {
    const system = testSystem();
    const allocator = testing.allocator;
    const systems = [_]argon_mod.System{system};
    var ctx = testCtx(&systems);
    defer ctx.deinit();
    const consoles = try makeConsoles(allocator, &systems[0], 2);
    const roms = try makeRoms(allocator, &systems[0], &.{ "Sonic.gb", "Zelda.gb" });
    defer browse.freeRomList(allocator, roms);
    ctx.screen = .{ .rom_browse = .{
        .consoles = consoles,
        .console_selected = 1,
        .console_scroll = 0,
        .roms = roms,
        .selected = 0,
        .scroll = 0,
        .is_recents = false,
    } };

    const intent = dispatch(&ctx, keyEvent(device.config.KEY_B)) orelse return error.ExpectedIntent;

    try testing.expect(intent == .navigate);
    try testing.expect(intent.navigate == .console_list);
    try testing.expectEqual(@as(usize, 1), intent.navigate.console_list.selected);
    try testing.expectEqual(@as(usize, 0), intent.navigate.console_list.scroll);
    try testing.expectEqual(@as(usize, 2), intent.navigate.console_list.consoles.len);

    try testing.expect(!@hasField(Ctx, "art_cache"));

    defer browse.freeConsoleList(allocator, consoles);
}

test "shoulder steps preserve list rows and animate coverflow in both directions" {
    const systems = [_]argon_mod.System{testSystem()};
    const names = [_][]const u8{"Game.gb"} ** 32;
    const roms = try makeRoms(testing.allocator, &systems[0], &names);
    defer browse.freeRomList(testing.allocator, roms);
    for ([_]@TypeOf(@as(Ctx, undefined).view_mode){ .list, .horizontal_coverflow }) |mode| {
        var ctx = testCtx(&systems);
        defer ctx.deinit();
        ctx.view_mode = mode;
        ctx.max_visible = 7;
        ctx.screen = .{ .rom_browse = .{
            .consoles = &.{},
            .console_selected = 0,
            .console_scroll = 0,
            .roms = roms,
            .selected = 9,
            .scroll = 6,
            .is_recents = true,
        } };
        ctx.settleTo(9);
        const step: usize = if (mode == .list) 7 else 10;
        _ = dispatch(&ctx, keyEvent(device.config.KEY_R));
        try testing.expectEqual(9 + step, ctx.screen.rom_browse.selected);
        if (mode == .list) try testing.expectEqual(@as(usize, 13), ctx.screen.rom_browse.scroll);
        try testing.expect(ctx.animating);
        try testing.expectEqual(@as(f32, 9), ctx.current_pos);
        try testing.expectEqual(@as(f32, 6), ctx.current_scroll);
        try testing.expectEqual(@as(f32, @floatFromInt(9 + step)), ctx.target_pos);

        ctx.current_pos = 11.5;
        ctx.current_scroll = 8.5;
        _ = dispatch(&ctx, keyEvent(device.config.KEY_L));
        try testing.expectEqual(@as(usize, 9), ctx.screen.rom_browse.selected);
        try testing.expectEqual(@as(f32, 11.5), ctx.current_pos);
        try testing.expectEqual(@as(f32, 8.5), ctx.current_scroll);
        try testing.expectEqual(ctx.current_pos, ctx.anim_start_pos);
        try testing.expectEqual(ctx.current_scroll, ctx.anim_start_scroll);
        try testing.expectEqual(@as(f32, 9), ctx.target_pos);
    }
}

test "shoulder steps clamp boundaries and ignore repeats and releases" {
    const systems = [_]argon_mod.System{testSystem()};
    const names = [_][]const u8{"Game.gb"} ** 13;
    const roms = try makeRoms(testing.allocator, &systems[0], &names);
    defer browse.freeRomList(testing.allocator, roms);
    for ([_]@TypeOf(@as(Ctx, undefined).view_mode){ .list, .horizontal_coverflow }) |mode| {
        for ([_]usize{ 0, 1, 13 }) |count| {
            var ctx = testCtx(&systems);
            defer ctx.deinit();
            ctx.view_mode = mode;
            ctx.screen = .{ .rom_browse = .{
                .consoles = &.{},
                .console_selected = 0,
                .console_scroll = 0,
                .roms = roms[0..count],
                .selected = 0,
                .scroll = 0,
                .is_recents = false,
            } };
            _ = dispatch(&ctx, keyEvent(device.config.KEY_L));
            try testing.expectEqual(@as(usize, 0), ctx.screen.rom_browse.selected);
            try testing.expect(!ctx.animating);
            for (0..4) |_| _ = dispatch(&ctx, keyEvent(device.config.KEY_R));
            const last = count -| 1;
            try testing.expectEqual(last, ctx.screen.rom_browse.selected);
            if (mode == .list) try testing.expectEqual(count -| ctx.max_visible, ctx.screen.rom_browse.scroll);
            for ([_]u16{ device.config.KEY_L, device.config.KEY_R }) |code| {
                for ([_]i32{ 0, 2 }) |value| {
                    var event = keyEvent(code);
                    event.value = value;
                    _ = dispatch(&ctx, event);
                    try testing.expectEqual(last, ctx.screen.rom_browse.selected);
                }
            }
            for (0..4) |_| _ = dispatch(&ctx, keyEvent(device.config.KEY_L));
            try testing.expectEqual(@as(usize, 0), ctx.screen.rom_browse.selected);
            try testing.expectEqual(@as(usize, 0), ctx.screen.rom_browse.scroll);
        }
    }
}
