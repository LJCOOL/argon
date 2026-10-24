//! Holds native DS presentation state shared by video presentation paths.

const osd = @import("osd");
const ds_native = @import("ds_native_video.zig");

/// Holds native DS presentation state; main thread only.
pub const DsState = struct {
    /// Retains the latest staged DS frame for lazy Save States capture.
    staged_preview: ds_native.StagedPreview = .{},
    /// Records that the native presentation log line was written.
    native_announced: bool = false,
    /// Swaps the main and inset screens.
    screens_swapped: bool = false,
    /// Selects the screen composition.
    layout: osd.DsLayout = .pip,
    /// Marks software composition of packed DS screens in progress.
    composing_software: bool = false,
    /// Marks the packed settings preview as captured.
    settings_packed_ready: bool = false,
};

/// Process singleton for native DS presentation state.
pub var ds: DsState = .{};
