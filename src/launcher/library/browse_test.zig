//! Exercises browse behavior and regression cases.

const subject = @import("browse.zig");
const BundleOpenFailure = subject.TestAccess.BundleOpenFailure;
const ConsoleEntry = subject.ConsoleEntry;
const MAX_SCAN_COUNT = subject.TestAccess.MAX_SCAN_COUNT;
const RestoreAction = subject.RestoreAction;
const RestoreInput = subject.RestoreInput;
const RomEntry = subject.RomEntry;
const ScanFaults = subject.TestAccess.ScanFaults;
const argon_mod = subject.TestAccess.argon_mod;
const buildConsoleList = subject.buildConsoleList;
const buildRomList = subject.buildRomList;
const buildRomListWithFaults = subject.TestAccess.buildRomListWithFaults;
const detectMode = subject.detectMode;
const freeConsoleList = subject.freeConsoleList;
const freeRomList = subject.freeRomList;
const findConsoleFolderSystem = subject.findConsoleFolderSystem;
const findConsoleIndexForRom = subject.findConsoleIndexForRom;
const isConsoleFolderEntry = subject.isConsoleFolderEntry;
const preflightResume = subject.preflightResume;
const restoreNavigation = subject.restoreNavigation;
const scanMatchableEntries = subject.TestAccess.scanMatchableEntries;
const std = @import("std");

var browse_test_ext = [_][]u8{@constCast(".gb")};

test "flat browsing identifies ZIP system from the contained ROM" {
    var gb = browseTestSystem();
    var gb_ext = [_][]u8{ @constCast(".gb"), @constCast(".gbc"), @constCast(".zip") };
    gb.extensions = &gb_ext;
    var gba = browseTestSystem();
    var gba_ext = [_][]u8{ @constCast(".gba"), @constCast(".zip") };
    gba.extensions = &gba_ext;
    gba.tag = @constCast("GBA");
    var ds = browseTestSystem();
    var ds_ext = [_][]u8{ @constCast(".nds"), @constCast(".zip") };
    ds.extensions = &ds_ext;
    ds.tag = @constCast("DS");
    const systems = [_]argon_mod.System{ gba, ds, gb };
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var root_buf: [std.fs.max_path_bytes]u8 = undefined;
    const root = try browseTestRoot(&tmp, &root_buf);
    const cases = [_]struct { bytes: []const u8, tag: ?[]const u8 }{
        .{ .bytes = @embedFile("cartridge_zip_fixture"), .tag = "GB" },
        .{ .bytes = @embedFile("ds_zip_fixture"), .tag = "DS" },
        .{ .bytes = @embedFile("multiple_zip_fixture"), .tag = null },
    };
    for (cases) |case| {
        try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "Game.zip", .data = case.bytes });
        const roms = try buildRomList(std.testing.allocator, std.testing.io, root, &systems, null);
        defer freeRomList(std.testing.allocator, roms);
        try std.testing.expectEqual(@as(usize, if (case.tag != null) 1 else 0), roms.len);
        if (case.tag) |tag| try std.testing.expectEqualStrings(tag, roms[0].system.tag);
    }
}

test "shipped cartridge systems list ZIP games while PlayStation excludes them" {
    var cwd = try std.Io.Dir.cwd().openDir(std.testing.io, ".", .{});
    defer cwd.close(std.testing.io);
    var cwd_buf: [std.fs.max_path_bytes]u8 = undefined;
    const cwd_len = try cwd.realPath(std.testing.io, &cwd_buf);
    var systems_buf: [std.fs.max_path_bytes]u8 = undefined;
    const systems_path = try std.fmt.bufPrint(&systems_buf, "{s}/vendor/argon/systems", .{cwd_buf[0..cwd_len]});
    const systems = try argon_mod.scanSystems(std.testing.allocator, std.testing.io, systems_path, .builtin);
    defer argon_mod.freeSystems(std.testing.allocator, systems);
    for ([_][]const u8{ "GB", "GBA", "NES", "SNES", "MD", "SMS", "GG", "PS1" }) |tag| {
        const system = for (systems) |*system| {
            if (std.mem.eql(u8, system.tag, tag)) break system;
        } else return error.TestUnexpectedResult;
        var tmp = std.testing.tmpDir(.{});
        defer tmp.cleanup();
        try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "Game.ZIP", .data = "archive" });
        var root_buf: [std.fs.max_path_bytes]u8 = undefined;
        const root = try browseTestRoot(&tmp, &root_buf);
        const roms = try buildRomList(std.testing.allocator, std.testing.io, root, systems, system);
        defer freeRomList(std.testing.allocator, roms);
        try std.testing.expectEqual(@as(usize, if (std.mem.eql(u8, tag, "PS1")) 0 else 1), roms.len);
        if (roms.len > 0) {
            try std.testing.expectEqualStrings(tag, roms[0].system.tag);
            try std.testing.expect(!roms[0].is_bundle);
        }
    }
}

