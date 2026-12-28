//! Drives device RGB lights from the theme accent and screen brightness.

const std = @import("std");
const log = @import("log");

/// Converts a brightness duty into a driver scale; the lowest step turns the lights off.
pub fn scaleForDuty(duty: u32, scale_max: u32) u32 {
    if (duty < 10) return 0;
    return duty * scale_max / 100;
}

/// Applies a per-channel gamma curve so LEDs show saturated colour; 1.0 is identity.
pub fn gammaCorrect(rgb: u24, comptime gamma: f32) u24 {
    if (gamma == 1.0) return rgb;
    const lut = comptime blk: {
        @setEvalBranchQuota(100_000);
        var t: [256]u8 = undefined;
        for (&t, 0..) |*v, i| {
            const x = @as(f32, @floatFromInt(i)) / 255.0;
            v.* = @intFromFloat(@round(255.0 * std.math.pow(f32, x, gamma)));
        }
        break :blk t;
    };
    const r: u24 = lut[@as(u8, @truncate(rgb >> 16))];
    const g: u24 = lut[@as(u8, @truncate(rgb >> 8))];
    const b: u24 = lut[@as(u8, @truncate(rgb))];
    return (r << 16) | (g << 8) | b;
}

/// Builds lights state around a backend.
pub fn module(comptime Backend: type) type {
    return struct {
        var accent: ?u24 = null;
        var enabled: bool = true;
        var duty: u32 = 0;

        /// Sets the light colour from an ARGB accent; alpha is ignored.
        pub fn setAccent(argb: u32) void {
            accent = @truncate(argb);
            apply();
        }

        /// Turns the lights on or off.
        pub fn setEnabled(on: bool) void {
            enabled = on;
            apply();
        }

        /// Reports whether the lights are on.
        pub fn isEnabled() bool {
            return enabled;
        }

        /// Rescales the lights for a new brightness duty.
        pub fn setBrightnessDuty(d: u32) void {
            duty = d;
            apply();
        }

        /// Restores defaults for tests.
        pub fn reset() void {
            accent = null;
            enabled = true;
            duty = 0;
        }

        fn apply() void {
            const rgb = accent orelse return;
            const scale = if (enabled) scaleForDuty(duty, Backend.lights.scale_max) else 0;
            Backend.lights.write(gammaCorrect(rgb, Backend.lights.gamma), scale) catch |e| {
                var buf: [64]u8 = undefined;
                const msg = std.fmt.bufPrint(&buf, "lights: write failed ({s})", .{@errorName(e)}) catch "lights: write failed";
                log.err(msg);
            };
        }
    };
}

const Lights = module(@import("backend"));

/// Sets the light colour from an ARGB accent.
pub const setAccent = Lights.setAccent;
/// Turns the lights on or off.
pub const setEnabled = Lights.setEnabled;
/// Reports whether the lights are on.
pub const isEnabled = Lights.isEnabled;
/// Rescales the lights for a new brightness duty.
pub const setBrightnessDuty = Lights.setBrightnessDuty;
/// Restores defaults for tests.
pub const reset = Lights.reset;
