//! Exercises osd settings behavior and regression cases.

const subject = @import("osd_settings.zig");
const DisplayEffect = subject.TestAccess.DisplayEffect;
const ScaleMode = subject.ScaleMode;
const SettingsFocus = subject.SettingsFocus;
const SettingsNavigationState = subject.SettingsNavigationState;
const applySettingsInput = subject.applySettingsInput;
const clampOverlayIndexForMode = subject.clampOverlayIndexForMode;
const isKnownScaleModeString = subject.isKnownScaleModeString;
const moveSettingsFocus = subject.moveSettingsFocus;
const nextOverlayIndex = subject.nextOverlayIndex;
const previousOverlayIndex = subject.previousOverlayIndex;
const scaleModeFromString = subject.scaleModeFromString;
const scaleModeLabel = subject.scaleModeLabel;
const scaleModeNext = subject.scaleModeNext;
const scaleModePrev = subject.scaleModePrev;
const scaleModeToString = subject.scaleModeToString;
const effectsAvailable = subject.effectsAvailable;
const resolveScaleMode = subject.resolveScaleMode;
const ScalingFilter = subject.ScalingFilter;
const std = @import("std");

test "DS layout navigates independently of the LCD effect" {
    const state: SettingsNavigationState = .{
        .focus = .effect,
        .scale_mode = .fit,
        .overlay_index = 0,
        .overlay_count = 1,
        .effect = .lcd,
        .system_tag = "DS",
        .native_effect = .lcd,
    };
    const focused = applySettingsInput(state, .down);
    try std.testing.expectEqual(SettingsFocus.ds_layout, focused.focus);
    const single = applySettingsInput(focused, .right);
    try std.testing.expectEqual(subject.DsLayout.single_screen, single.ds_layout);
    try std.testing.expectEqual(DisplayEffect.lcd, single.effect);
    try std.testing.expectEqual(subject.DsLayout.pip, applySettingsInput(single, .left).ds_layout);
    var other = state;
    other.system_tag = "GBA";
    try std.testing.expectEqual(SettingsFocus.effect, applySettingsInput(other, .down).focus);
}

test "DS layout restores saved values and defaults to PiP" {
    try std.testing.expectEqual(subject.DsLayout.single_screen, subject.DsLayout.fromString("single_screen"));
    try std.testing.expectEqual(subject.DsLayout.pip, subject.DsLayout.fromString("invalid"));
    try std.testing.expectEqual(subject.DsLayout.pip, subject.DsLayout.fromString("pip"));
    try std.testing.expectEqualStrings("single_screen", subject.DsLayout.single_screen.toString());
}

test "settings focus moves vertically without wrapping" {
    try std.testing.expectEqual(SettingsFocus.scaling, moveSettingsFocus(.scaling, .up));
    try std.testing.expectEqual(SettingsFocus.filter, moveSettingsFocus(.scaling, .down));
    try std.testing.expectEqual(SettingsFocus.filter, moveSettingsFocus(.overlay, .up));
    try std.testing.expectEqual(SettingsFocus.effect, moveSettingsFocus(.overlay, .down));
}

test "settings input changes only the focused value" {
    const initial = SettingsNavigationState{
        .focus = .scaling,
        .scale_mode = .fit,
        .overlay_index = 0,
        .overlay_count = 3,
        .effect = .off,
    };
    const scaling = applySettingsInput(initial, .right);
    try std.testing.expectEqual(SettingsFocus.scaling, scaling.focus);
    try std.testing.expectEqual(ScaleMode.integer, scaling.scale_mode);
    try std.testing.expectEqual(@as(usize, 0), scaling.overlay_index);

    const overlay = applySettingsInput(.{
        .focus = .overlay,
        .scale_mode = .integer,
        .overlay_index = 0,
        .overlay_count = 3,
        .effect = .off,
    }, .right);
    try std.testing.expectEqual(SettingsFocus.overlay, overlay.focus);
    try std.testing.expectEqual(ScaleMode.integer, overlay.scale_mode);
    try std.testing.expectEqual(@as(usize, 1), overlay.overlay_index);

    const disabled = applySettingsInput(.{
        .focus = .overlay,
        .scale_mode = .stretch,
        .overlay_index = 2,
        .overlay_count = 3,
        .effect = .off,
    }, .left);
    try std.testing.expectEqual(ScaleMode.stretch, disabled.scale_mode);
    try std.testing.expectEqual(@as(usize, 2), disabled.overlay_index);
}

test "settings focus includes effect and clamps at both ends" {
    try std.testing.expectEqual(SettingsFocus.effect, moveSettingsFocus(.overlay, .down));
    try std.testing.expectEqual(SettingsFocus.effect, moveSettingsFocus(.effect, .down));
    try std.testing.expectEqual(SettingsFocus.overlay, moveSettingsFocus(.effect, .up));
    try std.testing.expectEqual(SettingsFocus.scaling, moveSettingsFocus(.scaling, .up));
}

