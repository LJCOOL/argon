//! Exercises osd animation behavior and regression cases.

const fixtures = @import("fixtures.zig");
const std = fixtures.std;
const subject = fixtures.subject;

const ANIM_DURATION_NS = subject.ANIM_DURATION_NS;

const OsdAnimState = subject.OsdAnimState;

const OsdType = subject.OsdType;

const activeOsdIsStrip = subject.activeOsdIsStrip;

const commitFfBadgeRender = subject.TestAccess.commitFfBadgeRender;

const resetAnimState = subject.resetAnimState;

const triggerOsd = subject.triggerOsd;

const updateAnimState = subject.updateAnimState;

fn ffBadgeNeedsRender(glyph: []const u8) bool {
    return !(&subject.ff_badge_tile_ready).* or !std.mem.eql(u8, glyph, (&subject.ff_badge_last_glyph).*);
}

test "FF badge lifecycle preserves failed state and retries" {
    const old_ready = (&subject.ff_badge_tile_ready).*;
    const old_glyph = (&subject.ff_badge_last_glyph).*;
    defer {
        (&subject.ff_badge_tile_ready).* = old_ready;
        (&subject.ff_badge_last_glyph).* = old_glyph;
    }

    (&subject.ff_badge_tile_ready).* = true;
    (&subject.ff_badge_last_glyph).* = "old";
    commitFfBadgeRender("new", false);
    try std.testing.expect(!(&subject.ff_badge_tile_ready).*);
    try std.testing.expectEqualStrings("old", (&subject.ff_badge_last_glyph).*);

    try std.testing.expect(ffBadgeNeedsRender("new"));
    commitFfBadgeRender("new", true);
    try std.testing.expect((&subject.ff_badge_tile_ready).*);
    try std.testing.expectEqualStrings("new", (&subject.ff_badge_last_glyph).*);
    try std.testing.expect(!ffBadgeNeedsRender("new"));
    try std.testing.expect(ffBadgeNeedsRender("other"));
}

test "triggerOsd: idle→appearing" {
    resetAnimState();
    (&subject.card_tile_ready).* = true;

    triggerOsd(.volume, 50, 0, 1_000_000_000, 0);

    try std.testing.expectEqual(OsdType.volume, (&subject.active_osd).*);
    try std.testing.expectEqual(OsdAnimState.appearing, (&subject.anim_state).*);
    try std.testing.expectEqual(@as(f32, 0.0), (&subject.anim_t).*);
    try std.testing.expectEqual(@as(i64, 0), (&subject.anim_start_ns).*);
    try std.testing.expectEqual(@as(i64, 1_000_000_000), (&subject.hide_at_ns).*);
    try std.testing.expectEqual(@as(u8, 50), (&subject.osd_level_cache).*);
    try std.testing.expectEqual(@as(u8, 0), (&subject.disc_num_cache).*);
    try std.testing.expectEqual(@as(bool, false), (&subject.card_tile_ready).*);
}

test "triggerOsd: same-type update during visible" {
    resetAnimState();
    (&subject.card_tile_ready).* = true;
    (&subject.active_osd).* = .volume;
    (&subject.anim_state).* = .visible;
    (&subject.anim_start_ns).* = 0;
    (&subject.hide_at_ns).* = 5_000_000_000;
    (&subject.osd_level_cache).* = 50;

    triggerOsd(.volume, 75, 0, 2_000_000_000, 10_000_000_000);

    try std.testing.expectEqual(@as(u8, 75), (&subject.osd_level_cache).*);
    try std.testing.expectEqual(@as(i64, 12_000_000_000), (&subject.hide_at_ns).*);
    try std.testing.expectEqual(OsdAnimState.visible, (&subject.anim_state).*);
    try std.testing.expectEqual(@as(bool, false), (&subject.card_tile_ready).*);
}

test "triggerOsd: same-type update during appearing" {
    resetAnimState();
    (&subject.card_tile_ready).* = true;
    (&subject.active_osd).* = .volume;
    (&subject.anim_state).* = .appearing;
    (&subject.anim_start_ns).* = 0;
    (&subject.hide_at_ns).* = 5_000_000_000;
    (&subject.osd_level_cache).* = 50;

    triggerOsd(.volume, 30, 0, 1_000_000_000, 10_000_000_000);

    try std.testing.expectEqual(@as(u8, 30), (&subject.osd_level_cache).*);
    try std.testing.expectEqual(@as(i64, 11_000_000_000), (&subject.hide_at_ns).*);
    try std.testing.expectEqual(OsdAnimState.appearing, (&subject.anim_state).*);
    try std.testing.expectEqual(@as(bool, false), (&subject.card_tile_ready).*);
}

