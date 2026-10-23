//! Invokes retro_run with the libretro audio/video intent set for the call.
const libretro = @import("libretro.zig");

/// Sets the intent, then runs the core for one frame.
pub fn invokeCore(retro_run: *const fn () callconv(.c) void, intent: libretro.AvIntent) void {
    libretro.setAvIntent(intent);
    retro_run();
}
