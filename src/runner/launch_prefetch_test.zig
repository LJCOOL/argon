//! Exercises launch prefetch claiming and release paths.
const std = @import("std");
const subject = @import("rom/launch_prefetch.zig");

const missing_core: subject.Request = .{
    .core_name = "missing",
    .core_so_path = "/nonexistent/missing_libretro.so",
    .rom_path = "/nonexistent/game.gb",
    .rom_extensions = &.{".gb"},
};

test "missing core yields no claim" {
    var prefetch: subject.Prefetch = .{};
    defer prefetch.deinit();
    prefetch.start(std.testing.allocator, std.testing.io, missing_core);
    prefetch.join();
    try std.testing.expect(prefetch.claim(missing_core.core_so_path, missing_core.rom_path) == null);
}

test "claim before worker finishes joins first" {
    var prefetch: subject.Prefetch = .{};
    defer prefetch.deinit();
    prefetch.start(std.testing.allocator, std.testing.io, missing_core);
    try std.testing.expect(prefetch.claim(missing_core.core_so_path, missing_core.rom_path) == null);
    prefetch.join();
}

test "deinit without claim releases everything" {
    var prefetch: subject.Prefetch = .{};
    prefetch.start(std.testing.allocator, std.testing.io, missing_core);
    prefetch.deinit();
}

test "claim is one-shot" {
    var prefetch: subject.Prefetch = .{};
    defer prefetch.deinit();
    prefetch.start(std.testing.allocator, std.testing.io, missing_core);
    _ = prefetch.claim(missing_core.core_so_path, missing_core.rom_path);
    try std.testing.expect(prefetch.claim(missing_core.core_so_path, missing_core.rom_path) == null);
}

test "unstarted prefetch claims nothing" {
    var prefetch: subject.Prefetch = .{};
    defer prefetch.deinit();
    try std.testing.expect(prefetch.claim(missing_core.core_so_path, missing_core.rom_path) == null);
}
