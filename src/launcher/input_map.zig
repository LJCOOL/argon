//! Maps physical face buttons to launcher actions.

const std = @import("std");
const device = @import("device");
const input = @import("input");
const platform = @import("platform");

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

/// Parses the optional button layout setting from configuration content.
pub fn parseSetting(content: []const u8) ButtonLayout {
    return fromString(platform.parseStringSetting(content, "button_layout") orelse "nintendo");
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

test "playstation normalizes physical face buttons to launcher actions" {
    try std.testing.expectEqual(device.config.KEY_B, normalizeEvent(.playstation, event(device.config.KEY_A, 1)).code);
    try std.testing.expectEqual(device.config.KEY_A, normalizeEvent(.playstation, event(device.config.KEY_B, 1)).code);
    try std.testing.expectEqual(device.config.KEY_Y, normalizeEvent(.playstation, event(device.config.KEY_X, 1)).code);
    try std.testing.expectEqual(device.config.KEY_X, normalizeEvent(.playstation, event(device.config.KEY_Y, 1)).code);
    const key_up = normalizeEvent(.playstation, event(device.config.KEY_A, 0));
    try std.testing.expectEqual(device.config.KEY_B, key_up.code);
    try std.testing.expectEqual(@as(i32, 0), key_up.value);
    const repeat = normalizeEvent(.playstation, event(device.config.KEY_A, 2));
    try std.testing.expectEqual(device.config.KEY_B, repeat.code);
    try std.testing.expectEqual(@as(i32, 2), repeat.value);
}

test "nintendo preserves every event code and value" {
    const source = event(device.config.KEY_X, 2);
    try std.testing.expectEqual(source.code, normalizeEvent(.nintendo, source).code);
    try std.testing.expectEqual(source.value, normalizeEvent(.nintendo, source).value);
}

test "button layout assigns physical face buttons to actions" {
    try std.testing.expectEqual(.a, buttonForAction(.nintendo, .confirm));
    try std.testing.expectEqual(.b, buttonForAction(.nintendo, .back));
    try std.testing.expectEqual(.y, buttonForAction(.nintendo, .secondary));
    try std.testing.expectEqual(.x, buttonForAction(.nintendo, .auxiliary));
    try std.testing.expectEqual(.b, buttonForAction(.playstation, .confirm));
    try std.testing.expectEqual(.a, buttonForAction(.playstation, .back));
    try std.testing.expectEqual(.x, buttonForAction(.playstation, .secondary));
    try std.testing.expectEqual(.y, buttonForAction(.playstation, .auxiliary));
}

fn event(code: u16, value: i32) input.InputEvent {
    return .{ .time_sec = 0, .time_usec = 0, .type = input.EV_KEY, .code = code, .value = value };
}
