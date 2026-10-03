//! Exercises game launch behavior and regression cases.

const subject = @import("game_launch.zig");
const argon_mod = subject.TestAccess.argon_mod;
const autosave = subject.TestAccess.autosave;
const device = subject.TestAccess.device;
const generateM3u = subject.generateM3u;
const persistencePaths = subject.TestAccess.persistencePaths;
const publishAutosave = subject.TestAccess.publishAutosave;
const resolveRunnerRomPath = subject.resolveRunnerRomPath;
const std = @import("std");

test "ZIP persistence paths use the archive name" {
    var save_path_buf: [512]u8 = undefined;
    var savestate_path_buf: [512]u8 = undefined;
    var slot_dir_buf: [512]u8 = undefined;
    var screenshot_path_buf: [512]u8 = undefined;
    const paths = persistencePaths("GB", "/roms/Outer.zip", &save_path_buf, &savestate_path_buf, &slot_dir_buf, &screenshot_path_buf) orelse return error.TestUnexpectedResult;
    try std.testing.expectEqualStrings("Outer", paths.stem);
    try std.testing.expect(std.mem.endsWith(u8, paths.save_path, "/GB/Outer.srm"));
    try std.testing.expect(std.mem.endsWith(u8, paths.savestate_path, "/GB/Outer.auto"));
    try std.testing.expect(std.mem.endsWith(u8, paths.savestate_slot_dir, "/GB/Outer/"));
}

test "resolveRunnerRomPath: preserves a direct ROM path" {
    var system = argon_mod.System{
        .tag = @constCast("GB"),
        .name = @constCast("Game Boy"),
        .core = @constCast("core"),
        .extensions = &.{},
        .aspect_ratio = null,
        .scale_mode = null,
        .overlays_fit = &.{},
        .overlays_integer = &.{},
        .core_options = &.{},
        .requires_bios = false,
    };
    var path_buf: [std.fs.max_path_bytes + 1]u8 = undefined;

    const resolved = resolveRunnerRomPath(
        std.testing.allocator,
        std.testing.io,
        &system,
        "/roms/Metroid.gb",
        &path_buf,
    ) orelse return error.TestUnexpectedResult;

    try std.testing.expectEqualStrings("/roms/Metroid.gb", resolved);
}

test "resolveRunnerRomPath: reuses a bundle playlist" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    try std.Io.Dir.createDirPath(tmp.dir, std.testing.io, "Disc Collection");
    try std.Io.Dir.writeFile(tmp.dir, std.testing.io, .{
        .sub_path = "Disc Collection/disc-one.chd",
        .data = "disc",
    });
    try std.Io.Dir.writeFile(tmp.dir, std.testing.io, .{
        .sub_path = "Disc Collection/Disc Collection.m3u",
        .data = "disc-one.chd\n",
    });

    var root_buf: [std.fs.max_path_bytes]u8 = undefined;
    const root_len = try tmp.dir.realPath(std.testing.io, &root_buf);
    var bundle_buf: [std.fs.max_path_bytes]u8 = undefined;
    const bundle_path = try std.fmt.bufPrint(&bundle_buf, "{s}/Disc Collection", .{root_buf[0..root_len]});
    var extensions = [_][]u8{@constCast(".chd")};
    var system = argon_mod.System{
        .tag = @constCast("PS1"),
        .name = @constCast("PlayStation"),
        .core = @constCast("core"),
        .extensions = &extensions,
        .aspect_ratio = null,
        .scale_mode = null,
        .overlays_fit = &.{},
        .overlays_integer = &.{},
        .core_options = &.{},
        .requires_bios = false,
    };
    var path_buf: [std.fs.max_path_bytes + 1]u8 = undefined;

    const resolved = resolveRunnerRomPath(
        std.testing.allocator,
        std.testing.io,
        &system,
        bundle_path,
        &path_buf,
    ) orelse return error.TestUnexpectedResult;

    try std.testing.expect(std.mem.endsWith(u8, resolved, "/Disc Collection.m3u"));
}

