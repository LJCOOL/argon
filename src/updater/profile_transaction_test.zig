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

const a64_elf = blk: {
    var bytes: [64]u8 = @splat(0);
    @memcpy(bytes[0..4], "\x7fELF");
    bytes[4] = 2;
    bytes[5] = 1;
    bytes[6] = 1;
    std.mem.writeInt(u16, bytes[16..18], 3, .little);
    std.mem.writeInt(u16, bytes[18..20], 183, .little);
    std.mem.writeInt(u32, bytes[20..24], 1, .little);
    std.mem.writeInt(u16, bytes[52..54], 64, .little);
    break :blk bytes;
};

fn write(dir: std.Io.Dir, path: []const u8, data: []const u8, mode: u16) !void {
    if (std.fs.path.dirname(path)) |parent| try dir.createDirPath(std.testing.io, parent);
    const file = try dir.createFile(std.testing.io, path, .{ .permissions = .fromMode(mode) });
    defer file.close(std.testing.io);
    try file.writeStreamingAll(std.testing.io, data);
}

/// Builds a three-profile format 4 test archive and copies it to the fixture card.
pub fn packageFixture(tmp: std.Io.Dir, root: []const u8, version: []const u8) !void {
    inline for (.{ .{ paths.flip_profile_id, &arm_elf }, .{ "aarch64-gnu-glibc217", &a64_elf }, .{ "aarch64-a35-gnu-glibc217", &a64_elf } }) |profile| {
        try write(tmp, "dist/profiles/" ++ profile[0] ++ "/argon", profile[1], 0o755);
        try write(tmp, "dist/profiles/" ++ profile[0] ++ "/argon-update", profile[1], 0o755);
        try write(tmp, "dist/profiles/" ++ profile[0] ++ "/cores/core_libretro.so", profile[1], 0o755);
        try write(tmp, "dist/boot/bootstrap/" ++ profile[0] ++ "/argon-update", profile[1], 0o755);
    }
    try write(tmp, "dist/common/systems/GB.system/system.toml", "core = \"core\"\n", 0o644);
    try write(tmp, "dist/devices.toml", "[flip]\nprofile = \"armv7-neon-gnueabihf-glibc217\"\n\n[brick]\nprofile = \"aarch64-gnu-glibc217\"\n\n[xu_mini_m]\nprofile = \"aarch64-a35-gnu-glibc217\"\n", 0o644);
    try write(tmp, "dist/.tmp_update/runtime.sh", "#!/bin/sh\n", 0o755);
    try write(tmp, "dist/System/starts/00-argon.sh", "#!/bin/sh\nbrick hook\n", 0o755);
    try write(tmp, "dist/boot/00-argon-miyoo-loop.ko", "module", 0o644);
    try write(tmp, "dist/boot/10-argon-early.ko", "early module", 0o644);
    try write(tmp, "dist/boot/argon-early-start", "early helper", 0o755);
    try write(tmp, "dist/boot/argon-supervisor", "new supervisor", 0o755);
    try write(tmp, "dist/boot/argon-xu-init", "xu init", 0o755);
    try write(tmp, "dist/boot/argon-xu-start", "xu start", 0o755);
    try write(tmp, "dist/boot/xu/post-sysroot.sh", "# argon-xu-hook v1\n", 0o644);
    try write(tmp, "dist/boot/xu/argon-xu-probe.sh", "#!/bin/sh\n", 0o755);
    try write(tmp, "dist/ports/Install Argon.sh", "#!/bin/sh\n", 0o755);

    const generator = std.mem.span(std.c.getenv("ARGON_PACKAGE_GENERATOR") orelse return error.MissingPackageGenerator);
    const dist = try std.fmt.allocPrint(std.testing.allocator, "{s}/dist", .{root});
    defer std.testing.allocator.free(dist);
    const output = try std.fmt.allocPrint(std.testing.allocator, "{s}/dist/argon.zip", .{root});
    defer std.testing.allocator.free(output);
    const result = try std.process.run(std.testing.allocator, std.testing.io, .{ .argv = &.{ generator, dist, output, version } });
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
        .profile = paths.flip_profile_id,
        .updater_version = .{ .major = 1, .minor = 1, .patch = 0 },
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
    var engine = subject.Engine{ .allocator = std.testing.allocator, .io = std.testing.io, .layout = paths.Layout.init(card), .target = "flip", .profile = paths.flip_profile_id, .updater_version = .{ .major = 1, .minor = 1, .patch = 0 } };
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
        .profile = paths.flip_profile_id,
        .updater_version = .{ .major = 1, .minor = 1, .patch = 0 },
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
    var engine = subject.Engine{ .allocator = std.testing.allocator, .io = std.testing.io, .layout = paths.Layout.init(card), .target = "flip", .profile = paths.flip_profile_id, .updater_version = .{ .major = 1, .minor = 1, .patch = 0 } };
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
    var engine = subject.Engine{ .allocator = std.testing.allocator, .io = std.testing.io, .layout = paths.Layout.init(card), .target = "flip", .profile = paths.flip_profile_id, .updater_version = .{ .major = 1, .minor = 1, .patch = 0 } };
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
        .profile = paths.flip_profile_id,
        .updater_version = .{ .major = 1, .minor = 1, .patch = 0 },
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
        .profile = paths.flip_profile_id,
        .updater_version = .{ .major = 1, .minor = 1, .patch = 0 },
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
        .profile = paths.flip_profile_id,
        .updater_version = .{ .major = 1, .minor = 1, .patch = 0 },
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
        .profile = paths.flip_profile_id,
        .updater_version = .{ .major = 1, .minor = 1, .patch = 0 },
        .log_file = log_file,
    };
    try std.testing.expectEqual(subject.RunResult.rejected, try engine.run());
    log_file.close(std.testing.io);
    const log = try tmp.dir.readFileAlloc(std.testing.io, "updater.log", std.testing.allocator, std.Io.Limit.limited(4096));
    defer std.testing.allocator.free(log);
    // Stage timing lines come first; the rejection is the last line.
    try std.testing.expect(std.mem.endsWith(u8, log, "rejected: reason=CrcMismatch\n"));
    var lines = std.mem.splitScalar(u8, log[0 .. log.len - "rejected: reason=CrcMismatch\n".len], '\n');
    while (lines.next()) |line| {
        if (line.len != 0) try std.testing.expect(std.mem.startsWith(u8, line, "stage: "));
    }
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
        .profile = paths.flip_profile_id,
        .updater_version = .{ .major = 1, .minor = 1, .patch = 0 },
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
    var engine = subject.Engine{ .allocator = std.testing.allocator, .io = std.testing.io, .layout = paths.Layout.init(card), .target = "flip", .profile = paths.flip_profile_id, .updater_version = .{ .major = 1, .minor = 1, .patch = 0 } };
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
        var engine = subject.Engine{ .allocator = std.testing.allocator, .io = std.testing.io, .layout = paths.Layout.init(card), .target = "flip", .profile = paths.flip_profile_id, .updater_version = .{ .major = 1, .minor = 1, .patch = 0 } };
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
        var engine = subject.Engine{ .allocator = std.testing.allocator, .io = std.testing.io, .layout = paths.Layout.init(card), .target = "flip", .profile = paths.flip_profile_id, .updater_version = .{ .major = 1, .minor = 1, .patch = 0 } };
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
        .profile = paths.flip_profile_id,
        .updater_version = .{ .major = 1, .minor = 1, .patch = 0 },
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
    const result = try std.process.run(std.testing.allocator, std.testing.io, .{ .argv = &.{ generator, "--image-only", dist, "1.2.3" } });
    defer std.testing.allocator.free(result.stdout);
    defer std.testing.allocator.free(result.stderr);
    try std.testing.expect(std.mem.indexOf(u8, result.stderr, "InvalidElf") != null);
    try std.testing.expectError(error.FileNotFound, tmp.dir.openFile(std.testing.io, "dist/runtime.sqfs", .{}));
}