test "effect row hides for systems without a supported effect" {
    try std.testing.expectEqual(@as(usize, 3), subject.settingsRowCount("NES", .off));
    try std.testing.expectEqual(@as(usize, 4), subject.settingsRowCount("GBA", .lcd));
    try std.testing.expectEqual(@as(usize, 5), subject.settingsRowCount("DS", .lcd));
    const state = SettingsNavigationState{ .focus = .overlay, .scale_mode = .integer, .overlay_index = 0, .overlay_count = 0, .system_tag = "NES" };
    try std.testing.expectEqual(SettingsFocus.overlay, applySettingsInput(state, .down).focus);
}

test "settings input cycles effects for the selected system" {
    for ([_][]const u8{ "GBA", "NES" }, [_]DisplayEffect{ .lcd, .off }) |tag, expected| {
        const state = subject.SettingsNavigationState{
            .focus = .effect,
            .scale_mode = .integer,
            .overlay_index = 0,
            .overlay_count = 2,
            .native_effect = expected,
            .system_tag = tag,
        };
        const enabled = applySettingsInput(state, .right);
        try std.testing.expectEqual(expected, enabled.effect);
        try std.testing.expectEqual(DisplayEffect.off, applySettingsInput(enabled, .right).effect);
        try std.testing.expectEqual(expected, applySettingsInput(state, .left).effect);
    }
}

test "overlay index cycling wraps and handles empty choices" {
    try std.testing.expectEqual(@as(usize, 1), nextOverlayIndex(0, 3));
    try std.testing.expectEqual(@as(usize, 0), nextOverlayIndex(2, 3));
    try std.testing.expectEqual(@as(usize, 2), previousOverlayIndex(0, 3));
    try std.testing.expectEqual(@as(usize, 0), previousOverlayIndex(1, 3));
    try std.testing.expectEqual(@as(usize, 2), nextOverlayIndex(4, 3));
    try std.testing.expectEqual(@as(usize, 0), previousOverlayIndex(4, 3));
    try std.testing.expectEqual(@as(usize, 0), nextOverlayIndex(4, 0));
    try std.testing.expectEqual(@as(usize, 0), previousOverlayIndex(4, 0));
}

test "scaleModeFromString: canonical values" {
    try std.testing.expectEqual(ScaleMode.fit, scaleModeFromString("fit"));
    try std.testing.expectEqual(ScaleMode.integer, scaleModeFromString("integer"));
    try std.testing.expectEqual(ScaleMode.stretch, scaleModeFromString("stretch"));
}

test "scaleModeFromString: unknown junk defaults to fit" {
    try std.testing.expectEqual(ScaleMode.fit, scaleModeFromString("banana"));
    try std.testing.expectEqual(ScaleMode.fit, scaleModeFromString(""));
    try std.testing.expectEqual(ScaleMode.fit, scaleModeFromString("STRETCH"));
}

test "scaleModeToString: round-trips all three values" {
    try std.testing.expectEqualStrings("fit", scaleModeToString(.fit));
    try std.testing.expectEqualStrings("integer", scaleModeToString(.integer));
    try std.testing.expectEqualStrings("stretch", scaleModeToString(.stretch));
}

test "scaleModeLabel: UI labels" {
    try std.testing.expectEqualStrings("Fit", scaleModeLabel(.fit));
    try std.testing.expectEqualStrings("Integer", scaleModeLabel(.integer));
    try std.testing.expectEqualStrings("Stretch", scaleModeLabel(.stretch));
}

test "scaleModeNext: cycles forward with wrap" {
    try std.testing.expectEqual(ScaleMode.integer, scaleModeNext(.fit, false));
    try std.testing.expectEqual(ScaleMode.stretch, scaleModeNext(.integer, false));
    try std.testing.expectEqual(ScaleMode.fit, scaleModeNext(.stretch, false));
}

test "scaleModePrev: cycles backward with wrap" {
    try std.testing.expectEqual(ScaleMode.stretch, scaleModePrev(.fit, false));
    try std.testing.expectEqual(ScaleMode.fit, scaleModePrev(.integer, false));
    try std.testing.expectEqual(ScaleMode.integer, scaleModePrev(.stretch, false));
}

test "isKnownScaleModeString: canonical values only" {
    try std.testing.expect(isKnownScaleModeString("fit"));
    try std.testing.expect(isKnownScaleModeString("integer"));
    try std.testing.expect(isKnownScaleModeString("stretch"));
    try std.testing.expect(!isKnownScaleModeString("banana"));
    try std.testing.expect(!isKnownScaleModeString(""));
}

