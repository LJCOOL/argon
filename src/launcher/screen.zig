//! Defines screens, snapshots, and monotonic timing.

const std = @import("std");
const clock = @import("clock");
const browse = @import("browse");
const toml = @import("toml");
const dev_screenshot = @import("dev_screenshot");

/// Visible settings entry.
pub const SettingsEntry = struct {
    /// Displayed setting name.
    name: []const u8,
    /// Displayed setting description.
    description: []const u8,
};

/// Lists built-in preferences alphabetically, with developer-only UI Scale last.
pub const system_settings_entries = [_]SettingsEntry{
    .{ .name = "Animations", .description = "Enable or disable interface animations" },
    .{ .name = "Button Layout", .description = "Choose face button layout" },
    .{ .name = "Font", .description = "Choose interface font" },
    .{ .name = "Theme", .description = "Change theme colours" },
    .{ .name = "UI Scale", .description = "Choose interface size" },
};

/// Returns preferences entries, including UI scale only in developer mode.
pub fn systemSettingsEntries() []const SettingsEntry {
    const dev_mode = dev_screenshot.devModeEnabled();
    return system_settings_entries[0..if (dev_mode) system_settings_entries.len else system_settings_entries.len - 1];
}

/// Names displayed by the button-layout selector.
pub const button_layout_options = [_][]const u8{ "Nintendo", "PlayStation" };

/// Names displayed by the animation selector.
pub const animation_options = [_][]const u8{ "On", "Off" };

/// Reports theme loading result.
pub const ThemeLoadResult = enum(u2) {
    loaded,
    missing,
    empty,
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
    font: struct {
        /// Selects a bundled font row.
        selected: usize,
        /// Tracks the visible font rows.
        scroll: usize,
    },
    animations: struct {
        /// Selects On or Off.
        selected: usize,
        /// Tracks the visible option rows.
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
    /// Releases owned screen resources while preserving borrowed projections.
    pub fn deinitOwned(self: *Screen, allocator: std.mem.Allocator) void {
        switch (self.*) {
            .console_list, .system_settings, .button_layout, .animations, .font => {},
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
        }
    }
};

/// Returns monotonic nanoseconds for frame scheduling.
pub fn getMonotonicNs() i64 {
    return clock.monotonicNsSigned();
}

var ui_clock_override: ?i64 = null;

/// Returns the time UI animations read: the recording clock while a take is recording, otherwise
/// monotonic time. Frame-loop thread only.
pub fn uiNowNs() i64 {
    return ui_clock_override orelse getMonotonicNs();
}

/// Pins `uiNowNs` to a simulated time, or restores monotonic time with null. Frame-loop thread only.
pub fn setUiClock(now_ns: ?i64) void {
    ui_clock_override = now_ns;
}

/// Names displayed by the font selector.
pub const font_options = [_][]const u8{ "Exo 2", "Roboto", "Iosevka" };
