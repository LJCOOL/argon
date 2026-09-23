//! Provides scripted runner seams for tests.
const std = @import("std");
const device = @import("device");
const core_frame = @import("core_frame");
const osd = @import("osd");
const display_effect = @import("display_effect");

/// Matches the runner compositor settings accepted by the launcher.
pub const CorePreviewSettings = struct {
    scale_mode: osd.ScaleMode,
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

/// Matches the production Restore bitmap position.
pub const restore_slot_bit: u7 = 99;

/// Supplies the canned manual-slot bitmap.
pub var canned_slots_bitmap: u128 = 0;

/// Supplies the canned save result.
pub var last_save_result: bool = true;

/// Reports the automatic-save result for production launcher host tests.
pub const RunResult = struct {
    /// Indicates whether the automatic savestate was written.
    autosave_saved: bool = false,
};

/// Returns the scripted slot bitmap.
pub fn enumerateManualSlots(slot_dir_path: [:0]const u8) u128 {
    _ = slot_dir_path;
    return canned_slots_bitmap;
}

/// Returns scripted save result without writes.
pub fn saveManualSlot(
    allocator: std.mem.Allocator,
    src_auto_path: [:0]const u8,
    src_ss_path: [:0]const u8,
    slot_dir_path: [:0]const u8,
    slot_num: u8,
) bool {
    _ = allocator;
    _ = src_auto_path;
    _ = src_ss_path;
    _ = slot_dir_path;
    _ = slot_num;
    return last_save_result;
}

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

/// Preserves deletion calls without filesystem effects.
pub fn deleteManualSlot(slot_dir_path: [:0]const u8, slot_num: u8) void {
    _ = slot_dir_path;
    _ = slot_num;
}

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