var browse_warning_calls: usize = 0;

var browse_warning_buf: [128]u8 = undefined;

var browse_warning_len: usize = 0;

fn recordBrowseWarning(message: []const u8) void {
    browse_warning_calls += 1;
    browse_warning_len = @min(message.len, browse_warning_buf.len);
    @memcpy(browse_warning_buf[0..browse_warning_len], message[0..browse_warning_len]);
}

fn browseTestSystem() argon_mod.System {
    return .{
        .tag = @constCast("GB"),
        .name = @constCast("Game Boy"),
        .core = @constCast("gambatte"),
        .extensions = browse_test_ext[0..],
        .aspect_ratio = null,
        .scale_mode = null,
        .core_options = &.{},
        .requires_bios = false,
    };
}

test "folder aliases resolve case-insensitively and retain canonical identity" {
    const alias_tags = [_][]u8{ @constCast("GENESIS"), @constCast("MEGA DRIVE") };
    var system = browseTestSystem();
    system.tags = @constCast(&alias_tags);
    const systems = [_]argon_mod.System{system};

    const tagged = findConsoleFolderSystem(&systems, "Sonic (genesis)") orelse return error.TestUnexpectedResult;
    try std.testing.expectEqualStrings("GB", tagged.tag);
    try std.testing.expect(findConsoleFolderSystem(&systems, "GENESIS") != null);
    try std.testing.expect(findConsoleFolderSystem(&systems, "Sonic (unknown)") == null);
}

fn browseTestRoot(tmp: *std.testing.TmpDir, buf: []u8) ![]const u8 {
    const n = try tmp.dir.realPath(std.testing.io, buf);
    return buf[0..n];
}

fn writeBrowseFiles(tmp: *std.testing.TmpDir, count: usize) !void {
    var name_buf: [32]u8 = undefined;
    for (0..count) |i| {
        const name = try std.fmt.bufPrint(&name_buf, "game-{d}.gb", .{i});
        try std.Io.Dir.writeFile(tmp.dir, std.testing.io, .{ .sub_path = name, .data = "rom" });
    }
}

fn writeBrowseBundles(tmp: *std.testing.TmpDir, count: usize, with_child: bool) !void {
    var name_buf: [32]u8 = undefined;
    var child_buf: [64]u8 = undefined;
    for (0..count) |i| {
        const name = try std.fmt.bufPrint(&name_buf, "bundle-{d}", .{i});
        try std.Io.Dir.createDirPath(tmp.dir, std.testing.io, name);
        if (with_child) {
            const child = try std.fmt.bufPrint(&child_buf, "{s}/game.gb", .{name});
            try std.Io.Dir.writeFile(tmp.dir, std.testing.io, .{ .sub_path = child, .data = "rom" });
        }
    }
}

fn writeTaggedBrowseFolders(tmp: *std.testing.TmpDir, count: usize) !void {
    var name_buf: [32]u8 = undefined;
    var child_buf: [64]u8 = undefined;
    for (0..count) |i| {
        const name = try std.fmt.bufPrint(&name_buf, "Console {d} (GB)", .{i});
        try std.Io.Dir.createDirPath(tmp.dir, std.testing.io, name);
        const child = try std.fmt.bufPrint(&child_buf, "{s}/game.gb", .{name});
        try std.Io.Dir.writeFile(tmp.dir, std.testing.io, .{ .sub_path = child, .data = "rom" });
    }
}

fn writeBrowseBundleFiles(tmp: *std.testing.TmpDir, count: usize) !void {
    var child_buf: [64]u8 = undefined;
    try std.Io.Dir.createDirPath(tmp.dir, std.testing.io, "Console (GB)");
    for (0..count) |i| {
        const child = try std.fmt.bufPrint(&child_buf, "Console (GB)/game-{d}.gb", .{i});
        try std.Io.Dir.writeFile(tmp.dir, std.testing.io, .{ .sub_path = child, .data = "rom" });
    }
}

