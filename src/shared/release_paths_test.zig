const std = @import("std");
const paths = @import("release_paths.zig");

test "release paths keep shared files and profile cores separate" {
    const roots = paths.Roots{ .common = "/card/.argon/releases/1.2.3/common", .profile = "/card/.argon/releases/1.2.3/profiles/armv7-neon-gnueabihf-glibc217" };
    var buf: [256]u8 = undefined;
    try std.testing.expectEqualStrings("/card/.argon/releases/1.2.3/common/systems", try roots.systemsDir(&buf));
    try std.testing.expectEqualStrings("/card/.argon/releases/1.2.3/common/system/themes.toml", try roots.themeFile(&buf));
    try std.testing.expectEqualStrings("/card/.argon/releases/1.2.3/common/systems/GBA.system/overlay.png", try roots.overlayFile(&buf, "GBA", "overlay.png"));
    try std.testing.expectEqualStrings("/card/.argon/releases/1.2.3/common/systems/GBA.system/bezels/3x2.png", try roots.overlayFile(&buf, "GBA", "bezels/3x2.png"));
    try std.testing.expectEqualStrings("/card/.argon/releases/1.2.3/profiles/armv7-neon-gnueabihf-glibc217/cores/mgba_libretro.so", try roots.coreFile(&buf, "mgba"));
    try std.testing.expectError(error.InvalidPathComponent, roots.coreFile(&buf, "../mgba"));
    try std.testing.expectError(error.InvalidPathComponent, roots.overlayFile(&buf, "GBA", "../escape.png"));
}

test "missing core is rejected before launch" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var path_buf: [std.fs.max_path_bytes]u8 = undefined;
    const root_len = try tmp.dir.realPath(std.testing.io, &path_buf);
    const missing = try std.fmt.allocPrint(std.testing.allocator, "{s}/cores/missing_libretro.so", .{path_buf[0..root_len]});
    defer std.testing.allocator.free(missing);
    try std.testing.expect(!paths.coreAvailable(std.testing.io, missing));
}

test "profileName returns profile root basename" {
    const roots = paths.Roots{ .common = "/r/common", .profile = "/r/profiles/armv7-neon-gnueabihf-glibc217" };
    try std.testing.expectEqualStrings("armv7-neon-gnueabihf-glibc217", roots.profileName());
}

test "userCoreFile builds per-profile path and rejects traversal" {
    var buf: [256]u8 = undefined;
    try std.testing.expectEqualStrings(
        "/mnt/SDCARD/Systems/GBA.system/cores/armv7-neon-gnueabihf-glibc217/gpsp_libretro.so",
        try paths.userCoreFile(&buf, "/mnt/SDCARD/Systems/GBA.system", "armv7-neon-gnueabihf-glibc217", "gpsp"),
    );
    try std.testing.expectError(error.InvalidPathComponent, paths.userCoreFile(&buf, "/s/X.system", "p", "../x"));
}

test "systemFile joins relative bezel paths and rejects absolute" {
    var buf: [256]u8 = undefined;
    try std.testing.expectEqualStrings("/s/GBA.system/bezels/752x560/3x2.png", try paths.systemFile(&buf, "/s/GBA.system", "bezels/752x560/3x2.png"));
    try std.testing.expectError(error.InvalidPathComponent, paths.systemFile(&buf, "/s/GBA.system", "/etc/passwd"));
}
