//! Checks the copies of the profile names that cannot import `identity.zig`: shell, Python, TOML and the release layout.

const std = @import("std");
const release_layout = @import("release_layout");
const registry = @import("device_registry");

/// Describes one device the build knows; `start_script` is empty when the supervisor's default starts it.
const Device = struct { id: []const u8, profile: []const u8, start_script: []const u8 };

const devices = blk: {
    var list: [registry.device_ids.len]Device = undefined;
    for (&list, registry.device_ids, registry.profile_ids, registry.start_scripts) |*device, id, profile, script| {
        device.* = .{ .id = id, .profile = profile, .start_script = script };
    }
    break :blk list;
};

/// Holds the text of each checked file; `start_scripts` runs parallel to `devices`.
const Files = struct {
    devices_toml: []const u8,
    supervisor: []const u8,
    start_scripts: [devices.len][]const u8,
    verify_bundle: []const u8,
    dist_layout_test: []const u8,
};

const real_files: Files = .{
    .devices_toml = @embedFile("devices_toml"),
    .supervisor = @embedFile("supervisor"),
    .start_scripts = blk: {
        var texts: [devices.len][]const u8 = @splat("");
        for (&texts, devices) |*text, device| {
            if (device.start_script.len != 0) text.* = @embedFile(device.start_script);
        }
        break :blk texts;
    },
    .verify_bundle = @embedFile("verify_bundle"),
    .dist_layout_test = @embedFile("dist_layout_test"),
};

/// Returns one "<file>: <profile>" entry for each copy that omits a device or names an unknown one.
fn missing(allocator: std.mem.Allocator, files: Files, expected: []const Device) ![]const []const u8 {
    var problems: std.ArrayList([]const u8) = .empty;
    for (expected, 0..) |device, index| {
        const Check = struct { file: []const u8, text: []const u8, needle: []const u8 };
        const checks = [_]Check{
            .{ .file = "bootstrap/devices.toml", .text = files.devices_toml, .needle = try std.fmt.allocPrint(allocator, "[{s}]\nprofile = \"{s}\"\n", .{ device.id, device.profile }) },
            .{ .file = "bootstrap/argon-supervisor", .text = files.supervisor, .needle = try std.fmt.allocPrint(allocator, "\n    {s}) SYSTEM_LIBS=", .{device.profile}) },
            .{ .file = "tools/ci/verify_bundle.py", .text = files.verify_bundle, .needle = try std.fmt.allocPrint(allocator, "\"{s}\"", .{device.profile}) },
            .{ .file = "tools/ci/dist_layout_test.sh", .text = files.dist_layout_test, .needle = device.profile },
        };
        for (checks) |check| {
            if (std.mem.indexOf(u8, check.text, check.needle) == null) try report(allocator, &problems, check.file, device.profile);
        }
        if (device.start_script.len != 0) {
            const needle = try std.fmt.allocPrint(allocator, "\nARGON_PROFILE={s}\n", .{device.profile});
            if (std.mem.indexOf(u8, files.start_scripts[index], needle) == null) try report(allocator, &problems, device.start_script, device.profile);
        }
        if (index >= release_layout.profiles.len or !std.mem.eql(u8, release_layout.profiles[index].id, device.profile)) {
            try report(allocator, &problems, "tools/release_layout.zig profiles", device.profile);
        }
        const helper = try std.fmt.allocPrint(allocator, "boot/bootstrap/{s}/argon-update", .{device.profile});
        for (release_layout.bootstrap) |file| {
            if (std.mem.eql(u8, file.path, helper)) break;
        } else try report(allocator, &problems, "tools/release_layout.zig bootstrap", device.profile);
    }
    if (release_layout.profiles.len > expected.len) {
        for (release_layout.profiles[expected.len..]) |profile| try report(allocator, &problems, "tools/release_layout.zig profiles", profile.id);
    }
    var lines = std.mem.splitScalar(u8, files.devices_toml, '\n');
    while (lines.next()) |line| {
        if (!std.mem.startsWith(u8, line, "[")) continue;
        for (expected) |device| {
            if (std.mem.eql(u8, std.mem.trim(u8, line, "[]"), device.id)) break;
        } else try report(allocator, &problems, "bootstrap/devices.toml", line);
    }
    return problems.items;
}

fn report(allocator: std.mem.Allocator, problems: *std.ArrayList([]const u8), file: []const u8, name: []const u8) !void {
    try problems.append(allocator, try std.fmt.allocPrint(allocator, "{s}: {s}", .{ file, name }));
}

test "every copy of the profile names lists every device" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const problems = try missing(arena.allocator(), real_files, &devices);
    for (problems) |problem| std.debug.print("missing or unknown device in {s}\n", .{problem});
    try std.testing.expectEqual(@as(usize, 0), problems.len);
}

test "a device missing from devices.toml is named" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var files = real_files;
    files.devices_toml = "[flip]\nprofile = \"armv7-neon-gnueabihf-glibc217\"\n";
    const problems = try missing(arena.allocator(), files, &devices);
    try std.testing.expectEqual(@as(usize, 2), problems.len);
    try std.testing.expectEqualStrings("bootstrap/devices.toml: aarch64-gnu-glibc217", problems[0]);
}

test "an unknown devices.toml section and a wrong start script are named" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var files = real_files;
    files.devices_toml = real_files.devices_toml ++ "\n[other]\nprofile = \"x\"\n";
    files.start_scripts[1] = "\nARGON_PROFILE=x\n";
    const problems = try missing(arena.allocator(), files, &devices);
    try std.testing.expectEqual(@as(usize, 2), problems.len);
    try std.testing.expectEqualStrings("bootstrap/argon-brick-hook: aarch64-gnu-glibc217", problems[0]);
    try std.testing.expectEqualStrings("bootstrap/devices.toml: [other]", problems[1]);
}