fn writeBrowseArtworkBundles(tmp: *std.testing.TmpDir, count: usize) !void {
    var rom_buf: [64]u8 = undefined;
    try std.Io.Dir.createDirPath(tmp.dir, std.testing.io, "GB (Game Boy)");
    for (0..count) |i| {
        const rom = try std.fmt.bufPrint(&rom_buf, "GB (Game Boy)/game-{d}.gb", .{i});
        try std.Io.Dir.writeFile(tmp.dir, std.testing.io, .{ .sub_path = rom, .data = "rom" });
        const art = try std.fmt.bufPrint(&rom_buf, "GB (Game Boy)/cover-{d}.png", .{i});
        try std.Io.Dir.writeFile(tmp.dir, std.testing.io, .{ .sub_path = art, .data = "art" });
    }
}

fn expectBoundedIgnoredScan(faults: ScanFaults, with_bundles: bool) !void {
    const system = browseTestSystem();
    const systems = [_]argon_mod.System{system};
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    if (with_bundles) {
        try writeBrowseBundles(&tmp, MAX_SCAN_COUNT + 5, faults.bundle_child_read_failure_all);
    } else {
        try writeBrowseFiles(&tmp, MAX_SCAN_COUNT + 5);
    }
    var path_buf: [std.fs.max_path_bytes]u8 = undefined;
    const root = try browseTestRoot(&tmp, &path_buf);
    browse_warning_calls = 0;
    const result = scanMatchableEntries(std.testing.allocator, std.testing.io, root, &systems, faults, recordBrowseWarning);
    try std.testing.expectEqual(MAX_SCAN_COUNT, result.ignored);
    try std.testing.expectEqual(@as(usize, 1), browse_warning_calls);
    try std.testing.expect(std.mem.indexOf(u8, browse_warning_buf[0..browse_warning_len], "ignored=11") != null);
    try std.testing.expect(std.mem.indexOf(u8, browse_warning_buf[0..browse_warning_len], "visited=11") != null);
    try std.testing.expect(std.mem.indexOf(u8, browse_warning_buf[0..browse_warning_len], "bundle-") == null);
    try std.testing.expect(std.mem.indexOf(u8, browse_warning_buf[0..browse_warning_len], "game-") == null);
}

test "browse detection uses the ten-entry boundary" {
    const system = browseTestSystem();
    const systems = [_]argon_mod.System{system};

    var ten_tmp = std.testing.tmpDir(.{});
    defer ten_tmp.cleanup();
    try writeBrowseFiles(&ten_tmp, 10);
    var ten_buf: [std.fs.max_path_bytes]u8 = undefined;
    const ten_root = try browseTestRoot(&ten_tmp, &ten_buf);
    try std.testing.expectEqual(.flat_list, detectMode(std.testing.allocator, std.testing.io, ten_root, &systems));

    var eleven_tmp = std.testing.tmpDir(.{});
    defer eleven_tmp.cleanup();
    try writeBrowseFiles(&eleven_tmp, 11);
    var eleven_buf: [std.fs.max_path_bytes]u8 = undefined;
    const eleven_root = try browseTestRoot(&eleven_tmp, &eleven_buf);
    try std.testing.expectEqual(.console_folder, detectMode(std.testing.allocator, std.testing.io, eleven_root, &systems));
}

test "browse detection keeps nine tagged folders flat" {
    const system = browseTestSystem();
    const systems = [_]argon_mod.System{system};
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try writeTaggedBrowseFolders(&tmp, 9);
    var path_buf: [std.fs.max_path_bytes]u8 = undefined;
    const root = try browseTestRoot(&tmp, &path_buf);

    try std.testing.expectEqual(.flat_list, detectMode(std.testing.allocator, std.testing.io, root, &systems));
}

test "browse detection counts ROM files inside a console folder" {
    const system = browseTestSystem();
    const systems = [_]argon_mod.System{system};

    var nine_tmp = std.testing.tmpDir(.{});
    defer nine_tmp.cleanup();
    try writeBrowseBundleFiles(&nine_tmp, 9);
    var nine_buf: [std.fs.max_path_bytes]u8 = undefined;
    const nine_root = try browseTestRoot(&nine_tmp, &nine_buf);
    try std.testing.expectEqual(.flat_list, detectMode(std.testing.allocator, std.testing.io, nine_root, &systems));

    var eleven_tmp = std.testing.tmpDir(.{});
    defer eleven_tmp.cleanup();
    try writeBrowseBundleFiles(&eleven_tmp, 11);
    var eleven_buf: [std.fs.max_path_bytes]u8 = undefined;
    const eleven_root = try browseTestRoot(&eleven_tmp, &eleven_buf);
    try std.testing.expectEqual(.console_folder, detectMode(std.testing.allocator, std.testing.io, eleven_root, &systems));
}

