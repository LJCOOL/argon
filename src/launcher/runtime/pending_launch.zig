//! Materializes stable launcher game-launch requests.

const std = @import("std");
const argon_mod = @import("systems");
const autosave = @import("autosave");
const ctx_mod = @import("input_dispatch");
const game_launch = @import("game_launch");

const LaunchRequest = @TypeOf(@as(ctx_mod.Intent, undefined).launch);

/// Owns one stable launch request until runner execution completes.
pub const PendingLaunch = struct {
    /// Identifies the request variant preserved by this value.
    pub const Source = enum {
        explicit,
        autosave,
    };

    /// Identifies the selected system metadata.
    source: Source,
    /// Points to system metadata owned by the launcher context.
    system: *const argon_mod.System,
    /// Stores the resolved runner ROM path and its sentinel.
    rom_path_buf: [std.fs.max_path_bytes + 1]u8 = undefined,
    /// Counts copied ROM path bytes excluding the sentinel.
    rom_path_len: usize = 0,
    /// Requests automatic core state loading.
    autoload: bool = true,
    /// Requests preserving the current autosave in Restore.
    capture_restore: bool = false,

    /// Materializes a request without retaining borrowed path storage.
    pub fn fromRequest(
        allocator: std.mem.Allocator,
        io: std.Io,
        systems: []const argon_mod.System,
        request: LaunchRequest,
    ) ?PendingLaunch {
        return switch (request) {
            .explicit => |explicit| materialize(
                allocator,
                io,
                explicit.system,
                explicit.rom_path,
                .{
                    .source = .explicit,
                    .system = explicit.system,
                    .autoload = explicit.autoload,
                    .capture_restore = explicit.capture_restore,
                },
            ),
            .autosave => |autosave_identity| {
                const system = for (systems) |*candidate| {
                    if (std.ascii.eqlIgnoreCase(autosave_identity.system_tag, candidate.tag)) break candidate;
                } else return null;

                return materialize(
                    allocator,
                    io,
                    system,
                    autosave_identity.rom_path,
                    .{
                        .source = .autosave,
                        .system = system,
                    },
                );
            },
        };
    }

    /// Returns the copied sentinel-terminated runner ROM path.
    pub fn romPath(self: *const PendingLaunch) [:0]const u8 {
        return self.rom_path_buf[0..self.rom_path_len :0];
    }

    /// Returns the canonical identity used by autosave persistence.
    pub fn identity(self: *const PendingLaunch) autosave.Identity {
        return .{ .system_tag = self.system.tag, .rom_path = self.romPath() };
    }
};

const Materialized = struct {
    source: PendingLaunch.Source,
    system: *const argon_mod.System,
    autoload: bool = true,
    capture_restore: bool = false,
};

fn materialize(
    allocator: std.mem.Allocator,
    io: std.Io,
    system: *const argon_mod.System,
    rom_path: []const u8,
    metadata: Materialized,
) ?PendingLaunch {
    var resolved_path_buf: [std.fs.max_path_bytes + 1]u8 = undefined;
    const resolved_path = game_launch.resolveRunnerRomPath(allocator, io, system, rom_path, &resolved_path_buf) orelse return null;

    var pending = PendingLaunch{
        .source = metadata.source,
        .system = metadata.system,
        .autoload = metadata.autoload,
        .capture_restore = metadata.capture_restore,
    };
    if (resolved_path.len >= pending.rom_path_buf.len) return null;
    @memcpy(pending.rom_path_buf[0..resolved_path.len], resolved_path);
    pending.rom_path_buf[resolved_path.len] = 0;
    pending.rom_path_len = resolved_path.len;
    return pending;
}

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
