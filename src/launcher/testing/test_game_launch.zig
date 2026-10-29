//! Provides scripted launcher seams for tests.
const std = @import("std");
const autosave = @import("autosave");
const osd = @import("osd");
const input_map = @import("input_map");

/// Describes explicit, marker, or autosave launch input.
pub const LaunchSpec = union(enum) {
    /// Carries explicit system and ROM inputs.
    explicit: struct {
        /// Target system metadata.
        system: *const @import("systems").System,
        /// ROM or bundle path.
        rom_path: []const u8,
        /// Automatic core-loading request.
        autoload: bool,
        /// Preserves the current autosave in Restore before launching.
        capture_restore: bool = false,
    },
    /// Carries validated marker launch input.
    from_marker: ValidatedMarker,
    /// Carries a validated latest-autosave identity.
    from_autosave: autosave.Identity,
};

/// Contains a validated system tag and ROM path.
pub const ValidatedMarker = struct {
    /// Validated system tag.
    tag: []const u8,
    /// Validated ROM path.
    rom: []const u8,
};

/// Classifies the latest scripted launch request.
pub const LaunchKind = enum {
    explicit,
    marker,
    autosave,
};

/// Captures launch classification and its requested identity.
pub const LaunchCall = struct {
    /// Identifies whether the request was explicit, marker, or autosave.
    kind: LaunchKind,
    /// Identifies the requested system and ROM paths.
    identity: autosave.Identity,
};

/// Counts prefetch releases for assertions.
pub const Prefetch = struct {
    /// Counts deinit calls.
    deinit_calls: usize = 0,

    /// Records one release.
    pub fn deinit(self: *Prefetch) void {
        self.deinit_calls += 1;
    }
};

/// Captures the latest prefetched ROM path.
pub var last_prefetch_rom: ?[]const u8 = null;

/// Captures whether the latest launch received a prefetch.
pub var last_launch_had_prefetch: bool = false;

/// Records the ROM path without starting work.
pub fn startPrefetch(prefetch: *Prefetch, allocator: std.mem.Allocator, io: std.Io, system: *const @import("systems").System, rom_path: []const u8) void {
    _ = prefetch;
    _ = allocator;
    _ = io;
    _ = system;
    last_prefetch_rom = rom_path;
}

/// Next scripted banner result.
pub var next_banner: ?[]const u8 = null;

/// Next scripted marker result.
pub var next_validated: ?ValidatedMarker = null;

/// Captures the latest scripted launch request.
pub var last_launch_call: ?LaunchCall = null;

/// Captures the latest theme accent passed through the launch seam.
pub var last_theme_accent: ?u32 = null;

/// Counts requested Restore snapshots.
pub var restore_save_calls: usize = 0;
/// Returns queued marker slices backed by caller buffers; rejects absent or oversized values.
pub fn readValidatedMarker(_: []const @import("systems").System, tag_buf: []u8, rom_buf: []u8) ?ValidatedMarker {
    const marker = next_validated orelse return null;
    if (marker.tag.len > tag_buf.len or marker.rom.len > rom_buf.len) return null;
    @memcpy(tag_buf[0..marker.tag.len], marker.tag);
    @memcpy(rom_buf[0..marker.rom.len], marker.rom);
    return .{ .tag = tag_buf[0..marker.tag.len], .rom = rom_buf[0..marker.rom.len] };
}

/// Uses queued globals without I/O, writes banner, returns GB/x without one or queued validation otherwise, then clears both queues.
pub fn launchGame(
    allocator: std.mem.Allocator,
    io: std.Io,
    systems: []const @import("systems").System,
    in_fd_int: i32,
    theme_bg: u32,
    theme_fg: u32,
    theme_accent: u32,
    button_layout: input_map.ButtonLayout,
    banner_out: *?[]const u8,
    spec: LaunchSpec,
    prefetch: ?*Prefetch,
) ?ValidatedMarker {
    last_launch_had_prefetch = prefetch != null;
    _ = allocator;
    _ = io;
    _ = systems;
    _ = in_fd_int;
    _ = theme_bg;
    _ = theme_fg;
    _ = button_layout;
    last_theme_accent = theme_accent;
    switch (spec) {
        .explicit => |e| {
            last_launch_call = .{ .kind = .explicit, .identity = .{ .system_tag = e.system.tag, .rom_path = e.rom_path } };
            if (e.capture_restore) restore_save_calls += 1;
        },
        .from_marker => |marker| {
            last_launch_call = .{ .kind = .marker, .identity = .{ .system_tag = marker.tag, .rom_path = marker.rom } };
        },
        .from_autosave => |identity| {
            last_launch_call = .{ .kind = .autosave, .identity = identity };
        },
    }

    banner_out.* = next_banner;

    const validated = if (next_banner == null) ValidatedMarker{ .tag = "GB", .rom = "x" } else next_validated;
    next_banner = null;
    next_validated = null;
    return validated;
}

/// Returns null without I/O, playlist generation, or caller-buffer changes.
pub fn generateM3u(
    allocator: std.mem.Allocator,
    io: std.Io,
    bundle_path: []const u8,
    folder_name: []const u8,
    system: *const @import("systems").System,
    m3u_path_buf: []u8,
) ?[:0]const u8 {
    _ = allocator;
    _ = io;
    _ = bundle_path;
    _ = folder_name;
    _ = system;
    _ = m3u_path_buf;
    return null;
}

/// Returns null without selecting an overlay or modifying the caller buffer.
pub fn selectOverlayPath(buf: []u8, system: *const @import("systems").System, scale_mode: osd.ScaleMode, overlay_index: usize) ?[:0]const u8 {
    _ = buf;
    _ = system;
    _ = scale_mode;
    _ = overlay_index;
    return null;
}

/// Accepts marker values without storing them or performing I/O.
pub fn writeLastGame(system_tag: []const u8, rom_path: []const u8) void {
    _ = system_tag;
    _ = rom_path;
}

/// Does nothing and performs no I/O.
pub fn clearLastGame() void {}
