//! Marshals TOML core options into NUL-terminated libretro option arrays.
const std = @import("std");
const libretro = @import("libretro.zig");
const toml = @import("toml");
const argonrun_log = @import("log.zig");

/// Allocates a libretro option array, degrading to empty or null values on allocation failure.
pub fn build(allocator: std.mem.Allocator, options: []const toml.CoreOption) []libretro.CoreOptionZ {
    var core_options_z: []libretro.CoreOptionZ = &.{};
    if (options.len > 0) {
        core_options_z = allocator.alloc(libretro.CoreOptionZ, options.len) catch blk: {
            argonrun_log.warn("runner: OOM building core_options_z; using empty slice");
            break :blk &.{};
        };
        if (core_options_z.len > 0) {
            var i: usize = 0;
            while (i < options.len) : (i += 1) {
                core_options_z[i] = .{
                    .key = options[i].key,
                    .value_z = allocator.dupeZ(u8, options[i].value) catch blk: {
                        argonrun_log.warn("runner: OOM dupeZ core option value");
                        break :blk null;
                    },
                };
            }
        }
    }
    return core_options_z;
}

/// Frees an array from build; clear any libretro reference to it first.
pub fn release(allocator: std.mem.Allocator, core_options_z: []libretro.CoreOptionZ) void {
    if (core_options_z.len > 0) {
        for (core_options_z) |opt| {
            if (opt.value_z) |vz| {
                const val_slice: [:0]const u8 = std.mem.span(vz);
                allocator.free(val_slice);
            }
        }
        allocator.free(core_options_z);
    }
}
