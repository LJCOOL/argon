//! Exercises versioned Flip release activation.

const std = @import("std");
const subject = @import("profile_transaction.zig");
const paths = @import("paths.zig");

const arm_elf = blk: {
    var bytes: [52]u8 = @splat(0);
    @memcpy(bytes[0..4], "\x7fELF");
    bytes[4] = 1;
    bytes[5] = 1;
    bytes[6] = 1;
    std.mem.writeInt(u16, bytes[16..18], 3, .little);
    std.mem.writeInt(u16, bytes[18..20], 40, .little);
    std.mem.writeInt(u32, bytes[20..24], 1, .little);
    std.mem.writeInt(u32, bytes[36..40], 0x05000400, .little);
    std.mem.writeInt(u16, bytes[40..42], 52, .little);
    break :blk bytes;
};

fn write(dir: std.Io.Dir, path: []const u8, data: []const u8, mode: u16) !void {
    if (std.fs.path.dirname(path)) |parent| try dir.createDirPath(std.testing.io, parent);
    const file = try dir.createFile(std.testing.io, path, .{ .permissions = .fromMode(mode) });
    defer file.close(std.testing.io);
    try file.writeStreamingAll(std.testing.io, data);
}

/// Builds a format 3 test archive and copies it to the fixture card.
pub fn packageFixture(tmp: std.Io.Dir, root: []const u8, version: []const u8) !void {
    const profile = paths.flip_profile_id;
    const argon = try std.fmt.allocPrint(std.testing.allocator, "dist/profiles/{s}/argon", .{profile});
    defer std.testing.allocator.free(argon);
    const core = try std.fmt.allocPrint(std.testing.allocator, "dist/profiles/{s}/cores/core_libretro.so", .{profile});
    defer std.testing.allocator.free(core);
    const bootstrap = try std.fmt.allocPrint(std.testing.allocator, "dist/boot/bootstrap/{s}/argon-update", .{profile});
    defer std.testing.allocator.free(bootstrap);
    try write(tmp, argon, &arm_elf, 0o755);
    try write(tmp, core, &arm_elf, 0o755);
    try write(tmp, "dist/common/systems/GB.system/system.toml", "core = \"core\"\n", 0o644);
    try write(tmp, "dist/devices.toml", "[flip]\nprofile = \"armv7-neon-gnueabihf-glibc217\"\n", 0o644);
    try write(tmp, "dist/.tmp_update/runtime.sh", "#!/bin/sh\n", 0o755);
    try write(tmp, "dist/boot/00-argon-miyoo-loop.ko", "module", 0o644);
    try write(tmp, "dist/boot/10-argon-early.ko", "early module", 0o644);
    try write(tmp, "dist/boot/argon-early-start", "early helper", 0o755);
    try write(tmp, "dist/boot/argon-supervisor", "new supervisor", 0o755);
    try write(tmp, bootstrap, &arm_elf, 0o755);
    const profile_helper = try std.fmt.allocPrint(std.testing.allocator, "dist/profiles/{s}/argon-update", .{profile});
    defer std.testing.allocator.free(profile_helper);
    try write(tmp, profile_helper, &arm_elf, 0o755);
    try write(tmp, "helper", &arm_elf, 0o755);

    const generator = std.mem.span(std.c.getenv("ARGON_PACKAGE_GENERATOR") orelse return error.MissingPackageGenerator);
    const dist = try std.fmt.allocPrint(std.testing.allocator, "{s}/dist", .{root});
    defer std.testing.allocator.free(dist);
    const output = try std.fmt.allocPrint(std.testing.allocator, "{s}/dist/argon.zip", .{root});
    defer std.testing.allocator.free(output);
    const helper = try std.fmt.allocPrint(std.testing.allocator, "{s}/helper", .{root});
    defer std.testing.allocator.free(helper);
    const result = try std.process.run(std.testing.allocator, std.testing.io, .{ .argv = &.{ generator, dist, output, version, helper } });
    defer std.testing.allocator.free(result.stdout);
    defer std.testing.allocator.free(result.stderr);
    switch (result.term) {
        .exited => |code| try std.testing.expectEqual(@as(u8, 0), code),
        else => return error.PackageGeneratorFailed,
    }
    const archive = try tmp.readFileAlloc(std.testing.io, "dist/argon.zip", std.testing.allocator, std.Io.Limit.limited(1024 * 1024));
    defer std.testing.allocator.free(archive);
    try write(tmp, "card/argon.zip", archive, 0o644);
}

