//! Orders the runner's sleep: save insurance state, hand off to the power daemon, then resume live.

/// Runs one sleep through `ops`, which supplies every side effect in the order listed in the body.
pub fn run(comptime Ops: type, ops: *Ops) void {
    ops.stopAudio();
    ops.finishRewind();
    const saved = ops.saveState();
    ops.saveFrame(saved);
    ops.writeSram();
    ops.sync();
    _ = ops.markerPresent();
    ops.renderSleep();
    ops.publishReady();
    ops.waitForWake();
    ops.removeReady();
    if (ops.shutdownRequested()) return;
    ops.renderWake();
    ops.startAudio();
}