test "game launch uses an existing playlist basename for persistence paths" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    try std.Io.Dir.createDirPath(tmp.dir, std.testing.io, "Final Fantasy VII");
    try std.Io.Dir.writeFile(tmp.dir, std.testing.io, .{
        .sub_path = "Final Fantasy VII/Disc Collection.m3u",
        .data = "disc-one.chd\n",
    });

    var root_buf: [std.fs.max_path_bytes]u8 = undefined;
    const root_len = try tmp.dir.realPath(std.testing.io, &root_buf);
    const root = root_buf[0..root_len];
    var bundle_buf: [std.fs.max_path_bytes]u8 = undefined;
    const bundle_path = try std.fmt.bufPrint(&bundle_buf, "{s}/Final Fantasy VII", .{root});
    var m3u_path_buf: [512]u8 = undefined;
    var system = argon_mod.System{
        .tag = @constCast("PS1"),
        .name = @constCast("PlayStation"),
        .core = @constCast("core"),
        .extensions = &.{},
        .aspect_ratio = null,
        .scale_mode = null,
        .overlays_fit = &.{},
        .overlays_integer = &.{},
        .core_options = &.{},
        .requires_bios = false,
    };

    const rom_z = generateM3u(std.testing.allocator, std.testing.io, bundle_path, "Final Fantasy VII", &system, &m3u_path_buf) orelse return error.TestUnexpectedResult;
    var expected_m3u_buf: [512]u8 = undefined;
    const expected_m3u = try std.fmt.bufPrint(&expected_m3u_buf, "{s}/Final Fantasy VII/Disc Collection.m3u", .{root});
    try std.testing.expectEqualStrings(expected_m3u, rom_z);

    var save_path_buf: [512]u8 = undefined;
    var savestate_path_buf: [512]u8 = undefined;
    var savestate_slot_dir_buf: [512]u8 = undefined;
    var screenshot_path_buf: [512]u8 = undefined;
    const paths = persistencePaths(system.tag, rom_z, &save_path_buf, &savestate_path_buf, &savestate_slot_dir_buf, &screenshot_path_buf) orelse return error.TestUnexpectedResult;
    try std.testing.expectEqualStrings("Disc Collection", paths.stem);

    var expected_path_buf: [512]u8 = undefined;
    const expected_save = try std.fmt.bufPrint(&expected_path_buf, "{s}/{s}/Disc Collection.srm", .{ device.saves_path, system.tag });
    try std.testing.expectEqualStrings(expected_save, paths.save_path);
    const expected_state = try std.fmt.bufPrint(&expected_path_buf, "{s}/{s}/Disc Collection.auto", .{ device.savestates_path, system.tag });
    try std.testing.expectEqualStrings(expected_state, paths.savestate_path);
    const expected_slot_dir = try std.fmt.bufPrint(&expected_path_buf, "{s}/{s}/Disc Collection/", .{ device.savestates_path, system.tag });
    try std.testing.expectEqualStrings(expected_slot_dir, paths.savestate_slot_dir);
    const expected_screenshot = try std.fmt.bufPrint(&expected_path_buf, "{s}/{s}/Disc Collection.screenshot.raw", .{ device.savestates_path, system.tag });
    try std.testing.expectEqualStrings(expected_screenshot, paths.screenshot_path);
}

test "game launch publishes autosave only after a successful save" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    var root_buf: [std.fs.max_path_bytes]u8 = undefined;
    const root_len = try tmp.dir.realPath(std.testing.io, &root_buf);
    var record_path_buf: [std.fs.max_path_bytes]u8 = undefined;
    const record_path = try std.fmt.bufPrint(&record_path_buf, "{s}/last_autosave", .{root_buf[0..root_len]});
    const identity = autosave.Identity{ .system_tag = "GB", .rom_path = "/mnt/SDCARD/Roms/Metroid.gb" };

    publishAutosave(std.testing.io, record_path, false, identity);
    const missing = std.Io.Dir.openFileAbsolute(std.testing.io, record_path, .{}) catch |err| switch (err) {
        error.FileNotFound => null,
        else => return err,
    };
    if (missing) |file| {
        file.close(std.testing.io);
        return error.TestUnexpectedResult;
    }

    publishAutosave(std.testing.io, record_path, true, identity);
    var record = try std.Io.Dir.openFileAbsolute(std.testing.io, record_path, .{});
    defer record.close(std.testing.io);
    var content_buf: [128]u8 = undefined;
    const content_len = try record.readPositionalAll(std.testing.io, &content_buf, 0);
    try std.testing.expectEqualStrings("GB\n/mnt/SDCARD/Roms/Metroid.gb\n", content_buf[0..content_len]);
}
