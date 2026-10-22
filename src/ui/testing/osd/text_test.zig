//! Exercises osd text behavior and regression cases.

const fixtures = @import("fixtures.zig");
const std = fixtures.std;
const subject = fixtures.subject;

const setSettingsOverlayLabel = subject.setSettingsOverlayLabel;

test "settings overlay labels retain a truncated stem" {
    const old_label = subject.get().settings_overlay_label;
    defer subject.get().settings_overlay_label = old_label;

    setSettingsOverlayLabel("overlay-name-that-is-much-longer-than-the-settings-label-buffer-and-needs-truncation");

    try std.testing.expect(std.mem.endsWith(u8, subject.get().settings_overlay_label, "..."));
    try std.testing.expect(subject.get().settings_overlay_label.len <= (&subject.settings_overlay_label_buf).*.len);
}
