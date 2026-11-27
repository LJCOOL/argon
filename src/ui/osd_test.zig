//! Discovers osd behavior groups and helper regression suites.

test {
    _ = @import("testing/osd/tiles_test.zig");
    _ = @import("testing/osd/settings_test.zig");
    _ = @import("testing/osd/animation_test.zig");
    _ = @import("testing/osd/cheats_test.zig");
    _ = @import("testing/osd/settings_retained_test.zig");
    _ = @import("osd_geometry_test.zig");
    _ = @import("osd_settings_test.zig");
    _ = @import("osd_settings_text_test.zig");
}
