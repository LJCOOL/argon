//! Exercises the Settings card drawn from retained pieces against the full redraw.

const fixtures = @import("fixtures.zig");
const std = fixtures.std;
const subject = fixtures.subject;

const bg: u32 = 0xff101010;
const fg: u32 = 0xfff0f0f0;
const accent: u32 = 0xffe94560;

fn expectNear(want: []const u32, got: []const u32) !void {
    for (want, got, 0..) |a, b, i| {
        inline for ([_]u5{ 0, 8, 16, 24 }) |sh| {
            const ca: i32 = @intCast((a >> sh) & 0xFF);
            const cb: i32 = @intCast((b >> sh) & 0xFF);
            if (@abs(ca - cb) > 2) {
                std.debug.print("pixel {d}: want {x:0>8} got {x:0>8}\n", .{ i, a, b });
                return error.TestExpectedEqual;
            }
        }
    }
}

const Rig = struct {
    retained: subject.SettingsRetained,
    tile: []u32,
    want: []u32,
    scale: u8,
    width: u32,
    height: u32,

    fn init(scale: u8) !Rig {
        const width: u32 = 280 * @as(u32, scale);
        const height: u32 = 156 * @as(u32, scale);
        const n = @as(usize, width) * height;
        const tile = try std.testing.allocator.alloc(u32, n);
        errdefer std.testing.allocator.free(tile);
        const want = try std.testing.allocator.alloc(u32, n);
        errdefer std.testing.allocator.free(want);
        return .{ .retained = try subject.SettingsRetained.init(std.testing.allocator, width, height), .tile = tile, .want = want, .scale = scale, .width = width, .height = height };
    }
    fn deinit(self: *Rig) void {
        self.retained.deinit(std.testing.allocator);
        std.testing.allocator.free(self.tile);
        std.testing.allocator.free(self.want);
    }
    fn k(self: *const Rig) f64 {
        return @as(f64, @floatFromInt(self.scale)) / 2.0;
    }
    fn draw(self: *Rig) bool {
        return self.retained.render(std.testing.io, std.testing.allocator, self.tile, self.width, self.height, self.k(), self.scale, bg, fg, accent);
    }
    fn check(self: *Rig) !void {
        subject.TestAccess.renderSettingsReference(std.testing.io, std.testing.allocator, self.want, self.width, self.height, self.k(), self.scale, bg, fg, accent);
        try expectNear(self.want, self.tile);
    }
};

const Case = struct {
    tag: []const u8 = "NES",
    native: subject.DisplayEffect = .off,
    focus: subject.SettingsFocus = .scaling,
    mode: subject.ScaleMode = .fit,
    overlay: bool = false,
    overlay_available: bool = true,
    effect: subject.DisplayEffect = .off,
    layout: subject.TestAccess.input_map.ButtonLayout = .nintendo,
    /// Sliding selection position; null rests on the focus.
    slide: ?f64 = null,
};

fn apply(case: Case) void {
    const s = subject.get();
    s.settings_system_tag = case.tag;
    s.settings_native_effect = case.native;
    s.settings_focus = case.focus;
    s.settings_scale_mode = case.mode;
    s.settings_overlay = case.overlay;
    s.settings_overlay_available = case.overlay_available;
    s.settings_display_effect = case.effect;
    s.settings_button_layout = case.layout;
    subject.TestAccess.setSettingsSelectionSlide(case.slide);
}

test "retained settings matches reference" {
    defer subject.resetState();
    const cases = [_]Case{
        .{},
        .{ .focus = .overlay, .overlay = true },
        .{ .focus = .overlay, .overlay_available = false },
        .{ .native = .lcd, .focus = .effect, .mode = .fit },
        .{ .native = .lcd, .focus = .effect, .mode = .integer, .effect = .lcd },
        .{ .native = .lcd, .focus = .scaling, .mode = .integer },
        .{ .tag = "DS", .focus = .ds_layout },
        .{ .tag = "DS", .focus = .overlay, .overlay_available = false },
        .{ .tag = "DS", .focus = .effect, .slide = 2.3 },
        .{ .tag = "DS", .focus = .ds_layout, .slide = 1.5 },
        .{ .focus = .overlay, .slide = 0.3 },
        .{ .layout = .playstation },
    };
    for ([_]u8{ 1, 2, 3 }) |scale| {
        var rig = try Rig.init(scale);
        defer rig.deinit();
        for (cases) |case| {
            apply(case);
            _ = rig.draw();
            rig.check() catch |e| {
                std.debug.print("scale {d} case {any}\n", .{ scale, case });
                return e;
            };
        }
    }
}