test "browse detection ignores artwork PNG sidecars" {
    const gb = browseTestSystem();
    const systems = [_]argon_mod.System{gb};

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try writeBrowseArtworkBundles(&tmp, 10);
    var path_buf: [std.fs.max_path_bytes]u8 = undefined;
    const root = try browseTestRoot(&tmp, &path_buf);
    try std.testing.expectEqual(.flat_list, detectMode(std.testing.allocator, std.testing.io, root, &systems));

    const roms = try buildRomList(std.testing.allocator, std.testing.io, root, &systems, null);
    defer freeRomList(std.testing.allocator, roms);
    try std.testing.expectEqual(@as(usize, 10), roms.len);
    for (roms) |rom| {
        try std.testing.expectEqualStrings("GB", rom.system.tag);
        try std.testing.expect(!rom.is_bundle);
    }
}

test "browse detection keeps mixed roots flat" {
    const system = browseTestSystem();
    const systems = [_]argon_mod.System{system};
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try writeTaggedBrowseFolders(&tmp, 1);
    try std.Io.Dir.writeFile(tmp.dir, std.testing.io, .{ .sub_path = "direct.gb", .data = "rom" });
    var path_buf: [std.fs.max_path_bytes]u8 = undefined;
    const root = try browseTestRoot(&tmp, &path_buf);

    try std.testing.expectEqual(.flat_list, detectMode(std.testing.allocator, std.testing.io, root, &systems));
}

test "browse scanner preserves visible matching semantics" {
    const system = browseTestSystem();
    const systems = [_]argon_mod.System{system};
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try std.Io.Dir.writeFile(tmp.dir, std.testing.io, .{ .sub_path = "visible.GB", .data = "rom" });
    try std.Io.Dir.writeFile(tmp.dir, std.testing.io, .{ .sub_path = ".hidden.gb", .data = "rom" });
    try std.Io.Dir.writeFile(tmp.dir, std.testing.io, .{ .sub_path = "notes.txt", .data = "text" });
    try std.Io.Dir.createDirPath(tmp.dir, std.testing.io, "bundle/nested");
    try std.Io.Dir.writeFile(tmp.dir, std.testing.io, .{ .sub_path = "bundle/game.gb", .data = "rom" });
    try std.Io.Dir.writeFile(tmp.dir, std.testing.io, .{ .sub_path = "bundle/nested/deeper.gb", .data = "rom" });
    try std.Io.Dir.createDirPath(tmp.dir, std.testing.io, "nested-only/deeper");
    try std.Io.Dir.writeFile(tmp.dir, std.testing.io, .{ .sub_path = "nested-only/deeper/game.gb", .data = "rom" });
    var path_buf: [std.fs.max_path_bytes]u8 = undefined;
    const root = try browseTestRoot(&tmp, &path_buf);
    const result = scanMatchableEntries(std.testing.allocator, std.testing.io, root, &systems, .{}, recordBrowseWarning);
    try std.testing.expectEqual(@as(usize, 2), result.count);
    try std.testing.expectEqual(@as(usize, 0), browse_warning_calls);
}

test "browse scanner applies bounded warning policy to failures" {
    const system = browseTestSystem();
    const systems = [_]argon_mod.System{system};
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try std.Io.Dir.writeFile(tmp.dir, std.testing.io, .{ .sub_path = "good.gb", .data = "rom" });
    try std.Io.Dir.createDirPath(tmp.dir, std.testing.io, "bundle");
    try std.Io.Dir.writeFile(tmp.dir, std.testing.io, .{ .sub_path = "bundle/game.gb", .data = "rom" });
    var path_buf: [std.fs.max_path_bytes]u8 = undefined;
    const root = try browseTestRoot(&tmp, &path_buf);

    browse_warning_calls = 0;
    const result = scanMatchableEntries(std.testing.allocator, std.testing.io, root, &systems, .{
        .direct_file_read_failure = "good.gb",
        .bundle_iteration_failure = "bundle",
    }, recordBrowseWarning);
    try std.testing.expectEqual(@as(usize, 0), result.count);
    try std.testing.expectEqual(@as(usize, 1), browse_warning_calls);
    try std.testing.expect(std.mem.indexOf(u8, browse_warning_buf[0..browse_warning_len], "ignored=2") != null);
    try std.testing.expect(std.mem.indexOf(u8, browse_warning_buf[0..browse_warning_len], "visited=2") != null);
    try std.testing.expect(std.mem.indexOf(u8, browse_warning_buf[0..browse_warning_len], "good.gb") == null);

    browse_warning_calls = 0;
    const incomplete = scanMatchableEntries(std.testing.allocator, std.testing.io, root, &systems, .{
        .root_iteration_failure_after = 0,
    }, recordBrowseWarning);
    try std.testing.expect(incomplete.incomplete);
    try std.testing.expectEqual(@as(usize, 1), browse_warning_calls);
}

