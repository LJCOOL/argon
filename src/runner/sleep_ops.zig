//! Binds the sleep sequence to the runner's audio, savestate, video and tmpfs operations.
const std = @import("std");
const linux = std.os.linux;
const libretro = @import("libretro");
const video = @import("video/root.zig");
const audio = @import("audio/root.zig");
const savestate = @import("savestate/root.zig");
const cheats = @import("cheats/root.zig");
const signal_mod = @import("signal.zig");
const shutdown_session = @import("shutdown_session.zig");
const device = @import("device");
const invokeCore = libretro.invokeCore;
const argonrun_log = @import("runner_log");

/// Supplies `sleep_session.run` with the live game's state.
pub const SleepOps = struct {
    /// Borrows the loaded core entry points.
    fns: *const libretro.CoreFns,
    /// Allocates savestate and preview buffers.
    allocator: std.mem.Allocator,
    /// Names the automatic savestate file.
    savestate_path: [:0]const u8,
    /// Names the SRAM file.
    save_path: [:0]const u8,
    /// Names the automatic savestate preview.
    screenshot_path: [:0]const u8,
    /// Borrows the game's audio state.
    audio_state: *audio.State,
    /// Borrows the game's cheat session so the insurance state keeps its cheat set.
    cheats: ?*cheats.Session = null,
    /// Borrows the game's rewind recorder.
    rewind: *savestate.RewindRecorder,

    /// Stops audio output before the device suspends.
    pub fn stopAudio(self: *SleepOps) void {
        argonrun_log.info("runner: sleep: stopping audio");
        audio.stopGame(self.audio_state);
    }

    /// Waits for a rewind state still being written, and keeps sleep out of the game's play time.
    pub fn finishRewind(self: *SleepOps) void {
        self.rewind.finish();
        self.rewind.pause();
    }

    /// Captures a preview frame, then writes the insurance savestate without unloading the core.
    pub fn saveState(self: *SleepOps) bool {
        video.requestSaveStateFrame(self.allocator);
        for (0..6) |_| {
            invokeCore(self.fns.retro_run, .require_video);
            if (video.saveStateFrameView() != null) break;
        }
        argonrun_log.info("runner: sleep: saving state");
        const sidecar = if (self.cheats) |session| session.sidecarBytes(self.allocator) else null;
        defer if (sidecar) |bytes| self.allocator.free(bytes);
        const ok = savestate.saveWithSidecar(self.fns, self.allocator, self.savestate_path, sidecar);
        if (!ok) argonrun_log.err("runner: sleep: savestate failed");
        return ok;
    }

    /// Writes the preview for a saved state, or removes a stale one.
    pub fn saveFrame(self: *SleepOps, saved: bool) void {
        if (saved) {
            shutdown_session.ShutdownVideoOps.saveSaveStateFrame(self.screenshot_path);
        } else {
            shutdown_session.ShutdownVideoOps.removeScreenshot(self.screenshot_path);
        }
        // Unlike shutdown, the game resumes: clearing would stop the frame tracking the
        // Save States menu reads, which only a game start turns back on ("NO FRAME").
    }

    /// Persists cartridge save RAM.
    pub fn writeSram(self: *SleepOps) void {
        savestate.writeSram(self.fns, self.save_path);
    }

    /// Flushes everything written to the card.
    pub fn sync(_: *SleepOps) void {
        _ = linux.syscall0(.sync);
    }

    /// Reports whether the launcher's resume marker is on disk.
    pub fn markerPresent(_: *SleepOps) bool {
        const rc: isize = @bitCast(linux.faccessat(linux.AT.FDCWD, device.last_game_path, linux.F_OK, 0));
        if (rc < 0) argonrun_log.warn("runner: sleep: resume marker missing");
        return rc >= 0;
    }

    /// Plays the CRT power-off animation.
    pub fn renderSleep(_: *SleepOps) void {
        shutdown_session.ShutdownVideoOps.renderCrtShutdown();
    }

    /// Tells the power daemon the runner is ready for suspend.
    pub fn publishReady(_: *SleepOps) void {
        const rc: isize = @bitCast(linux.open(device.sleep_ready_tmpfs_path, .{ .ACCMODE = .WRONLY, .CREAT = true, .TRUNC = true, .CLOEXEC = true }, 0o644));
        if (rc < 0) {
            argonrun_log.err("runner: sleep: failed to publish ready");
            return;
        }
        _ = linux.close(@intCast(rc));
        argonrun_log.info("runner: sleep: ready");
    }

    /// Blocks until the daemon's wake signal or a shutdown request.
    pub fn waitForWake(_: *SleepOps) void {
        const req: linux.timespec = .{ .sec = 0, .nsec = 20 * std.time.ns_per_ms };
        while (!signal_mod.takeSleepSignal()) {
            if (signal_mod.isShutdownRequested()) return;
            _ = linux.nanosleep(&req, null);
        }
        argonrun_log.info("runner: sleep: wake");
    }

    /// Reports whether shutdown arrived while asleep.
    pub fn shutdownRequested(_: *SleepOps) bool {
        return signal_mod.isShutdownRequested();
    }

    /// Removes the ready marker.
    pub fn removeReady(_: *SleepOps) void {
        _ = linux.unlinkat(linux.AT.FDCWD, device.sleep_ready_tmpfs_path, 0);
    }

    /// Plays the CRT wake animation.
    pub fn renderWake(_: *SleepOps) void {
        video.renderCrtWake();
    }

    /// Restarts audio at the core's current rate.
    pub fn startAudio(self: *SleepOps) void {
        audio.startGame(self.audio_state, self.audio_state.source_rate.load(.acquire));
    }
};
