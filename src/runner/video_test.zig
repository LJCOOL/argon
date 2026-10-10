//! Discovers video behavior groups and helper regression suites.

test {
    _ = @import("testing/video/frame_test.zig");
    _ = @import("testing/video/preview_test.zig");
    _ = @import("testing/video/presentation_test.zig");
    _ = @import("testing/video/overlay_test.zig");
    _ = @import("video_frame_test.zig");
    _ = @import("video_neon_test.zig");
    _ = @import("video_filter_test.zig");
    _ = @import("video_overlay_test.zig");
    _ = @import("video_state_test.zig");
}
