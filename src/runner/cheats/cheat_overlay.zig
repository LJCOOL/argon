//! Hosts the in-runner Cheats card: opening, event handling, rendering and teardown.
const std = @import("std");
const device = @import("device");
const input_map = @import("input_map");
const UiLayout = @import("ui_layout");
const input = @import("runner_input");
const libretro = @import("libretro");
const osd = @import("osd");
const argonrun_log = @import("runner_log");
const video = @import("../video/root.zig");
const savestate = @import("../savestate/root.zig");
const cheat_menu = @import("cheat_menu.zig");
const cheat_backdrop = @import("cheat_backdrop.zig");
const Session = @import("session.zig").Session;

comptime {
    const a = @typeInfo(input.CheatMenuEvent).@"enum".fields;
    const b = @typeInfo(cheat_menu.Event).@"enum".fields;
    std.debug.assert(a.len == b.len);
    for (a, b) |x, y| std.debug.assert(std.mem.eql(u8, x.name, y.name));
}

/// Carries the session values the card needs.
pub const Config = struct {
    io: std.Io,
    /// Names the per-game slot directory that holds Restore.
    slot_dir: [:0]const u8,
    ui_layout: UiLayout,
    button_layout: input_map.ButtonLayout,
    background: u32,
    foreground: u32,
    accent: u32,
    session: *Session,
};

/// Presents the filter snapshot to the renderer as rows, mapping each back to its `.cht` index.
const FilteredSource = struct {
    session: *Session,
    menu: *const cheat_menu.CheatMenu,

    pub fn count(self: *const FilteredSource) usize {
        return self.menu.rowCount(self.session.count());
    }
    pub fn desc(self: *const FilteredSource, row: usize) []const u8 {
        return self.session.desc(self.menu.cheatIndex(row));
    }
    pub fn isOn(self: *const FilteredSource, row: usize) bool {
        return self.session.isOn(self.menu.cheatIndex(row));
    }
};

/// Adapts the live session and core to `cheat_menu.CheatMenu.handle`.
const Ctx = struct {
    session: *Session,
    fns: *const libretro.CoreFns,
    allocator: std.mem.Allocator,
    slot_dir: [:0]const u8,

    pub fn count(self: *Ctx) usize {
        return self.session.count();
    }
    pub fn toggle(self: *Ctx, i: usize) void {
        self.session.toggle(i);
    }
    pub fn isOn(self: *Ctx, i: usize) bool {
        return self.session.isOn(i);
    }
    /// Fails without writing when the core has no `retro_reset`, so Reset game shows `Reset failed`.
    pub fn writeRestore(self: *Ctx) bool {
        if (self.fns.retro_reset == null) return false;
        const sidecar = self.session.sidecarBytes(self.allocator);
        defer if (sidecar) |bytes| self.allocator.free(bytes);
        return savestate.writeRestoreSlot(self.fns, self.allocator, self.slot_dir, video.saveStateFrameView(), sidecar);
    }
    pub fn reset(self: *Ctx) void {
        self.fns.retro_reset.?();
    }
    pub fn reapply(self: *Ctx) void {
        self.session.reapply();
    }
};

