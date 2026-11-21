//! Interprets Menu button holds: hint overlay display and exit-on-release.
const input = @import("runner_input");
const osd = @import("osd");
const rom = @import("../rom/root.zig");
const video = @import("../video/root.zig");
const monotonicNs = @import("clock").monotonicNs;

/// Tracks hold timing and chord state across frames.
pub const MenuButton = struct {
    /// Records when the current hold began, or zero when not held.
    hold_start_ns: u64 = 0,
    /// Remembers the previous chord state to detect its rising edge.
    chord_live_prev: bool = false,

    /// Shows or dismisses the hint overlay from the hold and chord state.
    pub fn updateHints(self: *MenuButton, input_state: *const input.State) void {
        if (input_state.r_chord_live and !self.chord_live_prev and osd.get().active_osd == .hints) osd.startDismissal(@as(i64, @intCast(monotonicNs())));
        self.chord_live_prev = input_state.r_chord_live;

        if (input_state.menu_held) {
            if (self.hold_start_ns == 0) {
                self.hold_start_ns = monotonicNs();
            } else if (monotonicNs() - self.hold_start_ns >= 500_000_000) {
                if (osd.get().active_osd == .none and !input_state.r_chord_live) {
                    rom.refreshDiscHint();
                    video.notifyHintOsd();
                }
            }
        } else {
            if (self.hold_start_ns != 0) {
                self.hold_start_ns = 0;
            }

            if (osd.get().active_osd == .hints and
                (osd.get().anim_state == .visible or osd.get().anim_state == .held_visible))
            {
                osd.startDismissal(@as(i64, @intCast(monotonicNs())));
            }
        }
    }

    /// Consumes a Menu release and reports whether it was a clean tap that should exit.
    pub fn consumeExit(input_state: *input.State) bool {
        if (!input.consumeMenuReleased(input_state)) return false;
        const hold_us = (@as(i64, input_state.menu_up_ts_sec) - @as(i64, input_state.menu_down_ts_sec)) * 1_000_000 +
            (@as(i64, input_state.menu_up_ts_usec) - @as(i64, input_state.menu_down_ts_usec));
        const exit_ok = !input.saveStateMenuIsActive(input_state) and !input_state.menu_screen_swap_used and !input_state.menu_record_used and input.menuExitHolds(hold_us, input_state.menu_down_seen, input_state.menu_vol_used, input_state.menu_disc_used, input_state.menu_ff_used, input_state.menu_screenshot_used, input_state.menu_save_state_used) and
            osd.get().active_osd != .settings;
        input_state.menu_down_seen = false;
        input_state.menu_vol_used = false;
        input_state.menu_disc_used = false;
        input_state.menu_ff_used = false;
        input_state.menu_screenshot_used = false;
        input_state.menu_record_used = false;
        input_state.menu_save_state_used = false;
        input_state.menu_screen_swap_used = false;
        return exit_ok;
    }
};
