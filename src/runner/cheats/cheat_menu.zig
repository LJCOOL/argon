//! Navigation, toggling and game reset for the in-runner Cheats card.

/// Mirrors `runner_input.CheatMenuEvent` by tag name so this file stays dependency-free.
pub const Event = enum { up, down, page_up, page_down, toggle, filter, reset_game, close };

/// Tells the host whether the card stays open.
pub const Action = enum { stay, close };

/// Message shown when Reset game cannot run.
pub const reset_failed_message = "Reset failed";

/// Snapshot capacity; matches `cht.max_cheats`.
pub const max_rows = 512;

/// Selection, scroll window and transient message of the open card.
pub const CheatMenu = struct {
    selected: usize = 0,
    scroll_top: usize = 0,
    visible_rows: usize = 6,
    message: ?[]const u8 = null,
    selection_moved: bool = false,
    /// `.cht` indices of the cheats that were on when the filter was entered.
    filter_rows: [max_rows]u16 = undefined,
    /// Rows in the snapshot; null shows the full list. `selected` and `scroll_top` count rows of the active list.
    filter_len: ?usize = null,

    /// Applies one event. `ctx` provides `count`, `isOn`, `toggle`, `writeRestore`, `reset` and `reapply`.
    pub fn handle(self: *CheatMenu, event: Event, ctx: anytype) Action {
        self.message = null;
        const n = self.rowCount(ctx.count());
        switch (event) {
            .up => if (self.selected > 0) self.moveTo(self.selected - 1),
            .down => if (self.selected + 1 < n) self.moveTo(self.selected + 1),
            .page_up => self.page(n, .up),
            .page_down => self.page(n, .down),
            .toggle => if (self.selected < n) ctx.toggle(self.cheatIndex(self.selected)),
            .filter => self.switchFilter(ctx),
            .close => return .close,
            .reset_game => {
                if (resetGame(ctx)) return .close;
                self.message = reset_failed_message;
            },
        }
        return .stay;
    }

    pub fn filtered(self: *const CheatMenu) bool {
        return self.filter_len != null;
    }

    /// Rows in the active list, given `n` cheats in total.
    pub fn rowCount(self: *const CheatMenu, n: usize) usize {
        return self.filter_len orelse n;
    }

    /// The `.cht` index shown on `row` of the active list.
    pub fn cheatIndex(self: *const CheatMenu, row: usize) usize {
        return if (self.filter_len != null) self.filter_rows[row] else row;
    }

    /// Whether X does anything: leaving the filter always can; entering needs a cheat that is on.
    pub fn canFilter(self: *const CheatMenu, ctx: anytype) bool {
        if (self.filtered()) return true;
        for (0..@min(ctx.count(), max_rows)) |i| if (ctx.isOn(i)) return true;
        return false;
    }

    fn switchFilter(self: *CheatMenu, ctx: anytype) void {
        if (self.filter_len) |len| {
            const cheat = if (self.selected < len) self.filter_rows[self.selected] else 0;
            self.filter_len = null;
            self.moveTo(cheat);
            return;
        }
        var len: usize = 0;
        var row: usize = 0;
        for (0..@min(ctx.count(), max_rows)) |i| {
            if (!ctx.isOn(i)) continue;
            if (i == self.selected) row = len;
            self.filter_rows[len] = @intCast(i);
            len += 1;
        }
        if (len == 0) return;
        self.filter_len = len;
        self.scroll_top = 0;
        self.moveTo(row);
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

/// Skips presenting a card frame identical to the last one, so the display engine is not
/// re-committed mid-scan for nothing.
pub const PresentGate = struct {
    /// Content key of the last presented frame; zero means none.
    last: u32 = 0,

    /// Returns whether to present the frame named by nonzero `key`, and records it if so.
    pub fn take(self: *PresentGate, key: u32, forced: bool) bool {
        if (!forced and key != 0 and key == self.last) return false;
        self.last = key;
        return true;
    }

    /// Forgets the last frame, so the next one is presented.
    pub fn forget(self: *PresentGate) void {
        self.last = 0;
    }
};
