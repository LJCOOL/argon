//! Owns pending game launches and launcher transition policy.

const z2d = @import("z2d");

const autosave = @import("autosave");
const boot = @import("boot");
const game_launch = @import("game_launch");
const input_dispatch = @import("input_dispatch");
const pending_launch = @import("pending_launch");
const runner = @import("runner");
const screen_mod = @import("screen");
const transition = @import("launcher_transition");

/// Carries one materialized explicit or autosave launch request.
pub const LaunchRequest = @TypeOf(@as(input_dispatch.Intent, undefined).launch);

/// Reports whether execution should return or hand control to poweroff policy.
pub const LaunchOutcome = enum {
    returning,
    poweroff_requested,
};

/// Owns one pending launch and its leaving or returning transition.
pub const LaunchRuntime = struct {
    /// Borrows launcher state for transition and banner updates.
    ctx: *input_dispatch.Ctx,
    /// Borrows launcher-owned pixels for background restoration.
    bg_pixels_buf: []z2d.pixel.ARGB,
    /// Owns the materialized launch until execution begins.
    pending: ?pending_launch.PendingLaunch = null,
    /// Stores the active leaving or returning transition.
    transition_state: transition.State = .{},
    /// Prefetches the pending game's core and ROM during the leaving transition.
    prefetch: game_launch.Prefetch = .{},

    /// Borrows launcher state and storage used to restore launch backgrounds.
    pub fn init(ctx: *input_dispatch.Ctx, bg_pixels_buf: []z2d.pixel.ARGB) LaunchRuntime {
        return .{ .ctx = ctx, .bg_pixels_buf = bg_pixels_buf };
    }

    /// Reports whether a pending launch or transition currently blocks input.
    pub fn isBusy(self: *const LaunchRuntime) bool {
        return self.pending != null or self.transition_state.phase != .idle;
    }

    /// Returns the transition state borrowed by frame rendering and input routing.
    pub fn transitionState(self: *const LaunchRuntime) *const transition.State {
        return &self.transition_state;
    }

    /// Returns the pending launch borrowed until execution begins.
    pub fn pendingLaunch(self: *const LaunchRuntime) ?*const pending_launch.PendingLaunch {
        if (self.pending) |*pending| return pending;
        return null;
    }

    /// Materializes a launch and starts the leaving transition.
    pub fn accept(self: *LaunchRuntime, request: LaunchRequest, now_ns: i64) void {
        _ = now_ns;
        const pending = pending_launch.PendingLaunch.fromRequest(
            self.ctx.allocator,
            self.ctx.io,
            self.ctx.systems,
            request,
        ) orelse {
            self.pending = null;
            self.transition_state.finish();
            self.ctx.banner_msg = "Unable to prepare game launch";
            return;
        };

        self.pending = pending;
        game_launch.startPrefetch(&self.prefetch, self.ctx.allocator, self.ctx.io, pending.system, pending.romPath());
        self.ctx.beginLaunch();
        // A launch that skips the autosave must not preview the moment it discards.
        if (pending.autoload) boot.reloadBackground(self.ctx, pending.identity(), self.bg_pixels_buf) else boot.clearBackground(self.ctx);
        self.transition_state.begin(.leaving, screen_mod.getMonotonicNs());
    }

    /// Executes the pending launch at the completed leaving-frame boundary.
    pub fn executePending(self: *LaunchRuntime, now_ns: i64) !LaunchOutcome {
        _ = now_ns;
        const pending = self.pending orelse return error.MissingPendingLaunch;
        self.pending = null;
        defer self.prefetch.deinit();
        switch (pending.source) {
            .explicit => {
                _ = game_launch.launchGame(self.ctx.allocator, self.ctx.io, self.ctx.systems, self.ctx.in_fd_int, self.ctx.theme.background, self.ctx.theme.foreground, self.ctx.theme.accent, self.ctx.button_layout, &self.ctx.banner_msg, .{ .explicit = .{
                    .system = pending.system,
                    .rom_path = pending.romPath(),
                    .autoload = pending.autoload,
                    .capture_restore = pending.capture_restore,
                } }, &self.prefetch);
            },
            .autosave => {
                _ = game_launch.launchGame(self.ctx.allocator, self.ctx.io, self.ctx.systems, self.ctx.in_fd_int, self.ctx.theme.background, self.ctx.theme.foreground, self.ctx.theme.accent, self.ctx.button_layout, &self.ctx.banner_msg, .{ .from_autosave = pending.identity() }, &self.prefetch);
            },
        }

        if (runner.wasShutdownRequested()) {
            self.transition_state.finish();
            return .poweroff_requested;
        }

        self.ctx.selectGame(pending.identity());
        self.ctx.finishLaunch();
        boot.reloadBackground(self.ctx, pending.identity(), self.bg_pixels_buf);
        self.transition_state.begin(.returning, screen_mod.getMonotonicNs());
        return .returning;
    }

    /// Restores launcher state and timestamps the returning transition after restore I/O.
    pub fn beginResume(self: *LaunchRuntime, identity: autosave.Identity) void {
        self.ctx.finishLaunch();
        boot.reloadBackground(self.ctx, identity, self.bg_pixels_buf);
        if (!runner.wasShutdownRequested()) {
            self.transition_state.begin(.returning, screen_mod.getMonotonicNs());
        }
    }

    /// Completes the returning transition after its frame and input boundary.
    pub fn finishReturn(self: *LaunchRuntime) void {
        self.transition_state.finish();
    }
};

const ModuleTestOwner = @This();

/// Exposes required internals only to regression test builds.
pub const TestAccess = if (@import("builtin").is_test) struct {
    /// Provides the original declaration for regression tests.
    pub const boot = ModuleTestOwner.boot;
    /// Provides the original declaration for regression tests.
    pub const game_launch = ModuleTestOwner.game_launch;
    /// Provides the original declaration for regression tests.
    pub const input_dispatch = ModuleTestOwner.input_dispatch;
    /// Provides the original declaration for regression tests.
    pub const screen_mod = ModuleTestOwner.screen_mod;
    /// Provides the original declaration for regression tests.
    pub const z2d = ModuleTestOwner.z2d;
} else struct {};