test "fresh Flip archive publishes a versioned release" {
    var tmp = std.testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    var root_buf: [std.fs.max_path_bytes]u8 = undefined;
    const root_len = try tmp.dir.realPath(std.testing.io, &root_buf);
    const root = root_buf[0..root_len];
    try packageFixture(tmp.dir, root, "1.2.3");
    const card = try std.fmt.allocPrint(std.testing.allocator, "{s}/card", .{root});
    defer std.testing.allocator.free(card);
    var engine = subject.Engine{
        .allocator = std.testing.allocator,
        .io = std.testing.io,
        .layout = paths.Layout.init(card),
        .target = "flip",
        .updater_version = .{ .major = 1, .minor = 0, .patch = 0 },
    };
    try std.testing.expectEqual(subject.RunResult.committed, try engine.run());
    const active = try tmp.dir.readFileAlloc(std.testing.io, "card/.updates/active-version", std.testing.allocator, std.Io.Limit.limited(64));
    defer std.testing.allocator.free(active);
    try std.testing.expectEqualStrings("1.2.3\n", active);
    const image = try tmp.dir.readFileAlloc(std.testing.io, "card/.argon/releases/1.2.3/runtime.sqfs", std.testing.allocator, std.Io.Limit.limited(1024 * 1024));
    defer std.testing.allocator.free(image);
    try std.testing.expectEqualStrings("hsqs", image[0..4]);
}

test "verified update publishes bootstrap files before returning" {
    var tmp = std.testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    var root_buf: [std.fs.max_path_bytes]u8 = undefined;
    const root_len = try tmp.dir.realPath(std.testing.io, &root_buf);
    const root = root_buf[0..root_len];
    const card = try std.fmt.allocPrint(std.testing.allocator, "{s}/card", .{root});
    defer std.testing.allocator.free(card);
    try write(tmp.dir, "card/.tmp_update/runtime.sh", "permanent blocker", 0o755);
    try write(tmp.dir, "card/boot/argon-supervisor", "private supervisor", 0o755);
    const running = try tmp.dir.openFile(std.testing.io, "card/boot/argon-supervisor", .{});
    defer running.close(std.testing.io);
    try packageFixture(tmp.dir, root, "1.2.3");
    var engine = subject.Engine{ .allocator = std.testing.allocator, .io = std.testing.io, .layout = paths.Layout.init(card), .target = "flip", .updater_version = .{ .major = 1, .minor = 0, .patch = 0 } };
    try std.testing.expectEqual(subject.RunResult.committed, try engine.run());
    const blocker = try tmp.dir.readFileAlloc(std.testing.io, "card/.tmp_update/runtime.sh", std.testing.allocator, std.Io.Limit.limited(64));
    defer std.testing.allocator.free(blocker);
    try std.testing.expectEqualStrings("#!/bin/sh\n", blocker);
    const supervisor = try tmp.dir.readFileAlloc(std.testing.io, "card/boot/argon-supervisor", std.testing.allocator, std.Io.Limit.limited(64));
    defer std.testing.allocator.free(supervisor);
    try std.testing.expectEqualStrings("new supervisor", supervisor);
    var running_bytes: [64]u8 = undefined;
    const running_len = try running.readPositionalAll(std.testing.io, &running_bytes, 0);
    try std.testing.expectEqualStrings("private supervisor", running_bytes[0..running_len]);
    for ([_][]const u8{ "boot/00-argon-miyoo-loop.ko", "boot/10-argon-early.ko", "boot/argon-early-start" }) |path| {
        var path_buf: [128]u8 = undefined;
        const published = try tmp.dir.openFile(std.testing.io, try std.fmt.bufPrint(&path_buf, "card/{s}", .{path}), .{});
        published.close(std.testing.io);
    }
    try std.testing.expectError(error.FileNotFound, tmp.dir.openFile(std.testing.io, "card/.tmp_update/updater", .{}));
    const helper = try tmp.dir.readFileAlloc(std.testing.io, "card/boot/bootstrap/armv7-neon-gnueabihf-glibc217/argon-update", std.testing.allocator, std.Io.Limit.limited(64));
    defer std.testing.allocator.free(helper);
    try std.testing.expectEqualSlices(u8, &arm_elf, helper);
    try std.testing.expectError(error.FileNotFound, tmp.dir.openFile(std.testing.io, "card/.updates/pending-version", .{}));
}

