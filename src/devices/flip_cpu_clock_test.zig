const std = @import("std");
const clock = @import("flip_cpu_clock.zig");

test "only explicit DS requests from 1500 through 1800 MHz enable overclocking" {
    try std.testing.expectEqual(@as(?u32, 1500), clock.requested("dsperate", "1500"));
    try std.testing.expectEqual(@as(?u32, 1600), clock.requested("dsperate", "1600"));
    try std.testing.expectEqual(@as(?u32, 1800), clock.requested("dsperate", "1800"));
    for ([_]?[]const u8{ null, "", "1200", "1499", "1801", "1500000", "1500 " }) |value|
        try std.testing.expectEqual(@as(?u32, null), clock.requested("dsperate", value));
    try std.testing.expectEqual(@as(?u32, null), clock.requested("gpsp", "1800"));
}

test "PLL programming reads 1800 MHz and restores the captured clock" {
    var regs = [_]u16{0} ** 2048;
    regs[0x232] = 1;
    const before = clock.Settings{ .lpf = clock.lpfFor(1000), .divider = 2 };
    regs[0x2a4] = @truncate(before.lpf);
    regs[0x2a6] = @truncate(before.lpf >> 16);
    regs[0x2ba] = 1;
    const captured = try clock.read(&regs);
    try std.testing.expectEqual(before, captured);
    try clock.program(&regs, .{ .lpf = clock.lpfFor(1800), .divider = 2 });
    const actual = (try clock.read(&regs)).mhz();
    try std.testing.expect(actual >= 1798 and actual <= 1802);
    try clock.program(&regs, captured);
    try std.testing.expectEqual(captured, try clock.read(&regs));
}

test "PLL polling times out and invalid divider is rejected" {
    var regs = [_]u16{0} ** 2048;
    regs[0x232] = 1;
    try std.testing.expectError(error.Timeout, clock.program(&regs, .{ .lpf = clock.lpfFor(1500), .divider = 2 }));
    regs[0x232] = 2;
    try std.testing.expectError(error.InvalidClock, clock.read(&regs));
}

test "divider changes preserve unrelated register bits and restore low clocks" {
    var regs = [_]u16{0} ** 2048;
    const low = clock.Settings{ .lpf = clock.lpfFor(800), .divider = 4 };
    regs[0x232] = 0xa5f3;
    regs[0x2a4] = @truncate(low.lpf);
    regs[0x2a6] = @truncate(low.lpf >> 16);
    regs[0x2ba] = 1;
    try std.testing.expectEqual(@as(u32, 400), (try clock.read(&regs)).mhz());
    try clock.program(&regs, .{ .lpf = clock.lpfFor(1500), .divider = 2 });
    try std.testing.expectEqual(@as(u16, 0xa5f1), regs[0x232]);
    try clock.program(&regs, low);
    try std.testing.expectEqual(@as(u16, 0xa5f3), regs[0x232]);
    try std.testing.expectEqual(low, try clock.read(&regs));
}

test "parallel_n64 accepts the same experimental clock range as DS" {
    try std.testing.expectEqual(@as(?u32, 1600), clock.requested("parallel_n64", "1600"));
    try std.testing.expectEqual(@as(?u32, null), clock.requested("parallel_n64", "1400"));
    try std.testing.expectEqual(@as(?u32, null), clock.requested("gambatte", "1600"));
}

test "benchmark cores are dsperate and parallel_n64 only" {
    try std.testing.expect(clock.benchmarkCore("dsperate"));
    try std.testing.expect(clock.benchmarkCore("parallel_n64"));
    try std.testing.expect(!clock.benchmarkCore("gambatte"));
}
