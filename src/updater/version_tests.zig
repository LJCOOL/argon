//! Verifies updater version and payload path contracts.

const std = @import("std");
const Version = @import("version.zig").Version;
const paths = @import("paths.zig");

test "version parser accepts three numeric components" {
    try std.testing.expectEqual(Version{ .major = 1, .minor = 24, .patch = 3 }, try Version.parse("1.24.3"));
}

test "version table matches Version.parse" {
    var lines = std.mem.tokenizeScalar(u8, @embedFile("version_cases.txt"), '\n');
    var cases: usize = 0;
    while (lines.next()) |line| {
        if (line[0] == '#') continue;
        const space = std.mem.indexOfScalar(u8, line, ' ').?;
        const kind = line[0..space];
        const value = line[space + 1 ..];
        if (std.mem.eql(u8, kind, "valid")) {
            _ = try Version.parse(value);
        } else {
            try std.testing.expectEqualStrings("invalid", kind);
            try std.testing.expectError(error.InvalidVersion, Version.parse(value));
        }
        cases += 1;
    }
    try std.testing.expect(cases >= 10);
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
        "Roms/Game.gb",                        "Saves/game.sav",  ".updates/active-version",         ".bin/argon",
        "common/../Roms/game",                 "common//theme",   ".argon/releases/../../Roms/game", ".argon/releases/1.2.3/common/theme",
        "profiles/../common/theme",            "profiles//argon", ".tmp_update/updater/extra",       ".tmp_update/bootstrap/../argon-update",
        "/.argon/releases/1.2.3/devices.toml",
    }) |path| try std.testing.expect(!paths.isAllowedPayloadPath(path));
}

test "semver beta versions format canonically and legacy betas keep their spelling" {
    var buf: [64]u8 = undefined;
    try std.testing.expectEqualStrings(".argon/releases/1.0.0-beta.5", try paths.releasePath(&buf, try Version.parse("1.0.0-beta.5")));
    try std.testing.expectEqualStrings(".argon/releases/1.0.0B5", try paths.releasePath(&buf, try Version.parse("1.0.0B5")));
    try std.testing.expectEqual(std.math.Order.eq, (try Version.parse("1.0.0B5")).compare(try Version.parse("1.0.0-beta.5")));
}