test "triggerOsd: same-type interrupt during dismissing" {
    resetAnimState();
    (&subject.card_tile_ready).* = true;
    (&subject.active_osd).* = .brightness;
    (&subject.anim_state).* = .dismissing;
    (&subject.anim_start_ns).* = 0;
    (&subject.hide_at_ns).* = 50_000_000;
    (&subject.osd_level_cache).* = 80;

    triggerOsd(.brightness, 80, 0, 1_000_000_000, 60_000_000);

    try std.testing.expectEqual(OsdAnimState.appearing, (&subject.anim_state).*);
    try std.testing.expectEqual(@as(f32, 0.0), (&subject.anim_t).*);
    try std.testing.expectEqual(@as(i64, 60_000_000), (&subject.anim_start_ns).*);
    try std.testing.expectEqual(@as(i64, 1_060_000_000), (&subject.hide_at_ns).*);
    try std.testing.expectEqual(@as(bool, false), (&subject.card_tile_ready).*);
}

test "triggerOsd: different-type replacement" {
    resetAnimState();
    (&subject.card_tile_ready).* = true;
    (&subject.active_osd).* = .volume;
    (&subject.anim_state).* = .visible;
    (&subject.anim_start_ns).* = 0;
    (&subject.hide_at_ns).* = 5_000_000_000;
    (&subject.osd_level_cache).* = 50;

    triggerOsd(.brightness, 60, 0, 1_000_000_000, 50_000_000);

    try std.testing.expectEqual(OsdType.brightness, (&subject.active_osd).*);
    try std.testing.expectEqual(OsdAnimState.appearing, (&subject.anim_state).*);
    try std.testing.expectEqual(@as(f32, 0.0), (&subject.anim_t).*);
    try std.testing.expectEqual(@as(i64, 50_000_000), (&subject.anim_start_ns).*);
    try std.testing.expectEqual(@as(bool, false), (&subject.card_tile_ready).*);
}

test "triggerOsd: disc type trigger" {
    resetAnimState();
    (&subject.card_tile_ready).* = true;

    triggerOsd(.disc, 0, 3, 1_000_000_000, 0);

    try std.testing.expectEqual(OsdType.disc, (&subject.active_osd).*);
    try std.testing.expectEqual(@as(u8, 3), (&subject.disc_num_cache).*);
    try std.testing.expectEqual(OsdAnimState.appearing, (&subject.anim_state).*);
    try std.testing.expectEqual(@as(i64, 0), (&subject.anim_start_ns).*);
    try std.testing.expectEqual(@as(bool, false), (&subject.card_tile_ready).*);
}

test "triggerOsd: warning type trigger" {
    resetAnimState();
    (&subject.card_tile_ready).* = true;

    triggerOsd(.warning, 10, 0, 10_000_000_000, 0);

    try std.testing.expectEqual(OsdType.warning, (&subject.active_osd).*);
    try std.testing.expectEqual(@as(u8, 10), (&subject.osd_level_cache).*);
    try std.testing.expectEqual(OsdAnimState.appearing, (&subject.anim_state).*);
    try std.testing.expectEqual(@as(bool, false), (&subject.card_tile_ready).*);
}

test "updateAnimState: appearing progress" {
    resetAnimState();
    (&subject.active_osd).* = .volume;
    (&subject.anim_state).* = .appearing;
    (&subject.anim_start_ns).* = 0;

    updateAnimState(60_000_000);

    try std.testing.expectEqual(OsdAnimState.appearing, (&subject.anim_state).*);
    try std.testing.expectApproxEqAbs(@as(f32, 0.5), (&subject.anim_t).*, 0.001);
}

test "updateAnimState: appearing→visible" {
    resetAnimState();
    (&subject.active_osd).* = .volume;
    (&subject.anim_state).* = .appearing;
    (&subject.anim_start_ns).* = 0;

    updateAnimState(ANIM_DURATION_NS + 1);

    try std.testing.expectEqual(OsdAnimState.visible, (&subject.anim_state).*);
    try std.testing.expectEqual(@as(f32, 1.0), (&subject.anim_t).*);
}

