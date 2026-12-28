//! Discovers video behavior groups and helper regression suites.

test {
    _ = @import("testing/frame_test.zig");
    _ = @import("testing/preview_test.zig");
    _ = @import("testing/presentation_test.zig");
    _ = @import("testing/overlay_test.zig");
    _ = @import("video_frame_test.zig");
    _ = @import("video_neon_test.zig");
    _ = @import("video_filter_test.zig");
    _ = @import("video_overlay_test.zig");
    _ = @import("video_state_test.zig");
}
