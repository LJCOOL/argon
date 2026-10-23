//! Binds core teardown and video shutdown operations to the shutdown lifecycle seam.
const std = @import("std");
const linux = std.os.linux;
const libretro = @import("libretro.zig");
const video = @import("video.zig");
const audio = @import("audio.zig");
const savestate = @import("savestate.zig");
const argonrun_log = @import("log.zig");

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

    /// Stops audio, persists state and SRAM, tears down the core, and synchronizes storage.
    pub fn run(self: *@This()) void {
        argonrun_log.info("runner: shutdown: stopping audio");
        audio.stopGame();

        argonrun_log.info("runner: saving state");
        argonrun_log.info(self.savestate_path);
        self.save_ok.* = savestate.saveAndDiscard(self.fns, self.allocator, self.savestate_path);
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