test "updateAnimState: visible→dismissing" {
    resetAnimState();
    (&subject.active_osd).* = .volume;
    (&subject.anim_state).* = .visible;
    (&subject.anim_start_ns).* = 0;
    (&subject.hide_at_ns).* = 1_000_000_000;

    updateAnimState(2_000_000_000);

    try std.testing.expectEqual(OsdAnimState.dismissing, (&subject.anim_state).*);
    try std.testing.expectEqual(@as(f32, 0.0), (&subject.anim_t).*);
    try std.testing.expectEqual(@as(i64, 2_000_000_000), (&subject.anim_start_ns).*);
}

test "updateAnimState: visible stays visible" {
    resetAnimState();
    (&subject.active_osd).* = .volume;
    (&subject.anim_state).* = .visible;
    (&subject.anim_start_ns).* = 0;
    (&subject.hide_at_ns).* = 10_000_000_000;

    updateAnimState(5_000_000_000);

    try std.testing.expectEqual(OsdAnimState.visible, (&subject.anim_state).*);
}

test "updateAnimState: visible warning countdown" {
    resetAnimState();
    (&subject.strip_tile_ready).* = true;
    (&subject.active_osd).* = .warning;
    (&subject.anim_state).* = .visible;
    (&subject.hide_at_ns).* = 10_000_000_000;
    (&subject.osd_level_cache).* = 10;

    updateAnimState(5_000_000_000);

    try std.testing.expectEqual(@as(u8, 6), (&subject.osd_level_cache).*);
    try std.testing.expectEqual(@as(bool, false), (&subject.strip_tile_ready).*);
}

test "updateAnimState: visible warning zero remaining" {
    resetAnimState();
    (&subject.strip_tile_ready).* = true;
    (&subject.active_osd).* = .warning;
    (&subject.anim_state).* = .visible;
    (&subject.hide_at_ns).* = 10_000_000_000;
    (&subject.osd_level_cache).* = 10;

    updateAnimState(10_000_000_001);

    try std.testing.expectEqual(OsdAnimState.dismissing, (&subject.anim_state).*);
    try std.testing.expectEqual(@as(f32, 0.0), (&subject.anim_t).*);
    try std.testing.expectEqual(@as(i64, 10_000_000_001), (&subject.anim_start_ns).*);
}

test "updateAnimState: dismissing progress" {
    resetAnimState();
    (&subject.active_osd).* = .volume;
    (&subject.anim_state).* = .dismissing;
    (&subject.anim_start_ns).* = 0;

    updateAnimState(60_000_000);

    try std.testing.expectEqual(OsdAnimState.dismissing, (&subject.anim_state).*);
    try std.testing.expectApproxEqAbs(@as(f32, 0.5), (&subject.anim_t).*, 0.001);
}

test "updateAnimState: dismissing→idle" {
    resetAnimState();
    (&subject.active_osd).* = .volume;
    (&subject.anim_state).* = .dismissing;
    (&subject.anim_start_ns).* = 0;

    updateAnimState(ANIM_DURATION_NS + 1);

    try std.testing.expectEqual(OsdAnimState.idle, (&subject.anim_state).*);
    try std.testing.expectEqual(OsdType.none, (&subject.active_osd).*);
    try std.testing.expectEqual(@as(i64, 0), (&subject.hide_at_ns).*);
}

test "updateAnimState: idle is no-op" {
    resetAnimState();

    updateAnimState(1_000_000_000);

    try std.testing.expectEqual(OsdAnimState.idle, (&subject.anim_state).*);
    try std.testing.expectEqual(OsdType.none, (&subject.active_osd).*);
}

test "resetAnimState: from visible" {
    resetAnimState();
    (&subject.active_osd).* = .volume;
    (&subject.anim_state).* = .visible;
    (&subject.anim_t).* = 0.8;
    (&subject.anim_start_ns).* = 1000;
    (&subject.hide_at_ns).* = 5000;
    (&subject.osd_level_cache).* = 75;
    (&subject.disc_num_cache).* = 2;

    resetAnimState();

    try std.testing.expectEqual(OsdType.none, (&subject.active_osd).*);
    try std.testing.expectEqual(OsdAnimState.idle, (&subject.anim_state).*);
    try std.testing.expectEqual(@as(f32, 0.0), (&subject.anim_t).*);
    try std.testing.expectEqual(@as(i64, 0), (&subject.anim_start_ns).*);
    try std.testing.expectEqual(@as(i64, 0), (&subject.hide_at_ns).*);
    try std.testing.expectEqual(@as(u8, 0), (&subject.osd_level_cache).*);
    try std.testing.expectEqual(@as(u8, 0), (&subject.disc_num_cache).*);
}

