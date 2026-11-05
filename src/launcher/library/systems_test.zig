//! Exercises systems behavior and regression cases.

const subject = @import("systems.zig");
const freeSystems = subject.freeSystems;
const scanSystems = subject.scanSystems;
const scanAllSystems = subject.scanAllSystems;
const std = @import("std");

test "scanSystems: discovers .system folders only, sorted by tag" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    try std.Io.Dir.createDirPath(tmp.dir, std.testing.io, "SNES.system");
    try std.Io.Dir.writeFile(tmp.dir, std.testing.io, .{
        .sub_path = "SNES.system/system.toml",
        .data = "name = \"SNES\"\ncore = \"snes9x2005_plus\"\nextensions = [\".sfc\"]\ntouch_controls = true\nn64_control_layouts = true\n",
    });
    try std.Io.Dir.createDirPath(tmp.dir, std.testing.io, "GB.system");
    try std.Io.Dir.writeFile(tmp.dir, std.testing.io, .{
        .sub_path = "GB.system/system.toml",
        .data = "name = \"Game Boy\"\ntags = [\"GBC\", \"POCKET\"]\ncore = \"gambatte\"\nextensions = [\".gb\"]\n",
    });
    try std.Io.Dir.createDirPath(tmp.dir, std.testing.io, "NES.clam");
    try std.Io.Dir.createDirPath(tmp.dir, std.testing.io, "not_a_package.txt");
    try std.Io.Dir.createDirPath(tmp.dir, std.testing.io, ".hidden.system");

    var abs_buf: [std.fs.max_path_bytes]u8 = undefined;
    const n = try tmp.dir.realPath(std.testing.io, &abs_buf);

    const systems = try scanSystems(std.testing.allocator, std.testing.io, abs_buf[0..n], .builtin);
    defer freeSystems(std.testing.allocator, systems);

    try std.testing.expectEqual(@as(usize, 2), systems.len);
    try std.testing.expectEqualStrings("GB", systems[0].tag);
    try std.testing.expectEqual(@as(usize, 2), systems[0].tags.len);
    try std.testing.expectEqualStrings("GBC", systems[0].tags[0]);
    try std.testing.expect(!systems[0].touch_controls);
    try std.testing.expectEqualStrings("SNES", systems[1].tag);
    try std.testing.expect(systems[1].touch_controls);
    try std.testing.expect(!systems[0].n64_control_layouts);
    try std.testing.expect(systems[1].n64_control_layouts);
}

test "scanSystems selects only the device resolution set" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.createDirPath(std.testing.io, "GBA.system");
    try tmp.dir.writeFile(std.testing.io, .{
        .sub_path = "GBA.system/system.toml",
        .data =
        \\name = "GBA"
        \\core = "gpSP"
        \\extensions = [".gba"]
        \\[overlays.752x560]
        \\fit = ["bezels/752x560/fit.png"]
        \\integer = ["bezels/752x560/integer.png"]
        \\[overlays.1024x768]
        \\fit = ["bezels/1024x768/fit.png"]
        \\integer = ["bezels/1024x768/integer.png"]
        ,
    });
    var abs_buf: [std.fs.max_path_bytes]u8 = undefined;
    const n = try tmp.dir.realPath(std.testing.io, &abs_buf);
    const systems = try scanSystems(std.testing.allocator, std.testing.io, abs_buf[0..n], .builtin);
    defer freeSystems(std.testing.allocator, systems);
    try std.testing.expectEqual(@as(usize, 1), systems.len);
    try std.testing.expectEqual(@as(usize, 1), systems[0].overlays_fit.len);
    try std.testing.expectEqual(@as(usize, 1), systems[0].overlays_integer.len);
    try std.testing.expectEqualStrings("bezels/752x560/fit.png", systems[0].overlays_fit[0]);
    try std.testing.expectEqualStrings("bezels/752x560/integer.png", systems[0].overlays_integer[0]);
}

test "scanSystems leaves missing device overlay sets empty" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.createDirPath(std.testing.io, "GB.system");
    try tmp.dir.writeFile(std.testing.io, .{
        .sub_path = "GB.system/system.toml",
        .data = "name = \"GB\"\ncore = \"gambatte\"\nextensions = [\".gb\"]\n[overlays.640x480]\nfit = [\"wrong.png\"]\ninteger = [\"wrong.png\"]",
    });
    var abs_buf: [std.fs.max_path_bytes]u8 = undefined;
    const n = try tmp.dir.realPath(std.testing.io, &abs_buf);
    const systems = try scanSystems(std.testing.allocator, std.testing.io, abs_buf[0..n], .builtin);
    defer freeSystems(std.testing.allocator, systems);
    try std.testing.expectEqual(@as(usize, 1), systems.len);
    try std.testing.expectEqual(@as(usize, 0), systems[0].overlays_fit.len);
    try std.testing.expectEqual(@as(usize, 0), systems[0].overlays_integer.len);
}

