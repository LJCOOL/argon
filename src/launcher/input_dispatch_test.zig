//! Registers launcher input dispatch regression groups.

test {
    _ = @import("testing/input_dispatch/console_list_test.zig");
    _ = @import("testing/input_dispatch/rom_browse_test.zig");
    _ = @import("testing/input_dispatch/settings_test.zig");
    _ = @import("testing/input_dispatch/shortcuts_test.zig");
    _ = @import("testing/input_dispatch/navigation_test.zig");
    _ = @import("testing/input_dispatch/theme_lights_test.zig");
}

test {
    _ = @import("screens/system_settings/handler_test.zig");
}
