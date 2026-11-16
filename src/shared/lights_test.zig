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
