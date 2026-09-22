//! Coordinates video lifecycle boundaries around core shutdown work.

/// Drains video output, captures the final frame, runs core teardown, and then
/// preserves the existing CRT animation/direct-release boundary.
pub fn runShutdownVideoLifecycle(
    comptime VideoOps: type,
    should_exit: bool,
    signal_shutdown: bool,
    screenshot_path: [:0]const u8,
    middle: anytype,
) void {
    VideoOps.stopMmaWorker();

    if (should_exit or signal_shutdown) {
        VideoOps.saveScreenshot(screenshot_path);
    }

    middle.run();

    if (signal_shutdown) {
        VideoOps.renderCrtShutdown();
    }

    VideoOps.releaseMmaBuffers();
}
