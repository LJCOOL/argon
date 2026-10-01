//! Exercises vol brt behavior and regression cases.

const subject = @import("vol_brt.zig");
const Adjustment = subject.Adjustment;
const adjustBrightness = subject.adjustBrightness;
const adjustVolume = subject.adjustVolume;
const brLevelToDutyCycle = subject.brLevelToDutyCycle;
const currentBrightnessPercent = subject.currentBrightnessPercent;
const currentMonoNs = subject.currentMonoNs;
const currentVolumePercent = subject.currentVolumePercent;
const debounceElapsed = subject.debounceElapsed;
const module = subject.module;
const parseBrightnessPersist = subject.parseBrightnessPersist;
const parseVolumePersist = subject.parseVolumePersist;
const setHeadphone = subject.setHeadphone;

const testing = @import("std").testing;

const TestBackend = @import("backend");

const SeamCtl = module(TestBackend);

const FailingBackend = struct {
    /// Provides failing brightness operations for tests.
    pub const brightness = struct {
        /// Always returns `error.IO`.
        pub fn setDutyCycle(_: u32) error{IO}!void {
            return error.IO;
        }
        /// Always returns `error.IO`.
        pub fn writeTmpfs(_: u32) error{IO}!void {
            return error.IO;
        }
        /// Always returns `error.IO`.
        pub fn readPersist(_: *[8]u8) error{ FileNotFound, IO }!usize {
            return error.IO;
        }
        /// Always returns `error.IO`.
        pub fn writePersist(_: []const u8) error{IO}!void {
            return error.IO;
        }
    };
    /// Provides failing volume operations for tests.
    pub const volume = struct {
        /// Applies the authoritative volume level.
        pub fn setVolume(_: u8) error{IO}!void {
            return error.IO;
        }
        /// Always returns `error.IO`.
        pub fn writeTmpfs(_: u8) error{IO}!void {
            return error.IO;
        }
        /// Always returns `error.IO`.
        pub fn readPersist(_: *[16]u8) error{ FileNotFound, IO }!usize {
            return error.IO;
        }
        /// Always returns `error.IO`.
        pub fn writePersist(_: []const u8) error{IO}!void {
            return error.IO;
        }
    };
    /// Provides failing audio operations for tests.
    pub const audio = struct {
        /// Always returns `error.IO`.
        pub fn writeMuteGpio(_: bool) error{IO}!void {
            return error.IO;
        }
    };
};

test "adjustVolume(-1) with speaker at 0 clamps at 0 — real backend behavior" {
    TestBackend.reset();
    (&subject.vol_speaker).* = 0;
    (&subject.vol_headphone).* = 0;
    (&subject.usb_audio_card).* = -1;
    (&subject.vol_last_change_ns).* = 0;
    (&subject.vol_pending_write).* = false;
    try testing.expectEqual(Adjustment.unchanged, adjustVolume(-1));
    try testing.expectEqual(@as(u8, 0), (&subject.vol_speaker).*);
    try testing.expect(!(&subject.vol_pending_write).*);
    try testing.expectEqual(@as(u32, 0), TestBackend.volume.tmpfs_calls);
    try testing.expectEqual(@as(u8, 0), TestBackend.volume.pct);
}

test "adjustVolume(1) with speaker at 10 stays at rail without pending write — real backend behavior" {
    TestBackend.reset();
    (&subject.vol_speaker).* = 10;
    (&subject.vol_headphone).* = 10;
    (&subject.usb_audio_card).* = -1;
    (&subject.vol_last_change_ns).* = 0;
    (&subject.vol_pending_write).* = false;
    try testing.expectEqual(Adjustment.unchanged, adjustVolume(1));
    try testing.expectEqual(@as(u8, 10), (&subject.vol_speaker).*);
    try testing.expect(!(&subject.vol_pending_write).*);
    try testing.expectEqual(@as(u32, 0), TestBackend.volume.tmpfs_calls);
    try testing.expectEqual(@as(u8, 0), TestBackend.volume.pct);
}

test "adjustBrightness(-1) with level 0 clamps at 0 — real backend behavior" {
    TestBackend.reset();
    (&subject.br_level).* = 0;
    (&subject.br_last_change_ns).* = 0;
    (&subject.br_pending_write).* = false;
    try testing.expectEqual(Adjustment.unchanged, adjustBrightness(-1));
    try testing.expectEqual(@as(u8, 0), (&subject.br_level).*);
    try testing.expect(!(&subject.br_pending_write).*);
    try testing.expectEqual(@as(u32, 0), TestBackend.brightness.duty_calls);
    try testing.expectEqual(@as(u32, 0), TestBackend.brightness.tmpfs_calls);
    try testing.expectEqual(@as(u32, 0), TestBackend.brightness.duty);
}

