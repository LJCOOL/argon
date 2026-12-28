//! Performs the two-frame disc eject and image swap requested from the menu chord.
const input = @import("runner_input");
const libretro = @import("libretro");
const osd = @import("osd");
const video = @import("../video/root.zig");
const argonrun_log = @import("runner_log");

/// Starts an eject on a pending request, then advances to the next disc one frame later.
pub fn step(input_state: *input.State, swap_after_one_frame: *bool) void {
    if (input.consumePendingDiscSwap(input_state)) {
        if (!swap_after_one_frame.*) {
            if (libretro.env_state.disk_control_callback) |*dcc| {
                if (dcc.set_eject_state) |fn_ptr| _ = fn_ptr(true);
                swap_after_one_frame.* = true;
            }
        }
    }
    if (swap_after_one_frame.*) {
        if (libretro.env_state.disk_control_callback) |*dcc| {
            swap_block: {
                const get_num = dcc.get_num_images orelse {
                    argonrun_log.warn("disc: get_num_images null");
                    break :swap_block;
                };
                const get_idx = dcc.get_image_index orelse {
                    argonrun_log.warn("disc: get_image_index null");
                    break :swap_block;
                };
                const set_idx = dcc.set_image_index orelse {
                    argonrun_log.warn("disc: set_image_index null");
                    break :swap_block;
                };
                const set_eject = dcc.set_eject_state orelse {
                    argonrun_log.warn("disc: set_eject_state null");
                    break :swap_block;
                };
                const num_images = get_num();
                const current_idx = get_idx();

                const next_idx: c_uint = if (num_images == 0) 0 else (current_idx + 1) % num_images;
                _ = set_idx(next_idx);
                _ = set_eject(false);

                const disc_display: u8 = if (next_idx + 1 > 255) 255 else @intCast(next_idx + 1);
                video.notifyDiscSwap(disc_display);
            }
        }
        swap_after_one_frame.* = false;
    }
}

/// Reports whether the loaded content exposes two or more disc images.
pub fn multiDisc() bool {
    const dcc = libretro.env_state.disk_control_callback orelse return false;
    const get_num = dcc.get_num_images orelse return false;
    return get_num() >= 2;
}

/// Shows the change-disc hint only for multi-disc content.
pub fn refreshDiscHint() void {
    osd.setDiscHintVisible(multiDisc());
}