test "browse scanner bounds ignored diagnostics for every failure category" {
    try expectBoundedIgnoredScan(.{ .direct_file_read_failure_all = true }, false);
    try expectBoundedIgnoredScan(.{ .bundle_open_failure_all = true }, true);
    try expectBoundedIgnoredScan(.{ .bundle_path_alloc_failure = true }, true);
    try expectBoundedIgnoredScan(.{ .bundle_iteration_failure_all = true }, true);
    try expectBoundedIgnoredScan(.{ .bundle_child_read_failure_all = true }, true);
}

test "browse scanner bounds root-open diagnostics" {
    const system = browseTestSystem();
    const systems = [_]argon_mod.System{system};
    browse_warning_calls = 0;
    const result = scanMatchableEntries(std.testing.allocator, std.testing.io, "/missing", &systems, .{ .root_open_failure = true }, recordBrowseWarning);
    try std.testing.expectEqual(@as(usize, 1), result.ignored);
    try std.testing.expectEqual(@as(usize, 1), browse_warning_calls);
}

test "browse scanner ignores inaccessible bundle children" {
    const system = browseTestSystem();
    const systems = [_]argon_mod.System{system};
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try std.Io.Dir.createDirPath(tmp.dir, std.testing.io, "bundle");
    try std.Io.Dir.writeFile(tmp.dir, std.testing.io, .{ .sub_path = "bundle/game.gb", .data = "rom" });
    var path_buf: [std.fs.max_path_bytes]u8 = undefined;
    const root = try browseTestRoot(&tmp, &path_buf);
    browse_warning_calls = 0;
    const result = scanMatchableEntries(std.testing.allocator, std.testing.io, root, &systems, .{
        .bundle_child_read_failure = "game.gb",
    }, recordBrowseWarning);
    try std.testing.expectEqual(@as(usize, 0), result.count);
    try std.testing.expectEqual(@as(usize, 1), result.ignored);
}

test "restoreNavigation requires exact mode-compatible membership" {
    const system = browseTestSystem();
    var consoles = [_]ConsoleEntry{.{
        .display_name = @constCast("Game Boy"),
        .system = &system,
        .rom_path = @constCast("/Roms/GB"),
    }};
    var roms = [_]RomEntry{.{
        .display_name = @constCast("Game"),
        .file_path = @constCast("/Roms/GB/Game.gb"),
        .system = &system,
        .is_bundle = false,
    }};
    const flat = restoreNavigation(.{
        .mode = .flat_list,
        .consoles = &.{},
        .flat_roms = roms[0..],
        .resume_tag = "GB",
        .resume_rom = "/Roms/GB/Game.gb",
    });
    try std.testing.expectEqualDeep(RestoreAction{ .flat = 0 }, flat);
    try std.testing.expectEqualDeep(RestoreAction.clear_marker, restoreNavigation(.{
        .mode = .flat_list,
        .consoles = &.{},
        .flat_roms = roms[0..],
        .resume_tag = "GB",
        .resume_rom = "/Roms/GB/Missing.gb",
    }));
    try std.testing.expectEqualDeep(RestoreAction{ .console = .{ .console_index = 0, .rom_index = 0 } }, restoreNavigation(.{
        .mode = .console_folder,
        .consoles = consoles[0..],
        .flat_roms = &.{},
        .resume_tag = "gb",
        .resume_rom = "/Roms/GB/Game.gb",
        .console_roms = roms[0..],
    }));
    try std.testing.expectEqualDeep(RestoreAction.free_then_clear_marker, restoreNavigation(.{
        .mode = .console_folder,
        .consoles = consoles[0..],
        .flat_roms = &.{},
        .resume_tag = "GB",
        .resume_rom = "/Roms/GB/Missing.gb",
        .console_roms = roms[0..],
    }));
}