test "adjustBrightness(1) with level 10 stays at rail without pending write — real backend behavior" {
    TestBackend.reset();
    (&subject.br_level).* = 10;
    (&subject.br_last_change_ns).* = 0;
    (&subject.br_pending_write).* = false;
    try testing.expectEqual(Adjustment.unchanged, adjustBrightness(1));
    try testing.expectEqual(@as(u8, 10), (&subject.br_level).*);
    try testing.expect(!(&subject.br_pending_write).*);
    try testing.expectEqual(@as(u32, 0), TestBackend.brightness.duty_calls);
    try testing.expectEqual(@as(u32, 0), TestBackend.brightness.tmpfs_calls);
    try testing.expectEqual(@as(u32, 0), TestBackend.brightness.duty);
}

test "adjustBrightness(1) from 5 arms pending and reaches the backend" {
    TestBackend.reset();
    (&subject.br_level).* = 5;
    (&subject.br_last_change_ns).* = 0;
    (&subject.br_pending_write).* = false;
    _ = adjustBrightness(1);
    try testing.expectEqual(@as(u8, 6), (&subject.br_level).*);
    try testing.expect((&subject.br_pending_write).*);
    try testing.expectEqual(@as(u32, 1), TestBackend.brightness.duty_calls);
    try testing.expectEqual(@as(u32, 1), TestBackend.brightness.tmpfs_calls);
}

test "adjustments report authoritative changes and getters" {
    TestBackend.reset();
    (&subject.vol_speaker).* = 2;
    (&subject.br_level).* = 5;
    (&subject.usb_audio_card).* = -1;
    try testing.expectEqual(@as(u8, 20), currentVolumePercent());
    try testing.expectEqual(@as(u8, 50), currentBrightnessPercent());
    try testing.expectEqual(Adjustment{ .changed = 30 }, adjustVolume(1));
    try testing.expectEqual(Adjustment{ .changed = 60 }, adjustBrightness(1));
    try testing.expectEqual(Adjustment.unchanged, adjustVolume(0));
}

test "adjustment result cases remain authoritative" {
    const Case = enum { success, lower_rail, upper_rail, primary_failure, mirror_failure };
    const cases = [_]Case{ .success, .lower_rail, .upper_rail, .primary_failure, .mirror_failure };
    for (cases) |case| {
        TestBackend.reset();
        (&subject.vol_speaker).* = 5;
        (&subject.br_level).* = 5;
        (&subject.usb_audio_card).* = -1;
        switch (case) {
            .success => {
                try testing.expectEqual(Adjustment{ .changed = 60 }, adjustBrightness(1));
                try testing.expectEqual(@as(u32, 1), TestBackend.brightness.duty_calls);
                try testing.expectEqual(@as(u32, 1), TestBackend.brightness.tmpfs_calls);
            },
            .lower_rail => {
                (&subject.vol_speaker).* = 0;
                try testing.expectEqual(Adjustment.unchanged, adjustVolume(-1));
                try testing.expectEqual(@as(u32, 0), TestBackend.volume.set_calls);
                try testing.expectEqual(@as(u32, 0), TestBackend.volume.tmpfs_calls);
            },
            .upper_rail => {
                (&subject.br_level).* = 10;
                try testing.expectEqual(Adjustment.unchanged, adjustBrightness(1));
                try testing.expectEqual(@as(u32, 0), TestBackend.brightness.duty_calls);
                try testing.expectEqual(@as(u32, 0), TestBackend.brightness.tmpfs_calls);
            },
            .primary_failure => {
                TestBackend.volume.scripted_err = error.IO;
                TestBackend.brightness.scripted_err = error.IO;
                try testing.expectEqual(Adjustment.failed, adjustVolume(1));
                try testing.expectEqual(Adjustment.failed, adjustBrightness(1));
                try testing.expectEqual(@as(u8, 50), currentVolumePercent());
                try testing.expectEqual(@as(u8, 50), currentBrightnessPercent());
                try testing.expectEqual(@as(u32, 0), TestBackend.volume.set_calls);
                try testing.expectEqual(@as(u32, 0), TestBackend.volume.tmpfs_calls);
                try testing.expectEqual(@as(u32, 0), TestBackend.brightness.duty_calls);
                try testing.expectEqual(@as(u32, 0), TestBackend.brightness.tmpfs_calls);
            },
            .mirror_failure => {
                TestBackend.volume.mirror_err = error.IO;
                TestBackend.brightness.mirror_err = error.IO;
                try testing.expectEqual(Adjustment{ .changed = 60 }, adjustVolume(1));
                try testing.expectEqual(Adjustment{ .changed = 60 }, adjustBrightness(1));
                try testing.expectEqual(@as(u32, 1), TestBackend.volume.set_calls);
                try testing.expectEqual(@as(u32, 0), TestBackend.volume.tmpfs_calls);
                try testing.expectEqual(@as(u32, 1), TestBackend.brightness.duty_calls);
                try testing.expectEqual(@as(u32, 0), TestBackend.brightness.tmpfs_calls);
            },
        }
    }
}

