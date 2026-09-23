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
};
