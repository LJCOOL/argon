//! Exercises autosave behavior and regression cases.

const subject = @import("autosave.zig");
const Identity = subject.Identity;
const argon_mod = subject.TestAccess.argon_mod;
const isResumableAt = subject.isResumableAt;
const parseRecord = subject.parseRecord;
const readOwned = subject.readOwned;
const screenshotPath = subject.screenshotPath;
const statePath = subject.statePath;
const std = @import("std");
const stemForRom = subject.stemForRom;
const writeRecord = subject.writeRecord;

fn testSystem() argon_mod.System {
    return .{
        .tag = @constCast("GB"),
        .name = @constCast("Game Boy"),
        .core = @constCast("gambatte"),
        .extensions = &.{},
        .aspect_ratio = null,
        .scale_mode = null,
        .overlays_fit = &.{},
        .overlays_integer = &.{},
        .core_options = &.{},
        .requires_bios = false,
    };
}

fn tmpRoot(tmp: *std.testing.TmpDir, buf: []u8) ![]const u8 {
    const n = try tmp.dir.realPath(std.testing.io, buf);
    return buf[0..n];
}

fn readAbsolute(path: []const u8, buf: []u8) ![]const u8 {
    var file = try std.Io.Dir.openFileAbsolute(std.testing.io, path, .{});
    defer file.close(std.testing.io);
    const n = try file.readPositionalAll(std.testing.io, buf, 0);
    return buf[0..n];
}

test "autosave: parseRecord canonicalizes a known system tag" {
    const systems = [_]argon_mod.System{testSystem()};
    var tag_buf: [16]u8 = undefined;
    var rom_buf: [128]u8 = undefined;

    const identity = parseRecord("gb\n/mnt/SDCARD/Roms/Metroid.gb\n", &systems, &tag_buf, &rom_buf) orelse return error.TestUnexpectedResult;
    try std.testing.expectEqualStrings("GB", identity.system_tag);
    try std.testing.expectEqualStrings("/mnt/SDCARD/Roms/Metroid.gb", identity.rom_path);
}

test "autosave: parseRecord rejects relative ROM paths" {
    const systems = [_]argon_mod.System{testSystem()};
    var tag_buf: [16]u8 = undefined;
    var rom_buf: [128]u8 = undefined;

    try std.testing.expect(parseRecord("GB\nRoms/Metroid.gb\n", &systems, &tag_buf, &rom_buf) == null);
}

test "autosave: writeRecord rejects relative ROM paths" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    var root_buf: [std.fs.max_path_bytes]u8 = undefined;
    const root = try tmpRoot(&tmp, &root_buf);
    var record_buf: [std.fs.max_path_bytes]u8 = undefined;
    const record_path = try std.fmt.bufPrint(&record_buf, "{s}/last_autosave", .{root});

    try std.testing.expect(!writeRecord(std.testing.io, record_path, .{
        .system_tag = "GB",
        .rom_path = "Roms/Metroid.gb",
    }));
}

test "autosave: readOwned ignores relative ROM records" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    try std.Io.Dir.writeFile(tmp.dir, std.testing.io, .{
        .sub_path = "last_autosave",
        .data = "GB\nRoms/Metroid.gb\n",
    });

    var root_buf: [std.fs.max_path_bytes]u8 = undefined;
    const root = try tmpRoot(&tmp, &root_buf);
    var record_buf: [std.fs.max_path_bytes]u8 = undefined;
    const record_path = try std.fmt.bufPrint(&record_buf, "{s}/last_autosave", .{root});
    const systems = [_]argon_mod.System{testSystem()};

    try std.testing.expect((try readOwned(std.testing.allocator, std.testing.io, record_path, root, &systems)) == null);
}

test "autosave: direct persistence checks reject relative ROM paths" {
    const identity = Identity{ .system_tag = "GB", .rom_path = "Roms/Metroid.gb" };
    try std.testing.expect(!isResumableAt(std.testing.io, "/tmp/savestates", identity));

    var state_buf: [256]u8 = undefined;
    var screenshot_buf: [256]u8 = undefined;
    try std.testing.expect(statePath(&state_buf, "/tmp/savestates", identity) == null);
    try std.testing.expect(screenshotPath(&screenshot_buf, "/tmp/savestates", identity) == null);
}

