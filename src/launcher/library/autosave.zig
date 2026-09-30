//! Persists latest automatic savestate identities and derived paths.

const std = @import("std");
const argon_mod = @import("systems");
const device = @import("device");
const screenshot = @import("screenshot");

const MAX_TAG_BYTES: usize = 256;
const MAX_ROM_BYTES: usize = std.fs.max_path_bytes;
const MAX_RECORD_BYTES: usize = MAX_TAG_BYTES + MAX_ROM_BYTES + 2;
const PATH_BUF_BYTES: usize = MAX_RECORD_BYTES + std.fs.max_path_bytes + 64;
const TEMP_SUFFIX = ".tmp";

/// Borrows the canonical system tag and runner ROM path.
pub const Identity = struct {
    /// Names the known system package.
    system_tag: []const u8,
    /// Names the canonical ROM path passed to the runner.
    rom_path: []const u8,
};

/// Owns a latest-autosave identity for launcher state.
pub const OwnedIdentity = struct {
    /// Owns the canonical system tag.
    system_tag: []u8,
    /// Owns the canonical runner ROM path.
    rom_path: []u8,

    /// Returns a borrowed view valid while this identity remains alive.
    pub fn borrowed(self: *const OwnedIdentity) Identity {
        return .{ .system_tag = self.system_tag, .rom_path = self.rom_path };
    }

    /// Releases both owned identity fields and invalidates this value.
    pub fn deinit(self: *OwnedIdentity, allocator: std.mem.Allocator) void {
        allocator.free(self.system_tag);
        allocator.free(self.rom_path);
        self.* = undefined;
    }
};

fn containsNul(value: []const u8) bool {
    return std.mem.indexOfScalar(u8, value, 0) != null;
}

fn validField(value: []const u8) bool {
    return value.len > 0 and !containsNul(value) and std.mem.indexOfScalar(u8, value, '\n') == null;
}

fn validCanonicalRomPath(value: []const u8) bool {
    return validField(value) and std.fs.path.isAbsolute(value);
}

/// Returns the filename stem used by persistence paths for a runner ROM path.
pub fn stemForRom(rom_path: []const u8) []const u8 {
    return screenshot.romStem(std.fs.path.basename(rom_path));
}

/// Parses exactly two newline-terminated fields and canonicalizes known tags.
pub fn parseRecord(
    content: []const u8,
    systems: []const argon_mod.System,
    tag_buf: []u8,
    rom_buf: []u8,
) ?Identity {
    if (content.len < 2 or content[content.len - 1] != '\n') return null;

    const first_nl = std.mem.indexOfScalar(u8, content, '\n') orelse return null;
    const rom_start = first_nl + 1;
    if (rom_start >= content.len) return null;

    const second_nl = std.mem.indexOfScalarPos(u8, content, rom_start, '\n') orelse return null;
    if (second_nl != content.len - 1) return null;

    const raw_tag = content[0..first_nl];
    const raw_rom = content[rom_start..second_nl];
    if (!validField(raw_tag) or !validCanonicalRomPath(raw_rom)) return null;
    if (raw_tag.len > tag_buf.len or raw_rom.len > rom_buf.len) return null;

    const system = for (systems) |*candidate| {
        if (std.ascii.eqlIgnoreCase(raw_tag, candidate.tag)) break candidate;
    } else return null;
    if (!validField(system.tag) or system.tag.len > tag_buf.len) return null;

    @memcpy(tag_buf[0..system.tag.len], system.tag);
    @memcpy(rom_buf[0..raw_rom.len], raw_rom);
    return .{
        .system_tag = tag_buf[0..system.tag.len],
        .rom_path = rom_buf[0..raw_rom.len],
    };
}

fn pathExists(io: std.Io, path: []const u8) !bool {
    var file = std.Io.Dir.openFileAbsolute(io, path, .{}) catch |err| switch (err) {
        error.FileNotFound => return false,
        else => return err,
    };
    file.close(io);
    return true;
}

