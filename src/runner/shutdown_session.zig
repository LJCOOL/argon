//! Binds core teardown and video shutdown operations to the shutdown lifecycle seam.
const std = @import("std");
const linux = std.os.linux;
const libretro = @import("libretro");
const video = @import("video/root.zig");
const audio = @import("audio/root.zig");
const savestate = @import("savestate/root.zig");
const cpu_ctl = @import("cpu_ctl.zig");
const tmpfs = @import("tmpfs");
const signal_mod = @import("signal.zig");
const shutdown_lifecycle = @import("runner_shutdown_lifecycle");
const invokeCore = libretro.invokeCore;
const argonrun_log = @import("runner_log");

/// Binds the lifecycle seam to the existing video shutdown operations.
pub const ShutdownVideoOps = struct {
    /// Drains and stops the video worker before shutdown capture.
    pub fn stopMmaWorker() void {
        video.stopMmaWorker();
    }

    /// Writes the retained core frame or removes a stale preview.
    pub fn saveSaveStateFrame(path: [:0]const u8) void {
        argonrun_log.info("runner: saving per-game core frame");
        if (video.writeSaveStateFrame(path)) return;
        _ = linux.unlinkat(linux.AT.FDCWD, path.ptr, 0);
        argonrun_log.warn("runner: core frame unavailable; removed stale preview");
    }

    /// Removes the screenshot at the supplied path.
    pub fn removeScreenshot(path: [:0]const u8) void {
        _ = linux.unlinkat(linux.AT.FDCWD, path.ptr, 0);
    }

    /// Renders the video shutdown animation.
    pub fn renderCrtShutdown() void {
        argonrun_log.info("runner: rendering CRT power-off animation");
        video.renderCrtShutdown();
    }

    /// Releases hardware video buffers after shutdown presentation.
    pub fn releaseMmaBuffers() void {
        video.releaseMmaBuffers();
    }
};

/// Performs the non-video core teardown between the final screenshot and CRT animation.
pub const ShutdownMiddle = struct {
    /// Borrows the loaded core entry points.
    fns: *const libretro.CoreFns,
    /// Allocates savestate buffers.
    allocator: std.mem.Allocator,
    /// Names the automatic savestate file.
    savestate_path: [:0]const u8,
    /// Names the SRAM file.
    save_path: [:0]const u8,
    /// Cleared so no disc swap survives teardown.
    swap_after_one_frame: *bool,
    /// Receives whether the savestate was written.
    save_ok: *bool,
    /// Borrows the game's audio state for teardown.
    audio_state: *audio.State,
    /// Encoded cheat set written beside the autosave; null when cheats are unavailable.
    cheat_sidecar: ?[]const u8 = null,

    /// Stops audio, persists state and SRAM, tears down the core, and synchronizes storage.
    pub fn run(self: *@This()) void {
        argonrun_log.info("runner: shutdown: stopping audio");
        audio.stopGame(self.audio_state);

        argonrun_log.info("runner: saving state");
        argonrun_log.info(self.savestate_path);
        self.save_ok.* = savestate.saveWithSidecar(self.fns, self.allocator, self.savestate_path, self.cheat_sidecar);
        if (!self.save_ok.*) argonrun_log.err("runner: savestate alloc or serialize failed");
        savestate.writeSram(self.fns, self.save_path);

        self.swap_after_one_frame.* = false;
        libretro.env_state.disk_control_callback = null;

        self.fns.retro_unload_game();
        self.fns.retro_deinit();

        argonrun_log.info("runner: sync");
        _ = linux.syscall0(.sync);
    }

    /// Reports whether shutdown state persistence succeeded.
    pub fn stateSaved(self: *const @This()) bool {
        return self.save_ok.*;
    }
};

/// Binds the wait for a rewind write to the shutdown request and its tmpfs flag.
const WriteOps = struct {
    /// Borrows the game's rewind recorder.
    rewind: *savestate.RewindRecorder,

    /// Reports whether a power-off was requested.
    pub fn shutdownRequested(_: *WriteOps) bool {
        return signal_mod.isShutdownRequested();
    }

    /// Tells the power daemon that shutdown has begun.
    pub fn publishRequest(_: *WriteOps) void {
        if (!tmpfs.writeShutdownRequested(false)) argonrun_log.err("runner: failed to publish shutdown request");
    }

    /// Finishes the write and frees the snapshot buffer before the autosave needs its own.
    pub fn finishRewind(self: *WriteOps) void {
        self.rewind.finish();
        self.rewind.deinit();
    }
};

/// Names the files written at shutdown.
pub const ShutdownPaths = struct {
    /// Names the automatic savestate file.
    savestate_path: [:0]const u8,
    /// Names the SRAM file.
    save_path: [:0]const u8,
    /// Names the shutdown screenshot or preview file.
    screenshot_path: [:0]const u8,
    /// Encoded cheat set for the autosave's sidecar; null when cheats are unavailable.
    cheat_sidecar: ?[]const u8 = null,
};

/// Finishes any rewind write, captures the final frame, saves state, tears down the core, and returns whether the savestate was written.
pub fn run(
    allocator: std.mem.Allocator,
    fns: *const libretro.CoreFns,
    paths: ShutdownPaths,
    should_exit: bool,
    swap_after_one_frame: *bool,
    ds_overclock: *?cpu_ctl.DsOverclock,
    audio_state: *audio.State,
    video_state: *video.State,
    rewind: *savestate.RewindRecorder,
) bool {
    var write_ops: WriteOps = .{ .rewind = rewind };
    shutdown_lifecycle.finishWrites(&write_ops);

    if (should_exit or signal_mod.isShutdownRequested()) {
        video.requestSaveStateFrame(allocator);
        video_state.flags.skip_frame = false;
        for (0..6) |_| {
            invokeCore(fns.retro_run, .require_video);
            if (video.saveStateFrameView() != null) break;
        }
    } else {
        video.clearSaveStateFrame();
    }

    var save_ok = false;
    var shutdown_middle = ShutdownMiddle{
        .fns = fns,
        .allocator = allocator,
        .savestate_path = paths.savestate_path,
        .save_path = paths.save_path,
        .swap_after_one_frame = swap_after_one_frame,
        .save_ok = &save_ok,
        .audio_state = audio_state,
        .cheat_sidecar = paths.cheat_sidecar,
    };
    shutdown_lifecycle.runShutdownVideoLifecycle(
        ShutdownVideoOps,
        should_exit,
        signal_mod.isShutdownRequested(),
        paths.screenshot_path,
        &shutdown_middle,
    );

    if (ds_overclock.*) |*clock| clock.restore() else cpu_ctl.restoreCpuGovernor();

    if (signal_mod.isShutdownRequested()) {
        if (!tmpfs.writeShutdownRequested(true)) argonrun_log.err("runner: failed to publish shutdown request");
    }

    return save_ok;
}
