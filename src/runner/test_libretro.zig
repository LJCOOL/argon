//! Provides scripted libretro test callbacks.
const std = @import("std");

/// Groups callback seams for runner tests.
pub const CoreFns = struct {
    /// Scripts savestate size queries.
    retro_serialize_size: *const fn () usize = undefined,
    /// Scripts savestate serialization callbacks.
    retro_serialize: *const fn (data: [*]u8, size: usize) bool = undefined,
    /// Scripts savestate restoration callbacks.
    retro_unserialize: *const fn (data: [*]const u8, size: usize) bool = undefined,
    /// Scripts core memory data lookups.
    retro_get_memory_data: *const fn (id: c_uint) ?*anyopaque = undefined,
    /// Scripts core memory size lookups.
    retro_get_memory_size: *const fn (id: c_uint) usize = undefined,
    /// Scripts cheat clearing.
    retro_cheat_reset: ?*const fn () callconv(.c) void = null,
    /// Scripts cheat installation.
    retro_cheat_set: ?*const fn (c_uint, bool, [*c]const u8) callconv(.c) void = null,
    /// Scripts core reset.
    retro_reset: ?*const fn () callconv(.c) void = null,
};

/// Identifies the B joypad button.
pub const RETRO_DEVICE_ID_JOYPAD_B: u16 = 0;
/// Identifies the Y joypad button.
pub const RETRO_DEVICE_ID_JOYPAD_Y: u16 = 1;
/// Identifies the Select joypad button.
pub const RETRO_DEVICE_ID_JOYPAD_SELECT: u16 = 2;
/// Identifies the Start joypad button.
pub const RETRO_DEVICE_ID_JOYPAD_START: u16 = 3;
/// Identifies the Up joypad button.
pub const RETRO_DEVICE_ID_JOYPAD_UP: u16 = 4;
/// Identifies the Down joypad button.
pub const RETRO_DEVICE_ID_JOYPAD_DOWN: u16 = 5;
/// Identifies the Left joypad button.
pub const RETRO_DEVICE_ID_JOYPAD_LEFT: u16 = 6;
/// Identifies the Right joypad button.
pub const RETRO_DEVICE_ID_JOYPAD_RIGHT: u16 = 7;
/// Identifies the A joypad button.
pub const RETRO_DEVICE_ID_JOYPAD_A: u16 = 8;
/// Identifies the X joypad button.
pub const RETRO_DEVICE_ID_JOYPAD_X: u16 = 9;
/// Identifies the L joypad button.
pub const RETRO_DEVICE_ID_JOYPAD_L: u16 = 10;
/// Identifies the R joypad button.
pub const RETRO_DEVICE_ID_JOYPAD_R: u16 = 11;
/// Identifies the L2 joypad button.
pub const RETRO_DEVICE_ID_JOYPAD_L2: u16 = 12;
/// Identifies the R2 joypad button.
pub const RETRO_DEVICE_ID_JOYPAD_R2: u16 = 13;
/// Identifies the L3 joypad button.
pub const RETRO_DEVICE_ID_JOYPAD_L3: u16 = 14;
/// Identifies the R3 joypad button.
pub const RETRO_DEVICE_ID_JOYPAD_R3: u16 = 15;
