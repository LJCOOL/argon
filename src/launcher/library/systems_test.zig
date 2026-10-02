//! Exercises systems behavior and regression cases.

const subject = @import("systems.zig");
const freeSystems = subject.freeSystems;
const scanSystems = subject.scanSystems;
const std = @import("std");

test "scanSystems: discovers .system folders only, sorted by tag" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    try std.Io.Dir.createDirPath(tmp.dir, std.testing.io, "SNES.system");
    try std.Io.Dir.writeFile(tmp.dir, std.testing.io, .{
        .sub_path = "SNES.system/system.toml",
        .data = "name = \"SNES\"\ncore = \"snes9x2005_plus\"\nextensions = [\".sfc\"]\ntouch_controls = true\n",
    });
    try std.Io.Dir.createDirPath(tmp.dir, std.testing.io, "GB.system");
    try std.Io.Dir.writeFile(tmp.dir, std.testing.io, .{
        .sub_path = "GB.system/system.toml",
        .data = "name = \"Game Boy\"\ntags = [\"GBC\", \"POCKET\"]\ncore = \"gambatte\"\nextensions = [\".gb\"]\n",
    });
    try std.Io.Dir.createDirPath(tmp.dir, std.testing.io, "NES.clam");
    try std.Io.Dir.createDirPath(tmp.dir, std.testing.io, "not_a_package.txt");
    try std.Io.Dir.createDirPath(tmp.dir, std.testing.io, ".hidden.system");

    var abs_buf: [std.fs.max_path_bytes]u8 = undefined;
    const n = try tmp.dir.realPath(std.testing.io, &abs_buf);

    const systems = try scanSystems(std.testing.allocator, std.testing.io, abs_buf[0..n]);
    defer freeSystems(std.testing.allocator, systems);

    try std.testing.expectEqual(@as(usize, 2), systems.len);
    try std.testing.expectEqualStrings("GB", systems[0].tag);
    try std.testing.expectEqual(@as(usize, 2), systems[0].tags.len);
    try std.testing.expectEqualStrings("GBC", systems[0].tags[0]);
    try std.testing.expect(!systems[0].touch_controls);
    try std.testing.expectEqualStrings("SNES", systems[1].tag);
    try std.testing.expect(systems[1].touch_controls);
}
