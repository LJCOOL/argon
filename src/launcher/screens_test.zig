//! Discovers launcher screen suites within the shared launcher source boundary.

test {
    _ = @import("screens/console_list/render_test.zig");
    _ = @import("screens/system_settings/render_test.zig");
    _ = @import("screens/theme_browser/render_test.zig");
}