test "update retains one previous release without a boot check" {
    var tmp = std.testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    var root_buf: [std.fs.max_path_bytes]u8 = undefined;
    const root_len = try tmp.dir.realPath(std.testing.io, &root_buf);
    const root = root_buf[0..root_len];
    try packageFixture(tmp.dir, root, "1.2.3");
    const card = try std.fmt.allocPrint(std.testing.allocator, "{s}/card", .{root});
    defer std.testing.allocator.free(card);
    var engine = subject.Engine{
        .allocator = std.testing.allocator,
        .io = std.testing.io,
        .layout = paths.Layout.init(card),
        .target = "flip",
        .updater_version = .{ .major = 1, .minor = 0, .patch = 0 },
    };
    try std.testing.expectEqual(subject.RunResult.committed, try engine.run());

    try packageFixture(tmp.dir, root, "1.2.4");
    try write(tmp.dir, "card/.tmp_update/runtime.sh", "stale hook", 0o755);
    try write(tmp.dir, "card/boot/bootstrap/armv7-neon-gnueabihf-glibc217/argon-update", "stale helper", 0o755);
    try std.testing.expectEqual(subject.RunResult.committed, try engine.run());
    const hook = try tmp.dir.readFileAlloc(std.testing.io, "card/.tmp_update/runtime.sh", std.testing.allocator, std.Io.Limit.limited(64));
    defer std.testing.allocator.free(hook);
    try std.testing.expectEqualStrings("#!/bin/sh\n", hook);
    const helper = try tmp.dir.readFileAlloc(std.testing.io, "card/boot/bootstrap/armv7-neon-gnueabihf-glibc217/argon-update", std.testing.allocator, std.Io.Limit.limited(64));
    defer std.testing.allocator.free(helper);
    try std.testing.expectEqualSlices(u8, &arm_elf, helper);
    try std.testing.expectEqual(subject.RunResult.no_update, try engine.run());
    const active = try tmp.dir.readFileAlloc(std.testing.io, "card/.updates/active-version", std.testing.allocator, std.Io.Limit.limited(64));
    defer std.testing.allocator.free(active);
    try std.testing.expectEqualStrings("1.2.4\n", active);
    const previous = try tmp.dir.readFileAlloc(std.testing.io, "card/.updates/previous-version", std.testing.allocator, std.Io.Limit.limited(64));
    defer std.testing.allocator.free(previous);
    try std.testing.expectEqualStrings("1.2.3\n", previous);
    const old = try tmp.dir.openDir(std.testing.io, "card/.argon/releases/1.2.3", .{});
    old.close(std.testing.io);
}

test "old boot markers do not control activation" {
    var tmp = std.testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    var root_buf: [std.fs.max_path_bytes]u8 = undefined;
    const root_len = try tmp.dir.realPath(std.testing.io, &root_buf);
    const root = root_buf[0..root_len];
    const card = try std.fmt.allocPrint(std.testing.allocator, "{s}/card", .{root});
    defer std.testing.allocator.free(card);
    var engine = subject.Engine{ .allocator = std.testing.allocator, .io = std.testing.io, .layout = paths.Layout.init(card), .target = "flip", .updater_version = .{ .major = 1, .minor = 0, .patch = 0 } };
    try packageFixture(tmp.dir, root, "1.2.3");
    try std.testing.expectEqual(subject.RunResult.committed, try engine.run());
    try write(tmp.dir, "card/.updates/boot-ok", "1.2.3\n", 0o644);
    try packageFixture(tmp.dir, root, "1.2.4");
    try std.testing.expectEqual(subject.RunResult.committed, try engine.run());
    try std.testing.expectError(error.FileNotFound, tmp.dir.openFile(std.testing.io, "card/.updates/boot-ok", .{}));
}

test "interrupted staging is discarded before a complete install" {
    var tmp = std.testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    var root_buf: [std.fs.max_path_bytes]u8 = undefined;
    const root_len = try tmp.dir.realPath(std.testing.io, &root_buf);
    const root = root_buf[0..root_len];
    const card = try std.fmt.allocPrint(std.testing.allocator, "{s}/card", .{root});
    defer std.testing.allocator.free(card);
    try write(tmp.dir, "card/.updates/staging-release/common/partial", "incomplete", 0o644);
    try packageFixture(tmp.dir, root, "1.2.3");
    var engine = subject.Engine{ .allocator = std.testing.allocator, .io = std.testing.io, .layout = paths.Layout.init(card), .target = "flip", .updater_version = .{ .major = 1, .minor = 0, .patch = 0 } };
    try std.testing.expectEqual(subject.RunResult.committed, try engine.run());
    try std.testing.expectError(error.FileNotFound, tmp.dir.openFile(std.testing.io, "card/.argon/releases/1.2.3/common/partial", .{}));
}

