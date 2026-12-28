//! Exercises crash report mapping lookup and formatting.

const std = @import("std");
const subject = @import("crash_report.zig");

const maps =
    \\55a0000000-55a0100000 r-xp 00000000 b3:01 1234 /tmp/argon-runtime.x/argon
    \\7f91600000-7f91700000 rwxp 00000000 00:00 0
    \\7f92000000-7f92040000 r-xp 00010000 b3:01 99 /tmp/argon-runtime.x/cores/gpsp_libretro.so
    \\7f92040000-7f92041000 ---p 00000000 00:00 0
    \\7ffff00000-7ffff21000 rw-p 00000000 00:00 0 [stack]
;

test "findMapping returns the line holding the address" {
    const m = subject.findMapping(maps, 0x7f92001234).?;
    try std.testing.expectEqual(@as(usize, 0x7f92000000), m.start);
    try std.testing.expectEqual(@as(usize, 0x7f92040000), m.end);
    try std.testing.expectEqualStrings("r-xp", m.perms);
    try std.testing.expectEqual(@as(usize, 0x10000), m.offset);
    try std.testing.expectEqualStrings("/tmp/argon-runtime.x/cores/gpsp_libretro.so", m.path);
}

test "findMapping treats the end address as outside the mapping" {
    const m = subject.findMapping(maps, 0x7f92040000).?;
    try std.testing.expectEqualStrings("---p", m.perms);
}

test "findMapping reports an anonymous mapping with an empty path" {
    const m = subject.findMapping(maps, 0x7f91659d28).?;
    try std.testing.expectEqualStrings("rwxp", m.perms);
    try std.testing.expectEqualStrings("", m.path);
}

test "findMapping returns null for an unmapped address" {
    try std.testing.expect(subject.findMapping(maps, 0x1000) == null);
    try std.testing.expect(subject.findMapping(maps, 0x7f91800000) == null);
}

test "findMapping ignores a truncated final line" {
    try std.testing.expect(subject.findMapping("7f91600000-7f9170", 0x7f91600010) == null);
}

test "writeLocation names the file and its file offset" {
    var buf: [256]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buf);
    try subject.writeLocation(&w, "pc", 0x7f92001234, maps);
    try std.testing.expectEqualStrings(
        "crash: pc=0x7f92001234 in 7f92000000-7f92040000 r-xp /tmp/argon-runtime.x/cores/gpsp_libretro.so+0x11234\n",
        w.buffered(),
    );
}

test "writeLocation labels anonymous memory" {
    var buf: [256]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buf);
    try subject.writeLocation(&w, "pc", 0x7f91659d28, maps);
    try std.testing.expectEqualStrings(
        "crash: pc=0x7f91659d28 in 7f91600000-7f91700000 rwxp [anon]+0x59d28\n",
        w.buffered(),
    );
}

test "writeLocation reports an unmapped address" {
    var buf: [256]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buf);
    try subject.writeLocation(&w, "lr", 0x1000, maps);
    try std.testing.expectEqualStrings("crash: lr=0x1000 not mapped\n", w.buffered());
}

test "wordWindow spans four words either side of the address" {
    const m = subject.findMapping(maps, 0x7f91659d28).?;
    const win = subject.wordWindow(m, 0x7f91659d28).?;
    try std.testing.expectEqual(@as(usize, 0x7f91659d18), win.first);
    try std.testing.expectEqual(@as(usize, 9), win.count);
}

test "wordWindow clips to the mapping bounds" {
    const m = subject.findMapping(maps, 0x7f91600004).?;
    const win = subject.wordWindow(m, 0x7f91600004).?;
    try std.testing.expectEqual(@as(usize, 0x7f91600000), win.first);
    try std.testing.expectEqual(@as(usize, 6), win.count);

    const end = subject.wordWindow(m, 0x7f916ffffc).?;
    try std.testing.expectEqual(@as(usize, 0x7f916fffec), end.first);
    try std.testing.expectEqual(@as(usize, 5), end.count);
}

test "wordWindow aligns a misaligned address down" {
    const m = subject.findMapping(maps, 0x7f91659d2a).?;
    const win = subject.wordWindow(m, 0x7f91659d2a).?;
    try std.testing.expectEqual(@as(usize, 0x7f91659d18), win.first);
}

test "wordWindow refuses unreadable memory" {
    const m = subject.findMapping(maps, 0x7f92040010).?;
    try std.testing.expect(subject.wordWindow(m, 0x7f92040010) == null);
}

test "writeWords brackets the word at the address" {
    var buf: [256]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buf);
    const words = [_]u32{ 0xd503201f, 0x00000000, 0x14000000 };
    try subject.writeWords(&w, 0x7f91659d24, &words, 0x7f91659d28);
    try std.testing.expectEqualStrings(
        "crash: code@0x7f91659d24: d503201f [00000000] 14000000\n",
        w.buffered(),
    );
}