test "steady settings frame redraws nothing" {
    defer subject.resetState();
    var rig = try Rig.init(2);
    defer rig.deinit();
    apply(.{ .native = .lcd, .focus = .overlay });
    try std.testing.expect(rig.draw());
    rig.retained.card.resetCounters();
    try std.testing.expect(!rig.draw());
    try std.testing.expectEqual(@as(u32, 0), rig.retained.card.redraws);
}

test "changing a value redraws only that row" {
    defer subject.resetState();
    var rig = try Rig.init(2);
    defer rig.deinit();
    apply(.{ .native = .lcd, .focus = .effect, .mode = .integer });
    _ = rig.draw();
    rig.retained.card.resetCounters();
    subject.get().settings_display_effect = .lcd;
    try std.testing.expect(rig.draw());
    try std.testing.expectEqual(@as(u32, 1), rig.retained.card.redraws);
    try rig.check();
}

test "settings bar slide redraws at most the bar" {
    defer subject.resetState();
    var rig = try Rig.init(2);
    defer rig.deinit();
    apply(.{ .tag = "DS", .focus = .effect, .slide = 1.0 });
    _ = rig.draw();
    rig.retained.card.resetCounters();
    subject.TestAccess.setSettingsSelectionSlide(1.4);
    try std.testing.expect(rig.draw());
    try std.testing.expect(rig.retained.card.redraws <= 1);
    try rig.check();
}

test "layout tile keeps settings pixels on a steady frame" {
    defer subject.resetState();
    defer subject.releaseSettingsRetained();
    const layout = fixtures.Layout.init(1024, 768, null, 3);
    const first = fixtures.renderLayoutTile(std.testing.io, std.testing.allocator, layout, .settings, 0, bg, fg, accent);
    const copy = try std.testing.allocator.dupe(u32, std.mem.bytesAsSlice(u32, std.mem.sliceAsBytes(first.pixels)));
    defer std.testing.allocator.free(copy);
    // A hints render reuses the shared layout storage; settings must repaint it afterwards.
    _ = fixtures.renderLayoutTile(std.testing.io, std.testing.allocator, layout, .hints, 0, bg, fg, accent);
    const again = fixtures.renderLayoutTile(std.testing.io, std.testing.allocator, layout, .settings, 0, bg, fg, accent);
    try std.testing.expect(std.mem.eql(u32, copy, std.mem.bytesAsSlice(u32, std.mem.sliceAsBytes(again.pixels))));
}

fn openSettings() void {
    subject.beginSettingsCard();
    subject.triggerOsd(.settings, 0, 0, std.math.maxInt(i32), 0);
}

test "closing settings with animations off releases its pieces" {
    defer subject.resetState();
    subject.get().animations_enabled = false;
    const layout = fixtures.Layout.init(1024, 768, null, 3);
    openSettings();
    _ = fixtures.renderLayoutTile(std.testing.io, std.testing.allocator, layout, .settings, 0, bg, fg, accent);
    try std.testing.expect(subject.TestAccess.settingsRetained() != null);
    subject.startDismissal(1);
    try std.testing.expectEqual(subject.OsdType.none, subject.get().active_osd);
    try std.testing.expect(subject.TestAccess.settingsRetained() == null);

    openSettings();
    _ = fixtures.renderLayoutTile(std.testing.io, std.testing.allocator, layout, .settings, 0, bg, fg, accent);
    const retained = subject.TestAccess.settingsRetained() orelse return error.TestExpectedEqual;
    // Chrome, bar, both text rows and the Screen size arrows (Overlay is disabled): a full first draw.
    try std.testing.expectEqual(@as(u32, 5), retained.card.redraws);
}

test "legacy settings tile matches the full redraw" {
    defer subject.resetState();
    openSettings();
    subject.get().settings_focus = .overlay;
    subject.get().settings_overlay_available = true;
    fixtures.renderCardTile(std.testing.io, std.testing.allocator, .settings, 0, bg, fg, accent);
    const w = subject.SETTINGS_CARD_TILE_W;
    const h = subject.SETTINGS_CARD_TILE_H;
    const want = try std.testing.allocator.alloc(u32, @as(usize, w) * h);
    defer std.testing.allocator.free(want);
    subject.TestAccess.renderSettingsReference(std.testing.io, std.testing.allocator, want, w, h, 1.0, 2, bg, fg, accent);
    try expectNear(want, std.mem.bytesAsSlice(u32, std.mem.sliceAsBytes(&subject.settings_card_tile)));
}