/// Reads, validates, and owns a resumable latest-autosave identity.
pub fn readOwned(
    allocator: std.mem.Allocator,
    io: std.Io,
    record_path: []const u8,
    savestates_path: []const u8,
    systems: []const argon_mod.System,
) !?OwnedIdentity {
    var content_buf: [MAX_RECORD_BYTES + 1]u8 = undefined;
    var record = std.Io.Dir.openFileAbsolute(io, record_path, .{}) catch |err| switch (err) {
        error.FileNotFound => return null,
        else => return err,
    };
    defer record.close(io);
    const n = record.readPositionalAll(io, &content_buf, 0) catch |err| return err;
    if (n == content_buf.len) return null;

    var tag_buf: [MAX_TAG_BYTES]u8 = undefined;
    var rom_buf: [MAX_ROM_BYTES]u8 = undefined;
    const parsed = parseRecord(content_buf[0..n], systems, &tag_buf, &rom_buf) orelse return null;
    if (!validCanonicalRomPath(parsed.rom_path)) return null;
    if (!(try isResumableAtResult(io, savestates_path, parsed))) return null;

    const owned_tag = try allocator.dupe(u8, parsed.system_tag);
    errdefer allocator.free(owned_tag);
    const owned_rom = try allocator.dupe(u8, parsed.rom_path);
    return .{ .system_tag = owned_tag, .rom_path = owned_rom };
}

/// Atomically replaces a latest-autosave record at an absolute path.
pub fn writeRecord(io: std.Io, record_path: []const u8, identity: Identity) bool {
    if (!std.fs.path.isAbsolute(record_path) or containsNul(record_path)) return false;
    if (!validField(identity.system_tag) or !validCanonicalRomPath(identity.rom_path)) return false;
    if (identity.system_tag.len > MAX_TAG_BYTES or identity.rom_path.len > MAX_ROM_BYTES) return false;

    var temp_path_buf: [std.fs.max_path_bytes + TEMP_SUFFIX.len]u8 = undefined;
    const temp_path = std.fmt.bufPrint(&temp_path_buf, "{s}{s}", .{ record_path, TEMP_SUFFIX }) catch return false;
    var temp = std.Io.Dir.createFileAbsolute(io, temp_path, .{}) catch return false;
    var closed = false;
    var replaced = false;
    defer {
        if (!closed) temp.close(io);
        if (!replaced) std.Io.Dir.deleteFileAbsolute(io, temp_path) catch {};
    }

    temp.writeStreamingAll(io, identity.system_tag) catch return false;
    temp.writeStreamingAll(io, "\n") catch return false;
    temp.writeStreamingAll(io, identity.rom_path) catch return false;
    temp.writeStreamingAll(io, "\n") catch return false;

    temp.close(io);
    closed = true;
    std.Io.Dir.renameAbsolute(temp_path, record_path, io) catch return false;
    replaced = true;
    return true;
}

/// Writes the latest-autosave record using the active device path.
pub fn writeLatest(io: std.Io, identity: Identity) bool {
    return writeRecord(io, device.last_autosave_path, identity);
}

/// Checks resumability using the active device savestate root.
pub fn isResumable(io: std.Io, identity: Identity) bool {
    return isResumableAt(io, device.savestates_path, identity);
}

/// Checks ROM and automatic state existence under an injected savestate root.
pub fn isResumableAt(io: std.Io, savestates_path: []const u8, identity: Identity) bool {
    return isResumableAtResult(io, savestates_path, identity) catch false;
}

fn isResumableAtResult(io: std.Io, savestates_path: []const u8, identity: Identity) !bool {
    if (!validField(identity.system_tag) or !validCanonicalRomPath(identity.rom_path)) return false;
    if (!(try pathExists(io, identity.rom_path))) return false;

    var path_buf: [PATH_BUF_BYTES]u8 = undefined;
    const state_path = statePath(&path_buf, savestates_path, identity) orelse return false;
    return pathExists(io, state_path);
}

/// Formats the automatic savestate path for an identity.
pub fn statePath(path_buf: []u8, savestates_path: []const u8, identity: Identity) ?[:0]const u8 {
    if (!validCanonicalRomPath(identity.rom_path)) return null;
    const stem = stemForRom(identity.rom_path);
    return std.fmt.bufPrintZ(path_buf, "{s}/{s}/{s}.auto", .{ savestates_path, identity.system_tag, stem }) catch null;
}

/// Formats the automatic screenshot path for an identity.
pub fn screenshotPath(path_buf: []u8, savestates_path: []const u8, identity: Identity) ?[:0]const u8 {
    if (!validCanonicalRomPath(identity.rom_path)) return null;
    const stem = stemForRom(identity.rom_path);
    return std.fmt.bufPrintZ(path_buf, "{s}/{s}/{s}.screenshot.raw", .{ savestates_path, identity.system_tag, stem }) catch null;
}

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
