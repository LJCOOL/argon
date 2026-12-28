//! Exercises art schedule behavior and regression cases.

const subject = @import("art_schedule.zig");
const ArtSchedule = subject.ArtSchedule;
const artWindowIsResolved = subject.TestAccess.artWindowIsResolved;
const art_mod = subject.TestAccess.art_mod;
const art_worker_mod = subject.TestAccess.art_worker_mod;
const browse = subject.TestAccess.browse;
const fast_scroll = subject.TestAccess.fast_scroll;
const identityHash = subject.TestAccess.identityHash;
const input_dispatch = subject.TestAccess.input_dispatch;
const std = @import("std");

const argon_mod = @import("systems");

test "identity hash separates adjacent path parts" {
    try std.testing.expect(identityHash(&.{ "ab", "c" }) != identityHash(&.{ "a", "bc" }));
}

test "artwork window requires every requested slot" {
    const TestCache = struct {
        pixels: [7]bool,

        /// Reports whether the configured artwork phase is resolved.
        pub fn isResolved(self: *const @This(), index: usize, file_path: []const u8) bool {
            _ = file_path;
            return self.pixels[index];
        }
    };

    var system: argon_mod.System = undefined;
    var test_roms = [_]browse.RomEntry{
        .{ .display_name = @constCast("A"), .file_path = @constCast("/a"), .system = &system, .is_bundle = false },
        .{ .display_name = @constCast("B"), .file_path = @constCast("/b"), .system = &system, .is_bundle = false },
        .{ .display_name = @constCast("C"), .file_path = @constCast("/c"), .system = &system, .is_bundle = false },
        .{ .display_name = @constCast("D"), .file_path = @constCast("/d"), .system = &system, .is_bundle = false },
        .{ .display_name = @constCast("E"), .file_path = @constCast("/e"), .system = &system, .is_bundle = false },
        .{ .display_name = @constCast("F"), .file_path = @constCast("/f"), .system = &system, .is_bundle = false },
        .{ .display_name = @constCast("G"), .file_path = @constCast("/g"), .system = &system, .is_bundle = false },
    };
    var cache = TestCache{ .pixels = .{ true, true, true, true, true, true, false } };
    try std.testing.expect(!artWindowIsResolved(&cache, &test_roms, 3));
}

test "artwork polling waits for neighbors and resolves missing covers without reposting" {
    var system: argon_mod.System = undefined;
    var roms = [_]browse.RomEntry{
        .{ .display_name = @constCast("A"), .file_path = @constCast("/a.gb"), .system = &system, .is_bundle = false },
        .{ .display_name = @constCast("B"), .file_path = @constCast("/b.gb"), .system = &system, .is_bundle = false },
        .{ .display_name = @constCast("C"), .file_path = @constCast("/c.gb"), .system = &system, .is_bundle = false },
    };
    var ctx: input_dispatch.Ctx = undefined;
    ctx.screen = .{ .rom_browse = .{
        .consoles = &.{},
        .console_selected = 0,
        .console_scroll = 0,
        .roms = &roms,
        .selected = 1,
        .scroll = 0,
        .is_recents = false,
    } };
    var worker = art_worker_mod.ArtWorker{ .io = std.testing.io };
    var cache = art_mod.ArtCache.init(std.testing.allocator);
    defer cache.deinit();
    var schedule = ArtSchedule{};
    const rapid = fast_scroll.State{ .active = true, .direction = .right };
    schedule.prepare(&ctx, rapid, &worker, .{ .cache = &cache, .identity = .{} });
    const request = worker.ring[0];
    try std.testing.expect(schedule.pending());
    cache.installUnavailable(&cache.entries[0], 1, roms[1].file_path, .missing);
    schedule.prepare(&ctx, rapid, &worker, .{ .cache = &cache, .identity = request.art.identity });
    try std.testing.expect(schedule.pending());
    cache.installUnavailable(&cache.entries[1], 0, roms[0].file_path, .missing);
    cache.installUnavailable(&cache.entries[2], 2, roms[2].file_path, .missing);
    schedule.prepare(&ctx, rapid, &worker, .{ .cache = &cache, .identity = request.art.identity });
    try std.testing.expect(!schedule.pending());
    try std.testing.expectEqual(@as(u64, 1), schedule.next_request_id);
    try std.testing.expect(!request.art.selected_only);
}

test "artwork requests cover twelve neighbors and follow direction reversals" {
    var system: argon_mod.System = undefined;
    var roms: [27]browse.RomEntry = undefined;
    var paths: [27][24]u8 = undefined;
    for (&roms, &paths, 0..) |*rom, *path, index| {
        rom.* = .{
            .display_name = @constCast("Cover"),
            .file_path = try std.fmt.bufPrint(path, "/cover-{d}.gb", .{index}),
            .system = &system,
            .is_bundle = false,
        };
    }
    var ctx: input_dispatch.Ctx = undefined;
    ctx.screen = .{ .rom_browse = .{
        .consoles = &.{},
        .console_selected = 0,
        .console_scroll = 0,
        .roms = &roms,
        .selected = 12,
        .scroll = 0,
        .is_recents = false,
    } };
    var worker = art_worker_mod.ArtWorker{ .io = std.testing.io };
    var cache = art_mod.ArtCache.init(std.testing.allocator);
    defer cache.deinit();
    var schedule = ArtSchedule{};
    schedule.prepare(&ctx, .{ .active = true, .direction = .right }, &worker, .{ .cache = &cache, .identity = .{} });
    const first = worker.ring[0].art;
    var valid: usize = 0;
    for (first.entries) |entry| {
        if (entry.valid) valid += 1;
    }
    try std.testing.expectEqual(@as(usize, 25), valid);
    try std.testing.expectEqual(@as(usize, 0), first.entries[0].rom_index);
    try std.testing.expectEqual(@as(usize, 24), first.entries[24].rom_index);
    try std.testing.expect(first.prefetch_forward);
    try std.testing.expect(!first.selected_only);

    ctx.screen.rom_browse.selected = 11;
    schedule.prepare(&ctx, .{ .active = true, .direction = .left }, &worker, .{ .cache = &cache, .identity = .{} });
    const second = worker.ring[1].art;
    try std.testing.expect(!second.prefetch_forward);
    try std.testing.expect(!second.entries[24].valid);
    try std.testing.expectEqual(@as(usize, 23), second.entries[23].rom_index);

    ctx.screen.rom_browse.selected = 12;
    schedule.prepare(&ctx, .{}, &worker, .{ .cache = &cache, .identity = .{} });
    try std.testing.expect(worker.ring[2].art.prefetch_forward);
}
