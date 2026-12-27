//! Runs the Mini Flip tests. A test root sits outside its device folder so the tests can reach shared code.

test {
    _ = @import("flip/cpu_clock_test.zig");
    _ = @import("flip/display_rotator_test.zig");
}