test "scanSystems reads the device overscale opt-in" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.createDirPath(std.testing.io, "GB.system");
    try tmp.dir.writeFile(std.testing.io, .{
        .sub_path = "GB.system/system.toml",
        .data =
        \\name = "GB"
        \\core = "gambatte"
        \\extensions = [".gb"]
        \\display_effect = "lcd"
        \\[display.752x560]
        \\overscale = true
        ,
    });
    var abs_buf: [std.fs.max_path_bytes]u8 = undefined;
    const n = try tmp.dir.realPath(std.testing.io, &abs_buf);
    const systems = try scanSystems(std.testing.allocator, std.testing.io, abs_buf[0..n], .builtin);
    defer freeSystems(std.testing.allocator, systems);
    try std.testing.expect(systems[0].overscale);
    try std.testing.expectEqualStrings("lcd", systems[0].display_effect.?);
}

fn writeSystem(dir: std.Io.Dir, name: []const u8, core: []const u8) !void {
    var path_buf: [128]u8 = undefined;
    try std.Io.Dir.createDirPath(dir, std.testing.io, name);
    var data_buf: [128]u8 = undefined;
    try std.Io.Dir.writeFile(dir, std.testing.io, .{
        .sub_path = try std.fmt.bufPrint(&path_buf, "{s}/system.toml", .{name}),
        .data = try std.fmt.bufPrint(&data_buf, "core = \"{s}\"\nextensions = [\".x\"]\n", .{core}),
    });
}

test "scanAllSystems: user gba.system overrides built-in GBA.system" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try writeSystem(tmp.dir, "builtin/GBA.system", "gpSP");
    try writeSystem(tmp.dir, "user/gba.system", "mgba");

    var abs_buf: [std.fs.max_path_bytes]u8 = undefined;
    const n = try tmp.dir.realPath(std.testing.io, &abs_buf);
    var b_buf: [std.fs.max_path_bytes]u8 = undefined;
    var u_buf: [std.fs.max_path_bytes]u8 = undefined;
    const systems = try scanAllSystems(
        std.testing.allocator,
        std.testing.io,
        try std.fmt.bufPrint(&b_buf, "{s}/builtin", .{abs_buf[0..n]}),
        try std.fmt.bufPrint(&u_buf, "{s}/user", .{abs_buf[0..n]}),
    );
    defer freeSystems(std.testing.allocator, systems);

    try std.testing.expectEqual(@as(usize, 1), systems.len);
    try std.testing.expectEqualStrings("mgba", systems[0].core);
    try std.testing.expectEqualStrings("GBA", systems[0].tag);
    try std.testing.expectEqual(subject.Origin.user, systems[0].origin);
    try std.testing.expect(std.mem.endsWith(u8, systems[0].dir, "/user/gba.system"));
}

test "scanAllSystems: user-only system is added" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try writeSystem(tmp.dir, "builtin/GB.system", "gambatte");
    try writeSystem(tmp.dir, "user/PICO8.system", "fake08");

    var abs_buf: [std.fs.max_path_bytes]u8 = undefined;
    const n = try tmp.dir.realPath(std.testing.io, &abs_buf);
    var b_buf: [std.fs.max_path_bytes]u8 = undefined;
    var u_buf: [std.fs.max_path_bytes]u8 = undefined;
    const systems = try scanAllSystems(
        std.testing.allocator,
        std.testing.io,
        try std.fmt.bufPrint(&b_buf, "{s}/builtin", .{abs_buf[0..n]}),
        try std.fmt.bufPrint(&u_buf, "{s}/user", .{abs_buf[0..n]}),
    );
    defer freeSystems(std.testing.allocator, systems);

    try std.testing.expectEqual(@as(usize, 2), systems.len);
    try std.testing.expectEqualStrings("GB", systems[0].tag);
    try std.testing.expectEqual(subject.Origin.builtin, systems[0].origin);
    try std.testing.expect(std.mem.endsWith(u8, systems[0].dir, "/builtin/GB.system"));
    try std.testing.expectEqualStrings("PICO8", systems[1].tag);
}

test "scanAllSystems: missing or empty user dir yields built-ins only" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try writeSystem(tmp.dir, "builtin/GB.system", "gambatte");
    try writeSystem(tmp.dir, "builtin/NES.system", "fceumm");
    try std.Io.Dir.createDirPath(tmp.dir, std.testing.io, "empty");

    var abs_buf: [std.fs.max_path_bytes]u8 = undefined;
    const n = try tmp.dir.realPath(std.testing.io, &abs_buf);
    var b_buf: [std.fs.max_path_bytes]u8 = undefined;
    const builtin_path = try std.fmt.bufPrint(&b_buf, "{s}/builtin", .{abs_buf[0..n]});

    const expected = try scanSystems(std.testing.allocator, std.testing.io, builtin_path, .builtin);
    defer freeSystems(std.testing.allocator, expected);

    for ([_][]const u8{ "missing", "empty" }) |user_name| {
        var u_buf: [std.fs.max_path_bytes]u8 = undefined;
        const user_path = try std.fmt.bufPrint(&u_buf, "{s}/{s}", .{ abs_buf[0..n], user_name });
        const systems = try scanAllSystems(std.testing.allocator, std.testing.io, builtin_path, user_path);
        defer freeSystems(std.testing.allocator, systems);
        try std.testing.expectEqual(expected.len, systems.len);
        for (expected, systems) |e, s| {
            try std.testing.expectEqualStrings(e.tag, s.tag);
            try std.testing.expectEqualStrings(e.dir, s.dir);
        }
    }
}
