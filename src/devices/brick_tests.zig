//! Runs the Brick tests. A test root sits outside its device folder so the tests can reach shared code.

test {
    _ = @import("brick/device_test.zig");
    _ = @import("brick/hand_back_test.zig");
    _ = @import("brick/input_test.zig");
    _ = @import("brick/layer_plan_test.zig");
    _ = @import("brick/compose_test.zig");
    _ = @import("brick/frame_slots_test.zig");
    _ = @import("brick/gles_test.zig");
    _ = @import("brick/gles_outputs_test.zig");
    _ = @import("brick/display_memory_test.zig");
    _ = @import("brick/frame_presenter_test.zig");
}