test "brLevelToDutyCycle maps rails and interior values" {
    try testing.expectEqual(@as(u32, 6), brLevelToDutyCycle(0));
    try testing.expectEqual(@as(u32, 50), brLevelToDutyCycle(5));
    try testing.expectEqual(@as(u32, 100), brLevelToDutyCycle(10));
}

test "debounceElapsed below 500ms window is false" {
    const t: i64 = 1_000_000_000;
    try testing.expect(!debounceElapsed(t, t + 499_999_999));
}

test "debounceElapsed at exactly 500ms window is true" {
    const t: i64 = 1_000_000_000;
    try testing.expect(debounceElapsed(t, t + 500_000_000));
}

test "parseVolumePersist parses two-line format scaled to steps" {
    const parsed = parseVolumePersist("50\n80\n");
    try testing.expect(parsed != null);
    try testing.expectEqual(@as(u8, 5), parsed.?.spk);
    try testing.expectEqual(@as(u8, 8), parsed.?.hp);
}

test "parseVolumePersist rejects out-of-range speaker percent" {
    try testing.expect(parseVolumePersist("101\n80\n") == null);
}

test "parseVolumePersist rejects partial file" {
    try testing.expect(parseVolumePersist("50\n") == null);
}

test "parseVolumePersist rejects garbage" {
    try testing.expect(parseVolumePersist("garbage\n") == null);
}

test "parseBrightnessPersist parses single int" {
    try testing.expectEqual(@as(u8, 5), parseBrightnessPersist("5\n").?);
}

test "parseBrightnessPersist rejects out-of-range level" {
    try testing.expect(parseBrightnessPersist("11\n") == null);
}

test "parseBrightnessPersist rejects garbage" {
    try testing.expect(parseBrightnessPersist("garbage") == null);
}

test "setHeadphone(false) with speaker output is idempotent" {
    TestBackend.reset();
    (&subject.usb_audio_card).* = -1;
    (&subject.vol_speaker).* = 3;
    (&subject.vol_headphone).* = 3;
    setHeadphone(false);
    try testing.expectEqual(@as(i32, -1), (&subject.usb_audio_card).*);
}

test "setHeadphone(true) switches to headphone output" {
    TestBackend.reset();
    (&subject.usb_audio_card).* = -1;
    (&subject.vol_speaker).* = 3;
    (&subject.vol_headphone).* = 7;
    setHeadphone(true);
    try testing.expectEqual(@as(i32, 1), (&subject.usb_audio_card).*);
}

test "module(FailingBackend) propagates error.IO (SEAM-03 contract)" {
    const FCtl = module(FailingBackend);
    try testing.expectEqual(Adjustment.failed, FCtl.adjustBrightness(1));
    try testing.expectEqual(Adjustment.failed, FCtl.adjustVolume(1));

    (&subject.vol_pending_write).* = true;
    (&subject.br_pending_write).* = true;
    (&subject.vol_last_change_ns).* = currentMonoNs() - 1_000_000_000;
    (&subject.br_last_change_ns).* = currentMonoNs() - 1_000_000_000;
    try testing.expectError(error.IO, FCtl.checkVolumePersist());
    try testing.expectError(error.IO, FCtl.checkBrightnessPersist());

    (&subject.usb_audio_card).* = -1;
    try testing.expectError(error.IO, FCtl.loadVolumePersist());
    try testing.expectError(error.IO, FCtl.setHeadphone(true));
    try testing.expectError(error.IO, FCtl.applyCurrentBrightness());
    try testing.expectError(error.IO, FCtl.refreshVolumeTmpfs());
    try testing.expectError(error.IO, FCtl.refreshBrightnessTmpfs());
}