test "clampOverlayIndexForMode: stretch preserves, fit/integer reset out-of-range" {
    try std.testing.expectEqual(@as(usize, 3), clampOverlayIndexForMode(.stretch, 3, 2));
    try std.testing.expectEqual(@as(usize, 0), clampOverlayIndexForMode(.stretch, 0, 0));

    try std.testing.expectEqual(@as(usize, 2), clampOverlayIndexForMode(.fit, 2, 2));
    try std.testing.expectEqual(@as(usize, 0), clampOverlayIndexForMode(.integer, 0, 2));

    try std.testing.expectEqual(@as(usize, 0), clampOverlayIndexForMode(.fit, 3, 2));
    try std.testing.expectEqual(@as(usize, 0), clampOverlayIndexForMode(.integer, 5, 1));
}

test "fit and stretch share a filter while integer retains it without edits" {
    var state = SettingsNavigationState{ .focus = .filter, .scale_mode = .fit, .overlay_index = 0, .overlay_count = 1 };
    state = applySettingsInput(state, .right);
    try std.testing.expectEqual(subject.ScalingFilter.sharp_bilinear, state.filter);
    state.scale_mode = .stretch;
    state = applySettingsInput(state, .right);
    try std.testing.expectEqual(subject.ScalingFilter.bilinear, state.filter);
    state.scale_mode = .integer;
    const disabled = applySettingsInput(state, .right);
    try std.testing.expectEqual(subject.ScalingFilter.bilinear, disabled.filter);
    state.scale_mode = .fit;
    state = applySettingsInput(state, .right);
    try std.testing.expectEqual(subject.ScalingFilter.nearest, state.filter);
}

test "saved shimmerless selection migrates to sharp bilinear" {
    const migrated = subject.ScalingFilter.fromString("sharp_shimmerless");
    try std.testing.expectEqualStrings("Sharp Bilinear", migrated.label());
    try std.testing.expectEqualStrings("sharp_bilinear", migrated.toString());
}

test "effect row ignores left and right when effects are unavailable" {
    const state = SettingsNavigationState{
        .focus = .effect,
        .scale_mode = .fit,
        .filter = .sharp_bilinear,
        .overlay_index = 0,
        .overlay_count = 2,
        .effect = .crt,
        .system_tag = "SNES",
    };
    try std.testing.expectEqual(DisplayEffect.crt, applySettingsInput(state, .left).effect);
    try std.testing.expectEqual(DisplayEffect.crt, applySettingsInput(state, .right).effect);
    try std.testing.expect(!subject.effectsAvailable(.fit, .bilinear));
    try std.testing.expect(!subject.effectsAvailable(.fit, .nearest));
    try std.testing.expect(subject.effectsAvailable(.integer, .bilinear));
}

test "overscale string round-trips" {
    try std.testing.expectEqual(ScaleMode.overscale, scaleModeFromString("overscale"));
    try std.testing.expectEqualStrings("overscale", scaleModeToString(.overscale));
    try std.testing.expectEqualStrings("Overscale", scaleModeLabel(.overscale));
    try std.testing.expect(isKnownScaleModeString("overscale"));
}

test "cycle includes overscale only when allowed" {
    try std.testing.expectEqual(ScaleMode.overscale, scaleModeNext(.integer, true));
    try std.testing.expectEqual(ScaleMode.stretch, scaleModeNext(.overscale, true));
    try std.testing.expectEqual(ScaleMode.stretch, scaleModeNext(.integer, false));
    try std.testing.expectEqual(ScaleMode.overscale, scaleModePrev(.stretch, true));
    try std.testing.expectEqual(ScaleMode.integer, scaleModePrev(.stretch, false));
    try std.testing.expectEqual(ScaleMode.integer, scaleModePrev(.overscale, true));
}

test "settings input cycles to overscale when allowed" {
    const base: SettingsNavigationState = .{ .focus = .scaling, .scale_mode = .integer, .overlay_index = 0, .overlay_count = 1 };
    try std.testing.expectEqual(ScaleMode.stretch, applySettingsInput(base, .right).scale_mode);
    var allowed = base;
    allowed.overscale_allowed = true;
    try std.testing.expectEqual(ScaleMode.overscale, applySettingsInput(allowed, .right).scale_mode);
}

test "overscale locks filter and allows effects" {
    try std.testing.expect(effectsAvailable(.overscale, .nearest));
    const s = applySettingsInput(.{ .focus = .filter, .scale_mode = .overscale, .filter = .nearest, .overlay_index = 0, .overlay_count = 1 }, .right);
    try std.testing.expectEqual(ScalingFilter.nearest, s.filter);
}

test "overscale clamps overlay index like integer" {
    try std.testing.expectEqual(@as(usize, 0), clampOverlayIndexForMode(.overscale, 5, 2));
}

test "resolveScaleMode falls back to integer without opt-in" {
    try std.testing.expectEqual(ScaleMode.integer, resolveScaleMode(.overscale, false));
    try std.testing.expectEqual(ScaleMode.overscale, resolveScaleMode(.overscale, true));
    try std.testing.expectEqual(ScaleMode.fit, resolveScaleMode(.fit, false));
}
