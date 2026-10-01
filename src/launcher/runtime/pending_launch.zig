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

const ModuleTestOwner = @This();

/// Exposes required internals only to regression test builds.
pub const TestAccess = if (@import("builtin").is_test) struct {
    /// Provides the original declaration for regression tests.
    pub const LaunchRequest = ModuleTestOwner.LaunchRequest;
    /// Provides the original declaration for regression tests.
    pub const argon_mod = ModuleTestOwner.argon_mod;
    /// Provides the original declaration for regression tests.
    pub const ctx_mod = ModuleTestOwner.ctx_mod;
} else struct {};