test "resetAnimState: from appearing" {
    resetAnimState();
    (&subject.active_osd).* = .volume;
    (&subject.anim_state).* = .appearing;
    (&subject.anim_t).* = 0.5;
    (&subject.anim_start_ns).* = 1000;
    (&subject.hide_at_ns).* = 5000;
    (&subject.osd_level_cache).* = 75;
    (&subject.disc_num_cache).* = 2;

    resetAnimState();

    try std.testing.expectEqual(OsdType.none, (&subject.active_osd).*);
    try std.testing.expectEqual(OsdAnimState.idle, (&subject.anim_state).*);
    try std.testing.expectEqual(@as(f32, 0.0), (&subject.anim_t).*);
    try std.testing.expectEqual(@as(i64, 0), (&subject.anim_start_ns).*);
    try std.testing.expectEqual(@as(i64, 0), (&subject.hide_at_ns).*);
    try std.testing.expectEqual(@as(u8, 0), (&subject.osd_level_cache).*);
    try std.testing.expectEqual(@as(u8, 0), (&subject.disc_num_cache).*);
}

test "resetAnimState: from dismissing" {
    resetAnimState();
    (&subject.active_osd).* = .volume;
    (&subject.anim_state).* = .dismissing;
    (&subject.anim_t).* = 0.3;
    (&subject.anim_start_ns).* = 1000;
    (&subject.hide_at_ns).* = 5000;
    (&subject.osd_level_cache).* = 75;
    (&subject.disc_num_cache).* = 2;

    resetAnimState();

    try std.testing.expectEqual(OsdType.none, (&subject.active_osd).*);
    try std.testing.expectEqual(OsdAnimState.idle, (&subject.anim_state).*);
    try std.testing.expectEqual(@as(f32, 0.0), (&subject.anim_t).*);
    try std.testing.expectEqual(@as(i64, 0), (&subject.anim_start_ns).*);
    try std.testing.expectEqual(@as(i64, 0), (&subject.hide_at_ns).*);
    try std.testing.expectEqual(@as(u8, 0), (&subject.osd_level_cache).*);
    try std.testing.expectEqual(@as(u8, 0), (&subject.disc_num_cache).*);
}

test "activeOsdIsStrip: strip types true, others false" {
    resetAnimState();
    (&subject.active_osd).* = .volume;
    try std.testing.expect(activeOsdIsStrip());
    (&subject.active_osd).* = .brightness;
    try std.testing.expect(activeOsdIsStrip());
    (&subject.active_osd).* = .disc;
    try std.testing.expect(activeOsdIsStrip());
    (&subject.active_osd).* = .warning;
    try std.testing.expect(activeOsdIsStrip());
    (&subject.active_osd).* = .hints;
    try std.testing.expect(!activeOsdIsStrip());
    (&subject.active_osd).* = .settings;
    try std.testing.expect(!activeOsdIsStrip());
    (&subject.active_osd).* = .none;
    try std.testing.expect(!activeOsdIsStrip());
}

test "disabled animations show and dismiss overlays immediately but preserve visibility deadlines" {
    subject.animations_enabled = false;
    defer subject.animations_enabled = true;
    resetAnimState();
    defer resetAnimState();
    triggerOsd(.volume, 5, 0, 1_000, 100);
    try std.testing.expectEqual(OsdAnimState.visible, subject.anim_state);
    try std.testing.expectEqual(@as(f32, 1), subject.anim_t);
    subject.updateAnimState(1_099);
    try std.testing.expectEqual(OsdAnimState.visible, subject.anim_state);
    subject.updateAnimState(1_100);
    try std.testing.expectEqual(OsdAnimState.idle, subject.anim_state);
    triggerOsd(.settings, 0, 0, 1_000, 2_000);
    subject.updateAnimState(20_000);
    try std.testing.expectEqual(OsdAnimState.held_visible, subject.anim_state);
    subject.startDismissal(20_000);
    try std.testing.expectEqual(OsdAnimState.idle, subject.anim_state);
}

test "disabled animations retrigger a dismissing overlay at its final position" {
    resetAnimState();
    defer resetAnimState();
    subject.animations_enabled = true;
    defer subject.animations_enabled = true;
    triggerOsd(.volume, 5, 0, 1_000, 100);
    subject.startDismissal(500);
    subject.animations_enabled = false;
    triggerOsd(.volume, 6, 0, 1_000, 501);
    try std.testing.expectEqual(OsdAnimState.visible, subject.anim_state);
    try std.testing.expectEqual(@as(f32, 1), subject.anim_t);
    try std.testing.expectEqual(@as(i64, 1_501), subject.hide_at_ns);
}
