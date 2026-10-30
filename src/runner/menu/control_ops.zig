//! Applies pending volume and brightness changes from the input runtime after core calls.
const audio = @import("../audio/root.zig");
const input = @import("runner_input");
const video = @import("../video/root.zig");
const vol_brt = @import("vol_brt");

/// Publishes the latest control changes after a core call.
pub const ControlIteration = struct {
    /// Borrows the input state owned by the running game.
    input_state: *input.State,

    /// Applies one pending volume change from the input runtime.
    pub fn consumePendingVolume(self: ControlIteration) void {
        if (input.consumePendingVolume(self.input_state)) |level| {
            audio.setVolumeLevel(level);
            video.notifyVolumeChange(level);
        }
    }

    /// Applies one pending brightness change from the input runtime.
    pub fn consumePendingBrightness(self: ControlIteration) void {
        if (input.consumePendingBrightness(self.input_state)) |level| {
            video.notifyBrightnessChange(level);
        }
    }

    /// Checks debounced volume persistence after control updates.
    pub fn checkVolumePersist(_: ControlIteration) void {
        vol_brt.checkVolumePersist();
    }

    /// Checks debounced brightness persistence after control updates.
    pub fn checkBrightnessPersist(_: ControlIteration) void {
        vol_brt.checkBrightnessPersist();
    }
};
