//! Provides scripted runner seams for tests.
const std = @import("std");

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
