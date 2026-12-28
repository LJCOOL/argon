//! Coordinates video lifecycle boundaries around core shutdown work.

/// Drains video output, saves the core state and matching raw frame, then
/// preserves the CRT animation/direct-release boundary.
pub fn runShutdownVideoLifecycle(
    comptime VideoOps: type,
    should_exit: bool,
    signal_shutdown: bool,
    screenshot_path: [:0]const u8,
    middle: anytype,
) void {
    VideoOps.stopMmaWorker();
    middle.run();

    if (should_exit or signal_shutdown) {
        if (middle.stateSaved()) {
            VideoOps.saveSaveStateFrame(screenshot_path);
        } else {
            VideoOps.removeScreenshot(screenshot_path);
        }
    }

    if (signal_shutdown) {
        VideoOps.renderCrtShutdown();
    }

    VideoOps.releaseMmaBuffers();
}
