//! Exercises pending launch behavior and regression cases.

const subject = @import("pending_launch.zig");
const LaunchRequest = subject.TestAccess.LaunchRequest;
const PendingLaunch = subject.PendingLaunch;
const argon_mod = subject.TestAccess.argon_mod;
const ctx_mod = subject.TestAccess.ctx_mod;
const std = @import("std");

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

test "PendingLaunch retains ZIP identity for explicit launches and autosave resume" {
    const systems = [_]argon_mod.System{testSystem()};
    const requests = [_]LaunchRequest{
        .{ .explicit = .{ .system = &systems[0], .rom_path = "/roms/Outer.zip", .autoload = false } },
        .{ .autosave = .{ .system_tag = "gb", .rom_path = "/roms/Outer.zip" } },
    };
    for (requests) |request| {
        const pending = PendingLaunch.fromRequest(std.testing.allocator, std.testing.io, &systems, request) orelse return error.TestUnexpectedResult;
        try std.testing.expectEqualStrings("GB", pending.identity().system_tag);
        try std.testing.expectEqualStrings("/roms/Outer.zip", pending.identity().rom_path);
        try std.testing.expectEqualStrings("/roms/Outer.zip", pending.romPath());
    }
}

test "PendingLaunch preserves explicit launch metadata" {
    const system = testSystem();
    const systems = [_]argon_mod.System{system};
    const request: ctx_mod.Intent = .{ .launch = .{ .explicit = .{
        .system = &systems[0],
        .rom_path = "/roms/Metroid.gb",
        .autoload = false,
        .capture_restore = true,
    } } };

    const pending = PendingLaunch.fromRequest(std.testing.allocator, std.testing.io, &systems, request.launch) orelse return error.TestUnexpectedResult;

    try std.testing.expectEqual(PendingLaunch.Source.explicit, pending.source);
    try std.testing.expect(pending.system == &systems[0]);
    try std.testing.expectEqualStrings("/roms/Metroid.gb", pending.romPath());
    try std.testing.expect(!pending.autoload);
    try std.testing.expect(pending.capture_restore);
}

test "PendingLaunch stores the canonical bundle playlist path" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    try std.Io.Dir.createDirPath(tmp.dir, std.testing.io, "Disc Collection");
    try std.Io.Dir.writeFile(tmp.dir, std.testing.io, .{
        .sub_path = "Disc Collection/disc-one.chd",
        .data = "disc",
    });
    try std.Io.Dir.writeFile(tmp.dir, std.testing.io, .{
        .sub_path = "Disc Collection/Disc Collection.m3u",
        .data = "disc-one.chd\n",
    });

    var root_buf: [std.fs.max_path_bytes]u8 = undefined;
    const root_len = try tmp.dir.realPath(std.testing.io, &root_buf);
    var bundle_buf: [std.fs.max_path_bytes]u8 = undefined;
    const bundle_path = try std.fmt.bufPrint(&bundle_buf, "{s}/Disc Collection", .{root_buf[0..root_len]});
    var extensions = [_][]u8{@constCast(".chd")};
    var system = testSystem();
    system.extensions = extensions[0..];
    const systems = [_]argon_mod.System{system};
    const request: LaunchRequest = .{ .explicit = .{
        .system = &systems[0],
        .rom_path = bundle_path,
        .autoload = true,
    } };

    const pending = PendingLaunch.fromRequest(std.testing.allocator, std.testing.io, &systems, request) orelse return error.TestUnexpectedResult;

    try std.testing.expectEqualStrings("Disc Collection.m3u", std.fs.path.basename(pending.romPath()));
    try std.testing.expect(std.mem.endsWith(u8, pending.romPath(), "/Disc Collection.m3u"));
    try std.testing.expectEqualStrings(pending.romPath(), pending.identity().rom_path);
}

test "PendingLaunch copies autosave identities into fixed storage" {
    const system = testSystem();
    const systems = [_]argon_mod.System{system};
    var tag_buf = [_]u8{ 'g', 'b' };
    var rom_buf = [_]u8{ '/', 'r', 'o', 'm', 's', '/', 'M', 'e', 't', 'r', 'o', 'i', 'd', '.', 'g', 'b' };
    const request: LaunchRequest = .{ .autosave = .{
        .system_tag = tag_buf[0..],
        .rom_path = rom_buf[0..],
    } };

    var pending = PendingLaunch.fromRequest(std.testing.allocator, std.testing.io, &systems, request) orelse return error.TestUnexpectedResult;
    @memset(&tag_buf, 'x');
    @memset(&rom_buf, 'x');

    try std.testing.expectEqual(PendingLaunch.Source.autosave, pending.source);
    try std.testing.expect(pending.system == &systems[0]);
    try std.testing.expectEqualStrings("GB", pending.identity().system_tag);
    try std.testing.expectEqualStrings("/roms/Metroid.gb", pending.identity().rom_path);
    try std.testing.expectEqualStrings("/roms/Metroid.gb", pending.romPath());
}

test "PendingLaunch rejects unknown autosave systems and overlong paths" {
    const system = testSystem();
    const systems = [_]argon_mod.System{system};
    const unknown: LaunchRequest = .{ .autosave = .{
        .system_tag = "UNKNOWN",
        .rom_path = "/roms/Metroid.gb",
    } };
    try std.testing.expect(PendingLaunch.fromRequest(std.testing.allocator, std.testing.io, &systems, unknown) == null);

    var overlong = std.mem.zeroes([std.fs.max_path_bytes + 1]u8);
    overlong[0] = '/';
    const too_long: LaunchRequest = .{ .explicit = .{
        .system = &systems[0],
        .rom_path = overlong[0..],
        .autoload = true,
    } };
    try std.testing.expect(PendingLaunch.fromRequest(std.testing.allocator, std.testing.io, &systems, too_long) == null);
}
