const std = @import("std");
const cheat_menu = @import("cheat_menu.zig");
const CheatMenu = cheat_menu.CheatMenu;

const Call = enum { write_restore, reset, reapply };

const FakeCtx = struct {
    on: [20]bool = [_]bool{false} ** 20,
    n: usize = 3,
    write_ok: bool = true,
    calls: [8]Call = undefined,
    call_count: usize = 0,

    fn record(self: *FakeCtx, call: Call) void {
        self.calls[self.call_count] = call;
        self.call_count += 1;
    }
    pub fn count(self: *FakeCtx) usize {
        return self.n;
    }
    pub fn toggle(self: *FakeCtx, i: usize) void {
        self.on[i] = !self.on[i];
    }
    pub fn allOff(self: *FakeCtx) void {
        @memset(&self.on, false);
    }
    pub fn writeRestore(self: *FakeCtx) bool {
        self.record(.write_restore);
        return self.write_ok;
    }
    pub fn reset(self: *FakeCtx) void {
        self.record(.reset);
    }
    pub fn reapply(self: *FakeCtx) void {
        self.record(.reapply);
    }
};

test "toggle flips selected cheat" {
    var ctx: FakeCtx = .{};
    var menu: CheatMenu = .{};
    _ = menu.handle(.down, &ctx);
    try std.testing.expectEqual(cheat_menu.Action.stay, menu.handle(.toggle, &ctx));
    try std.testing.expect(ctx.on[1]);
    try std.testing.expect(!ctx.on[0]);
    _ = menu.handle(.toggle, &ctx);
    try std.testing.expect(!ctx.on[1]);
}

test "all off clears every cheat" {
    var ctx: FakeCtx = .{};
    ctx.on[0] = true;
    ctx.on[2] = true;
    var menu: CheatMenu = .{};
    try std.testing.expectEqual(cheat_menu.Action.stay, menu.handle(.all_off, &ctx));
    for (ctx.on) |on| try std.testing.expect(!on);
}

test "selection stays visible when scrolling" {
    var ctx: FakeCtx = .{ .n = 20 };
    var menu: CheatMenu = .{ .visible_rows = 6 };
    for (0..19) |_| _ = menu.handle(.down, &ctx);
    try std.testing.expectEqual(@as(usize, 19), menu.selected);
    try std.testing.expectEqual(@as(usize, 14), menu.scroll_top);
    _ = menu.handle(.down, &ctx);
    try std.testing.expectEqual(@as(usize, 19), menu.selected);
    for (0..19) |_| _ = menu.handle(.up, &ctx);
    try std.testing.expectEqual(@as(usize, 0), menu.selected);
    try std.testing.expectEqual(@as(usize, 0), menu.scroll_top);
}

test "reset writes restore slot before resetting" {
    var ctx: FakeCtx = .{};
    var menu: CheatMenu = .{};
    try std.testing.expectEqual(cheat_menu.Action.close, menu.handle(.reset_game, &ctx));
    try std.testing.expectEqualSlices(Call, &.{ .write_restore, .reset, .reapply }, ctx.calls[0..ctx.call_count]);
    try std.testing.expect(menu.message == null);
}

test "reset aborted when restore write fails" {
    var ctx: FakeCtx = .{ .write_ok = false };
    var menu: CheatMenu = .{};
    try std.testing.expectEqual(cheat_menu.Action.stay, menu.handle(.reset_game, &ctx));
    try std.testing.expectEqualSlices(Call, &.{.write_restore}, ctx.calls[0..ctx.call_count]);
    try std.testing.expectEqualStrings("Reset failed", menu.message.?);
    // The next action clears the message.
    _ = menu.handle(.down, &ctx);
    try std.testing.expect(menu.message == null);
}

test "back closes" {
    var ctx: FakeCtx = .{};
    var menu: CheatMenu = .{};
    try std.testing.expectEqual(cheat_menu.Action.close, menu.handle(.close, &ctx));
}

test "selection moves mark the marquee restart" {
    var ctx: FakeCtx = .{};
    var menu: CheatMenu = .{};
    try std.testing.expect(!menu.takeSelectionMoved());
    _ = menu.handle(.down, &ctx);
    try std.testing.expect(menu.takeSelectionMoved());
    try std.testing.expect(!menu.takeSelectionMoved());
}

test "L1 and R1 page by the visible rows, keeping the bar's row" {
    var ctx: FakeCtx = .{ .n = 20 };
    var menu: CheatMenu = .{ .visible_rows = 6 };
    _ = menu.handle(.down, &ctx);
    _ = menu.handle(.down, &ctx);
    _ = menu.takeSelectionMoved();
    _ = menu.handle(.page_down, &ctx);
    try std.testing.expectEqual(@as(usize, 8), menu.selected);
    try std.testing.expectEqual(@as(usize, 6), menu.scroll_top);
    try std.testing.expect(menu.takeSelectionMoved());
    _ = menu.handle(.page_down, &ctx);
    _ = menu.handle(.page_down, &ctx);
    try std.testing.expectEqual(@as(usize, 19), menu.selected);
    try std.testing.expectEqual(@as(usize, 14), menu.scroll_top);
    _ = menu.handle(.page_down, &ctx);
    try std.testing.expect(!menu.takeSelectionMoved() or menu.selected == 19);
    _ = menu.handle(.page_up, &ctx);
    try std.testing.expectEqual(@as(usize, 13), menu.selected);
    try std.testing.expectEqual(@as(usize, 8), menu.scroll_top);
    _ = menu.handle(.page_up, &ctx);
    _ = menu.handle(.page_up, &ctx);
    _ = menu.handle(.page_up, &ctx);
    try std.testing.expectEqual(@as(usize, 0), menu.selected);
    try std.testing.expectEqual(@as(usize, 0), menu.scroll_top);
}

test "paging a list shorter than a page clamps to the ends" {
    var ctx: FakeCtx = .{ .n = 3 };
    var menu: CheatMenu = .{ .visible_rows = 6 };
    _ = menu.handle(.page_down, &ctx);
    try std.testing.expectEqual(@as(usize, 2), menu.selected);
    try std.testing.expectEqual(@as(usize, 0), menu.scroll_top);
    _ = menu.handle(.page_up, &ctx);
    try std.testing.expectEqual(@as(usize, 0), menu.selected);
}