test "third release removes the oldest fallback" {
    var tmp = std.testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    var root_buf: [std.fs.max_path_bytes]u8 = undefined;
    const root_len = try tmp.dir.realPath(std.testing.io, &root_buf);
    const root = root_buf[0..root_len];
    const card = try std.fmt.allocPrint(std.testing.allocator, "{s}/card", .{root});
    defer std.testing.allocator.free(card);
    var engine = subject.Engine{
        .allocator = std.testing.allocator,
        .io = std.testing.io,
        .layout = paths.Layout.init(card),
        .target = "flip",
        .updater_version = .{ .major = 1, .minor = 0, .patch = 0 },
    };
    for ([_][]const u8{ "1.2.3", "1.2.4" }) |version| {
        try packageFixture(tmp.dir, root, version);
        try std.testing.expectEqual(subject.RunResult.committed, try engine.run());
    }
    try packageFixture(tmp.dir, root, "1.2.5");
    try std.testing.expectEqual(subject.RunResult.committed, try engine.run());
    try std.testing.expectError(error.FileNotFound, tmp.dir.openDir(std.testing.io, "card/.argon/releases/1.2.3", .{}));
    const prior = try tmp.dir.readFileAlloc(std.testing.io, "card/.updates/previous-version", std.testing.allocator, std.Io.Limit.limited(64));
    defer std.testing.allocator.free(prior);
    try std.testing.expectEqualStrings("1.2.4\n", prior);
}

test "interrupted activation finishes publishing bootstrap and active version" {
    var tmp = std.testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    var root_buf: [std.fs.max_path_bytes]u8 = undefined;
    const root_len = try tmp.dir.realPath(std.testing.io, &root_buf);
    const root = root_buf[0..root_len];
    const card = try std.fmt.allocPrint(std.testing.allocator, "{s}/card", .{root});
    defer std.testing.allocator.free(card);
    try write(tmp.dir, "card/.updates/active-version", "1.2.3\n", 0o644);
    try write(tmp.dir, "card/.updates/profile-journal", "1.2.4\n", 0o644);
    try write(tmp.dir, "card/.tmp_update/runtime.sh", "old hook", 0o755);
    try write(tmp.dir, "card/.argon/releases/1.2.4/profiles/armv7-neon-gnueabihf-glibc217/argon", &arm_elf, 0o755);
    try write(tmp.dir, "card/.argon/releases/1.2.4/.tmp_update/runtime.sh", "new hook", 0o755);
    try write(tmp.dir, "card/.argon/releases/1.2.4/boot/argon-supervisor", "new supervisor", 0o755);
    try write(tmp.dir, "card/.argon/releases/1.2.4/boot/argon-early-start", "early helper", 0o755);
    try write(tmp.dir, "card/.argon/releases/1.2.4/boot/00-argon-miyoo-loop.ko", "module", 0o644);
    try write(tmp.dir, "card/.argon/releases/1.2.4/boot/10-argon-early.ko", "early module", 0o644);
    try write(tmp.dir, "card/.argon/releases/1.2.4/boot/bootstrap/armv7-neon-gnueabihf-glibc217/argon-update", &arm_elf, 0o755);
    var engine = subject.Engine{
        .allocator = std.testing.allocator,
        .io = std.testing.io,
        .layout = paths.Layout.init(card),
        .target = "flip",
        .updater_version = .{ .major = 1, .minor = 0, .patch = 0 },
    };
    try std.testing.expectEqual(subject.RunResult.committed, try engine.run());
    const active = try tmp.dir.readFileAlloc(std.testing.io, "card/.updates/active-version", std.testing.allocator, std.Io.Limit.limited(64));
    defer std.testing.allocator.free(active);
    try std.testing.expectEqualStrings("1.2.4\n", active);
    const hook = try tmp.dir.readFileAlloc(std.testing.io, "card/.tmp_update/runtime.sh", std.testing.allocator, std.Io.Limit.limited(64));
    defer std.testing.allocator.free(hook);
    try std.testing.expectEqualStrings("new hook", hook);
    try std.testing.expectError(error.FileNotFound, tmp.dir.openFile(std.testing.io, "card/.updates/profile-journal", .{}));
}

