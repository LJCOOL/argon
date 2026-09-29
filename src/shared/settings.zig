//! Persists launcher settings and section values.

const std = @import("std");
const builtin = @import("builtin");
const linux = std.os.linux;
const device = @import("device");
const platform = @import("platform");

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
    writeSettingInternal(io, allocator, key, value, null, logger);
}

/// Persists an integer UI scale preference.
pub fn writeUiScale(io: std.Io, allocator: std.mem.Allocator, scale: u8, logger: ?*const fn ([]const u8) void) void {
    if (scale == 0) return;
    var value_buf: [3]u8 = undefined;
    const value = std.fmt.bufPrint(&value_buf, "{d}", .{scale}) catch unreachable;
    writeSettingInternal(io, allocator, "ui_scale", value, scale, logger);
}

fn writeSettingInternal(io: std.Io, allocator: std.mem.Allocator, key: []const u8, value: []const u8, raw_scale: ?u8, logger: ?*const fn ([]const u8) void) void {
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

    const out = allocator.alloc(u8, n + key.len + value.len + 8) catch return;
    defer allocator.free(out);
    const written = (if (raw_scale) |scale|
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

/// Reads a positive integer UI scale from top-level settings content.
/// Screen fit is checked by ui_layout when a device selects the value.
pub fn parseUiScale(content: []const u8) ?u8 {
    const value = platform.parseStringSetting(content, "ui_scale") orelse return null;
    const scale = std.fmt.parseInt(u8, value, 10) catch return null;
    return if (scale > 0) scale else null;
}

const testing = @import("std").testing;

test "writeSettingBuf: add new key to empty content" {
    var buf: [2048]u8 = undefined;
    const written = try writeSettingBuf("", "scale_mode", "integer", &buf);
    const result = buf[0..written];
    try std.testing.expect(std.mem.indexOf(u8, result, "scale_mode = \"integer\"") != null);
}

test "writeSettingBuf: change existing key" {
    var buf: [2048]u8 = undefined;
    const written = try writeSettingBuf("scale_mode = \"fit\"\n", "scale_mode", "integer", &buf);
    const result = buf[0..written];
    try std.testing.expect(std.mem.indexOf(u8, result, "scale_mode = \"integer\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, result, "scale_mode = \"fit\"") == null);
}

test "writeSettingBuf: remove key by setting empty value" {
    var buf: [2048]u8 = undefined;
    const written = try writeSettingBuf("scale_mode = \"fit\"\n", "scale_mode", "", &buf);
    const result = buf[0..written];
    try std.testing.expect(std.mem.indexOf(u8, result, "scale_mode") == null);
}

test "writeSettingBuf: tmpDir roundtrip preserves all fields (D-01)" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const fixture = "name = \"GBA\"\nscale_mode = \"fit\"\n";
    try std.Io.Dir.writeFile(tmp.dir, std.testing.io, .{ .sub_path = "test.toml", .data = fixture });
    const content = try std.Io.Dir.readFileAlloc(tmp.dir, std.testing.io, "test.toml", std.testing.allocator, std.Io.Limit.limited(1024));
    defer std.testing.allocator.free(content);
    var buf: [2048]u8 = undefined;
    const written = try writeSettingBuf(content, "scale_mode", "integer", &buf);
    const result = buf[0..written];
    try std.testing.expect(std.mem.indexOf(u8, result, "name = \"GBA\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, result, "scale_mode = \"integer\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, result, "scale_mode = \"fit\"") == null);
}

test "writeSectionSettingBuf: add key to new section" {
    var buf: [4096]u8 = undefined;
    const written = try writeSectionSettingBuf("name = \"GBA\"\n", "GBA", "scale_mode", "integer", &buf);
    const result = buf[0..written];
    try std.testing.expect(std.mem.indexOf(u8, result, "[GBA]") != null);
    try std.testing.expect(std.mem.indexOf(u8, result, "scale_mode = \"integer\"") != null);
}

test "writeSectionSettingBuf: change key in existing section" {
    var buf: [4096]u8 = undefined;
    const written = try writeSectionSettingBuf("[GBA]\nscale_mode = \"fit\"\n", "GBA", "scale_mode", "integer", &buf);
    const result = buf[0..written];
    try std.testing.expect(std.mem.indexOf(u8, result, "scale_mode = \"integer\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, result, "scale_mode = \"fit\"") == null);
}

test "scanlines setting round trips beside existing display settings" {
    var buf: [512]u8 = undefined;
    const content = "[GBA]\nscale_mode = \"integer\"\noverlay_index = \"1\"\n";
    const written = try writeSectionSettingBuf(content, "GBA", "display_effect", "scanlines", &buf);
    const result = buf[0..written];
    try std.testing.expect(std.mem.indexOf(u8, result, "scale_mode = \"integer\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, result, "overlay_index = \"1\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, result, "display_effect = \"scanlines\"") != null);
}

test "writeSectionSettingBuf: remove key from section" {
    var buf: [4096]u8 = undefined;
    const written = try writeSectionSettingBuf("[GBA]\nscale_mode = \"fit\"\n", "GBA", "scale_mode", "", &buf);
    const result = buf[0..written];
    try std.testing.expect(std.mem.indexOf(u8, result, "[GBA]") != null);
    try std.testing.expect(std.mem.indexOf(u8, result, "scale_mode") == null);
}

test "writeSectionSettingBuf: preserves other sections" {
    var buf: [4096]u8 = undefined;
    const content = "[GBA]\nscale_mode = \"fit\"\n\n[SNES]\nscale_mode = \"integer\"\n";
    const written = try writeSectionSettingBuf(content, "GBA", "scale_mode", "integer", &buf);
    const result = buf[0..written];
    try std.testing.expect(std.mem.indexOf(u8, result, "[GBA]") != null);
    try std.testing.expect(std.mem.indexOf(u8, result, "[SNES]") != null);
    try std.testing.expect(std.mem.indexOf(u8, result, "scale_mode = \"integer\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, result, "scale_mode = \"fit\"") == null);
}

test "writeSectionSettingBuf: add key preserves empty section headers" {
    var buf: [4096]u8 = undefined;
    const written = try writeSectionSettingBuf("[GBA]\n[SNES]\n", "GBA", "scale_mode", "fit", &buf);
    const result = buf[0..written];
    try std.testing.expect(std.mem.indexOf(u8, result, "[GBA]") != null);
    try std.testing.expect(std.mem.indexOf(u8, result, "[SNES]") != null);
    try std.testing.expect(std.mem.indexOf(u8, result, "scale_mode = \"fit\"") != null);
}

test "writeSettingBuf: output overflow returns error.Overflow, never silent skip" {
    var buf: [16]u8 = undefined;
    try std.testing.expectError(error.Overflow, writeSettingBuf("", "some_key", "some_value", &buf));
}

test "writeSettingBuf: out_buf of exactly the right size succeeds" {
    var buf: [8]u8 = undefined;
    const written = try writeSettingBuf("", "k", "v", &buf);
    try std.testing.expectEqual(@as(usize, 8), written);
    try std.testing.expect(std.mem.indexOf(u8, buf[0..written], "k = \"v\"") != null);
}

test "writeSectionSettingBuf: overflow in target section returns error.Overflow" {
    var buf: [19]u8 = undefined;
    try std.testing.expectError(error.Overflow, writeSectionSettingBuf("[GBA]\nscale_mode = \"fit\"\n", "GBA", "other", "1", &buf));
}

test "PERS-02: >2KB content preserves every key and value (writeSectionSettingBuf round-trip)" {
    const allocator = std.testing.allocator;
    var content: std.ArrayList(u8) = .empty;
    defer content.deinit(allocator);

    var i: usize = 0;
    while (i < 12) : (i += 1) {
        const header = try std.fmt.allocPrint(allocator, "[sys{d}]\n", .{i});
        defer allocator.free(header);
        try content.appendSlice(allocator, header);
        var j: usize = 0;
        while (j < 16) : (j += 1) {
            if (j == 7 and i != 5) continue;
            const line = try std.fmt.allocPrint(allocator, "key_{d} = \"value_{d}\"\n", .{ j, j });
            defer allocator.free(line);
            try content.appendSlice(allocator, line);
        }
    }
    const fixture = content.items;
    try std.testing.expect(fixture.len > 2048);

    const out = try allocator.alloc(u8, fixture.len + 64);
    defer allocator.free(out);
    const written = try writeSectionSettingBuf(fixture, "sys5", "key_7", "changed", out);
    const result = out[0..written];

    try std.testing.expect(std.mem.indexOf(u8, result, "key_15 = \"value_15\"") != null);

    try std.testing.expect(std.mem.indexOf(u8, result, "key_7 = \"changed\"") != null);

    try std.testing.expect(std.mem.indexOf(u8, result, "key_7 = \"value_7\"") == null);
}

test "PERS-02 read: >2KB file reads a key past byte 2048 through readSectionString" {
    const allocator = std.testing.allocator;
    var content: std.ArrayList(u8) = .empty;
    defer content.deinit(allocator);

    var i: usize = 0;
    while (i < 12) : (i += 1) {
        const header = try std.fmt.allocPrint(allocator, "[sys{d}]\n", .{i});
        defer allocator.free(header);
        try content.appendSlice(allocator, header);
        var j: usize = 0;
        while (j < 16) : (j += 1) {
            if (j == 7 and i != 5) continue;
            const line = try std.fmt.allocPrint(allocator, "key_{d} = \"value_{d}\"\n", .{ j, j });
            defer allocator.free(line);
            try content.appendSlice(allocator, line);
        }
    }
    const fixture = content.items;
    try std.testing.expect(fixture.len > 2048);

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try std.Io.Dir.writeFile(tmp.dir, std.testing.io, .{ .sub_path = "settings.toml", .data = fixture });
    var abs_buf: [std.fs.max_path_bytes]u8 = undefined;
    const n = try tmp.dir.realPath(std.testing.io, &abs_buf);

    const abs_path = try std.fmt.allocPrint(allocator, "{s}/settings.toml", .{abs_buf[0..n]});
    defer allocator.free(abs_path);

    const far_value = readSectionString(std.testing.io, allocator, abs_path, "sys11", "key_15") orelse return error.TestUnexpectedResult;
    defer allocator.free(far_value);
    try std.testing.expect(std.mem.eql(u8, far_value, "value_15"));
}

test "STRS-04 round-trip: stretch survives write → read → parse" {
    const allocator = std.testing.allocator;

    var out_buf: [256]u8 = undefined;
    const written = try writeSectionSettingBuf("[GBA]\n", "GBA", "scale_mode", "stretch", &out_buf);
    const serialized = out_buf[0..written];

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try std.Io.Dir.writeFile(tmp.dir, std.testing.io, .{ .sub_path = "settings.toml", .data = serialized });
    var abs_buf: [std.fs.max_path_bytes]u8 = undefined;
    const n = try tmp.dir.realPath(std.testing.io, &abs_buf);

    const abs_path = try std.fmt.allocPrint(allocator, "{s}/settings.toml", .{abs_buf[0..n]});
    defer allocator.free(abs_path);

    const value = readSectionString(std.testing.io, allocator, abs_path, "GBA", "scale_mode") orelse return error.TestUnexpectedResult;
    defer allocator.free(value);
    try std.testing.expect(std.mem.eql(u8, value, "stretch"));

    const osd = @import("osd");
    try std.testing.expect(osd.scaleModeFromString(value) == .stretch);
}

test "writeSettingBuf: empty content creates content from scratch (single top-level key)" {
    var buf: [64]u8 = undefined;
    const written = try writeSettingBuf("", "show_art", "false", &buf);
    const result = buf[0..written];
    try std.testing.expect(std.mem.indexOf(u8, result, "show_art = \"false\"") != null);
}

test "writeSettingBuf: inserts new top-level key before sections" {
    var buf: [256]u8 = undefined;
    const content = "theme = \"Argon Dark\"\n\n[GBA]\nscale_mode = \"fit\"\n";
    const written = try writeSettingBuf(content, "button_layout", "playstation", &buf);
    const result = buf[0..written];
    const key_pos = std.mem.indexOf(u8, result, "button_layout = \"playstation\"") orelse return error.TestUnexpectedResult;
    const section_pos = std.mem.indexOf(u8, result, "[GBA]") orelse return error.TestUnexpectedResult;
    try std.testing.expect(key_pos < section_pos);
}

test "writeSettingBuf: preserves section keys when adding a global key" {
    var buf: [256]u8 = undefined;
    const content = "[GBA]\nshow_art = \"false\"\n";
    const written = try writeSettingBuf(content, "show_art", "true", &buf);
    const result = buf[0..written];
    const global_pos = std.mem.indexOf(u8, result, "show_art = \"true\"") orelse return error.TestUnexpectedResult;
    const section_pos = std.mem.indexOf(u8, result, "[GBA]") orelse return error.TestUnexpectedResult;
    try std.testing.expect(global_pos < section_pos);
    try std.testing.expect(std.mem.indexOf(u8, result, "show_art = \"false\"") != null);
}

test "readFileAlloc: reads settings beyond the legacy boot buffer size" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    var fixture: std.ArrayList(u8) = .empty;
    defer fixture.deinit(std.testing.allocator);
    try fixture.appendNTimes(std.testing.allocator, '#', 600);
    try fixture.append(std.testing.allocator, '\n');
    try fixture.appendSlice(std.testing.allocator, "button_layout = \"playstation\"\n");
    try std.Io.Dir.writeFile(tmp.dir, std.testing.io, .{ .sub_path = "settings.toml", .data = fixture.items });

    var path_buf: [std.fs.max_path_bytes]u8 = undefined;
    const path_len = try tmp.dir.realPath(std.testing.io, &path_buf);
    const path = try std.fmt.allocPrint(std.testing.allocator, "{s}/settings.toml", .{path_buf[0..path_len]});
    defer std.testing.allocator.free(path);

    const content = readFileAlloc(std.testing.io, std.testing.allocator, path) orelse return error.TestUnexpectedResult;
    defer std.testing.allocator.free(content);
    try std.testing.expect(content.len > 512);
    try std.testing.expectEqualStrings("playstation", platform.parseStringSetting(content, "button_layout").?);
}

