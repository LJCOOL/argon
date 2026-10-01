//! Exercises input map behavior and regression cases.

const subject = @import("input_map.zig");
const ButtonLayout = subject.ButtonLayout;
const buttonForAction = subject.buttonForAction;
const device = subject.TestAccess.device;
const input = subject.TestAccess.input;
const normalizeEvent = subject.normalizeEvent;
const parseSetting = subject.parseSetting;
const std = @import("std");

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

test "button layout parser accepts a legacy value after a system section" {
    const content = "[GBA]\nscale_mode = \"fit\"\nbutton_layout = \"playstation\"\n";
    try std.testing.expectEqual(ButtonLayout.playstation, parseSetting(content));
}

fn event(code: u16, value: i32) input.InputEvent {
    return .{ .time_sec = 0, .time_usec = 0, .type = input.EV_KEY, .code = code, .value = value };
}
