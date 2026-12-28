const std = @import("std");
const linux = std.os.linux;
const level_store = @import("level_store.zig");

/// Stands in for the Linux file calls: records one open file and scripts errors.
const Fake = struct {
    const Options = struct { open_error: linux.E = .SUCCESS, read_error: linux.E = .SUCCESS, content: []const u8 = "" };
    var options: Options = .{};
    var last_path: []const u8 = "";
    var last_flags: linux.O = .{};
    var last_mode: linux.mode_t = 0;
    var buffer: [64]u8 = undefined;
    var written_len: usize = 0;
    var closes: u32 = 0;

    fn reset(new: Options) void {
        options = new;
        last_path = "";
        written_len = 0;
        closes = 0;
    }

    fn failure(code: linux.E) usize {
        return @bitCast(-@as(isize, @intFromEnum(code)));
    }

    fn written() []const u8 {
        return buffer[0..written_len];
    }

    pub fn open(path: [*:0]const u8, flags: linux.O, mode: linux.mode_t) usize {
        last_path = std.mem.span(path);
        last_flags = flags;
        last_mode = mode;
        return if (options.open_error == .SUCCESS) 3 else failure(options.open_error);
    }

    pub fn read(_: i32, buf: [*]u8, count: usize) usize {
        if (options.read_error != .SUCCESS) return failure(options.read_error);
        const n = @min(count, options.content.len);
        @memcpy(buf[0..n], options.content[0..n]);
        return n;
    }

    pub fn write(_: i32, buf: [*]const u8, count: usize) usize {
        @memcpy(buffer[written_len..][0..count], buf[0..count]);
        written_len += count;
        return count;
    }

    pub fn close(_: i32) usize {
        closes += 1;
        return 0;
    }
};

const Store = level_store.LevelStore(Fake, .{ .tmpfs = "/tmp/level", .persist = "/card/level" });

test "a missing saved level is not an IO error" {
    Fake.reset(.{ .open_error = .NOENT });
    var buf: [8]u8 = undefined;
    try std.testing.expectError(error.FileNotFound, Store.readPersist(&buf));
}

test "any other open failure is an IO error" {
    Fake.reset(.{ .open_error = .ACCES });
    var buf: [8]u8 = undefined;
    try std.testing.expectError(error.IO, Store.readPersist(&buf));
    try std.testing.expectError(error.IO, Store.writePersist("5"));
    try std.testing.expectError(error.IO, Store.writeTmpfs(5));
}

test "a saved level is read back from the card" {
    Fake.reset(.{ .content = "60" });
    var buf: [8]u8 = undefined;
    const n = try Store.readPersist(&buf);
    try std.testing.expectEqualStrings("60", buf[0..n]);
    try std.testing.expectEqualStrings("/card/level", Fake.last_path);
    try std.testing.expectEqual(@as(u32, 1), Fake.closes);
}

test "a failed read counts as an empty file and closes it" {
    Fake.reset(.{ .read_error = .IO });
    var buf: [8]u8 = undefined;
    try std.testing.expectEqual(@as(usize, 0), try Store.readPersist(&buf));
    try std.testing.expectEqual(@as(u32, 1), Fake.closes);
}

test "levels are written as a decimal line, saved bytes unchanged" {
    Fake.reset(.{});
    try Store.writeTmpfs(70);
    try std.testing.expectEqualStrings("/tmp/level", Fake.last_path);
    try std.testing.expectEqualStrings("70\n", Fake.written());
    try std.testing.expect(Fake.last_flags.CREAT and Fake.last_flags.TRUNC and Fake.last_flags.CLOEXEC);
    try std.testing.expect(Fake.last_flags.ACCMODE == .WRONLY);
    try std.testing.expectEqual(@as(linux.mode_t, 0o644), Fake.last_mode);
    Fake.reset(.{});
    try Store.writePersist("7");
    try std.testing.expectEqualStrings("/card/level", Fake.last_path);
    try std.testing.expectEqualStrings("7", Fake.written());
    try std.testing.expectEqual(@as(u32, 1), Fake.closes);
}