test "corrupt archive is rejected before release activation" {
    var tmp = std.testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    var root_buf: [std.fs.max_path_bytes]u8 = undefined;
    const root_len = try tmp.dir.realPath(std.testing.io, &root_buf);
    const root = root_buf[0..root_len];
    try packageFixture(tmp.dir, root, "1.2.3");
    const card = try std.fmt.allocPrint(std.testing.allocator, "{s}/card", .{root});
    defer std.testing.allocator.free(card);
    const archive = try tmp.dir.readFileAlloc(std.testing.io, "card/argon.zip", std.testing.allocator, std.Io.Limit.limited(1024 * 1024));
    defer std.testing.allocator.free(archive);
    const offset = std.mem.indexOf(u8, archive, "hsqs") orelse return error.TestUnexpectedResult;
    archive[offset + 10] ^= 0xff;
    try write(tmp.dir, "card/argon.zip", archive, 0o644);
    var engine = subject.Engine{
        .allocator = std.testing.allocator,
        .io = std.testing.io,
        .layout = paths.Layout.init(card),
        .target = "flip",
        .updater_version = .{ .major = 1, .minor = 0, .patch = 0 },
    };
    try std.testing.expectEqual(subject.RunResult.rejected, try engine.run());
    try std.testing.expectError(error.FileNotFound, tmp.dir.openDir(std.testing.io, "card/.argon/releases/1.2.3", .{}));
    const rejected = try tmp.dir.openFile(std.testing.io, "card/.updates/rejected/argon.zip", .{});
    rejected.close(std.testing.io);
}

test "rejected archive logs the validation error" {
    var tmp = std.testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    var root_buf: [std.fs.max_path_bytes]u8 = undefined;
    const root_len = try tmp.dir.realPath(std.testing.io, &root_buf);
    const root = root_buf[0..root_len];
    try packageFixture(tmp.dir, root, "1.2.3");
    const card = try std.fmt.allocPrint(std.testing.allocator, "{s}/card", .{root});
    defer std.testing.allocator.free(card);
    const archive = try tmp.dir.readFileAlloc(std.testing.io, "card/argon.zip", std.testing.allocator, std.Io.Limit.limited(1024 * 1024));
    defer std.testing.allocator.free(archive);
    const offset = std.mem.indexOf(u8, archive, "hsqs") orelse return error.TestUnexpectedResult;
    archive[offset + 10] ^= 0xff;
    try write(tmp.dir, "card/argon.zip", archive, 0o644);
    const log_file = try tmp.dir.createFile(std.testing.io, "updater.log", .{});
    var engine = subject.Engine{
        .allocator = std.testing.allocator,
        .io = std.testing.io,
        .layout = paths.Layout.init(card),
        .target = "flip",
        .updater_version = .{ .major = 1, .minor = 0, .patch = 0 },
        .log_file = log_file,
    };
    try std.testing.expectEqual(subject.RunResult.rejected, try engine.run());
    log_file.close(std.testing.io);
    const log = try tmp.dir.readFileAlloc(std.testing.io, "updater.log", std.testing.allocator, std.Io.Limit.limited(4096));
    defer std.testing.allocator.free(log);
    try std.testing.expectEqualStrings("rejected: reason=CrcMismatch\n", log);
}

test "consecutive update archives activate without a boot check" {
    var tmp = std.testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    var root_buf: [std.fs.max_path_bytes]u8 = undefined;
    const root_len = try tmp.dir.realPath(std.testing.io, &root_buf);
    const root = root_buf[0..root_len];
    try packageFixture(tmp.dir, root, "1.2.3");
    const card = try std.fmt.allocPrint(std.testing.allocator, "{s}/card", .{root});
    defer std.testing.allocator.free(card);
    var engine = subject.Engine{
        .allocator = std.testing.allocator,
        .io = std.testing.io,
        .layout = paths.Layout.init(card),
        .target = "flip",
        .updater_version = .{ .major = 1, .minor = 0, .patch = 0 },
    };
    try std.testing.expectEqual(subject.RunResult.committed, try engine.run());
    try packageFixture(tmp.dir, root, "1.2.4");
    try std.testing.expectEqual(subject.RunResult.committed, try engine.run());
    const active = try tmp.dir.readFileAlloc(std.testing.io, "card/.updates/active-version", std.testing.allocator, std.Io.Limit.limited(64));
    defer std.testing.allocator.free(active);
    try std.testing.expectEqualStrings("1.2.4\n", active);
}