test "image-only generator refuses a helper without the updater's required mode" {
    var tmp = std.testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    var root_buf: [std.fs.max_path_bytes]u8 = undefined;
    const len = try tmp.dir.realPath(std.testing.io, &root_buf);
    const root = root_buf[0..len];
    try packageFixture(tmp.dir, root, "1.2.3");
    try tmp.dir.deleteFile(std.testing.io, "dist/runtime.sqfs");
    {
        // Set the mode after creation so the umask cannot mask the permissive helper.
        const loose = try tmp.dir.openFile(std.testing.io, "dist/boot/bootstrap/aarch64-gnu-glibc217/argon-update", .{});
        defer loose.close(std.testing.io);
        try loose.setPermissions(std.testing.io, .fromMode(0o777));
    }
    const generator = std.mem.span(std.c.getenv("ARGON_PACKAGE_GENERATOR") orelse return error.MissingPackageGenerator);
    const dist = try std.fmt.allocPrint(std.testing.allocator, "{s}/dist", .{root});
    defer std.testing.allocator.free(dist);
    const result = try std.process.run(std.testing.allocator, std.testing.io, .{ .argv = &.{ generator, "--image-only", dist, "1.2.3" } });
    defer std.testing.allocator.free(result.stdout);
    defer std.testing.allocator.free(result.stderr);
    try std.testing.expect(std.mem.indexOf(u8, result.stderr, "ModeMismatch") != null);
    try std.testing.expectError(error.FileNotFound, tmp.dir.openFile(std.testing.io, "dist/runtime.sqfs", .{}));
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
        .profile = paths.flip_profile_id,
        .updater_version = .{ .major = 1, .minor = 1, .patch = 0 },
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

const next_profile = "aarch64-next-gnu-glibc217";
const flip_helper = "boot/bootstrap/" ++ paths.flip_profile_id ++ "/argon-update";
const next_helper = "boot/bootstrap/" ++ next_profile ++ "/argon-update";
const both_registry = "[flip]\nprofile = \"" ++ paths.flip_profile_id ++ "\"\n\n[next]\nprofile = \"" ++ next_profile ++ "\"\n";

const Payload = struct { path: []const u8, data: []const u8, mode: u32 };

const release_bootstrap = [_][]const u8{ flip_helper, next_helper, "boot/argon-supervisor", "System/starts/00-argon.sh", ".tmp_update/runtime.sh" };

const release_payloads = [_]Payload{
    .{ .path = "runtime.sqfs", .data = "hsqs two profiles", .mode = 0o644 },
    .{ .path = "devices.toml", .data = both_registry, .mode = 0o644 },
    .{ .path = flip_helper, .data = "flip helper", .mode = 0o755 },
    .{ .path = next_helper, .data = "next helper", .mode = 0o755 },
    .{ .path = "boot/argon-supervisor", .data = "release supervisor", .mode = 0o755 },
    .{ .path = "System/starts/00-argon.sh", .data = "#!/bin/sh\nnext device hook\n", .mode = 0o755 },
    .{ .path = ".tmp_update/runtime.sh", .data = "release blocker", .mode = 0o755 },
};

fn appendStored(archive: *std.ArrayList(u8), central: *std.ArrayList(u8), name: []const u8, data: []const u8, mode: u32) !void {
    const local_offset = archive.items.len;
    var local: [30]u8 = @splat(0);
    @memcpy(local[0..4], "PK\x03\x04");
    std.mem.writeInt(u16, local[4..6], 20, .little);
    std.mem.writeInt(u32, local[14..18], std.hash.Crc32.hash(data), .little);
    std.mem.writeInt(u32, local[18..22], @intCast(data.len), .little);
    std.mem.writeInt(u32, local[22..26], @intCast(data.len), .little);
    std.mem.writeInt(u16, local[26..28], @intCast(name.len), .little);
    try archive.appendSlice(std.testing.allocator, &local);
    try archive.appendSlice(std.testing.allocator, name);
    try archive.appendSlice(std.testing.allocator, data);
    var header: [46]u8 = @splat(0);
    @memcpy(header[0..4], "PK\x01\x02");
    std.mem.writeInt(u16, header[4..6], 20, .little);
    std.mem.writeInt(u16, header[6..8], 20, .little);
    std.mem.writeInt(u32, header[16..20], std.hash.Crc32.hash(data), .little);
    std.mem.writeInt(u32, header[20..24], @intCast(data.len), .little);
    std.mem.writeInt(u32, header[24..28], @intCast(data.len), .little);
    std.mem.writeInt(u16, header[28..30], @intCast(name.len), .little);
    std.mem.writeInt(u32, header[38..42], (0o100000 | mode) << 16, .little);
    std.mem.writeInt(u32, header[42..46], @intCast(local_offset), .little);
    try central.appendSlice(std.testing.allocator, &header);
    try central.appendSlice(std.testing.allocator, name);
}

/// Writes a format 4 release archive to `card/argon.zip` with the given profiles and payloads.
fn writeReleaseArchive(tmp: std.Io.Dir, version: []const u8, profiles: []const u8, bootstrap: []const []const u8, payloads: []const Payload) !void {
    var manifest: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer manifest.deinit();
    try manifest.writer.print("format = 4\nversion = \"{s}\"\nprofiles = {s}\nminimum_updater = \"1.1.0\"\nbootstrap = [", .{ version, profiles });
    for (bootstrap, 0..) |path, index| try manifest.writer.print("{s}\"{s}\"", .{ if (index == 0) "" else ", ", path });
    try manifest.writer.writeAll("]\n");
    try writeArchive(tmp, &manifest, payloads);
}

/// Writes a Flip-only format 3 release archive to `card/argon.zip`.
fn writeFlipOnlyArchive(tmp: std.Io.Dir, version: []const u8, payloads: []const Payload) !void {
    var manifest: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer manifest.deinit();
    try manifest.writer.print("format = 3\nversion = \"{s}\"\nprofiles = [\"{s}\"]\nminimum_updater = \"1.0.0\"\n", .{ version, paths.flip_profile_id });
    try writeArchive(tmp, &manifest, payloads);
}

/// Appends file records for `payloads` to `manifest` and writes the stored archive to `card/argon.zip`.
fn writeArchive(tmp: std.Io.Dir, manifest: *std.Io.Writer.Allocating, payloads: []const Payload) !void {
    for (payloads) |payload| {
        var digest: [32]u8 = undefined;
        std.crypto.hash.sha2.Sha256.hash(payload.data, &digest, .{});
        try manifest.writer.print("\n[[file]]\npath = \"{s}\"\nsize = {d}\nmode = {d}\nsha256 = \"{s}\"\n", .{ payload.path, payload.data.len, payload.mode, std.fmt.bytesToHex(digest, .lower) });
    }

    var archive: std.ArrayList(u8) = .empty;
    defer archive.deinit(std.testing.allocator);
    var central: std.ArrayList(u8) = .empty;
    defer central.deinit(std.testing.allocator);
    try appendStored(&archive, &central, "manifest.toml", manifest.written(), 0o644);
    for (payloads) |payload| {
        const name = try std.fmt.allocPrint(std.testing.allocator, "payload/{s}", .{payload.path});
        defer std.testing.allocator.free(name);
        try appendStored(&archive, &central, name, payload.data, payload.mode);
    }
    const central_offset = archive.items.len;
    try archive.appendSlice(std.testing.allocator, central.items);
    var end: [22]u8 = @splat(0);
    @memcpy(end[0..4], "PK\x05\x06");
    std.mem.writeInt(u16, end[8..10], @intCast(payloads.len + 1), .little);
    std.mem.writeInt(u16, end[10..12], @intCast(payloads.len + 1), .little);
    std.mem.writeInt(u32, end[12..16], @intCast(central.items.len), .little);
    std.mem.writeInt(u32, end[16..20], @intCast(central_offset), .little);
    try archive.appendSlice(std.testing.allocator, &end);
    try write(tmp, "card/argon.zip", archive.items, 0o644);
}

const both_profiles = "[\"" ++ paths.flip_profile_id ++ "\", \"" ++ next_profile ++ "\"]";

fn releaseEngine(card: []const u8) subject.Engine {
    return .{
        .allocator = std.testing.allocator,
        .io = std.testing.io,
        .layout = paths.Layout.init(card),
        .target = "flip",
        .profile = paths.flip_profile_id,
        .updater_version = .{ .major = 1, .minor = 1, .patch = 0 },
    };
}

fn expectCardFile(tmp: std.Io.Dir, path: []const u8, expected: []const u8) !void {
    var path_buf: [256]u8 = undefined;
    const bytes = try tmp.readFileAlloc(std.testing.io, try std.fmt.bufPrint(&path_buf, "card/{s}", .{path}), std.testing.allocator, std.Io.Limit.limited(1024));
    defer std.testing.allocator.free(bytes);
    try std.testing.expectEqualStrings(expected, bytes);
}

test "format 4 release publishes the card hooks it declares" {
    var tmp = std.testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    var root_buf: [std.fs.max_path_bytes]u8 = undefined;
    const root = root_buf[0..try tmp.dir.realPath(std.testing.io, &root_buf)];
    const card = try std.fmt.allocPrint(std.testing.allocator, "{s}/card", .{root});
    defer std.testing.allocator.free(card);
    try writeReleaseArchive(tmp.dir, "1.3.0", both_profiles, &release_bootstrap, &release_payloads);
    var engine = releaseEngine(card);
    try std.testing.expectEqual(subject.RunResult.committed, try engine.run());
    try expectCardFile(tmp.dir, ".updates/active-version", "1.3.0\n");
    try expectCardFile(tmp.dir, ".argon/releases/1.3.0/runtime.sqfs", "hsqs two profiles");
    for (release_payloads[2..]) |payload| try expectCardFile(tmp.dir, payload.path, payload.data);
    try std.testing.expectError(error.FileNotFound, tmp.dir.openFile(std.testing.io, "card/argon.zip", .{}));
}

var published_order: [16][64]u8 = undefined;
var published_lengths: [16]usize = undefined;
var published_count: usize = 0;

fn recordBootstrapPublication(path: []const u8) !void {
    for (release_bootstrap) |target| if (std.mem.eql(u8, path, target)) {
        for (published_order[0..published_count], published_lengths[0..published_count]) |seen, len| if (std.mem.eql(u8, seen[0..len], path)) return;
        @memcpy(published_order[published_count][0..path.len], path);
        published_lengths[published_count] = path.len;
        published_count += 1;
    };
}

test "format 4 publication follows the declared order" {
    var tmp = std.testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    var root_buf: [std.fs.max_path_bytes]u8 = undefined;
    const root = root_buf[0..try tmp.dir.realPath(std.testing.io, &root_buf)];
    const card = try std.fmt.allocPrint(std.testing.allocator, "{s}/card", .{root});
    defer std.testing.allocator.free(card);
    const reversed = [_][]const u8{ ".tmp_update/runtime.sh", "System/starts/00-argon.sh", "boot/argon-supervisor", next_helper, flip_helper };
    try writeReleaseArchive(tmp.dir, "1.3.0", both_profiles, &reversed, &release_payloads);
    published_count = 0;
    var engine = releaseEngine(card);
    engine.sync_parent_hook = recordBootstrapPublication;
    try std.testing.expectEqual(subject.RunResult.committed, try engine.run());
    try std.testing.expectEqual(reversed.len, published_count);
    for (reversed, 0..) |expected, index| try std.testing.expectEqualStrings(expected, published_order[index][0..published_lengths[index]]);
}

fn stopAfterNewHookPublication(path: []const u8) !void {
    if (std.mem.eql(u8, path, "System/starts/00-argon.sh")) return error.TestInterruption;
}

test "interrupted format 4 publication republishes the declared hooks on recovery" {
    var tmp = std.testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    var root_buf: [std.fs.max_path_bytes]u8 = undefined;
    const root = root_buf[0..try tmp.dir.realPath(std.testing.io, &root_buf)];
    const card = try std.fmt.allocPrint(std.testing.allocator, "{s}/card", .{root});
    defer std.testing.allocator.free(card);
    try packageFixture(tmp.dir, root, "1.2.3");
    var engine = releaseEngine(card);
    try std.testing.expectEqual(subject.RunResult.committed, try engine.run());
    try writeReleaseArchive(tmp.dir, "1.3.0", both_profiles, &release_bootstrap, &release_payloads);
    engine.sync_parent_hook = stopAfterNewHookPublication;
    try std.testing.expectError(error.TestInterruption, engine.run());
    try expectCardFile(tmp.dir, ".updates/active-version", "1.2.3\n");
    try expectCardFile(tmp.dir, ".tmp_update/runtime.sh", "#!/bin/sh\n");
    engine.sync_parent_hook = null;
    try std.testing.expectEqual(subject.RunResult.committed, try engine.run());
    try expectCardFile(tmp.dir, ".updates/active-version", "1.3.0\n");
    try expectCardFile(tmp.dir, ".tmp_update/runtime.sh", "release blocker");
    try expectCardFile(tmp.dir, "System/starts/00-argon.sh", "#!/bin/sh\nnext device hook\n");
}

test "format 4 release must carry the running device's profile" {
    var tmp = std.testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    var root_buf: [std.fs.max_path_bytes]u8 = undefined;
    const root = root_buf[0..try tmp.dir.realPath(std.testing.io, &root_buf)];
    const card = try std.fmt.allocPrint(std.testing.allocator, "{s}/card", .{root});
    defer std.testing.allocator.free(card);
    try writeReleaseArchive(tmp.dir, "1.3.0", "[\"" ++ next_profile ++ "\"]", &release_bootstrap, &release_payloads);
    var engine = releaseEngine(card);
    try std.testing.expectEqual(subject.RunResult.rejected, try engine.run());
    try std.testing.expectError(error.FileNotFound, tmp.dir.openFile(std.testing.io, "card/System/starts/00-argon.sh", .{}));
    const quarantined = try tmp.dir.openFile(std.testing.io, "card/.updates/rejected/argon.zip", .{});
    quarantined.close(std.testing.io);
}

test "format 4 registry must map the running device's profile" {
    var tmp = std.testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    var root_buf: [std.fs.max_path_bytes]u8 = undefined;
    const root = root_buf[0..try tmp.dir.realPath(std.testing.io, &root_buf)];
    const card = try std.fmt.allocPrint(std.testing.allocator, "{s}/card", .{root});
    defer std.testing.allocator.free(card);
    var payloads = release_payloads;
    payloads[1].data = "[next]\nprofile = \"" ++ next_profile ++ "\"\n";
    try writeReleaseArchive(tmp.dir, "1.3.0", both_profiles, &release_bootstrap, &payloads);
    var engine = releaseEngine(card);
    try std.testing.expectEqual(subject.RunResult.rejected, try engine.run());
    try std.testing.expectError(error.FileNotFound, tmp.dir.openFile(std.testing.io, "card/.updates/active-version", .{}));
}

const brick_profile = "aarch64-gnu-glibc217";
const brick_helper = "boot/bootstrap/" ++ brick_profile ++ "/argon-update";
const flip_brick_profiles = "[\"" ++ paths.flip_profile_id ++ "\", \"" ++ brick_profile ++ "\"]";
const flip_brick_bootstrap = [_][]const u8{ flip_helper, brick_helper, "boot/argon-supervisor", ".tmp_update/runtime.sh", "System/starts/00-argon.sh" };
const flip_brick_payloads = [_]Payload{
    .{ .path = "runtime.sqfs", .data = "hsqs flip and brick", .mode = 0o644 },
    .{ .path = "devices.toml", .data = "[flip]\nprofile = \"" ++ paths.flip_profile_id ++ "\"\n\n[brick]\nprofile = \"" ++ brick_profile ++ "\"\n", .mode = 0o644 },
    .{ .path = flip_helper, .data = "flip helper", .mode = 0o755 },
    .{ .path = brick_helper, .data = "brick helper", .mode = 0o755 },
    .{ .path = "boot/argon-supervisor", .data = "release supervisor", .mode = 0o755 },
    .{ .path = ".tmp_update/runtime.sh", .data = "release blocker", .mode = 0o755 },
    .{ .path = "System/starts/00-argon.sh", .data = "#!/bin/sh\nbrick hook\n", .mode = 0o755 },
};
const flip_only_payloads = [_]Payload{
    .{ .path = "runtime.sqfs", .data = "hsqs flip only", .mode = 0o644 },
    .{ .path = "devices.toml", .data = "[flip]\nprofile = \"" ++ paths.flip_profile_id ++ "\"\n", .mode = 0o644 },
    .{ .path = flip_helper, .data = "flip-only helper", .mode = 0o755 },
    .{ .path = "boot/argon-supervisor", .data = "flip-only supervisor", .mode = 0o755 },
    .{ .path = ".tmp_update/runtime.sh", .data = "flip-only blocker", .mode = 0o755 },
    .{ .path = "boot/argon-early-start", .data = "flip-only early start", .mode = 0o755 },
    .{ .path = "boot/00-argon-miyoo-loop.ko", .data = "flip-only loop module", .mode = 0o644 },
    .{ .path = "boot/10-argon-early.ko", .data = "flip-only early module", .mode = 0o644 },
};

fn brickEngine(card: []const u8) subject.Engine {
    var engine = releaseEngine(card);
    engine.profile = brick_profile;
    return engine;
}

test "brick helper installs a format 4 release listing its profile" {
    var tmp = std.testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    var root_buf: [std.fs.max_path_bytes]u8 = undefined;
    const root = root_buf[0..try tmp.dir.realPath(std.testing.io, &root_buf)];
    const card = try std.fmt.allocPrint(std.testing.allocator, "{s}/card", .{root});
    defer std.testing.allocator.free(card);
    try writeReleaseArchive(tmp.dir, "1.3.0", flip_brick_profiles, &flip_brick_bootstrap, &flip_brick_payloads);
    var engine = brickEngine(card);
    try std.testing.expectEqual(subject.RunResult.committed, try engine.run());
    try expectCardFile(tmp.dir, ".updates/active-version", "1.3.0\n");
    try expectCardFile(tmp.dir, "System/starts/00-argon.sh", "#!/bin/sh\nbrick hook\n");
    const hook = try tmp.dir.statFile(std.testing.io, "card/System/starts/00-argon.sh", .{});
    try std.testing.expectEqual(@as(u32, 0o755), @as(u32, @intCast(hook.permissions.toMode() & 0o777)));
}

test "flip helper installs the Flip-only format 3 fixture" {
    var tmp = std.testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    var root_buf: [std.fs.max_path_bytes]u8 = undefined;
    const root = root_buf[0..try tmp.dir.realPath(std.testing.io, &root_buf)];
    const card = try std.fmt.allocPrint(std.testing.allocator, "{s}/card", .{root});
    defer std.testing.allocator.free(card);
    try writeFlipOnlyArchive(tmp.dir, "1.4.0", &flip_only_payloads);
    var engine = releaseEngine(card);
    try std.testing.expectEqual(subject.RunResult.committed, try engine.run());
    try expectCardFile(tmp.dir, ".updates/active-version", "1.4.0\n");
}

test "brick helper rejects a format 3 release" {
    var tmp = std.testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    var root_buf: [std.fs.max_path_bytes]u8 = undefined;
    const root = root_buf[0..try tmp.dir.realPath(std.testing.io, &root_buf)];
    const card = try std.fmt.allocPrint(std.testing.allocator, "{s}/card", .{root});
    defer std.testing.allocator.free(card);
    try writeReleaseArchive(tmp.dir, "1.3.0", flip_brick_profiles, &flip_brick_bootstrap, &flip_brick_payloads);
    var engine = brickEngine(card);
    try std.testing.expectEqual(subject.RunResult.committed, try engine.run());
    try writeFlipOnlyArchive(tmp.dir, "1.4.0", &flip_only_payloads);
    try std.testing.expectEqual(subject.RunResult.rejected, try engine.run());
    try expectCardFile(tmp.dir, ".updates/active-version", "1.3.0\n");
    for (flip_brick_payloads[2..]) |payload| try expectCardFile(tmp.dir, payload.path, payload.data);
    const quarantined = try tmp.dir.openFile(std.testing.io, "card/.updates/rejected/argon.zip", .{});
    quarantined.close(std.testing.io);
}

test "format 4 install logs each stage with elapsed time" {
    var tmp = std.testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    var root_buf: [std.fs.max_path_bytes]u8 = undefined;
    const root = root_buf[0..try tmp.dir.realPath(std.testing.io, &root_buf)];
    const card = try std.fmt.allocPrint(std.testing.allocator, "{s}/card", .{root});
    defer std.testing.allocator.free(card);
    try writeReleaseArchive(tmp.dir, "1.3.0", flip_brick_profiles, &flip_brick_bootstrap, &flip_brick_payloads);
    const log_file = try tmp.dir.createFile(std.testing.io, "updater.log", .{});
    var engine = brickEngine(card);
    engine.log_file = log_file;
    try std.testing.expectEqual(subject.RunResult.committed, try engine.run());
    log_file.close(std.testing.io);
    const log = try tmp.dir.readFileAlloc(std.testing.io, "updater.log", std.testing.allocator, std.Io.Limit.limited(4096));
    defer std.testing.allocator.free(log);

    const expected = [_][]const u8{ "checking_package", "verifying_release", "installing_files", "activating_release", "ready_to_launch" };
    var lines = std.mem.splitScalar(u8, log, '\n');
    var next: usize = 0;
    while (lines.next()) |line| {
        if (next == expected.len) break;
        var prefix_buf: [64]u8 = undefined;
        const prefix = try std.fmt.bufPrint(&prefix_buf, "stage: {s} +", .{expected[next]});
        if (!std.mem.startsWith(u8, line, prefix)) continue;
        try std.testing.expect(std.mem.endsWith(u8, line, " ms"));
        next += 1;
    }
    try std.testing.expectEqual(expected.len, next);
}