test "preflightResume permits only one exact compatible launch" {
    const system = browseTestSystem();
    var roms = [_]RomEntry{.{
        .display_name = @constCast("Game"),
        .file_path = @constCast("/Roms/Game.gb"),
        .system = &system,
        .is_bundle = false,
    }};
    const input = RestoreInput{
        .mode = .flat_list,
        .consoles = &.{},
        .flat_roms = roms[0..],
        .resume_tag = "GB",
        .resume_rom = "/Roms/Game.gb",
    };
    var launch_calls: usize = 0;
    const compatible = preflightResume(input, .{ .tag = "gb", .rom = "/Roms/Game.gb" });
    if (compatible == .flat) launch_calls += 1;
    try std.testing.expectEqual(@as(usize, 1), launch_calls);

    const wrong_mode = preflightResume(.{
        .mode = .console_folder,
        .consoles = &.{},
        .flat_roms = roms[0..],
        .resume_tag = "GB",
        .resume_rom = "/Roms/Game.gb",
    }, .{ .tag = "GB", .rom = "/Roms/Game.gb" });
    if (wrong_mode == .flat or wrong_mode == .console) launch_calls += 1;
    try std.testing.expectEqual(@as(usize, 1), launch_calls);
    try std.testing.expectEqualDeep(RestoreAction.clear_marker, wrong_mode);
    try std.testing.expectEqualDeep(RestoreAction.clear_marker, preflightResume(input, .{ .tag = "MD", .rom = "/Roms/Game.gb" }));
    try std.testing.expectEqualDeep(RestoreAction.clear_marker, preflightResume(input, .{ .tag = "GB", .rom = "/Roms/Missing.gb" }));
}

test "console resume picks the folder holding the ROM when two folders share a system" {
    const system = browseTestSystem();
    const consoles = [_]ConsoleEntry{
        .{ .display_name = @constCast("Game Boy (ALT)"), .system = &system, .rom_path = @constCast("/Roms/ALT") },
        .{ .display_name = @constCast("Game Boy (GB)"), .system = &system, .rom_path = @constCast("/Roms/GB") },
    };
    var roms = [_]RomEntry{.{
        .display_name = @constCast("Game"),
        .file_path = @constCast("/Roms/GB/Game.gb"),
        .system = &system,
        .is_bundle = false,
    }};

    try std.testing.expectEqual(@as(?usize, 1), findConsoleIndexForRom(consoles[0..], "GB", "/Roms/GB/Game.gb"));
    try std.testing.expectEqual(@as(?usize, 1), findConsoleIndexForRom(consoles[0..], "GB", "/Roms/GB/Bundle/Game.m3u"));
    try std.testing.expectEqual(@as(?usize, 0), findConsoleIndexForRom(consoles[0..], "GB", "/Elsewhere/Game.gb"));
    try std.testing.expectEqual(@as(?usize, null), findConsoleIndexForRom(consoles[0..], "MD", "/Roms/GB/Game.gb"));
    try std.testing.expectEqualDeep(RestoreAction{ .console = .{ .console_index = 1, .rom_index = 0 } }, preflightResume(.{
        .mode = .console_folder,
        .consoles = consoles[0..],
        .flat_roms = &.{},
        .resume_tag = "GB",
        .resume_rom = "/Roms/GB/Game.gb",
        .console_roms = roms[0..],
    }, .{ .tag = "GB", .rom = "/Roms/GB/Game.gb" }));
}

test "detected mode remains stable when a matched entry disappears before projection build" {
    const system = browseTestSystem();
    const systems = [_]argon_mod.System{system};
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try std.Io.Dir.writeFile(tmp.dir, std.testing.io, .{ .sub_path = "gone.gb", .data = "rom" });
    var path_buf: [std.fs.max_path_bytes]u8 = undefined;
    const root = try browseTestRoot(&tmp, &path_buf);
    const mode = detectMode(std.testing.allocator, std.testing.io, root, &systems);
    const list = try buildRomListWithFaults(std.testing.allocator, std.testing.io, root, &systems, null, .{ .unavailable_entry = "gone.gb" });
    defer freeRomList(std.testing.allocator, list);
    try std.testing.expectEqual(.flat_list, mode);
    try std.testing.expectEqual(@as(usize, 0), list.len);
}

