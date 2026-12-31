//! Coordinates video lifecycle boundaries around core shutdown work.

/// Waits for a rewind state still being written, telling the power daemon of a shutdown first:
/// it kills a runner that stays silent for five seconds, which would lose the autosave.
pub fn finishWrites(ops: anytype) void {
    const published = ops.shutdownRequested();
    if (published) ops.publishRequest();
    ops.finishRewind();
    if (!published and ops.shutdownRequested()) ops.publishRequest();
}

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