test "read optional UI scale as a positive integer" {
    try testing.expectEqual(@as(?u8, 3), parseUiScale("ui_scale = 3\n"));
    try testing.expectEqual(@as(?u8, 2), parseUiScale("ui_scale = \"2\"\n"));
    try testing.expectEqual(@as(?u8, null), parseUiScale("theme = \"dark\"\n"));
    try testing.expectEqual(@as(?u8, null), parseUiScale("ui_scale = 0\n"));
    try testing.expectEqual(@as(?u8, null), parseUiScale("ui_scale = 256\n"));
    try testing.expectEqual(@as(?u8, null), parseUiScale("ui_scale = abc\n"));
}

test "UI scale setting persists as a parseable integer preference" {
    var buf: [256]u8 = undefined;
    const written = try writeUiScaleBuf("theme = \"dark\"\n", 3, &buf);
    try testing.expect(std.mem.indexOf(u8, buf[0..written], "ui_scale = 3\n") != null);
    try testing.expect(std.mem.indexOf(u8, buf[0..written], "ui_scale = \"3\"") == null);
    try testing.expectEqual(@as(?u8, 3), parseUiScale(buf[0..written]));
    try testing.expect(std.mem.indexOf(u8, buf[0..written], "theme = \"dark\"") != null);
    const replaced = try writeUiScaleBuf("ui_scale = \"2\"\n[GB]\nscale_mode = \"integer\"\n", 3, &buf);
    try testing.expectEqualStrings("ui_scale = 3\n[GB]\nscale_mode = \"integer\"\n", buf[0..replaced]);
    try testing.expectError(error.InvalidScale, writeUiScaleBuf("", 0, &buf));
}
