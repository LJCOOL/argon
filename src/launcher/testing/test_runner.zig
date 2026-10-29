//! Provides scripted runner seams for tests.
const std = @import("std");
const device = @import("device");
const core_frame = @import("core_frame");
const osd = @import("osd");
const display_effect = @import("display_effect");

/// Matches the runner compositor settings accepted by the launcher.
pub const CorePreviewSettings = struct {
    scale_mode: osd.ScaleMode,
    /// Carries the shared Fit and Stretch filter.
    scaling_filter: osd.ScalingFilter = .nearest,
    aspect_ratio_override: ?[]const u8 = null,
    display_effect: display_effect.DisplayEffect = .off,
    overlay_path: ?[:0]const u8 = null,
};

/// Records the source frame and settings used for the latest host preview.
pub const PreviewCall = struct {
    frame_width: u32,
    frame_height: u32,
    frame_format: core_frame.PixelFormat,
    first_pixel_bytes: [4]u8,
    settings: CorePreviewSettings,
};

/// Supplies the most recent preview call made by launcher host tests.
pub var last_preview_call: ?PreviewCall = null;
/// Supplies the pixel value written by the scripted preview compositor.
pub var preview_fill: u32 = 0xff264870;
/// Supplies the scripted preview compositor result.
pub var preview_succeeds: bool = true;

/// Clears preview-compositor observations before a test.
pub fn resetPreviewTracking() void {
    last_preview_call = null;
    preview_fill = 0xff264870;
    preview_succeeds = true;
}

/// Records the launcher composition request and paints a deterministic frame.
pub fn renderCorePreviewWithSettings(
    allocator: std.mem.Allocator,
    destination: []u32,
    rect: anytype,
    frame: core_frame.FrameView,
    settings: CorePreviewSettings,
) bool {
    _ = allocator;
    _ = rect;
    var first_pixel_bytes = [_]u8{0} ** 4;
    @memcpy(first_pixel_bytes[0..@min(first_pixel_bytes.len, frame.pixels.len)], frame.pixels[0..@min(first_pixel_bytes.len, frame.pixels.len)]);
    last_preview_call = .{
        .frame_width = frame.width,
        .frame_height = frame.height,
        .frame_format = frame.format,
        .first_pixel_bytes = first_pixel_bytes,
        .settings = settings,
    };
    @memset(destination, preview_fill);
    return preview_succeeds;
}

/// Supplies the canned save result.
pub var last_save_result: bool = true;

/// Reports the automatic-save result for production launcher host tests.
pub const RunResult = struct {
    /// Indicates whether the automatic savestate was written.
    autosave_saved: bool = false,
    /// Matches archive launch failures returned by the production runner.
    launch_error: ?[]const u8 = null,
};

/// Copies the automatic state into Restore without filesystem effects.
pub fn saveRestoreSlot(
    allocator: std.mem.Allocator,
    src_auto_path: [:0]const u8,
    src_ss_path: [:0]const u8,
    slot_dir_path: [:0]const u8,
) bool {
    _ = allocator;
    _ = src_auto_path;
    _ = src_ss_path;
    _ = slot_dir_path;
    return last_save_result;
}

/// Runs no core and returns the default automatic-save result.
pub fn runGame(allocator: std.mem.Allocator, params: anytype) RunResult {
    _ = allocator;
    _ = params;
    return .{};
}

/// Mirrors the prefetch API without threads or I/O.
pub const launch_prefetch = struct {
    /// Mirrors the prefetch request fields.
    pub const Request = struct {
        /// Identifies the core.
        core_name: []const u8,
        /// Locates the core shared object.
        core_so_path: [:0]const u8,
        /// Locates the runner ROM path.
        rom_path: [:0]const u8,
        /// Lists system ROM extensions.
        rom_extensions: []const []const u8,
    };
    /// Stands in for a claimed core and ROM.
    pub const Claimed = struct {};
    /// Counts lifecycle calls for assertions.
    pub const Prefetch = struct {
        /// Counts started prefetches.
        start_calls: usize = 0,
        /// Counts claim attempts.
        claim_calls: usize = 0,

        /// Records a start request.
        pub fn start(self: *Prefetch, allocator: std.mem.Allocator, io: std.Io, request: Request) void {
            _ = allocator;
            _ = io;
            _ = request;
            self.start_calls += 1;
        }

        /// Records a claim and yields nothing.
        pub fn claim(self: *Prefetch, core_so_path: []const u8, rom_path: []const u8) ?Claimed {
            _ = core_so_path;
            _ = rom_path;
            self.claim_calls += 1;
            return null;
        }

        /// Releases nothing.
        pub fn deinit(self: *Prefetch) void {
            _ = self;
        }
    };
};

/// Reports whether shutdown was requested.
pub fn wasShutdownRequested() bool {
    return false;
}

/// Applies a pending headphone notification in host launcher tests.
pub fn synchronizeHeadphone(force: bool) void {
    _ = force;
}

/// Returns the cached headphone state in host launcher tests.
pub fn headphoneState() ?bool {
    return false;
}
