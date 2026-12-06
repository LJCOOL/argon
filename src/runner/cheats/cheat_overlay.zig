//! Hosts the in-runner Cheats card: opening, event handling, rendering and teardown.
const std = @import("std");
const device = @import("device");
const input_map = @import("input_map");
const UiLayout = @import("ui_layout");
const input = @import("runner_input");
const libretro = @import("libretro");
const core_frame = @import("core_frame");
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

/// Owns the open card, its backdrop and card tiles while visible.
pub const Overlay = struct {
    menu: ?cheat_menu.CheatMenu = null,
    /// The paused game frame, dimmed, painted once at open in panel order.
    backdrop: ?[]u32 = null,
    /// Premultiplied card, blended on the CPU when the hardware path is unavailable.
    tile: ?[]u32 = null,
    /// Straight-alpha copy of `tile` for the hardware OSD layer, refreshed when `tile` changes.
    layer: ?[]u32 = null,
    /// Retained card pieces; the tile is only rewritten when a piece changes.
    retained: ?osd.CheatsRetained = null,
    /// Content keys for `backdrop` and `layer`, so unchanged pixels are not recopied to hardware.
    backdrop_key: u32 = 0,
    layer_key: u32 = 0,
    /// Skips re-presenting an unchanged card; the backdrop is fixed while open, so the card key names the frame.
    present_gate: cheat_menu.PresentGate = .{},
    marquee_start_ns: i64 = 0,
    /// Selection bar slide, in visible rows.
    bar_from: f64 = 0,
    bar_to: f64 = 0,
    bar_start_ns: i64 = 0,

    /// Releases the buffers if open.
    pub fn deinit(self: *Overlay, allocator: std.mem.Allocator) void {
        if (self.layer) |pixels| allocator.free(pixels);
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
        // The runner's UI scale is fixed for the session, so the tiles sized here stay valid while open.
        const layer = allocator.alloc(u32, tile_len) catch {
            argonrun_log.err("runner: cheats card layer allocation failed");
            return;
        };
        @memset(layer, 0);
        const tile = allocator.alloc(u32, tile_len) catch {
            allocator.free(layer);
            argonrun_log.err("runner: cheats card tile allocation failed");
            return;
        };
        @memset(tile, 0);
        const backdrop = allocator.alloc(u32, screen) catch {
            allocator.free(layer);
            allocator.free(tile);
            argonrun_log.err("runner: cheats card backdrop allocation failed");
            return;
        };
        const retained = osd.CheatsRetained.init(allocator, scale) catch {
            allocator.free(layer);
            allocator.free(tile);
            allocator.free(backdrop);
            argonrun_log.err("runner: cheats card retained pieces allocation failed");
            return;
        };
        // Same retained frame the Save States menu captures at open, composed with the current display settings.
        paintBackdrop(backdrop, video.saveStateFrameView(), config.background);
        self.* = .{ .menu = .{ .visible_rows = osd.CHEATS_VISIBLE_ROWS }, .layer = layer, .backdrop = backdrop, .tile = tile, .retained = retained, .backdrop_key = video.newContentKey(), .marquee_start_ns = @intCast(video.uiNowNs()) };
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

        const now: i64 = @intCast(video.uiNowNs());
        if (menu.takeSelectionMoved()) {
            self.marquee_start_ns = now;
            self.bar_from = osd.cheatsBarRow(self.bar_from, self.bar_to, self.bar_start_ns, now);
            self.bar_to = @floatFromInt(menu.selected - menu.scroll_top);
            self.bar_start_ns = now;
        }
        const tile = self.tile.?;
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
        const changed = if (menu.filtered()) blk: {
            const filtered: FilteredSource = .{ .session = config.session, .menu = menu };
            break :blk self.retained.?.render(config.io, allocator, tile, scale, &filtered, view, config.background, config.foreground, config.accent, config.button_layout);
        } else self.retained.?.render(config.io, allocator, tile, scale, config.session, view, config.background, config.foreground, config.accent, config.button_layout);
        const layer = self.layer.?;
        const width = osd.cheatsCardWidth(scale);
        const height = osd.cheatsCardHeight(scale);
        var rows: video.RowSpan = .{ .top = 0, .bottom = height };
        if (changed and self.layer_key != 0) {
            const dirty = self.retained.?.dirtyRows();
            rows = .{ .top = dirty.top, .bottom = @min(dirty.bottom, height) };
        }
        const base_key = self.layer_key;
        if (changed or self.layer_key == 0) {
            const first = @as(usize, rows.top) * width;
            const last = @as(usize, rows.bottom) * width;
            video.unpremultiplyCard(layer[first..last], tile[first..last]);
            self.layer_key = video.newContentKey();
        }
        const forced = video.settleUiDeferredFailure() or video.uiPresentRequired();
        if (!self.present_gate.take(self.layer_key, forced)) return true;
        var card = centredCard(layer, tile, width, height);
        if (card) |*c| {
            c.key = self.layer_key;
            // The layer can be patched from `base_key` by rewriting only the changed rows.
            if (base_key != self.layer_key and base_key != 0) c.patch = .{ .base_key = base_key, .rows = rows };
        }
        video.presentCardFrame(std.mem.sliceAsBytes(self.backdrop.?), self.backdrop_key, card);
        return true;
    }
};

const TilePixel = std.meta.Child(@FieldType(video.OsdTile, "pixels"));

/// Composes `frame` as the game shows it (scale, filter, effect, overlay), falling back to a plain fit.
fn paintBackdrop(backdrop: []u32, frame: ?core_frame.FrameView, fallback: u32) void {
    const sw = device.config.screen_width;
    const sh = device.config.screen_height;
    if (frame) |f| if (video.renderCorePreview(backdrop, .{ .x = 0, .y = 0, .width = sw, .height = sh }, f)) {
        video.toPanelOrder(device.config.panel_orientation, backdrop, sw);
        cheat_backdrop.dimInPlace(backdrop);
        return;
    };
    cheat_backdrop.paint(backdrop, sw, sh, device.config.panel_orientation == .rotated_180, frame, fallback);
}

/// Places the card at the centre of the screen; a card larger than the screen shows only the backdrop.
fn centredCard(layer: []const u32, tile: []const u32, tw: u32, th: u32) ?video.CardTile {
    const sw = device.config.screen_width;
    const sh = device.config.screen_height;
    if (tw > sw or th > sh) return null;
    const len = @as(usize, tw) * th;
    return .{
        .tile = .{
            .pixels = std.mem.bytesAsSlice(TilePixel, std.mem.sliceAsBytes(layer[0..len])),
            .width = tw,
            .height = th,
            .logical_x = (sw - tw) / 2,
            .logical_y = (sh - th) / 2,
        },
        .premultiplied = tile[0..len],
    };
}