test "module(TestBackend) drives in-memory backend (SEAM-05 wiring)" {
    (&subject.br_level).* = 5;
    (&subject.br_pending_write).* = false;
    TestBackend.reset();
    try testing.expectEqual(Adjustment{ .changed = 60 }, SeamCtl.adjustBrightness(1));
    try testing.expectEqual(@as(u8, 6), (&subject.br_level).*);
    try testing.expectEqual(@as(u32, 1), TestBackend.brightness.duty_calls);
}

test "debounced persistence writes after the delay" {
    TestBackend.reset();
    (&subject.br_level).* = 7;
    (&subject.br_pending_write).* = true;
    (&subject.br_last_change_ns).* = currentMonoNs() - 500_000_000;

    try SeamCtl.checkBrightnessPersist();

    var buf: [8]u8 = undefined;
    const n = try TestBackend.brightness.readPersist(&buf);
    try testing.expectEqualStrings("7\n", buf[0..n]);
    try testing.expect(!(&subject.br_pending_write).*);
}

test "module(TestBackend) loadBrightnessPersist restores persisted br_level (CR-01)" {
    (&subject.br_level).* = 5;
    TestBackend.reset();
    try TestBackend.brightness.writePersist("7\n");
    try SeamCtl.loadBrightnessPersist();
    try testing.expectEqual(@as(u8, 7), (&subject.br_level).*);
}

test "module(TestBackend) loadBrightnessPersist keeps defaults on FileNotFound (CR-01)" {
    (&subject.br_level).* = 5;
    TestBackend.reset();
    TestBackend.brightness.scripted_err = error.FileNotFound;
    try SeamCtl.loadBrightnessPersist();
    try testing.expectEqual(@as(u8, 5), (&subject.br_level).*);
}

test "module(TestBackend) loadBrightnessPersist propagates scripted error.IO (SEAM-03, CR-01)" {
    (&subject.br_level).* = 5;
    TestBackend.reset();
    TestBackend.brightness.scripted_err = error.IO;
    try testing.expectError(error.IO, SeamCtl.loadBrightnessPersist());
}

test "module(FailingBackend) loadBrightnessPersist propagates error.IO (SEAM-03, CR-01)" {
    const FCtl = module(FailingBackend);
    (&subject.br_level).* = 5;
    try testing.expectError(error.IO, FCtl.loadBrightnessPersist());
}

test "module(TestBackend) loadVolumePersist restores persisted volume (CR-01 symmetry)" {
    (&subject.vol_speaker).* = 2;
    (&subject.vol_headphone).* = 2;
    TestBackend.reset();
    try TestBackend.volume.writePersist("50\n80\n");
    try SeamCtl.loadVolumePersist();
    try testing.expectEqual(@as(u8, 5), (&subject.vol_speaker).*);
    try testing.expectEqual(@as(u8, 8), (&subject.vol_headphone).*);
}

test "module(TestBackend) loadVolumePersist keeps defaults on FileNotFound (CR-01 symmetry)" {
    (&subject.vol_speaker).* = 2;
    (&subject.vol_headphone).* = 2;
    TestBackend.reset();
    TestBackend.volume.scripted_err = error.FileNotFound;
    try SeamCtl.loadVolumePersist();
    try testing.expectEqual(@as(u8, 2), (&subject.vol_speaker).*);
    try testing.expectEqual(@as(u8, 2), (&subject.vol_headphone).*);
}

test "module(TestBackend) loadVolumePersist propagates scripted error.IO (SEAM-03, CR-01 symmetry)" {
    (&subject.vol_speaker).* = 2;
    (&subject.vol_headphone).* = 2;
    TestBackend.reset();
    TestBackend.volume.scripted_err = error.IO;
    try testing.expectError(error.IO, SeamCtl.loadVolumePersist());
}

test "module(FailingBackend) loadVolumePersist propagates error.IO (SEAM-03, CR-01 symmetry)" {
    const FCtl = module(FailingBackend);
    (&subject.vol_speaker).* = 2;
    (&subject.vol_headphone).* = 2;
    try testing.expectError(error.IO, FCtl.loadVolumePersist());
}

test "currentMonoNs is >= 0 on host (pinned CRT clock export)" {
    try testing.expect(currentMonoNs() >= 0);
}
