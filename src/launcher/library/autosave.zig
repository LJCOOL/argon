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
        if (!replaced) std.Io.Dir.deleteFileAbsolute(io, temp_path) catch {}; // best-effort: a leftover temp file is harmless and the save already reported its result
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

const ModuleTestOwner = @This();

/// Exposes required internals only to regression test builds.
pub const TestAccess = if (@import("builtin").is_test) struct {
    /// Provides the original declaration for regression tests.
    pub const argon_mod = ModuleTestOwner.argon_mod;
} else struct {};
