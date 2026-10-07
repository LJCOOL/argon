//! Persists launcher settings and section values.

const std = @import("std");
const builtin = @import("builtin");
const linux = std.os.linux;
const device = @import("device");
const platform = @import("toml");

fn hasSettingKey(content: []const u8, key: []const u8) bool {
    var in_section = false;
    var lines = std.mem.splitScalar(u8, content, '\n');
    while (lines.next()) |raw_line| {
        const line = std.mem.trim(u8, raw_line, " \t\r");
        if (line.len == 0 or line[0] == '#') continue;
        if (line[0] == '[') {
            in_section = true;
            continue;
        }
        if (in_section) continue;
        const eq_idx = std.mem.indexOfScalar(u8, line, '=') orelse continue;
        const existing_key = std.mem.trim(u8, line[0..eq_idx], " \t");
        if (std.mem.eql(u8, existing_key, key)) return true;
    }
    return false;
}

/// Rewrites one setting into caller storage.
pub fn writeSettingBuf(content: []const u8, key: []const u8, value: []const u8, out_buf: []u8) !usize {
    return writeSettingBufFormatted(content, key, value, out_buf, true);
}

/// Rewrites the selected theme and its ARGB snapshot while preserving other settings.
pub fn writeThemeBuf(allocator: std.mem.Allocator, content: []const u8, name: []const u8, theme: platform.ThemeResult, out_buf: []u8) !usize {
    const scratch = try allocator.alloc(u8, out_buf.len);
    defer allocator.free(scratch);
    var n = try writeSettingBuf(content, "theme", name, out_buf);
    inline for (.{ "background", "foreground", "accent" }) |field| {
        var hex_buf: [9]u8 = undefined;
        const hex = try std.fmt.bufPrint(&hex_buf, "#{X:0>8}", .{@field(theme, field)});
        n = try writeSettingBuf(out_buf[0..n], "theme_" ++ field, hex, scratch);
        @memcpy(out_buf[0..n], scratch[0..n]);
    }
    return n;
}

/// Reads a complete ARGB snapshot; missing or invalid colours return null.
pub fn parseThemeSnapshot(content: []const u8) ?platform.ThemeResult {
    var theme: platform.ThemeResult = .{};
    inline for (.{ "background", "foreground", "accent" }) |field| {
        const value = platform.parseStringSetting(content, "theme_" ++ field) orelse return null;
        if (value.len != 9 or value[0] != '#') return null;
        @field(theme, field) = std.fmt.parseInt(u32, value[1..], 16) catch return null;
    }
    return theme;
}

/// Rewrites the UI scale as a TOML integer.
pub fn writeUiScaleBuf(content: []const u8, scale: u8, out_buf: []u8) !usize {
    if (scale == 0) return error.InvalidScale;
    var value_buf: [3]u8 = undefined;
    const value = try std.fmt.bufPrint(&value_buf, "{d}", .{scale});
    return writeSettingBufFormatted(content, "ui_scale", value, out_buf, false);
}

fn formatSettingLine(out_buf: []u8, key: []const u8, value: []const u8, quoted: bool) !usize {
    const line = if (quoted)
        std.fmt.bufPrint(out_buf, "{s} = \"{s}\"\n", .{ key, value })
    else
        std.fmt.bufPrint(out_buf, "{s} = {s}\n", .{ key, value });
    return (line catch return error.Overflow).len;
}