test "autosave: record round trip returns an owned validated identity" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    try std.Io.Dir.createDirPath(tmp.dir, std.testing.io, "Roms/GB");
    try std.Io.Dir.writeFile(tmp.dir, std.testing.io, .{ .sub_path = "Roms/GB/Metroid.gb", .data = "rom" });
    try std.Io.Dir.createDirPath(tmp.dir, std.testing.io, "states/GB");
    try std.Io.Dir.writeFile(tmp.dir, std.testing.io, .{ .sub_path = "states/GB/Metroid.auto", .data = "state" });
    try std.Io.Dir.writeFile(tmp.dir, std.testing.io, .{ .sub_path = "states/GB/Metroid.screenshot.raw", .data = "screenshot" });

    var root_buf: [std.fs.max_path_bytes]u8 = undefined;
    const root = try tmpRoot(&tmp, &root_buf);
    var record_buf: [std.fs.max_path_bytes]u8 = undefined;
    const record_path = try std.fmt.bufPrint(&record_buf, "{s}/last_autosave", .{root});
    var rom_path_buf: [std.fs.max_path_bytes]u8 = undefined;
    const rom_path = try std.fmt.bufPrint(&rom_path_buf, "{s}/Roms/GB/Metroid.gb", .{root});
    var state_root_buf: [std.fs.max_path_bytes]u8 = undefined;
    const savestates_path = try std.fmt.bufPrint(&state_root_buf, "{s}/states", .{root});

    try std.testing.expect(writeRecord(std.testing.io, record_path, .{ .system_tag = "GB", .rom_path = rom_path }));
    var content_buf: [std.fs.max_path_bytes]u8 = undefined;
    const content = try readAbsolute(record_path, &content_buf);
    var expected_buf: [std.fs.max_path_bytes]u8 = undefined;
    const expected = try std.fmt.bufPrint(&expected_buf, "GB\n{s}\n", .{rom_path});
    try std.testing.expectEqualStrings(expected, content);

    const systems = [_]argon_mod.System{testSystem()};
    const maybe_owned = try readOwned(std.testing.allocator, std.testing.io, record_path, savestates_path, &systems);
    try std.testing.expect(maybe_owned != null);
    var owned = maybe_owned.?;
    defer owned.deinit(std.testing.allocator);
    try std.testing.expectEqualStrings("GB", owned.system_tag);
    try std.testing.expectEqualStrings(rom_path, owned.rom_path);
    const borrowed = owned.borrowed();
    try std.testing.expectEqualStrings(owned.system_tag, borrowed.system_tag);
    try std.testing.expectEqualStrings(owned.rom_path, borrowed.rom_path);
}

test "autosave: malformed records are rejected" {
    const systems = [_]argon_mod.System{testSystem()};
    const malformed = [_][]const u8{
        "",
        "GB\n",
        "\n/path/Metroid.gb\n",
        "GB\n\n",
        "GB\n/path/Metroid.gb",
        "GB\n/path/Metroid.gb\nextra",
        "GB\n/path/Metroid.gb\n\n",
        "G\x00B\n/path/Metroid.gb\n",
        "GB\n/path/Metroid\x00.gb\n",
    };

    for (malformed) |content| {
        var tag_buf: [16]u8 = undefined;
        var rom_buf: [128]u8 = undefined;
        try std.testing.expect(parseRecord(content, &systems, &tag_buf, &rom_buf) == null);
    }
}

test "autosave: unknown systems are rejected" {
    const systems = [_]argon_mod.System{testSystem()};
    var tag_buf: [16]u8 = undefined;
    var rom_buf: [128]u8 = undefined;
    try std.testing.expect(parseRecord("GBA\n/mnt/SDCARD/Roms/Metroid.gb\n", &systems, &tag_buf, &rom_buf) == null);
}

test "autosave: fields larger than caller buffers are rejected" {
    const systems = [_]argon_mod.System{testSystem()};
    var short_tag: [1]u8 = undefined;
    var rom_buf: [128]u8 = undefined;
    try std.testing.expect(parseRecord("GB\n/mnt/SDCARD/Roms/Metroid.gb\n", &systems, &short_tag, &rom_buf) == null);

    var tag_buf: [16]u8 = undefined;
    var short_rom: [4]u8 = undefined;
    try std.testing.expect(parseRecord("GB\n/mnt/SDCARD/Roms/Metroid.gb\n", &systems, &tag_buf, &short_rom) == null);
}

test "autosave: path helpers derive the runner stem from an existing playlist" {
    const identity = Identity{
        .system_tag = "PS1",
        .rom_path = "/mnt/SDCARD/Roms/PS1/Final Fantasy VII/Disc Collection.m3u",
    };
    var state_buf: [512]u8 = undefined;
    var screenshot_buf: [512]u8 = undefined;
    try std.testing.expectEqualStrings("Disc Collection", stemForRom(identity.rom_path));
    const state = statePath(&state_buf, "/tmp/savestates", identity) orelse return error.TestUnexpectedResult;
    const screenshot_path = screenshotPath(&screenshot_buf, "/tmp/savestates", identity) orelse return error.TestUnexpectedResult;
    try std.testing.expectEqualStrings("/tmp/savestates/PS1/Disc Collection.auto", state);
    try std.testing.expectEqualStrings("/tmp/savestates/PS1/Disc Collection.screenshot.raw", screenshot_path);
}