/// Owns the open card, its screen canvas and card tile while visible.
pub const Overlay = struct {
    menu: ?cheat_menu.CheatMenu = null,
    canvas: ?[]u32 = null,
    /// The paused game frame, dimmed, painted once at open.
    backdrop: ?[]u32 = null,
    tile: ?[]u32 = null,
    /// Retained card pieces; the tile is only rewritten when a piece changes.
    retained: ?osd.CheatsRetained = null,
    marquee_start_ns: i64 = 0,
    /// Selection bar slide, in visible rows.
    bar_from: f64 = 0,
    bar_to: f64 = 0,
    bar_start_ns: i64 = 0,

    /// Releases the buffers if open.
    pub fn deinit(self: *Overlay, allocator: std.mem.Allocator) void {
        if (self.canvas) |pixels| allocator.free(pixels);
        if (self.tile) |pixels| allocator.free(pixels);
        if (self.backdrop) |pixels| allocator.free(pixels);
        if (self.retained) |*retained| retained.deinit(allocator);
        self.* = .{};
    }

    /// Consumes the open request every frame; opens only when cheats exist and no other menu is showing.
    pub fn openIfRequested(self: *Overlay, allocator: std.mem.Allocator, input_state: *input.State, config: Config, blocked: bool) void {
        if (!input.consumePendingCheatsOpen(input_state)) return;
        if (self.menu != null or blocked or !config.session.available()) return;
        const screen = @as(usize, device.config.screen_width) * device.config.screen_height;
        const scale = config.ui_layout.scale;
        const tile_len = @as(usize, osd.cheatsCardWidth(scale)) * osd.cheatsCardHeight(scale);
        const canvas = allocator.alloc(u32, screen) catch {
            argonrun_log.err("runner: cheats card canvas allocation failed");
            return;
        };
        const tile = allocator.alloc(u32, tile_len) catch {
            allocator.free(canvas);
            argonrun_log.err("runner: cheats card tile allocation failed");
            return;
        };
        const backdrop = allocator.alloc(u32, screen) catch {
            allocator.free(canvas);
            allocator.free(tile);
            argonrun_log.err("runner: cheats card backdrop allocation failed");
            return;
        };
        const retained = osd.CheatsRetained.init(allocator, scale) catch {
            allocator.free(canvas);
            allocator.free(tile);
            allocator.free(backdrop);
            argonrun_log.err("runner: cheats card retained pieces allocation failed");
            return;
        };
        // Same retained frame the Save States menu captures at open.
        cheat_backdrop.paint(backdrop, device.config.screen_width, device.config.screen_height, device.config.panel_orientation == .rotated_180, video.saveStateFrameView(), config.background);
        self.* = .{ .menu = .{ .visible_rows = osd.CHEATS_VISIBLE_ROWS }, .canvas = canvas, .backdrop = backdrop, .tile = tile, .retained = retained, .marquee_start_ns = @intCast(video.uiNowNs()) };
        input.setCheatMenuActive(input_state, true);
    }

    /// Runs one card frame and reports whether the card consumed it (the core stays paused).
    pub fn runFrame(self: *Overlay, allocator: std.mem.Allocator, input_state: *input.State, fns: *const libretro.CoreFns, config: Config) bool {
        const menu = if (self.menu) |*m| m else return false;
        var ctx: Ctx = .{ .session = config.session, .fns = fns, .allocator = allocator, .slot_dir = config.slot_dir };
        while (input.consumeCheatMenuEvent(input_state)) |event| {
            const mapped = std.meta.stringToEnum(cheat_menu.Event, @tagName(event)).?;
            if (menu.handle(mapped, &ctx) == .close) {
                self.deinit(allocator);
                input.setCheatMenuActive(input_state, false);
                return true;
            }
        }

        video.menu_perf.end(.input);
        const now: i64 = @intCast(video.uiNowNs());
        if (menu.takeSelectionMoved()) {
            self.marquee_start_ns = now;
            self.bar_from = osd.cheatsBarRow(self.bar_from, self.bar_to, self.bar_start_ns, now);
            self.bar_to = @floatFromInt(menu.selected - menu.scroll_top);
            self.bar_start_ns = now;
        }
        const canvas = self.canvas.?;
        const tile = self.tile.?;
        @memcpy(canvas, self.backdrop.?);
        const scale = config.ui_layout.scale;
        const view: osd.CheatsCardView = .{
            .selected = menu.selected,
            .scroll_top = menu.scroll_top,
            .marquee_elapsed_ns = now - self.marquee_start_ns,
            .message = menu.message,
            .bar_row = osd.cheatsBarRow(self.bar_from, self.bar_to, self.bar_start_ns, now),
            .filtered = menu.filtered(),
            .show_filter_hint = menu.canFilter(&ctx),
        };
        if (menu.filtered()) {
            const filtered: FilteredSource = .{ .session = config.session, .menu = menu };
            _ = self.retained.?.render(config.io, allocator, tile, scale, &filtered, view, config.background, config.foreground, config.accent, config.button_layout);
        } else {
            _ = self.retained.?.render(config.io, allocator, tile, scale, config.session, view, config.background, config.foreground, config.accent, config.button_layout);
        }
        blitCentered(canvas, tile, osd.cheatsCardWidth(scale), osd.cheatsCardHeight(scale));
        video.menu_perf.end(.render);
        video.presentUiFrame(canvas);
        return true;
    }
};

/// Blends the premultiplied card tile onto the centre of the screen canvas in panel scan order.
fn blitCentered(canvas: []u32, tile: []const u32, tw: u32, th: u32) void {
    const sw: usize = device.config.screen_width;
    const sh: usize = device.config.screen_height;
    if (tw > sw or th > sh) return;
    const ox = (sw - tw) / 2;
    const oy = (sh - th) / 2;
    const rotated = device.config.panel_orientation == .rotated_180;
    for (0..th) |y| for (0..tw) |x| {
        const src = tile[y * tw + x];
        const a = src >> 24;
        if (a == 0) continue;
        const lx = ox + x;
        const ly = oy + y;
        const index = if (rotated) (sh - 1 - ly) * sw + (sw - 1 - lx) else ly * sw + lx;
        canvas[index] = if (a == 255) src else over(src, canvas[index], a);
    };
}

fn over(src: u32, dst: u32, a: u32) u32 {
    var out: u32 = 0xff000000;
    inline for ([_]u5{ 0, 8, 16 }) |shift| {
        const s = (src >> shift) & 0xff;
        const d = (dst >> shift) & 0xff;
        const c: u32 = @min(255, s + d * (255 - a) / 255);
        out |= c << shift;
    }
    return out;
}