fn writeSettingBufFormatted(content: []const u8, key: []const u8, value: []const u8, out_buf: []u8, quoted: bool) !usize {
    const key_exists = hasSettingKey(content, key);
    var inserted = false;
    var in_section = false;
    var out_pos: usize = 0;
    var lines = std.mem.splitScalar(u8, content, '\n');
    while (lines.next()) |raw_line| {
        if (raw_line.len == 0 and lines.peek() == null) break;
        const line = std.mem.trim(u8, raw_line, " \t\r");
        if (line.len == 0 or line[0] == '#' or line[0] == '[') {
            if (line.len > 0 and line[0] == '[' and !key_exists and !inserted and value.len > 0) {
                out_pos += try formatSettingLine(out_buf[out_pos..], key, value, quoted);
                inserted = true;
            }
            if (line.len > 0 and line[0] == '[') in_section = true;
            if (out_pos + raw_line.len + 1 > out_buf.len) return error.Overflow;
            @memcpy(out_buf[out_pos..][0..raw_line.len], raw_line);
            out_pos += raw_line.len;
            out_buf[out_pos] = '\n';
            out_pos += 1;
            continue;
        }
        if (in_section) {
            if (out_pos + raw_line.len + 1 > out_buf.len) return error.Overflow;
            @memcpy(out_buf[out_pos..][0..raw_line.len], raw_line);
            out_pos += raw_line.len;
            out_buf[out_pos] = '\n';
            out_pos += 1;
            continue;
        }
        const eq_idx = std.mem.indexOfScalar(u8, line, '=') orelse {
            if (out_pos + raw_line.len + 1 > out_buf.len) return error.Overflow;
            @memcpy(out_buf[out_pos..][0..raw_line.len], raw_line);
            out_pos += raw_line.len;
            out_buf[out_pos] = '\n';
            out_pos += 1;
            continue;
        };
        const existing_key = std.mem.trim(u8, line[0..eq_idx], " \t");
        if (std.mem.eql(u8, existing_key, key)) {
            if (value.len == 0) {
                continue;
            }
            out_pos += try formatSettingLine(out_buf[out_pos..], key, value, quoted);
        } else {
            if (out_pos + raw_line.len + 1 > out_buf.len) return error.Overflow;
            @memcpy(out_buf[out_pos..][0..raw_line.len], raw_line);
            out_pos += raw_line.len;
            out_buf[out_pos] = '\n';
            out_pos += 1;
        }
    }
    if (!key_exists and !inserted and value.len > 0) {
        out_pos += try formatSettingLine(out_buf[out_pos..], key, value, quoted);
    }
    return out_pos;
}

/// Rewrites one section setting into storage.
pub fn writeSectionSettingBuf(content: []const u8, section: []const u8, key: []const u8, value: []const u8, out_buf: []u8) !usize {
    var out_pos: usize = 0;
    var in_target_section = false;
    var section_found_in_file = false;
    var found = false;

    var lines = std.mem.splitScalar(u8, content, '\n');
    while (lines.next()) |raw_line| {
        if (raw_line.len == 0 and lines.peek() == null) break;
        const line = std.mem.trim(u8, raw_line, " \t\r");

        if (line.len == 0 or line[0] == '#') {
            if (out_pos + raw_line.len + 1 > out_buf.len) return error.Overflow;
            @memcpy(out_buf[out_pos..][0..raw_line.len], raw_line);
            out_pos += raw_line.len;
            out_buf[out_pos] = '\n';
            out_pos += 1;
            continue;
        }

        if (line[0] == '[') {
            if (in_target_section and !found and value.len > 0) {
                const new_line = std.fmt.bufPrint(out_buf[out_pos..], "{s} = \"{s}\"\n", .{ key, value }) catch return error.Overflow;
                out_pos += new_line.len;
                found = true;
            }

            in_target_section = line.len > 2 and line[line.len - 1] == ']' and std.mem.eql(u8, line[1 .. line.len - 1], section);
            if (in_target_section) section_found_in_file = true;

            if (out_pos + raw_line.len + 1 > out_buf.len) return error.Overflow;
            @memcpy(out_buf[out_pos..][0..raw_line.len], raw_line);
            out_pos += raw_line.len;
            out_buf[out_pos] = '\n';
            out_pos += 1;
            continue;
        }

        if (in_target_section) {
            const eq_idx = std.mem.indexOfScalar(u8, line, '=') orelse {
                if (out_pos + raw_line.len + 1 > out_buf.len) return error.Overflow;
                @memcpy(out_buf[out_pos..][0..raw_line.len], raw_line);
                out_pos += raw_line.len;
                out_buf[out_pos] = '\n';
                out_pos += 1;
                continue;
            };
            const existing_key = std.mem.trim(u8, line[0..eq_idx], " \t");
            if (std.mem.eql(u8, existing_key, key)) {
                if (value.len == 0) {
                    found = true;
                    continue;
                }

                const new_line = std.fmt.bufPrint(out_buf[out_pos..], "{s} = \"{s}\"\n", .{ key, value }) catch return error.Overflow;
                out_pos += new_line.len;
                found = true;
            } else {
                if (out_pos + raw_line.len + 1 > out_buf.len) return error.Overflow;
                @memcpy(out_buf[out_pos..][0..raw_line.len], raw_line);
                out_pos += raw_line.len;
                out_buf[out_pos] = '\n';
                out_pos += 1;
            }
        } else {
            if (out_pos + raw_line.len + 1 > out_buf.len) return error.Overflow;
            @memcpy(out_buf[out_pos..][0..raw_line.len], raw_line);
            out_pos += raw_line.len;
            out_buf[out_pos] = '\n';
            out_pos += 1;
        }
    }

    if (!section_found_in_file) {
        if (value.len == 0) return out_pos;

        const new_section = std.fmt.bufPrint(out_buf[out_pos..], "\n[{s}]\n{s} = \"{s}\"\n", .{ section, key, value }) catch return error.Overflow;
        out_pos += new_section.len;
    } else if (!found and value.len > 0) {
        const new_line = std.fmt.bufPrint(out_buf[out_pos..], "{s} = \"{s}\"\n", .{ key, value }) catch return error.Overflow;
        out_pos += new_line.len;
    }

    return out_pos;
}

