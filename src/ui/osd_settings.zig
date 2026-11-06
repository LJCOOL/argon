//! Reduces settings navigation and converts persisted scaling choices.

const std = @import("std");
const display_effect = @import("display_effect");
const DisplayEffect = display_effect.DisplayEffect;

/// Selects the currently focused row in the settings card.
pub const SettingsFocus = enum { scaling, filter, overlay, effect, ds_layout };

/// Selects an enlarged DS screen alone or with a translucent inset.
pub const DsLayout = enum {
    pip,
    single_screen,

    /// Parses saved layouts, defaulting unknown values to PiP.
    pub fn fromString(value: []const u8) DsLayout {
        return if (std.mem.eql(u8, value, "single_screen")) .single_screen else .pip;
    }

    /// Returns the persisted spelling for this layout.
    pub fn toString(self: DsLayout) []const u8 {
        return @tagName(self);
    }

    /// Returns the settings label for this layout.
    pub fn label(self: DsLayout) []const u8 {
        return if (self == .pip) "PiP" else "Single screen";
    }

    /// Switches between the two supported layouts.
    pub fn toggle(self: DsLayout) DsLayout {
        return if (self == .pip) .single_screen else .pip;
    }
};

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
    /// Stores the shared Fit and Stretch filter.
    filter: ScalingFilter = .nearest,
    /// Shows the overlay for the current mode when one exists.
    overlay: bool = false,
    /// Reports whether the current mode has an overlay file.
    overlay_available: bool = false,
    /// Stores the selected display effect.
    effect: DisplayEffect = .off,
    /// Identifies the system whose display effects are available.
    system_tag: []const u8 = "",
    /// Names the effect the system offers besides Off.
    native_effect: DisplayEffect = .off,
    /// Stores the selected DS screen composition.
    ds_layout: DsLayout = .pip,
    /// Offers Overscale while cycling Screen size when true.
    overscale_allowed: bool = false,
    /// Offers Integer while cycling Screen size when true.
    integer_allowed: bool = true,
};

/// Moves settings focus vertically and clamps at the first or last row.
pub fn moveSettingsFocus(focus: SettingsFocus, direction: SettingsFocusDirection) SettingsFocus {
    return switch (direction) {
        .up => switch (focus) {
            .scaling => .scaling,
            .filter => .scaling,
            .overlay => .filter,
            .effect => .overlay,
            .ds_layout => .effect,
        },
        .down => switch (focus) {
            .scaling => .filter,
            .filter => .overlay,
            .overlay => .effect,
            .effect => .effect,
            .ds_layout => .ds_layout,
        },
    };
}

/// Applies one directional input without performing video or persistence side effects.
pub fn applySettingsInput(state: SettingsNavigationState, input: SettingsInput) SettingsNavigationState {
    var result = state;
    switch (input) {
        .up => result.focus = moveSettingsFocus(state.focus, .up),
        .down => {
            const moved = if (state.focus == .effect and std.mem.eql(u8, state.system_tag, "DS")) .ds_layout else moveSettingsFocus(state.focus, .down);
            result.focus = if (@intFromEnum(moved) < settingsRowCount(state.system_tag, state.native_effect)) moved else state.focus;
        },
        .left => switch (state.focus) {
            .scaling => result.scale_mode = scaleModePrev(state.scale_mode, state.overscale_allowed, state.integer_allowed),
            .filter => if (!isIntegerFamily(state.scale_mode)) {
                result.filter = state.filter.previous();
            },
            .overlay => if (overlayToggleable(state)) {
                result.overlay = !state.overlay;
            },
            .effect => if (effectsAvailable(state.scale_mode, state.filter)) {
                result.effect = display_effect.previousForSystem(state.effect, state.native_effect);
            },
            .ds_layout => if (std.mem.eql(u8, state.system_tag, "DS")) {
                result.ds_layout = state.ds_layout.toggle();
            },
        },
        .right => switch (state.focus) {
            .scaling => result.scale_mode = scaleModeNext(state.scale_mode, state.overscale_allowed, state.integer_allowed),
            .filter => if (!isIntegerFamily(state.scale_mode)) {
                result.filter = state.filter.next();
            },
            .overlay => if (overlayToggleable(state)) {
                result.overlay = !state.overlay;
            },
            .effect => if (effectsAvailable(state.scale_mode, state.filter)) {
                result.effect = display_effect.nextForSystem(state.effect, state.native_effect);
            },
            .ds_layout => if (std.mem.eql(u8, state.system_tag, "DS")) {
                result.ds_layout = state.ds_layout.toggle();
            },
        },
    }
    return result;
}

fn overlayToggleable(state: SettingsNavigationState) bool {
    return state.overlay_available and state.scale_mode != .stretch;
}

/// Video scaling mode selection.
pub const ScaleMode = enum { fit, integer, overscale, stretch };

/// Parses a mode string; unknown values return `.fit`.
pub fn scaleModeFromString(s: []const u8) ScaleMode {
    if (std.mem.eql(u8, s, "integer")) return .integer;
    if (std.mem.eql(u8, s, "overscale")) return .overscale;
    if (std.mem.eql(u8, s, "stretch")) return .stretch;
    return .fit;
}

