//! Verifies updater version, ownership, and boot-marker contracts.

const std = @import("std");
const Version = @import("version.zig").Version;
const paths = @import("paths.zig");
const update = @import("update");

test "version parser accepts three numeric components" {
    try std.testing.expectEqual(Version{ .major = 1, .minor = 24, .patch = 3 }, try Version.parse("1.24.3"));
}

test "version parser rejects missing, signed, and four-component values" {
    try std.testing.expectError(error.InvalidVersion, Version.parse("1.2"));
    try std.testing.expectError(error.InvalidVersion, Version.parse("+1.2.3"));
    try std.testing.expectError(error.InvalidVersion, Version.parse("1.2.3.4"));
}

test "version comparison is numeric and lexicographic by component" {
    const old = try Version.parse("1.9.9");
    const newer = try Version.parse("1.10.0");
    try std.testing.expectEqual(std.math.Order.lt, old.compare(newer));
}

test "payload allowlist accepts only release-owned paths" {
    try std.testing.expect(paths.isAllowedPayloadPath(".bin/argon"));
    try std.testing.expect(paths.isAllowedPayloadPath(".systems/GB.system/lib/core.so"));
    try std.testing.expect(!paths.isAllowedPayloadPath("Roms/Game.gb"));
    try std.testing.expect(!paths.isAllowedPayloadPath("../.bin/argon"));
    try std.testing.expect(!paths.isAllowedPayloadPath("/.bin/argon"));
}

test "boot acknowledgement creates a marker atomically" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const marker = try std.fmt.allocPrint(std.testing.allocator, ".zig-cache/tmp/{s}/.updates/boot-ok", .{tmp.sub_path});
    defer std.testing.allocator.free(marker);

    try std.testing.expect(update.acknowledgeBootAt(std.testing.io, marker));
    const content = try tmp.dir.readFileAlloc(std.testing.io, ".updates/boot-ok", std.testing.allocator, std.Io.Limit.limited(16));
    defer std.testing.allocator.free(content);
    try std.testing.expectEqualStrings("ok\n", content);
}
