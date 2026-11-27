//! Navigation, toggling and game reset for the in-runner Cheats card.

/// Mirrors `runner_input.CheatMenuEvent` by tag name so this file stays dependency-free.
pub const Event = enum { up, down, page_up, page_down, toggle, all_off, reset_game, close };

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
            .page_up => self.page(n, .up),
            .page_down => self.page(n, .down),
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

    /// Moves a page of rows, keeping the selection on the same visible row as the launcher's L1/R1 do.
    fn page(self: *CheatMenu, n: usize, direction: enum { up, down }) void {
        if (n == 0) return;
        const rows = @max(self.visible_rows, 1);
        const current = @min(self.selected, n - 1);
        const target = switch (direction) {
            .up => current -| rows,
            .down => current + @min(rows, n - 1 - current),
        };
        if (target == self.selected) return;
        const row = self.selected -| self.scroll_top;
        self.selected = target;
        self.selection_moved = true;
        self.scroll_top = @min(target -| row, n -| rows);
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
