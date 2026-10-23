//! Applies persisted launcher settings that affect a runner session.
const std = @import("std");
const device = @import("device");
const osd = @import("osd");
const atlas = @import("atlas");
const settings_mod = @import("settings");

/// Applies animation and font settings and returns the requested UI scale, if any.
pub fn apply(io: std.Io, allocator: std.mem.Allocator) ?u8 {
    const settings_content = settings_mod.readFileAlloc(io, allocator, device.data_path ++ "/settings.toml");
    return if (settings_content) |content| blk: {
        defer allocator.free(content);
        osd.setAnimationsEnabled(settings_mod.parseAnimations(content));
        atlas.setFont(atlas.fontFromName(settings_mod.parseFont(content)));
        break :blk settings_mod.parseUiScale(content);
    } else null;
}