test "interrupted stage leaves a newer replacement archive usable" {
    var tmp = std.testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    var root_buf: [std.fs.max_path_bytes]u8 = undefined;
    const root_len = try tmp.dir.realPath(std.testing.io, &root_buf);
    const root = root_buf[0..root_len];
    const card = try std.fmt.allocPrint(std.testing.allocator, "{s}/card", .{root});
    defer std.testing.allocator.free(card);
    var engine = subject.Engine{ .allocator = std.testing.allocator, .io = std.testing.io, .layout = paths.Layout.init(card), .target = "flip", .updater_version = .{ .major = 1, .minor = 0, .patch = 0 } };
    try packageFixture(tmp.dir, root, "1.2.3");
    try std.testing.expectEqual(subject.RunResult.committed, try engine.run());
    try write(tmp.dir, "card/.updates/profile-journal", "1.2.4\n", 0o644);
    try write(tmp.dir, "card/.updates/staging-release/common/partial", "partial", 0o644);
    try packageFixture(tmp.dir, root, "1.2.5");
    try std.testing.expectEqual(subject.RunResult.committed, try engine.run());
    const active = try tmp.dir.readFileAlloc(std.testing.io, "card/.updates/active-version", std.testing.allocator, std.Io.Limit.limited(64));
    defer std.testing.allocator.free(active);
    try std.testing.expectEqualStrings("1.2.5\n", active);
}

test "rollback journal recovery finishes a fixed swap exactly once" {
    for (0..4) |phase| {
        var tmp = std.testing.tmpDir(.{ .iterate = true });
        defer tmp.cleanup();
        var root_buf: [std.fs.max_path_bytes]u8 = undefined;
        const len = try tmp.dir.realPath(std.testing.io, &root_buf);
        const card = try std.fmt.allocPrint(std.testing.allocator, "{s}/card", .{root_buf[0..len]});
        defer std.testing.allocator.free(card);
        try write(tmp.dir, "card/.argon/releases/1.2.3/runtime.sqfs", "old", 0o644);
        try write(tmp.dir, "card/.argon/releases/1.2.4/runtime.sqfs", "new", 0o644);
        try write(tmp.dir, "card/.updates/rollback", "", 0o644);
        try write(tmp.dir, "card/.updates/active-version", if (phase == 3) "1.2.3\n" else "1.2.4\n", 0o644);
        try write(tmp.dir, "card/.updates/previous-version", if (phase >= 2) "1.2.4\n" else "1.2.3\n", 0o644);
        if (phase != 0) try write(tmp.dir, "card/.updates/rollback-journal", "1.2.4\n1.2.3\n", 0o644);
        var engine = subject.Engine{ .allocator = std.testing.allocator, .io = std.testing.io, .layout = paths.Layout.init(card), .target = "flip", .updater_version = .{ .major = 1, .minor = 0, .patch = 0 } };
        try std.testing.expectEqual(subject.RunResult.rolled_back, try engine.rollback());
        const active = try tmp.dir.readFileAlloc(std.testing.io, "card/.updates/active-version", std.testing.allocator, std.Io.Limit.limited(64));
        defer std.testing.allocator.free(active);
        try std.testing.expectEqualStrings("1.2.3\n", active);
        const previous = try tmp.dir.readFileAlloc(std.testing.io, "card/.updates/previous-version", std.testing.allocator, std.Io.Limit.limited(64));
        defer std.testing.allocator.free(previous);
        try std.testing.expectEqualStrings("1.2.4\n", previous);
        try std.testing.expectEqual(subject.RunResult.no_update, try engine.rollback());
        try std.testing.expectError(error.FileNotFound, tmp.dir.openFile(std.testing.io, "card/.updates/rollback-journal", .{}));
        try std.testing.expectError(error.FileNotFound, tmp.dir.openFile(std.testing.io, "card/.updates/rollback", .{}));
    }
}