test "autosave: missing ROM or state prevents an owned identity" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try std.Io.Dir.createDirPath(tmp.dir, std.testing.io, "states/GB");
    try std.Io.Dir.writeFile(tmp.dir, std.testing.io, .{ .sub_path = "states/GB/Metroid.auto", .data = "state" });

    var root_buf: [std.fs.max_path_bytes]u8 = undefined;
    const root = try tmpRoot(&tmp, &root_buf);
    var record_buf: [std.fs.max_path_bytes]u8 = undefined;
    const record_path = try std.fmt.bufPrint(&record_buf, "{s}/last_autosave", .{root});
    var rom_path_buf: [std.fs.max_path_bytes]u8 = undefined;
    const rom_path = try std.fmt.bufPrint(&rom_path_buf, "{s}/Roms/Metroid.gb", .{root});
    var state_root_buf: [std.fs.max_path_bytes]u8 = undefined;
    const savestates_path = try std.fmt.bufPrint(&state_root_buf, "{s}/states", .{root});
    const identity = Identity{ .system_tag = "GB", .rom_path = rom_path };
    try std.testing.expect(writeRecord(std.testing.io, record_path, identity));

    const systems = [_]argon_mod.System{testSystem()};
    try std.testing.expect((try readOwned(std.testing.allocator, std.testing.io, record_path, savestates_path, &systems)) == null);
    try std.Io.Dir.createDirPath(tmp.dir, std.testing.io, "Roms");
    try std.Io.Dir.writeFile(tmp.dir, std.testing.io, .{ .sub_path = "Roms/Metroid.gb", .data = "rom" });

    var owned = (try readOwned(std.testing.allocator, std.testing.io, record_path, savestates_path, &systems)).?;
    owned.deinit(std.testing.allocator);
    try std.Io.Dir.deleteFile(tmp.dir, std.testing.io, "states/GB/Metroid.auto");
    try std.testing.expect((try readOwned(std.testing.allocator, std.testing.io, record_path, savestates_path, &systems)) == null);
}

test "autosave: a valid state remains resumable without a screenshot" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try std.Io.Dir.createDirPath(tmp.dir, std.testing.io, "Roms");
    try std.Io.Dir.writeFile(tmp.dir, std.testing.io, .{ .sub_path = "Roms/Metroid.gb", .data = "rom" });
    try std.Io.Dir.createDirPath(tmp.dir, std.testing.io, "states/GB");
    try std.Io.Dir.writeFile(tmp.dir, std.testing.io, .{ .sub_path = "states/GB/Metroid.auto", .data = "state" });

    var root_buf: [std.fs.max_path_bytes]u8 = undefined;
    const root = try tmpRoot(&tmp, &root_buf);
    var record_buf: [std.fs.max_path_bytes]u8 = undefined;
    const record_path = try std.fmt.bufPrint(&record_buf, "{s}/last_autosave", .{root});
    var rom_path_buf: [std.fs.max_path_bytes]u8 = undefined;
    const rom_path = try std.fmt.bufPrint(&rom_path_buf, "{s}/Roms/Metroid.gb", .{root});
    var state_root_buf: [std.fs.max_path_bytes]u8 = undefined;
    const savestates_path = try std.fmt.bufPrint(&state_root_buf, "{s}/states", .{root});
    const identity = Identity{ .system_tag = "GB", .rom_path = rom_path };
    try std.testing.expect(writeRecord(std.testing.io, record_path, identity));

    const systems = [_]argon_mod.System{testSystem()};
    try std.testing.expect(isResumableAt(std.testing.io, savestates_path, identity));
    const maybe_owned = try readOwned(std.testing.allocator, std.testing.io, record_path, savestates_path, &systems);
    try std.testing.expect(maybe_owned != null);
    var owned = maybe_owned.?;
    owned.deinit(std.testing.allocator);
}

test "autosave: failed replacement preserves the previous record" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const old_content = "GB\n/mnt/SDCARD/Roms/Old.gb\n";
    try std.Io.Dir.writeFile(tmp.dir, std.testing.io, .{ .sub_path = "last_autosave", .data = old_content });
    try std.Io.Dir.createDirPath(tmp.dir, std.testing.io, "last_autosave.tmp");

    var root_buf: [std.fs.max_path_bytes]u8 = undefined;
    const root = try tmpRoot(&tmp, &root_buf);
    var record_buf: [std.fs.max_path_bytes]u8 = undefined;
    const record_path = try std.fmt.bufPrint(&record_buf, "{s}/last_autosave", .{root});
    try std.testing.expect(!writeRecord(std.testing.io, record_path, .{
        .system_tag = "GB",
        .rom_path = "/mnt/SDCARD/Roms/New.gb",
    }));

    var content_buf: [128]u8 = undefined;
    const content = try readAbsolute(record_path, &content_buf);
    try std.testing.expectEqualStrings(old_content, content);
}
