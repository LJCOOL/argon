//! Verifies shared log open modes and write behavior.
const std = @import("std");
const log = @import("log");

fn pathZ(buf: []u8, tmp: *std.testing.TmpDir) ![:0]u8 {
    var real_buf: [std.fs.max_path_bytes]u8 = undefined;
    const len = try tmp.dir.realPath(std.testing.io, &real_buf);
    return std.fmt.bufPrintZ(buf, "{s}/logs/argon.log", .{real_buf[0..len]});
}

fn readLog(tmp: *std.testing.TmpDir, buf: []u8) ![]u8 {
    const data = try tmp.dir.readFile(std.testing.io, "logs/argon.log", buf);
    return @constCast(data);
}

test "truncate then append keeps both lines in order" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var pbuf: [std.fs.max_path_bytes + 32]u8 = undefined;
    const path = try pathZ(&pbuf, &tmp);

    log.open(path.ptr, .truncate);
    log.info("a");
    log.close();
    log.open(path.ptr, .append);
    log.warn("b");
    log.close();

    var buf: [256]u8 = undefined;
    try std.testing.expectEqualStrings("[INFO] a\n[WARN] b\n", try readLog(&tmp, &buf));
}

test "truncate clears previous content" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var pbuf: [std.fs.max_path_bytes + 32]u8 = undefined;
    const path = try pathZ(&pbuf, &tmp);

    log.open(path.ptr, .truncate);
    log.info("old");
    log.close();
    log.open(path.ptr, .truncate);
    log.err("new");
    log.close();

    var buf: [256]u8 = undefined;
    try std.testing.expectEqualStrings("[ERROR] new\n", try readLog(&tmp, &buf));
}

test "second open while open is ignored" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var pbuf: [std.fs.max_path_bytes + 32]u8 = undefined;
    const path = try pathZ(&pbuf, &tmp);

    log.open(path.ptr, .truncate);
    log.info("a");
    log.open(path.ptr, .truncate);
    log.info("b");
    log.close();

    var buf: [256]u8 = undefined;
    try std.testing.expectEqualStrings("[INFO] a\n[INFO] b\n", try readLog(&tmp, &buf));
}

test "write before open is a no-op" {
    log.close();
    log.info("ignored");
    log.write("INFO", "ignored");
}

test "rotate keeps the previous log beside the new one" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var pbuf: [std.fs.max_path_bytes + 32]u8 = undefined;
    const path = try pathZ(&pbuf, &tmp);

    log.open(path.ptr, .truncate);
    log.info("old");
    log.close();
    log.open(path.ptr, .rotate);
    log.info("new");
    log.close();

    var buf: [256]u8 = undefined;
    try std.testing.expectEqualStrings("[INFO] new\n", try readLog(&tmp, &buf));
    const prev = try tmp.dir.readFile(std.testing.io, "logs/argon.log.prev", &buf);
    try std.testing.expectEqualStrings("[INFO] old\n", prev);
}

test "appendLine keeps every line across calls, independent of the open log, and writes long lines whole" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var pbuf: [std.fs.max_path_bytes + 32]u8 = undefined;
    const path = try pathZ(&pbuf, &tmp);

    const long = "x" ** 700;
    try std.testing.expect(log.appendLine(path.ptr, "first"));
    try std.testing.expect(log.appendLine(path.ptr, long));

    var buf: [1024]u8 = undefined;
    try std.testing.expectEqualStrings("first\n" ++ long ++ "\n", try readLog(&tmp, &buf));
}
