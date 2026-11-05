//! Verifies updater version and payload path contracts.

const std = @import("std");
const Version = @import("version.zig").Version;
const paths = @import("paths.zig");

test "version parser accepts three numeric components" {
    try std.testing.expectEqual(Version{ .major = 1, .minor = 24, .patch = 3 }, try Version.parse("1.24.3"));
}

test "version parser rejects malformed versions" {
    for ([_][]const u8{ "1.2", "+1.2.3", "1.2.3.4", "1.0.0B", "1.0.0b1", "1.0.0B1x", "1.0.0-beta", "1.0.0-beta.", "1.0.0-alpha.1", "1.0.0-beta.1x", "1.0.0-beta1", "1.0-beta.1", "1.0.0B1-beta.1" }) |value| {
        try std.testing.expectError(error.InvalidVersion, Version.parse(value));
    }
}

test "beta versions sort before their final release" {
    const beta_one = try Version.parse("1.0.0-beta.1");
    const beta_thirteen = try Version.parse("1.0.0B13");
    const release = try Version.parse("1.0.0");
    try std.testing.expectEqual(std.math.Order.lt, beta_one.compare(beta_thirteen));
    try std.testing.expectEqual(std.math.Order.lt, beta_thirteen.compare(release));
}

test "version comparison uses numeric components" {
    const old = try Version.parse("1.9.9");
    const newer = try Version.parse("1.10.0");
    try std.testing.expectEqual(std.math.Order.lt, old.compare(newer));
}

test "release path uses the Flip profile tree" {
    var buf: [128]u8 = undefined;
    try std.testing.expectEqualStrings(".argon/releases/1.2.3", try paths.releasePath(&buf, try Version.parse("1.2.3")));
    try std.testing.expectEqualStrings("armv7-neon-gnueabihf-glibc217", paths.flip_profile_id);
}

test "payload allowlist accepts release files and bootstrap entrypoints" {
    for ([_][]const u8{
        "common/systems/GB.system/system.toml",
        "profiles/armv7-neon-gnueabihf-glibc217/argon",
        "profiles/arm64-linux/cores/example_libretro.so",
        "devices.toml",
        ".tmp_update/updater",
        ".tmp_update/bootstrap/armv7-neon-gnueabihf-glibc217/argon-update",
    }) |path| try std.testing.expect(paths.isAllowedPayloadPath(path));
}

test "payload allowlist rejects traversal and user data" {
    for ([_][]const u8{
        "Roms/Game.gb", "Saves/game.sav", ".updates/active-version", ".bin/argon",
        "common/../Roms/game", "common//theme", ".argon/releases/../../Roms/game",
        ".argon/releases/1.2.3/common/theme", "profiles/../common/theme", "profiles//argon",
        ".tmp_update/updater/extra", ".tmp_update/bootstrap/../argon-update",
        "/.argon/releases/1.2.3/devices.toml",
    }) |path| try std.testing.expect(!paths.isAllowedPayloadPath(path));
}

test "semver beta versions format canonically and legacy betas keep their spelling" {
    var buf: [64]u8 = undefined;
    try std.testing.expectEqualStrings(".argon/releases/1.0.0-beta.5", try paths.releasePath(&buf, try Version.parse("1.0.0-beta.5")));
    try std.testing.expectEqualStrings(".argon/releases/1.0.0B5", try paths.releasePath(&buf, try Version.parse("1.0.0B5")));
    try std.testing.expectEqual(std.math.Order.eq, (try Version.parse("1.0.0B5")).compare(try Version.parse("1.0.0-beta.5")));
}