test "detected mode remains stable when a matched entry becomes inaccessible before projection build" {
    const system = browseTestSystem();
    const systems = [_]argon_mod.System{system};
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try std.Io.Dir.writeFile(tmp.dir, std.testing.io, .{ .sub_path = "blocked.gb", .data = "rom" });
    var path_buf: [std.fs.max_path_bytes]u8 = undefined;
    const root = try browseTestRoot(&tmp, &path_buf);
    const mode = detectMode(std.testing.allocator, std.testing.io, root, &systems);
    const list = try buildRomListWithFaults(std.testing.allocator, std.testing.io, root, &systems, null, .{ .unavailable_entry = "blocked.gb" });
    defer freeRomList(std.testing.allocator, list);
    try std.testing.expectEqual(.flat_list, mode);
    try std.testing.expectEqual(@as(usize, 0), list.len);
}

test "projection omits expected bundle open failures" {
    const system = browseTestSystem();
    const systems = [_]argon_mod.System{system};
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try std.Io.Dir.createDirPath(tmp.dir, std.testing.io, "bundle");
    try std.Io.Dir.writeFile(tmp.dir, std.testing.io, .{ .sub_path = "bundle/game.gb", .data = "rom" });
    var path_buf: [std.fs.max_path_bytes]u8 = undefined;
    const root = try browseTestRoot(&tmp, &path_buf);

    for ([_]BundleOpenFailure{ .file_not_found, .not_dir, .access_denied }) |failure| {
        for ([_]?*const argon_mod.System{ null, &system }) |console_system| {
            const list = try buildRomListWithFaults(std.testing.allocator, std.testing.io, root, &systems, console_system, .{ .bundle_open_failure = failure });
            defer freeRomList(std.testing.allocator, list);
            try std.testing.expectEqual(@as(usize, 0), list.len);
        }
    }
}

test "projection propagates unexpected bundle open failures" {
    const system = browseTestSystem();
    const systems = [_]argon_mod.System{system};
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try std.Io.Dir.createDirPath(tmp.dir, std.testing.io, "bundle");
    try std.Io.Dir.writeFile(tmp.dir, std.testing.io, .{ .sub_path = "bundle/game.gb", .data = "rom" });
    var path_buf: [std.fs.max_path_bytes]u8 = undefined;
    const root = try browseTestRoot(&tmp, &path_buf);

    for ([_]?*const argon_mod.System{ null, &system }) |console_system| {
        try std.testing.expectError(error.UnexpectedBundleOpen, buildRomListWithFaults(
            std.testing.allocator,
            std.testing.io,
            root,
            &systems,
            console_system,
            .{ .bundle_open_failure = .unexpected },
        ));
    }
}

test "console folder entry requires a tagged bundle" {
    const system = browseTestSystem();
    const systems = [_]argon_mod.System{system};
    const tagged = RomEntry{
        .display_name = @constCast("Game Boy"),
        .file_path = @constCast("/Roms/Game Boy (GB)"),
        .system = &systems[0],
        .is_bundle = true,
    };
    try std.testing.expect(isConsoleFolderEntry(&systems, tagged));

    var untagged = tagged;
    untagged.file_path = @constCast("/Roms/Game Collection");
    try std.testing.expect(!isConsoleFolderEntry(&systems, untagged));

    var file = tagged;
    file.is_bundle = false;
    try std.testing.expect(!isConsoleFolderEntry(&systems, file));
}

fn consoleLabels(tmp: *std.testing.TmpDir, folders: []const []const u8, systems: []const argon_mod.System) ![]ConsoleEntry {
    for (folders) |name| try std.Io.Dir.createDirPath(tmp.dir, std.testing.io, name);
    var root_buf: [std.fs.max_path_bytes]u8 = undefined;
    const root = try browseTestRoot(tmp, &root_buf);
    return buildConsoleList(std.testing.allocator, std.testing.io, root, systems);
}

test "console rows are titled with the system name" {
    const systems = [_]argon_mod.System{browseTestSystem()};
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const list = try consoleLabels(&tmp, &.{"GB"}, &systems);
    defer freeConsoleList(std.testing.allocator, list);
    try std.testing.expectEqual(@as(usize, 1), list.len);
    try std.testing.expectEqualStrings("Game Boy", list[0].display_name);
}

