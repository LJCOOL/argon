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

test "device overlay sets reach launch path selection" {
    const c = @cImport(@cInclude("stdlib.h"));
    const previous_common = if (std.c.getenv("ARGON_COMMON_ROOT")) |value| try std.testing.allocator.dupeZ(u8, std.mem.span(value)) else null;
    defer if (previous_common) |value| std.testing.allocator.free(value);
    const previous_profile = if (std.c.getenv("ARGON_PROFILE_ROOT")) |value| try std.testing.allocator.dupeZ(u8, std.mem.span(value)) else null;
    defer if (previous_profile) |value| std.testing.allocator.free(value);
    defer {
        if (previous_common) |value| {
            _ = c.setenv("ARGON_COMMON_ROOT", value, 1);
        } else {
            _ = c.unsetenv("ARGON_COMMON_ROOT");
        }
        if (previous_profile) |value| {
            _ = c.setenv("ARGON_PROFILE_ROOT", value, 1);
        } else {
            _ = c.unsetenv("ARGON_PROFILE_ROOT");
        }
    }
    try std.testing.expectEqual(@as(c_int, 0), c.setenv("ARGON_COMMON_ROOT", "/card/.argon/releases/test/common", 1));
    try std.testing.expectEqual(@as(c_int, 0), c.setenv("ARGON_PROFILE_ROOT", "/card/.argon/releases/test/profiles/flip", 1));
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.createDirPath(std.testing.io, "GBA.system");
    try tmp.dir.writeFile(std.testing.io, .{
        .sub_path = "GBA.system/system.toml",
        .data = "name = \"GBA\"\ncore = \"gpSP\"\nextensions = [\".gba\"]\n[overlays.752x560]\nfit = [\"bezels/752x560/fit.png\"]\ninteger = [\"bezels/752x560/integer.png\"]\n[overlays.1024x768]\nfit = [\"bezels/1024x768/other.png\"]",
    });
    try tmp.dir.createDirPath(std.testing.io, "GB.system");
    try tmp.dir.writeFile(std.testing.io, .{
        .sub_path = "GB.system/system.toml",
        .data = "name = \"GB\"\ncore = \"gambatte\"\nextensions = [\".gb\"]\n[overlays.1024x768]\nfit = [\"other.png\"]",
    });
    var abs_buf: [std.fs.max_path_bytes]u8 = undefined;
    const n = try tmp.dir.realPath(std.testing.io, &abs_buf);
    const systems = try argon_mod.scanSystems(std.testing.allocator, std.testing.io, abs_buf[0..n], .builtin);
    defer argon_mod.freeSystems(std.testing.allocator, systems);
    try std.testing.expectEqual(@as(usize, 2), systems.len);
    var path_buf: [512]u8 = undefined;
    var expected_buf: [std.fs.max_path_bytes]u8 = undefined;
    try std.testing.expectEqualStrings(try std.fmt.bufPrint(&expected_buf, "{s}/GBA.system/bezels/752x560/fit.png", .{abs_buf[0..n]}), subject.selectOverlayPath(&path_buf, &systems[1], .fit, 1).?);
    try std.testing.expectEqualStrings(try std.fmt.bufPrint(&expected_buf, "{s}/GBA.system/bezels/752x560/integer.png", .{abs_buf[0..n]}), subject.selectOverlayPath(&path_buf, &systems[1], .integer, 1).?);
    try std.testing.expectEqualStrings(try std.fmt.bufPrint(&expected_buf, "{s}/GBA.system/bezels/752x560/integer.png", .{abs_buf[0..n]}), subject.selectOverlayPath(&path_buf, &systems[1], .overscale, 1).?);
    try std.testing.expect(subject.selectOverlayPath(&path_buf, &systems[1], .stretch, 1) == null);
    try std.testing.expect(subject.selectOverlayPath(&path_buf, &systems[1], .fit, 0) == null);
    try std.testing.expect(subject.selectOverlayPath(&path_buf, &systems[1], .fit, 2) == null);
    try std.testing.expect(subject.selectOverlayPath(&path_buf, &systems[0], .fit, 1) == null);
}

test "resolveCorePath returns null for an unavailable core" {
    var system = missingCoreSystem();
    var buf: [512]u8 = undefined;
    try std.testing.expect(std.meta.isError(subject.resolveCorePath(std.testing.io, &system, &buf)));
}

test "startPrefetch skips an unavailable core" {
    var system = missingCoreSystem();
    var prefetch: subject.Prefetch = .{};
    defer prefetch.deinit();
    subject.startPrefetch(&prefetch, std.testing.allocator, std.testing.io, &system, "/roms/first.gb");
    try std.testing.expectEqual(@as(usize, 0), prefetch.start_calls);
}

