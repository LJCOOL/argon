//! Navigation, toggling and game reset for the in-runner Cheats card.

/// Mirrors `runner_input.CheatMenuEvent` by tag name so this file stays dependency-free.
pub const Event = enum { up, down, toggle, all_off, reset_game, close };

/// Tells the host whether the card stays open.
pub const Action = enum { stay, close };

/// Message shown when Reset game cannot run.
pub const reset_failed_message = "Reset failed";

/// Selection, scroll window and transient message of the open card.
pub const CheatMenu = struct {
    selected: usize = 0,
    scroll_top: usize = 0,
    visible_rows: usize = 6,
    message: ?[]const u8 = null,
    selection_moved: bool = false,

    /// Applies one event. `ctx` provides `count`, `toggle`, `allOff`, `writeRestore`, `reset` and `reapply`.
    pub fn handle(self: *CheatMenu, event: Event, ctx: anytype) Action {
        self.message = null;
        const n = ctx.count();
        switch (event) {
            .up => if (self.selected > 0) self.moveTo(self.selected - 1),
            .down => if (self.selected + 1 < n) self.moveTo(self.selected + 1),
            .toggle => if (self.selected < n) ctx.toggle(self.selected),
            .all_off => ctx.allOff(),
            .close => return .close,
            .reset_game => {
                if (resetGame(ctx)) return .close;
                self.message = reset_failed_message;
            },
        }
        return .stay;
    }

    /// Returns and clears whether the selection moved since the last call.
    pub fn takeSelectionMoved(self: *CheatMenu) bool {
        const moved = self.selection_moved;
        self.selection_moved = false;
        return moved;
    }

    fn moveTo(self: *CheatMenu, index: usize) void {
        self.selected = index;
        self.selection_moved = true;
        const rows = @max(self.visible_rows, 1);
        if (index < self.scroll_top) self.scroll_top = index;
        if (index >= self.scroll_top + rows) self.scroll_top = index + 1 - rows;
    }
};

/// Writes Restore first; only then resets the core and reapplies cheats. Returns false when nothing was reset.
pub fn resetGame(ctx: anytype) bool {
    if (!ctx.writeRestore()) return false;
    ctx.reset();
    ctx.reapply();
    return true;
}
