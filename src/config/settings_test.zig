//! Exercises settings behavior and regression cases.

const subject = @import("settings.zig");
const parseUiScale = subject.parseUiScale;
const platform = subject.TestAccess.platform;
const readFileAlloc = subject.readFileAlloc;
const readSectionString = subject.readSectionString;
const std = @import("std");
const writeSectionSettingBuf = subject.writeSectionSettingBuf;
const writeSettingBuf = subject.writeSettingBuf;
const writeUiScaleBuf = subject.writeUiScaleBuf;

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

test "animations preference defaults on and roundtrips off without changing other settings" {
    try testing.expect(subject.parseAnimations(""));
    try testing.expect(subject.parseAnimations("animations = \"invalid\""));
    var buf: [1024]u8 = undefined;
    const n = try writeSettingBuf("button_layout = \"nintendo\"\n[GB]\nscale_mode = \"fit\"\n", "animations", "off", &buf);
    try testing.expect(!subject.parseAnimations(buf[0..n]));
    try testing.expect(std.mem.indexOf(u8, buf[0..n], "button_layout = \"nintendo\"") != null);
    try testing.expect(std.mem.indexOf(u8, buf[0..n], "scale_mode = \"fit\"") != null);
    var enabled_buf: [1024]u8 = undefined;
    const m = try writeSettingBuf(buf[0..n], "animations", "on", &enabled_buf);
    try testing.expect(subject.parseAnimations(enabled_buf[0..m]));
}

test "settings rewrite removes obsolete theme colours and preserves unrelated sections" {
    var buf: [2048]u8 = undefined;
    const content = "theme = \"Old\"\ntheme_background = \"#FFFFFFFF\"\ntheme_foreground = \"#FFFFFFFF\"\ntheme_accent = \"#FFFFFFFF\"\nui_scale = 2\n[GBA]\ntheme_background = \"section value\"\n";
    const n = try writeSettingBuf(content, "theme", "New", &buf);
    const result = buf[0..n];
    try testing.expectEqualStrings("New", platform.parseStringSetting(result, "theme").?);
    try testing.expect(platform.parseStringSetting(result, "theme_background") == null);
    try testing.expect(platform.parseStringSetting(result, "theme_foreground") == null);
    try testing.expect(platform.parseStringSetting(result, "theme_accent") == null);
    try testing.expectEqual(@as(?u8, 2), parseUiScale(result));
    try testing.expect(std.mem.indexOf(u8, result, "[GBA]\ntheme_background = \"section value\"\n") != null);
}

test "font preference preserves known choices and defaults unknown values" {
    try testing.expectEqualStrings("exo2", subject.parseFont(""));
    try testing.expectEqualStrings("roboto", subject.parseFont("font = \"roboto\""));
    try testing.expectEqualStrings("exo2", subject.parseFont("font = \"unknown\""));
}

test "font setting round trips without changing other preferences" {
    var buf: [512]u8 = undefined;
    const n = try writeSettingBuf("animations = \"off\"\n[GB]\nscale_mode = \"fit\"\n", "font", "roboto", &buf);
    try testing.expectEqualStrings("roboto", subject.parseFont(buf[0..n]));
    try testing.expect(!subject.parseAnimations(buf[0..n]));
    try testing.expect(std.mem.indexOf(u8, buf[0..n], "scale_mode = \"fit\"") != null);
}

test "Roboto preference round trips" {
    var buf: [256]u8 = undefined;
    const n = try writeSettingBuf("", "font", "roboto", &buf);
    try testing.expectEqualStrings("roboto", subject.parseFont(buf[0..n]));
}

test "Iosevka preference round trips" {
    var buf: [256]u8 = undefined;
    const n = try writeSettingBuf("", "font", "iosevka", &buf);
    try testing.expectEqualStrings("iosevka", subject.parseFont(buf[0..n]));
}

test "parseLights defaults on and reads off" {
    try testing.expect(subject.parseLights(""));
    try testing.expect(!subject.parseLights("lights = \"off\"\n"));
    try testing.expect(subject.parseLights("lights = \"on\"\n"));
}
