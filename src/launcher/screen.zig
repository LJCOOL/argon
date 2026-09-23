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
    .{ .name = "Button Layout", .description = "Choose face button layout" },
};

/// Names displayed by the button-layout selector.
pub const button_layout_options = [_][]const u8{ "Nintendo", "PlayStation" };

/// Reports theme loading result.
pub const ThemeLoadResult = enum(u2) {
    loaded,
    missing,
    empty,
};

/// Borrows source screen data for Save States operations.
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

/// Owns slots and borrows source screen data.
pub const SaveState = struct {
    /// Caller screen snapshot.
    caller: CallerSnapshot,
    /// Selected slot index.
    selected_slot: usize,
    /// Slot-list scroll position.
    scroll: usize,
    /// Tracks whether the Save States view has aligned the shared coverflow position.
    coverflow_position_initialized: bool = true,

    /// Allocated slot entries.
    slots: []SlotEntry,
};

/// Holds screen payloads; deinitOwned releases only explicitly owned allocations.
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
        /// ROM projection; ownership follows roms_owned.
        roms: []browse.RomEntry,
        /// Whether the ROM projection is allocator-owned.
        roms_owned: bool = false,
        /// Selected ROM index.
        selected: usize,
        /// ROM-list scroll position.
        scroll: usize,
        /// Recent-list selection flag.
        is_recents: bool = false,
        /// Flat-root ROM projection; ownership follows root_roms_owned.
        root_roms: ?[]browse.RomEntry = null,
        /// Whether the flat-root ROM projection is allocator-owned.
        root_roms_owned: bool = false,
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
    },
    button_layout: struct {
        /// Selected button-layout row.
        selected: usize,
        /// Button-layout row scroll position.
        scroll: usize,
    },
    theme_browser: struct {
        /// Selected theme index.
        selected: usize,
        /// Theme-list scroll position.
        scroll: usize,
        /// Allocated theme entries; ownership follows themes_owned.
        themes: []toml.Theme,
        /// Whether the theme entries are allocator-owned.
        themes_owned: bool = false,
        /// Theme loading result.
        load_result: ThemeLoadResult,
    },
    /// Save-state browser payload.
    save_browser: SaveState,

    /// Releases owned screen resources while preserving borrowed projections.
    pub fn deinitOwned(self: *Screen, allocator: std.mem.Allocator) void {
        switch (self.*) {
            .console_list, .system_settings, .button_layout => {},
            .rom_browse => |*state| {
                if (state.roms_owned) {
                    browse.freeRomList(allocator, state.roms);
                    state.roms = &.{};
                    state.roms_owned = false;
                }
                if (state.root_roms_owned) {
                    if (state.root_roms) |root_roms| browse.freeRomList(allocator, root_roms);
                    state.root_roms = null;
                    state.root_roms_owned = false;
                }
            },
            .theme_browser => |*state| {
                if (state.themes_owned) {
                    toml.freeThemes(allocator, state.themes);
                    state.themes = &.{};
                    state.themes_owned = false;
                }
            },
            .save_browser => |*state| {
                allocator.free(state.slots);
                state.slots = &.{};
            },
        }
    }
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
