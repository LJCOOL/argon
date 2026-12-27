//! Runs the XU Mini M tests. A test root sits outside its device folder so the tests can reach shared code.

test {
    _ = @import("xu_mini_m/device_test.zig");
    _ = @import("xu_mini_m/input_test.zig");
    _ = @import("xu_mini_m/drm_screen_test.zig");
    _ = @import("xu_mini_m/rga_rotator_test.zig");
    _ = @import("xu_mini_m/presenter_test.zig");
}