test "rollback rejects missing or identical previous versions without mutation" {
    for ([_]?[]const u8{ null, "1.2.4\n" }) |previous| {
        var tmp = std.testing.tmpDir(.{ .iterate = true });
        defer tmp.cleanup();
        var root_buf: [std.fs.max_path_bytes]u8 = undefined;
        const len = try tmp.dir.realPath(std.testing.io, &root_buf);
        const card = try std.fmt.allocPrint(std.testing.allocator, "{s}/card", .{root_buf[0..len]});
        defer std.testing.allocator.free(card);
        try write(tmp.dir, "card/.updates/active-version", "1.2.4\n", 0o644);
        try write(tmp.dir, "card/.updates/rollback", "", 0o644);
        if (previous) |value| try write(tmp.dir, "card/.updates/previous-version", value, 0o644);
        var engine = subject.Engine{ .allocator = std.testing.allocator, .io = std.testing.io, .layout = paths.Layout.init(card), .target = "flip", .updater_version = .{ .major = 1, .minor = 0, .patch = 0 } };
        try std.testing.expectError(error.NoPreviousRelease, engine.rollback());
        const active = try tmp.dir.readFileAlloc(std.testing.io, "card/.updates/active-version", std.testing.allocator, std.Io.Limit.limited(64));
        defer std.testing.allocator.free(active);
        try std.testing.expectEqualStrings("1.2.4\n", active);
    }
}

fn stopAfterRequestDeletion(path: []const u8) !void {
    if (std.mem.eql(u8, path, ".updates/rollback")) return error.TestInterruption;
}

test "rollback durably removes request before deleting journal" {
    var tmp = std.testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    var root_buf: [std.fs.max_path_bytes]u8 = undefined;
    const len = try tmp.dir.realPath(std.testing.io, &root_buf);
    const card = try std.fmt.allocPrint(std.testing.allocator, "{s}/card", .{root_buf[0..len]});
    defer std.testing.allocator.free(card);
    try write(tmp.dir, "card/.argon/releases/1.2.3/runtime.sqfs", "old", 0o644);
    try write(tmp.dir, "card/.updates/active-version", "1.2.4\n", 0o644);
    try write(tmp.dir, "card/.updates/previous-version", "1.2.3\n", 0o644);
    try write(tmp.dir, "card/.updates/rollback", "", 0o644);
    var engine = subject.Engine{
        .allocator = std.testing.allocator,
        .io = std.testing.io,
        .layout = paths.Layout.init(card),
        .target = "flip",
        .updater_version = .{ .major = 1, .minor = 0, .patch = 0 },
        .sync_parent_hook = stopAfterRequestDeletion,
    };
    try std.testing.expectError(error.TestInterruption, engine.rollback());
    const journal = try tmp.dir.openFile(std.testing.io, "card/.updates/rollback-journal", .{});
    journal.close(std.testing.io);
    try std.testing.expectError(error.FileNotFound, tmp.dir.openFile(std.testing.io, "card/.updates/rollback", .{}));
    engine.sync_parent_hook = null;
    try std.testing.expectEqual(subject.RunResult.rolled_back, try engine.rollback());
    try std.testing.expectEqual(subject.RunResult.no_update, try engine.rollback());
    const active = try tmp.dir.readFileAlloc(std.testing.io, "card/.updates/active-version", std.testing.allocator, std.Io.Limit.limited(64));
    defer std.testing.allocator.free(active);
    try std.testing.expectEqualStrings("1.2.3\n", active);
}

test "image-only generator validates ELF before creating an image" {
    var tmp = std.testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    var root_buf: [std.fs.max_path_bytes]u8 = undefined;
    const len = try tmp.dir.realPath(std.testing.io, &root_buf);
    const root = root_buf[0..len];
    try packageFixture(tmp.dir, root, "1.2.3");
    try tmp.dir.deleteFile(std.testing.io, "dist/runtime.sqfs");
    try write(tmp.dir, "dist/profiles/armv7-neon-gnueabihf-glibc217/argon", "invalid ELF", 0o755);
    const generator = std.mem.span(std.c.getenv("ARGON_PACKAGE_GENERATOR") orelse return error.MissingPackageGenerator);
    const dist = try std.fmt.allocPrint(std.testing.allocator, "{s}/dist", .{root});
    defer std.testing.allocator.free(dist);
    const helper = try std.fmt.allocPrint(std.testing.allocator, "{s}/helper", .{root});
    defer std.testing.allocator.free(helper);
    const result = try std.process.run(std.testing.allocator, std.testing.io, .{ .argv = &.{ generator, "--image-only", dist, "1.2.3", helper } });
    defer std.testing.allocator.free(result.stdout);
    defer std.testing.allocator.free(result.stderr);
    try std.testing.expect(std.mem.indexOf(u8, result.stderr, "InvalidElf") != null);
    try std.testing.expectError(error.FileNotFound, tmp.dir.openFile(std.testing.io, "dist/runtime.sqfs", .{}));
}