fn monotonicNs() i64 {
    if (comptime builtin.os.tag != .linux) return 0;
    var ts: linux.timespec = undefined;
    _ = linux.clock_gettime(.MONOTONIC, &ts);
    return @as(i64, ts.sec) * 1_000_000_000 + @as(i64, ts.nsec);
}

fn fsyncAndLog(file: std.Io.File, io: std.Io, logger: ?*const fn ([]const u8) void) void {
    _ = io;
    if (comptime builtin.os.tag != .linux) return;
    const t0 = monotonicNs();

    const rc: isize = @bitCast(linux.syscall1(.fsync, @intCast(file.handle)));
    if (rc < 0) {
        if (logger) |log_fn| {
            if (std.c.getenv("ARGON_PERF_LOG")) |v| {
                if (std.mem.len(v) > 0) {
                    var buf: [64]u8 = undefined;
                    const msg = std.fmt.bufPrint(&buf, "settings.toml fsync FAILED (errno {d})", .{-rc}) catch return;
                    log_fn(msg);
                }
            }
        }
        return;
    }
    const t1 = monotonicNs();

    if (logger) |log_fn| {
        if (std.c.getenv("ARGON_PERF_LOG")) |v| {
            if (std.mem.len(v) > 0) {
                var buf: [64]u8 = undefined;
                const msg = std.fmt.bufPrint(&buf, "settings.toml fsync: {d}ms", .{@divTrunc(t1 - t0, 1_000_000)}) catch return;
                log_fn(msg);
            }
        }
    }
}

/// Persists one setting with best-effort logging.
pub fn writeSetting(io: std.Io, allocator: std.mem.Allocator, key: []const u8, value: []const u8, logger: ?*const fn ([]const u8) void) void {
    writeSettingInternal(io, allocator, key, value, null, null, logger);
}

/// Persists an integer UI scale preference.
pub fn writeUiScale(io: std.Io, allocator: std.mem.Allocator, scale: u8, logger: ?*const fn ([]const u8) void) void {
    if (scale == 0) return;
    var value_buf: [3]u8 = undefined;
    const value = std.fmt.bufPrint(&value_buf, "{d}", .{scale}) catch unreachable;
    writeSettingInternal(io, allocator, "ui_scale", value, scale, null, logger);
}

/// Persists the selected theme name and colours in one settings write.
pub fn writeTheme(io: std.Io, allocator: std.mem.Allocator, name: []const u8, theme: platform.ThemeResult, logger: ?*const fn ([]const u8) void) void {
    writeSettingInternal(io, allocator, "theme", name, null, theme, logger);
}

fn writeSettingInternal(io: std.Io, allocator: std.mem.Allocator, key: []const u8, value: []const u8, raw_scale: ?u8, theme: ?platform.ThemeResult, logger: ?*const fn ([]const u8) void) void {
    if (comptime builtin.os.tag != .linux) return;
    const path = device.data_path ++ "/settings.toml";
    std.Io.Dir.createDirAbsolute(io, device.data_path, .default_dir) catch {};

    var content: []u8 = &.{};
    var n: usize = 0;
    read_blk: {
        const file_r = std.Io.Dir.openFileAbsolute(io, path, .{}) catch |err| {
            if (err == error.FileNotFound) break :read_blk;
            return;
        };
        defer file_r.close(io);

        content = allocator.alloc(u8, 4096) catch return;
        while (true) {
            const remaining = content.len - n;

            const amt = file_r.readPositionalAll(io, content[n..], n) catch return;
            n += amt;
            if (amt < remaining) break;
            content = allocator.realloc(content, content.len * 2) catch return;
        }
    }
    defer allocator.free(content);

    const out = allocator.alloc(u8, n + key.len + value.len + 128) catch return;
    defer allocator.free(out);
    const written = (if (theme) |snapshot|
        writeThemeBuf(allocator, content[0..n], value, snapshot, out)
    else if (raw_scale) |scale|
        writeUiScaleBuf(content[0..n], scale, out)
    else
        writeSettingBuf(content[0..n], key, value, out)) catch {
        if (logger) |log_fn| log_fn("settings.toml: write overflow — setting not persisted");
        return;
    };

    const file = std.Io.Dir.createFile(.cwd(), io, path, .{}) catch return;
    defer file.close(io);
    _ = file.writePositionalAll(io, out[0..written], 0) catch return;

    fsyncAndLog(file, io, logger);
}