fn missingCoreSystem() argon_mod.System {
    return .{
        .tag = @constCast("GB"),
        .name = @constCast("Game Boy"),
        .core = @constCast("definitely_missing_core"),
        .extensions = &.{},
        .aspect_ratio = null,
        .scale_mode = null,
        .overlays_fit = &.{},
        .overlays_integer = &.{},
        .core_options = &.{},
        .requires_bios = false,
    };
}

const ProfileEnv = struct {
    const c = @cImport(@cInclude("stdlib.h"));
    previous: ?[:0]u8,

    fn set(profile_root: [:0]const u8) !ProfileEnv {
        const previous = if (std.c.getenv("ARGON_PROFILE_ROOT")) |value| try std.testing.allocator.dupeZ(u8, std.mem.span(value)) else null;
        _ = c.setenv("ARGON_COMMON_ROOT", "/card/.argon/releases/test/common", 1);
        _ = c.setenv("ARGON_PROFILE_ROOT", profile_root.ptr, 1);
        return .{ .previous = previous };
    }

    fn restore(self: ProfileEnv) void {
        if (self.previous) |value| {
            _ = c.setenv("ARGON_PROFILE_ROOT", value, 1);
            std.testing.allocator.free(value);
        } else {
            _ = c.unsetenv("ARGON_PROFILE_ROOT");
        }
    }
};

fn userSystem(dir: []u8, core: []const u8) argon_mod.System {
    var system = missingCoreSystem();
    system.core = @constCast(core);
    system.origin = .user;
    system.dir = dir;
    return system;
}

test "resolveCorePath: user system uses its own per-profile core" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.createDirPath(std.testing.io, "X.system/cores/armv7-neon-gnueabihf-glibc217");
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "X.system/cores/armv7-neon-gnueabihf-glibc217/gpsp_libretro.so", .data = "" });
    var abs_buf: [std.fs.max_path_bytes]u8 = undefined;
    const n = try tmp.dir.realPath(std.testing.io, &abs_buf);
    const env = try ProfileEnv.set("/card/.argon/releases/test/profiles/armv7-neon-gnueabihf-glibc217");
    defer env.restore();

    var dir_buf: [std.fs.max_path_bytes]u8 = undefined;
    const system = userSystem(try std.fmt.bufPrint(&dir_buf, "{s}/X.system", .{abs_buf[0..n]}), "gpSP");
    var buf: [512]u8 = undefined;
    var expected_buf: [std.fs.max_path_bytes]u8 = undefined;
    try std.testing.expectEqualStrings(
        try std.fmt.bufPrint(&expected_buf, "{s}/X.system/cores/armv7-neon-gnueabihf-glibc217/gpsp_libretro.so", .{abs_buf[0..n]}),
        try subject.resolveCorePath(std.testing.io, &system, &buf),
    );
}

test "resolveCorePath: user system without core for this profile is CoreUnavailable" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.createDirPath(std.testing.io, "X.system/cores/other-profile");
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "X.system/cores/other-profile/gpsp_libretro.so", .data = "" });
    var abs_buf: [std.fs.max_path_bytes]u8 = undefined;
    const n = try tmp.dir.realPath(std.testing.io, &abs_buf);
    const env = try ProfileEnv.set("/card/.argon/releases/test/profiles/armv7-neon-gnueabihf-glibc217");
    defer env.restore();

    var dir_buf: [std.fs.max_path_bytes]u8 = undefined;
    const system = userSystem(try std.fmt.bufPrint(&dir_buf, "{s}/X.system", .{abs_buf[0..n]}), "gpsp");
    var buf: [512]u8 = undefined;
    try std.testing.expectError(error.CoreUnavailable, subject.resolveCorePath(std.testing.io, &system, &buf));
}

test "resolveCorePath: user core ../evil is InvalidCorePath" {
    const env = try ProfileEnv.set("/card/.argon/releases/test/profiles/armv7-neon-gnueabihf-glibc217");
    defer env.restore();
    const system = userSystem(@constCast("/mnt/SDCARD/Systems/X.system"), "../evil");
    var buf: [512]u8 = undefined;
    try std.testing.expectError(error.InvalidCorePath, subject.resolveCorePath(std.testing.io, &system, &buf));
}

test "selectOverlayPath: user system bezel resolves inside user dir" {
    var system = userSystem(@constCast("/mnt/SDCARD/Systems/GBA.system"), "mgba");
    const fit = [_][]u8{@constCast("bezels/752x560/fit.png")};
    system.overlays_fit = @constCast(&fit);
    var buf: [512]u8 = undefined;
    try std.testing.expectEqualStrings("/mnt/SDCARD/Systems/GBA.system/bezels/752x560/fit.png", subject.selectOverlayPath(&buf, &system, .fit, 1).?);
}
