//! Exercises theme-accent lights state and brightness scaling.

const testing = @import("std").testing;
const subject = @import("lights.zig");
const TestBackend = @import("backend");

const Lights = subject.module(TestBackend);

fn fresh() void {
    TestBackend.reset();
    Lights.reset();
}

test "scaleForDuty turns the lowest step off and scales the rest" {
    try testing.expectEqual(@as(u32, 0), subject.scaleForDuty(6, 60));
    try testing.expectEqual(@as(u32, 6), subject.scaleForDuty(10, 60));
    try testing.expectEqual(@as(u32, 30), subject.scaleForDuty(50, 60));
    try testing.expectEqual(@as(u32, 60), subject.scaleForDuty(100, 60));
}

test "no write before accent" {
    fresh();
    Lights.setBrightnessDuty(50);
    try testing.expectEqual(@as(u32, 0), TestBackend.lights.write_calls);
}

test "accent writes rgb at current scale, brightness rescales" {
    fresh();
    Lights.setBrightnessDuty(50);
    Lights.setAccent(0xffe94560);
    try testing.expectEqual(@as(u24, 0xe94560), TestBackend.lights.last_rgb);
    try testing.expectEqual(subject.scaleForDuty(50, TestBackend.lights.scale_max), TestBackend.lights.last_scale);
    Lights.setBrightnessDuty(100);
    try testing.expectEqual(TestBackend.lights.scale_max, TestBackend.lights.last_scale);
    try testing.expectEqual(@as(u24, 0xe94560), TestBackend.lights.last_rgb);
}

test "disabled writes zero and ignores brightness" {
    fresh();
    Lights.setBrightnessDuty(50);
    Lights.setAccent(0xffe94560);
    Lights.setEnabled(false);
    try testing.expect(!Lights.isEnabled());
    try testing.expectEqual(@as(u32, 0), TestBackend.lights.last_scale);
    Lights.setBrightnessDuty(100);
    Lights.setAccent(0xff00ff00);
    try testing.expectEqual(@as(u32, 0), TestBackend.lights.last_scale);
    Lights.setEnabled(true);
    try testing.expectEqual(@as(u24, 0x00ff00), TestBackend.lights.last_rgb);
    try testing.expectEqual(TestBackend.lights.scale_max, TestBackend.lights.last_scale);
}

test "write failure is logged" {
    fresh();
    TestBackend.lights.scripted_err = error.IO;
    Lights.setAccent(0xffe94560);
    try testing.expectEqual(@as(u32, 0), TestBackend.lights.write_calls);
}

test "gammaCorrect is identity at 1.0" {
    try testing.expectEqual(@as(u24, 0xe94560), subject.gammaCorrect(0xe94560, 1.0));
    try testing.expectEqual(@as(u24, 0x9d7fe8), subject.gammaCorrect(0x9d7fe8, 1.0));
}

test "gammaCorrect keeps endpoints" {
    try testing.expectEqual(@as(u24, 0x000000), subject.gammaCorrect(0x000000, 2.2));
    try testing.expectEqual(@as(u24, 0xffffff), subject.gammaCorrect(0xffffff, 2.2));
}

test "gammaCorrect deepens a strong accent" {
    try testing.expectEqual(@as(u24, 0xd10e1e), subject.gammaCorrect(0xe94560, 2.2));
}
