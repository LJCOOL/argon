//! Hosts the in-runner Save States menu: opening, event handling, rendering and teardown.
const std = @import("std");
const device = @import("device");
const input_map = @import("input_map");
const UiLayout = @import("ui_layout");
const input = @import("runner_input");
const libretro = @import("libretro");
const save_state_menu = @import("save_state_menu.zig");
const cheats = @import("../cheats/root.zig");
const video = @import("../video/root.zig");
const argonrun_log = @import("runner_log");

/// Carries the session values the menu needs.
pub const Config = struct {
    /// Supplies filesystem access for slot listing.
    io: std.Io,
    /// Names the per-game slot directory.
    slot_dir: [:0]const u8,
    /// Sizes menu content for the runner screen.
    ui_layout: UiLayout,
    /// Selects the face-button convention.
    button_layout: input_map.ButtonLayout,
    /// Sets the menu background colour.
    background: u32,
    /// Sets the menu foreground colour.
    foreground: u32,
    /// Sets the menu accent colour.
    accent: u32,
    /// Borrows the game's cheat session; null when the runner has none.
    cheats: ?*cheats.Session = null,
    /// Gives the game's play time when the menu opens, for rewind ages.
    play_ms: u64 = 0,
};

/// Owns the open menu and its canvas while visible.
pub const Overlay = struct {
    /// Holds the open menu, or null when closed.
    menu: ?save_state_menu.Menu = null,
    /// Holds the render canvas while the menu is open.
    canvas: ?[]u32 = null,
    /// Records a state load until `consumeLoaded` reports it.
    loaded: bool = false,

    /// Releases the menu and canvas if open.
    pub fn deinit(self: *Overlay, allocator: std.mem.Allocator) void {
        if (self.menu) |*menu| menu.deinit(allocator);
        if (self.canvas) |pixels| allocator.free(pixels);
    }

    /// Opens the menu when input requested it and none is showing.
    pub fn openIfRequested(self: *Overlay, allocator: std.mem.Allocator, input_state: *input.State, config: Config) void {
        if (self.menu == null and input.consumePendingSaveStateOpen(input_state)) {
            input.setSaveStateMenuActive(input_state, true);
            const pending_frame = video.saveStateFrameView();

            const menu_pixel_count = std.math.mul(usize, @as(usize, device.config.screen_width), @as(usize, device.config.screen_height)) catch 0;
            if (menu_pixel_count == 0) {
                argonrun_log.err("runner: save-state menu canvas size invalid");
                input.setSaveStateMenuActive(input_state, false);
            } else if (allocator.alloc(u32, menu_pixel_count)) |pixels| {
                self.canvas = pixels;
                self.menu = save_state_menu.Menu.open(allocator, config.io, config.slot_dir, pending_frame) catch |err| blk: {
                    var err_buf: [128]u8 = undefined;
                    const err_msg = std.fmt.bufPrint(&err_buf, "runner: save-state menu open failed: {s}", .{@errorName(err)}) catch "runner: save-state menu open failed";
                    argonrun_log.err(err_msg);
                    allocator.free(pixels);
                    self.canvas = null;
                    input.setSaveStateMenuActive(input_state, false);
                    break :blk null;
                };
                if (self.menu) |*menu| {
                    menu.ui_layout = config.ui_layout;
                    menu.cheats = config.cheats;
                    menu.play_ms = config.play_ms;
                }
            } else |err| {
                var err_buf: [128]u8 = undefined;
                const err_msg = std.fmt.bufPrint(&err_buf, "runner: save-state menu canvas allocation failed: {s}", .{@errorName(err)}) catch "runner: save-state menu canvas allocation failed";
                argonrun_log.err(err_msg);
                input.setSaveStateMenuActive(input_state, false);
            }
        }
    }

    /// Reports once that a state was loaded from the menu.
    pub fn consumeLoaded(self: *Overlay) bool {
        defer self.loaded = false;
        return self.loaded;
    }

    /// Runs one menu frame and reports whether the menu consumed the frame.
    pub fn runFrame(self: *Overlay, allocator: std.mem.Allocator, input_state: *input.State, fns: *const libretro.CoreFns, config: Config) bool {
        if (self.menu) |*menu| {
            const menu_button_layout: save_state_menu.Menu.ButtonLayout = switch (config.button_layout) {
                .nintendo => .nintendo,
                .playstation => .playstation,
            };
            while (input.consumeSaveStateMenuEvent(input_state)) |event| {
                const action = menu.handle(save_state_menu.eventForButtonLayout(event, menu_button_layout), fns, allocator);
                if (action == .loaded) self.loaded = true;
            }

            const now_i: i64 = @intCast(video.uiNowNs());
            // A settled deferred failure shows a stale game frame; recording and screenshots capture presented frames.
            const settled = video.settleUiDeferredFailure();
            if (menu.shouldRender(now_i, settled or video.uiPresentRequired())) {
                menu.renderWithLayout(allocator, self.canvas.?, now_i, .{
                    .background = config.background,
                    .foreground = config.foreground,
                    .accent = config.accent,
                }, menu_button_layout);
                menu.finishFrame(now_i, video.presentUiFrame(self.canvas.?));
            }

            if (menu.transitionComplete(now_i)) {
                menu.deinit(allocator);
                self.menu = null;
                allocator.free(self.canvas.?);
                self.canvas = null;
                input.setSaveStateMenuActive(input_state, false);
            }
            return true;
        }
        return false;
    }
};