/// Returns the persisted lowercase spelling for a mode.
pub fn scaleModeToString(m: ScaleMode) []const u8 {
    return switch (m) {
        .fit => "fit",
        .integer => "integer",
        .overscale => "overscale",
        .stretch => "stretch",
    };
}

/// Returns the display label for a mode.
pub fn scaleModeLabel(m: ScaleMode) []const u8 {
    return switch (m) {
        .fit => "Fit",
        .integer => "Integer",
        .overscale => "Overscale",
        .stretch => "Stretch",
    };
}

/// Returns the next mode, wrapping from `.stretch` to `.fit`; skips `.integer` and `.overscale` unless allowed.
pub fn scaleModeNext(m: ScaleMode, overscale_allowed: bool, integer_allowed: bool) ScaleMode {
    var next = m;
    while (true) {
        next = switch (next) {
            .fit => .integer,
            .integer => .overscale,
            .overscale => .stretch,
            .stretch => .fit,
        };
        if (scaleModeAllowed(next, overscale_allowed, integer_allowed)) return next;
    }
}

/// Returns the previous mode, wrapping from `.fit` to `.stretch`; skips `.integer` and `.overscale` unless allowed.
pub fn scaleModePrev(m: ScaleMode, overscale_allowed: bool, integer_allowed: bool) ScaleMode {
    var prev = m;
    while (true) {
        prev = switch (prev) {
            .fit => .stretch,
            .integer => .fit,
            .overscale => .integer,
            .stretch => .overscale,
        };
        if (scaleModeAllowed(prev, overscale_allowed, integer_allowed)) return prev;
    }
}

fn scaleModeAllowed(m: ScaleMode, overscale_allowed: bool, integer_allowed: bool) bool {
    return switch (m) {
        .integer => integer_allowed,
        .overscale => overscale_allowed,
        .fit, .stretch => true,
    };
}

/// Reports whether a mode uses whole-pixel multiples: Integer or Overscale.
pub fn isIntegerFamily(m: ScaleMode) bool {
    return m == .integer or m == .overscale;
}

/// Returns the overlay for a mode: none in Stretch or when off, else the integer or fit file.
pub fn overlayForMode(m: ScaleMode, enabled: bool, fit: ?[:0]const u8, integer: ?[:0]const u8) ?[:0]const u8 {
    if (!enabled or m == .stretch) return null;
    return if (isIntegerFamily(m)) integer else fit;
}

/// Replaces a mode the system does not offer: Overscale with Integer, and Integer with Fit.
pub fn resolveScaleMode(m: ScaleMode, overscale_allowed: bool, integer_allowed: bool) ScaleMode {
    const resolved = if (m == .overscale and !overscale_allowed) .integer else m;
    return if (resolved == .integer and !integer_allowed) .fit else resolved;
}

/// Reports whether the input exactly names a supported mode.
pub fn isKnownScaleModeString(s: []const u8) bool {
    return std.mem.eql(u8, s, "fit") or std.mem.eql(u8, s, "integer") or std.mem.eql(u8, s, "overscale") or std.mem.eql(u8, s, "stretch");
}

const ModuleTestOwner = @This();

/// Exposes required internals only to regression test builds.
pub const TestAccess = if (@import("builtin").is_test) struct {
    /// Provides the original declaration for regression tests.
    pub const DisplayEffect = ModuleTestOwner.DisplayEffect;
} else struct {};

/// Returns visible settings rows; hides Effect when the system supports none and DS layout outside DS.
pub fn settingsRowCount(system_tag: []const u8, native_effect: DisplayEffect) usize {
    if (std.mem.eql(u8, system_tag, "DS")) return 5;
    return if (native_effect == .off) 3 else 4;
}

/// Reports whether display effects can draw; only Integer and Overscale align effects with source pixels.
pub fn effectsAvailable(scale_mode: ScaleMode, _: ScalingFilter) bool {
    return isIntegerFamily(scale_mode);
}

/// Selects pixel interpolation independently of viewport dimensions.
pub const ScalingFilter = enum {
    nearest,
    sharp_bilinear,
    bilinear,

    /// Parses persisted values, defaulting missing or unknown choices to Nearest.
    pub fn fromString(value: []const u8) ScalingFilter {
        if (std.mem.eql(u8, value, "sharp_bilinear") or std.mem.eql(u8, value, "sharp_shimmerless")) return .sharp_bilinear;
        if (std.mem.eql(u8, value, "bilinear")) return .bilinear;
        return .nearest;
    }

    /// Returns the stable spelling stored in settings.
    pub fn toString(self: ScalingFilter) []const u8 {
        return @tagName(self);
    }

    /// Returns the name displayed in the filter row.
    pub fn label(self: ScalingFilter) []const u8 {
        return switch (self) {
            .nearest => "Nearest",
            .sharp_bilinear => "Sharp Bilinear",
            .bilinear => "Bilinear",
        };
    }

    /// Advances the filter selection with wrapping.
    pub fn next(self: ScalingFilter) ScalingFilter {
        return switch (self) {
            .nearest => .sharp_bilinear,
            .sharp_bilinear => .bilinear,
            .bilinear => .nearest,
        };
    }

    /// Reverses the filter selection with wrapping.
    pub fn previous(self: ScalingFilter) ScalingFilter {
        return switch (self) {
            .nearest => .bilinear,
            .sharp_bilinear => .nearest,
            .bilinear => .sharp_bilinear,
        };
    }
};
