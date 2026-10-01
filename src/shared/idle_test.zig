//! Exercises idle behavior and regression cases.

const subject = @import("idle.zig");
const IdleAction = subject.IdleAction;
const checkIdleTimerState = subject.checkIdleTimerState;

const std = @import("std");

const testing = @import("std").testing;

const one_sec_ns: i64 = 1_000_000_000;

const ten_sec_ns: i64 = 10_000_000_000;

const one_min_ns: i64 = 60_000_000_000;

const two_min_ns: i64 = 120_000_000_000;

test "not seeded returns noop" {
    try testing.expectEqual(IdleAction.noop, checkIdleTimerState(0, false, 0, 0));
}

test "within 2-minute threshold returns noop" {
    try testing.expectEqual(IdleAction.noop, checkIdleTimerState(1000, false, 0, 1000 + one_min_ns));
}

test "threshold crossed enters warning" {
    try testing.expectEqual(IdleAction.enter_warning, checkIdleTimerState(1000, false, 0, 1000 + two_min_ns + one_sec_ns));
}

test "exactly at 120s threshold enters warning" {
    try testing.expectEqual(IdleAction.enter_warning, checkIdleTimerState(1000, false, 0, 1000 + two_min_ns));
}

test "warning active within 10s returns noop" {
    try testing.expectEqual(IdleAction.noop, checkIdleTimerState(0, true, 0, 5 * one_sec_ns));
}

test "warning cancelled by more recent activity" {
    try testing.expectEqual(IdleAction.cancel_warning, checkIdleTimerState(5 * one_sec_ns, true, 0, 5 * one_sec_ns));
}

test "warning 10s expired powers off" {
    try testing.expectEqual(IdleAction.power_off, checkIdleTimerState(0, true, 0, 11 * one_sec_ns));
}

test "exactly at 10s warning boundary powers off" {
    try testing.expectEqual(IdleAction.power_off, checkIdleTimerState(0, true, 0, ten_sec_ns));
}