test "console rows reaching one system through aliases get folder suffixes" {
    const alias_tags = [_][]u8{@constCast("DMG")};
    var gb = browseTestSystem();
    gb.tags = @constCast(&alias_tags);
    const systems = [_]argon_mod.System{gb};
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const list = try consoleLabels(&tmp, &.{ "GB", "DMG" }, &systems);
    defer freeConsoleList(std.testing.allocator, list);
    try std.testing.expectEqual(@as(usize, 2), list.len);
    try std.testing.expectEqualStrings("Game Boy (DMG)", list[0].display_name);
    try std.testing.expectEqualStrings("Game Boy (GB)", list[1].display_name);
}

test "console rows suffix every member of a three-way clash" {
    const alias_tags = [_][]u8{ @constCast("DMG"), @constCast("GAMEBOY") };
    var gb = browseTestSystem();
    gb.tags = @constCast(&alias_tags);
    const systems = [_]argon_mod.System{gb};
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const list = try consoleLabels(&tmp, &.{ "GB", "DMG", "GAMEBOY" }, &systems);
    defer freeConsoleList(std.testing.allocator, list);
    try std.testing.expectEqual(@as(usize, 3), list.len);
    try std.testing.expectEqualStrings("Game Boy (DMG)", list[0].display_name);
    try std.testing.expectEqualStrings("Game Boy (GAMEBOY)", list[1].display_name);
    try std.testing.expectEqualStrings("Game Boy (GB)", list[2].display_name);
}

test "console rows of distinct systems sharing a name get folder suffixes" {
    const gb = browseTestSystem();
    var other = browseTestSystem();
    other.tag = @constCast("GBX");
    const systems = [_]argon_mod.System{ gb, other };
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const list = try consoleLabels(&tmp, &.{ "GB", "GBX" }, &systems);
    defer freeConsoleList(std.testing.allocator, list);
    try std.testing.expectEqual(@as(usize, 2), list.len);
    try std.testing.expectEqualStrings("Game Boy (GB)", list[0].display_name);
    try std.testing.expectEqualStrings("Game Boy (GBX)", list[1].display_name);
}

test "console rows sort by system name" {
    var gb = browseTestSystem();
    gb.tag = @constCast("ZZ");
    var arcade = browseTestSystem();
    arcade.tag = @constCast("AA");
    arcade.name = @constCast("Zebra Arcade");
    const systems = [_]argon_mod.System{ gb, arcade };
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const list = try consoleLabels(&tmp, &.{ "ZZ", "AA" }, &systems);
    defer freeConsoleList(std.testing.allocator, list);
    try std.testing.expectEqual(@as(usize, 2), list.len);
    try std.testing.expectEqualStrings("Game Boy", list[0].display_name);
    try std.testing.expectEqualStrings("Zebra Arcade", list[1].display_name);
}

test "console rows suffix only the clashing names in a mixed list" {
    const alias_tags = [_][]u8{@constCast("DMG")};
    var gb = browseTestSystem();
    gb.tags = @constCast(&alias_tags);
    var nes = browseTestSystem();
    nes.tag = @constCast("FC");
    nes.name = @constCast("Nintendo");
    const systems = [_]argon_mod.System{ gb, nes };
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const list = try consoleLabels(&tmp, &.{ "GB", "DMG", "FC" }, &systems);
    defer freeConsoleList(std.testing.allocator, list);
    try std.testing.expectEqual(@as(usize, 3), list.len);
    try std.testing.expectEqualStrings("Game Boy (DMG)", list[0].display_name);
    try std.testing.expectEqualStrings("Game Boy (GB)", list[1].display_name);
    try std.testing.expectEqualStrings("Nintendo", list[2].display_name);
}

test "console list frees every label when allocation fails" {
    const alias_tags = [_][]u8{@constCast("DMG")};
    var gb = browseTestSystem();
    gb.tags = @constCast(&alias_tags);
    const systems = [_]argon_mod.System{gb};
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    for ([_][]const u8{ "GB", "DMG" }) |name| try std.Io.Dir.createDirPath(tmp.dir, std.testing.io, name);
    var root_buf: [std.fs.max_path_bytes]u8 = undefined;
    const root = try browseTestRoot(&tmp, &root_buf);
    try std.testing.checkAllAllocationFailures(std.testing.allocator, struct {
        fn run(allocator: std.mem.Allocator, r: []const u8, s: []const argon_mod.System) !void {
            const list = try buildConsoleList(allocator, std.testing.io, r, s);
            freeConsoleList(allocator, list);
        }
    }.run, .{ root, @as([]const argon_mod.System, &systems) });
}
