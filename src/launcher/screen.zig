//! Defines screens, snapshots, and monotonic timing.

const std = @import("std");
const builtin = @import("builtin");
const linux = std.os.linux;
const browse = @import("browse");
const toml = @import("platform");

/// Visible settings entry.
pub const SettingsEntry = struct {
    /// Displayed setting name.
    name: []const u8,
    /// Displayed setting description.
    description: []const u8,
};

/// Built-in system-settings entries.
pub const system_settings_entries = [_]SettingsEntry{
    .{ .name = "Theme", .description = "Change theme colours" },
};

/// Reports theme loading result.
pub const ThemeLoadResult = enum(u2) {
    loaded,
    missing,
    empty,
};

/// Borrows caller screen data for restoration.
pub const CallerSnapshot = struct {
    /// Caller screen kind.
    screen: enum { console_list, rom_browse },
    /// Borrowed console projection.
    consoles: []const browse.ConsoleEntry,
    /// Selected item index.
    selected: usize,
    /// Item scroll position.
    scroll: usize,
    /// Selected console index.
    console_selected: usize,
    /// Console scroll position.
    console_scroll: usize,
    /// Borrowed ROM projection.
    roms: []browse.RomEntry,

    /// Current animated position.
    current_pos: f32,
    /// Target animated position.
    target_pos: f32,
    /// Animation activity flag.
    animating: bool,
    /// Recent-list selection flag.
    is_recents: bool = false,
    /// Borrowed flat-root ROM projection.
    root_roms: ?[]browse.RomEntry = null,
    /// Flat-root selection index.
    root_selected: usize = 0,
    /// Flat-root scroll position.
    root_scroll: usize = 0,
};

/// Describes one save-state slot.
pub const SlotEntry = struct {
    /// One-based manual slot number, or zero for the Restore slot.
    slot_number: u8,
    /// Slot occupancy flag.
    is_occupied: bool,
    /// Identifies the automatically maintained Restore slot.
    is_restore: bool = false,
};

/// Owns slots and borrows caller screen data.
pub const SaveState = struct {
    /// Caller screen snapshot.
    caller: CallerSnapshot,
    /// Selected slot index.
    selected_slot: usize,
    /// Slot-list scroll position.
    scroll: usize,

    /// Allocated slot entries.
    slots: []SlotEntry,
};

/// Represents active screen and caller-owned collections.
pub const Screen = union(enum) {
    console_list: struct {
        /// Borrowed console projection.
        consoles: []const browse.ConsoleEntry,
        /// Selected console index.
        selected: usize,
        /// Console-list scroll position.
        scroll: usize,
    },
    rom_browse: struct {
        /// Borrowed console projection.
        consoles: []const browse.ConsoleEntry,
        /// Selected console index.
        console_selected: usize,
        /// Console-list scroll position.
        console_scroll: usize,
        /// Borrowed ROM projection.
        roms: []browse.RomEntry,
        /// Selected ROM index.
        selected: usize,
        /// ROM-list scroll position.
        scroll: usize,
        /// Recent-list selection flag.
        is_recents: bool = false,
        /// Borrowed flat-root ROM projection.
        root_roms: ?[]browse.RomEntry = null,
        /// Flat-root selection index.
        root_selected: usize = 0,
        /// Flat-root scroll position.
        root_scroll: usize = 0,
    },
    system_settings: struct {
        /// Selected setting index.
        selected: usize,
        /// Settings-list scroll position.
        scroll: usize,
        /// Caller screen snapshot.
        caller: CallerSnapshot,
    },
    theme_browser: struct {
        /// Selected theme index.
        selected: usize,
        /// Theme-list scroll position.
        scroll: usize,
        /// Allocated theme entries.
        themes: []toml.Theme,
        /// Theme loading result.
        load_result: ThemeLoadResult,
        /// Caller screen snapshot.
        caller: CallerSnapshot,
    },
    /// Save-state browser payload.
    save_browser: SaveState,
};

/// Returns monotonic nanoseconds for frame scheduling.
pub fn getMonotonicNs() i64 {
    if (comptime builtin.os.tag == .linux) {
        var ts: linux.timespec = undefined;
        _ = linux.clock_gettime(.MONOTONIC, &ts);
        return @as(i64, ts.sec) * 1_000_000_000 + @as(i64, ts.nsec);
    }
    var ts: std.c.timespec = undefined;
    _ = std.c.clock_gettime(.MONOTONIC, &ts);
    return @as(i64, ts.sec) * 1_000_000_000 + @as(i64, ts.nsec);
}
