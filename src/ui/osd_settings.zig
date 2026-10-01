//! Reduces settings navigation and converts persisted scaling choices.

const std = @import("std");
const display_effect = @import("display_effect");
const DisplayEffect = display_effect.DisplayEffect;

test "settings card exposes a three-row focus model" {
    try std.testing.expect(@hasDecl(@This(), "SettingsFocus"));
}

test "settings focus moves vertically without wrapping" {
    try std.testing.expectEqual(SettingsFocus.scaling, moveSettingsFocus(.scaling, .up));
    try std.testing.expectEqual(SettingsFocus.overlay, moveSettingsFocus(.scaling, .down));
    try std.testing.expectEqual(SettingsFocus.scaling, moveSettingsFocus(.overlay, .up));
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

test "settings input cycles only supported effect values" {
    const result = applySettingsInput(.{
        .focus = .effect,
        .scale_mode = .fit,
        .overlay_index = 0,
        .overlay_count = 2,
        .effect = .off,
    }, .right);
    try std.testing.expectEqual(ScaleMode.fit, result.scale_mode);
    try std.testing.expectEqual(@as(usize, 0), result.overlay_index);
    try std.testing.expectEqual(DisplayEffect.scanlines, result.effect);

    const lcd = applySettingsInput(.{
        .focus = .effect,
        .scale_mode = .fit,
        .overlay_index = 0,
        .overlay_count = 2,
        .effect = .scanlines,
    }, .right);
    try std.testing.expectEqual(DisplayEffect.lcd, lcd.effect);

    const wrapped = applySettingsInput(.{
        .focus = .effect,
        .scale_mode = .fit,
        .overlay_index = 0,
        .overlay_count = 2,
        .effect = .lcd,
    }, .right);
    try std.testing.expectEqual(DisplayEffect.off, wrapped.effect);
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

/// Selects the currently focused row in the settings card.
pub const SettingsFocus = enum { scaling, overlay, effect };

/// Selects vertical movement within the settings card.
pub const SettingsFocusDirection = enum { up, down };

/// Identifies a directional input for the settings card.
pub const SettingsInput = enum { up, down, left, right };

/// Holds settings-card values while directional input is reduced.
pub const SettingsNavigationState = struct {
    /// Identifies the row receiving input.
    focus: SettingsFocus,
    /// Stores the current scaling choice.
    scale_mode: ScaleMode,
    /// Stores the selected one-based overlay index.
    overlay_index: usize,
    /// Stores the number of overlay choices including zero.
    overlay_count: usize,
    /// Stores the selected display effect.
    effect: DisplayEffect = .off,
};

/// Moves settings focus vertically and clamps at the first or last row.
pub fn moveSettingsFocus(focus: SettingsFocus, direction: SettingsFocusDirection) SettingsFocus {
    return switch (direction) {
        .up => switch (focus) {
            .scaling => .scaling,
            .overlay => .scaling,
            .effect => .overlay,
        },
        .down => switch (focus) {
            .scaling => .overlay,
            .overlay => .effect,
            .effect => .effect,
        },
    };
}

/// Applies one directional input without performing video or persistence side effects.
pub fn applySettingsInput(state: SettingsNavigationState, input: SettingsInput) SettingsNavigationState {
    var result = state;
    switch (input) {
        .up => result.focus = moveSettingsFocus(state.focus, .up),
        .down => result.focus = moveSettingsFocus(state.focus, .down),
        .left => switch (state.focus) {
            .scaling => result.scale_mode = scaleModePrev(state.scale_mode),
            .overlay => {
                if (state.scale_mode != .stretch) result.overlay_index = previousOverlayIndex(state.overlay_index, state.overlay_count);
            },
            .effect => result.effect = display_effect.previous(state.effect),
        },
        .right => switch (state.focus) {
            .scaling => result.scale_mode = scaleModeNext(state.scale_mode),
            .overlay => {
                if (state.scale_mode != .stretch) result.overlay_index = nextOverlayIndex(state.overlay_index, state.overlay_count);
            },
            .effect => result.effect = display_effect.next(state.effect),
        },
    }
    return result;
}

/// Selects the next one-based overlay index, wrapping through zero.
pub fn nextOverlayIndex(index: usize, count: usize) usize {
    if (count == 0) return 0;
    return (index + 1) % count;
}

/// Selects the previous one-based overlay index, wrapping through zero.
pub fn previousOverlayIndex(index: usize, count: usize) usize {
    if (count == 0) return 0;
    const normalized = index % count;
    return if (normalized == 0) count - 1 else normalized - 1;
}

/// Video scaling mode selection.
pub const ScaleMode = enum { fit, integer, stretch };

/// Parses a mode string; unknown values return `.fit`.
pub fn scaleModeFromString(s: []const u8) ScaleMode {
    if (std.mem.eql(u8, s, "integer")) return .integer;
    if (std.mem.eql(u8, s, "stretch")) return .stretch;
    return .fit;
}

/// Returns the persisted lowercase spelling for a mode.
pub fn scaleModeToString(m: ScaleMode) []const u8 {
    return switch (m) {
        .fit => "fit",
        .integer => "integer",
        .stretch => "stretch",
    };
}

/// Returns the display label for a mode.
pub fn scaleModeLabel(m: ScaleMode) []const u8 {
    return switch (m) {
        .fit => "Fit",
        .integer => "Integer",
        .stretch => "Stretch",
    };
}

/// Returns the next mode, wrapping from `.stretch` to `.fit`.
pub fn scaleModeNext(m: ScaleMode) ScaleMode {
    return switch (m) {
        .fit => .integer,
        .integer => .stretch,
        .stretch => .fit,
    };
}

/// Returns the previous mode, wrapping from `.fit` to `.stretch`.
pub fn scaleModePrev(m: ScaleMode) ScaleMode {
    return switch (m) {
        .fit => .stretch,
        .integer => .fit,
        .stretch => .integer,
    };
}

/// Reports whether the input exactly names a supported mode.
pub fn isKnownScaleModeString(s: []const u8) bool {
    return std.mem.eql(u8, s, "fit") or std.mem.eql(u8, s, "integer") or std.mem.eql(u8, s, "stretch");
}

/// Returns zero for out-of-range fit/integer indices; stretch preserves every index.
pub fn clampOverlayIndexForMode(mode: ScaleMode, index: usize, array_len: usize) usize {
    // Overlay index zero disables overlays; valid indices start at one.
    return switch (mode) {
        .stretch => index,
        .fit, .integer => if (index > array_len) 0 else index,
    };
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
    try std.testing.expectEqual(ScaleMode.integer, scaleModeNext(.fit));
    try std.testing.expectEqual(ScaleMode.stretch, scaleModeNext(.integer));
    try std.testing.expectEqual(ScaleMode.fit, scaleModeNext(.stretch));
}

test "scaleModePrev: cycles backward with wrap" {
    try std.testing.expectEqual(ScaleMode.stretch, scaleModePrev(.fit));
    try std.testing.expectEqual(ScaleMode.fit, scaleModePrev(.integer));
    try std.testing.expectEqual(ScaleMode.integer, scaleModePrev(.stretch));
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