/// Persists one section setting with logging.
pub fn writeSectionSetting(io: std.Io, allocator: std.mem.Allocator, section: []const u8, key: []const u8, value: []const u8, logger: ?*const fn ([]const u8) void) void {
    if (comptime builtin.os.tag != .linux) return;
    const path = device.data_path ++ "/settings.toml";
    std.Io.Dir.createDirAbsolute(io, device.data_path, .default_dir) catch {};

    var content: []u8 = &.{};
    var n: usize = 0;
    read_blk: {
        const file_r = std.Io.Dir.openFileAbsolute(io, path, .{}) catch |err| {
            if (err == error.FileNotFound) break :read_blk;
            return;
        };
        defer file_r.close(io);

        content = allocator.alloc(u8, 4096) catch return;
        while (true) {
            const remaining = content.len - n;

            const amt = file_r.readPositionalAll(io, content[n..], n) catch return;
            n += amt;
            if (amt < remaining) break;
            content = allocator.realloc(content, content.len * 2) catch return;
        }
    }
    defer allocator.free(content);

    const out = allocator.alloc(u8, n + section.len + key.len + value.len + 12) catch return;
    defer allocator.free(out);
    const written = writeSectionSettingBuf(content[0..n], section, key, value, out) catch {
        if (logger) |log_fn| log_fn("settings.toml: write overflow — setting not persisted");
        return;
    };

    const file = std.Io.Dir.createFile(.cwd(), io, path, .{}) catch return;
    defer file.close(io);
    _ = file.writePositionalAll(io, out[0..written], 0) catch return;

    fsyncAndLog(file, io, logger);
}

/// Reads an absolute file into allocator-owned storage, or returns null.
pub fn readFileAlloc(io: std.Io, allocator: std.mem.Allocator, path: []const u8) ?[]u8 {
    const file = std.Io.Dir.openFileAbsolute(io, path, .{}) catch return null;
    defer file.close(io);

    var content = allocator.alloc(u8, 4096) catch return null;
    var n: usize = 0;
    while (true) {
        const remaining = content.len - n;
        const amount = file.readPositionalAll(io, content[n..], n) catch {
            allocator.free(content);
            return null;
        };
        n += amount;
        if (amount < remaining) break;
        content = allocator.realloc(content, content.len * 2) catch {
            allocator.free(content);
            return null;
        };
    }
    return allocator.realloc(content, n) catch {
        allocator.free(content);
        return null;
    };
}

/// Duplicates a value, or returns null.
pub fn readSectionString(io: std.Io, allocator: std.mem.Allocator, path: []const u8, section: []const u8, key: []const u8) ?[]const u8 {
    const content = readFileAlloc(io, allocator, path) orelse return null;
    defer allocator.free(content);
    const value = platform.parseSectionString(content, section, key) orelse return null;
    return allocator.dupe(u8, value) catch null;
}

/// Reads a positive integer UI scale; device layout selection checks screen fit.
pub fn parseUiScale(content: []const u8) ?u8 {
    const value = platform.parseStringSetting(content, "ui_scale") orelse return null;
    const scale = std.fmt.parseInt(u8, value, 10) catch return null;
    return if (scale > 0) scale else null;
}

/// Reads the animation preference; absent or unrecognized values keep animations enabled.
pub fn parseAnimations(content: []const u8) bool {
    const value = platform.parseStringSetting(content, "animations") orelse return true;
    return !std.mem.eql(u8, value, "off");
}

const ModuleTestOwner = @This();

/// Exposes required internals only to regression test builds.
pub const TestAccess = if (@import("builtin").is_test) struct {
    /// Provides the original declaration for regression tests.
    pub const platform = ModuleTestOwner.platform;
} else struct {};

/// Reads the interface font identifier; absent or unknown choices default to Exo 2.
pub fn parseFont(content: []const u8) []const u8 {
    const value = platform.parseStringSetting(content, "font") orelse return "exo2";
    if (std.mem.eql(u8, value, "roboto")) return "roboto";
    return "exo2";
}
