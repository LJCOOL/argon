//! Maps physical face buttons to launcher actions.

const std = @import("std");
const device = @import("device");
const input = @import("input");
const platform = @import("toml");

/// Selects the physical face-button convention.
pub const ButtonLayout = enum {
    nintendo,
    playstation,
};

/// Names the launcher action represented by a face button.
pub const Action = enum {
    confirm,
    back,
    secondary,
    auxiliary,
};

/// Names physical face buttons used by runner settings actions.
pub const FaceButton = enum {
    a,
    b,
    x,
    y,
};

/// Converts a setting value, defaulting unknown values to Nintendo.
pub fn fromString(value: []const u8) ButtonLayout {
    return if (std.mem.eql(u8, value, "playstation")) .playstation else .nintendo;
}

/// Returns the configuration spelling for a button layout.
pub fn toString(layout: ButtonLayout) []const u8 {
    return switch (layout) {
        .nintendo => "nintendo",
        .playstation => "playstation",
    };
}

fn parseLegacySetting(content: []const u8, key: []const u8) ?[]const u8 {
    var lines = std.mem.splitScalar(u8, content, '\n');
    while (lines.next()) |raw_line| {
        const line = std.mem.trim(u8, raw_line, " \t\r");
        if (line.len == 0 or line[0] == '#' or line[0] == '[') continue;
        const eq_idx = std.mem.indexOfScalar(u8, line, '=') orelse continue;
        const existing_key = std.mem.trim(u8, line[0..eq_idx], " \t");
        if (!std.mem.eql(u8, existing_key, key)) continue;
        const value = std.mem.trim(u8, line[eq_idx + 1 ..], " \t\r");
        const unquoted = if (value.len >= 2 and value[0] == '"' and value[value.len - 1] == '"') value[1 .. value.len - 1] else value;
        return if (unquoted.len == 0) null else unquoted;
    }
    return null;
}

/// Parses the optional button layout setting from configuration content.
pub fn parseSetting(content: []const u8) ButtonLayout {
    const value = platform.parseStringSetting(content, "button_layout") orelse parseLegacySetting(content, "button_layout") orelse "nintendo";
    return fromString(value);
}

/// Normalizes a physical event to the launcher’s Nintendo face-button convention.
pub fn normalizeEvent(layout: ButtonLayout, event_value: input.InputEvent) input.InputEvent {
    if (layout == .nintendo or event_value.type != input.EV_KEY) return event_value;
    var result = event_value;
    result.code = switch (event_value.code) {
        device.config.KEY_A => device.config.KEY_B,
        device.config.KEY_B => device.config.KEY_A,
        device.config.KEY_X => device.config.KEY_Y,
        device.config.KEY_Y => device.config.KEY_X,
        else => event_value.code,
    };
    return result;
}

/// Returns the visible face-button label for a launcher action.
pub fn label(layout: ButtonLayout, action: Action) []const u8 {
    return switch (layout) {
        .nintendo => switch (action) {
            .confirm => "A",
            .back => "B",
            .secondary => "Y",
            .auxiliary => "X",
        },
        .playstation => switch (action) {
            .confirm => "×",
            .back => "○",
            .secondary => "△",
            .auxiliary => "□",
        },
    };
}

/// Returns the physical face button assigned to a logical action.
pub fn buttonForAction(layout: ButtonLayout, action: Action) FaceButton {
    return switch (layout) {
        .nintendo => switch (action) {
            .confirm => .a,
            .back => .b,
            .secondary => .y,
            .auxiliary => .x,
        },
        .playstation => switch (action) {
            .confirm => .b,
            .back => .a,
            .secondary => .x,
            .auxiliary => .y,
        },
    };
}

const ModuleTestOwner = @This();

/// Exposes required internals only to regression test builds.
pub const TestAccess = if (@import("builtin").is_test) struct {
    /// Provides the original declaration for regression tests.
    pub const device = ModuleTestOwner.device;
    /// Provides the original declaration for regression tests.
    pub const input = ModuleTestOwner.input;
} else struct {};