test "image-only generator installs the helper with the updater's required mode" {
    var tmp = std.testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    var root_buf: [std.fs.max_path_bytes]u8 = undefined;
    const len = try tmp.dir.realPath(std.testing.io, &root_buf);
    const root = root_buf[0..len];
    try packageFixture(tmp.dir, root, "1.2.3");
    try tmp.dir.deleteFile(std.testing.io, "dist/runtime.sqfs");
    {
        // Set the mode after creation so the umask cannot mask the permissive helper.
        const loose = try tmp.dir.openFile(std.testing.io, "helper", .{});
        defer loose.close(std.testing.io);
        try loose.setPermissions(std.testing.io, .fromMode(0o777));
    }
    const generator = std.mem.span(std.c.getenv("ARGON_PACKAGE_GENERATOR") orelse return error.MissingPackageGenerator);
    const dist = try std.fmt.allocPrint(std.testing.allocator, "{s}/dist", .{root});
    defer std.testing.allocator.free(dist);
    const helper = try std.fmt.allocPrint(std.testing.allocator, "{s}/helper", .{root});
    defer std.testing.allocator.free(helper);
    const result = try std.process.run(std.testing.allocator, std.testing.io, .{ .argv = &.{ generator, "--image-only", dist, "1.2.3", helper } });
    defer std.testing.allocator.free(result.stdout);
    defer std.testing.allocator.free(result.stderr);
    try std.testing.expectEqualStrings("", result.stderr);
    for ([_][]const u8{
        "dist/boot/bootstrap/armv7-neon-gnueabihf-glibc217/argon-update",
        "dist/profiles/armv7-neon-gnueabihf-glibc217/argon-update",
    }) |path| {
        const stat = try tmp.dir.statFile(std.testing.io, path, .{});
        try std.testing.expectEqual(@as(u32, 0o755), @as(u32, @intCast(stat.permissions.toMode() & 0o7777)));
    }
}

fn stopAfterEarlyHookPublication(path: []const u8) !void {
    if (std.mem.eql(u8, path, "boot/10-argon-early.ko")) return error.TestInterruption;
}

test "interrupted boot publication keeps active version until recovery completes" {
    var tmp = std.testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    var root_buf: [std.fs.max_path_bytes]u8 = undefined;
    const root_len = try tmp.dir.realPath(std.testing.io, &root_buf);
    const root = root_buf[0..root_len];
    try packageFixture(tmp.dir, root, "1.2.3");
    const card = try std.fmt.allocPrint(std.testing.allocator, "{s}/card", .{root});
    defer std.testing.allocator.free(card);
    var engine = subject.Engine{
        .allocator = std.testing.allocator,
        .io = std.testing.io,
        .layout = paths.Layout.init(card),
        .target = "flip",
        .updater_version = .{ .major = 1, .minor = 0, .patch = 0 },
    };
    try std.testing.expectEqual(subject.RunResult.committed, try engine.run());
    try packageFixture(tmp.dir, root, "1.2.4");
    engine.sync_parent_hook = stopAfterEarlyHookPublication;
    try std.testing.expectError(error.TestInterruption, engine.run());
    const active = try tmp.dir.readFileAlloc(std.testing.io, "card/.updates/active-version", std.testing.allocator, std.Io.Limit.limited(64));
    defer std.testing.allocator.free(active);
    try std.testing.expectEqualStrings("1.2.3\n", active);
    const journal = try tmp.dir.openFile(std.testing.io, "card/.updates/profile-journal", .{});
    journal.close(std.testing.io);
    engine.sync_parent_hook = null;
    try std.testing.expectEqual(subject.RunResult.committed, try engine.run());
    const recovered = try tmp.dir.readFileAlloc(std.testing.io, "card/.updates/active-version", std.testing.allocator, std.Io.Limit.limited(64));
    defer std.testing.allocator.free(recovered);
    try std.testing.expectEqualStrings("1.2.4\n", recovered);
    try std.testing.expectEqual(subject.RunResult.no_update, try engine.run());
}
