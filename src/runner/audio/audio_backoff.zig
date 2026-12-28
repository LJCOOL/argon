//! Computes bounded retry delays for the realtime audio writer after failed sends.

/// Maximum number of doublings applied to the base period.
const MAX_DOUBLINGS: u5 = 4;

/// Returns the sleep after `consecutive_failures` failures: zero for none, else doubling to sixteen periods.
pub fn delayUs(consecutive_failures: u32, period_us: u32) u32 {
    if (consecutive_failures == 0) return 0;
    const doublings: u5 = @intCast(@min(consecutive_failures - 1, MAX_DOUBLINGS));
    return period_us << doublings;
}

/// Reports whether failure number `consecutive_failures` should be logged.
/// Logs the first failure, then every sixty-fourth, to bound log volume.
pub fn shouldLog(consecutive_failures: u32) bool {
    return consecutive_failures == 1 or (consecutive_failures != 0 and consecutive_failures % 64 == 0);
}

/// Result of one writer output attempt.
pub const Outcome = enum { sent, muted, failed };

/// Writer reaction to an outcome: new failure count, sleep, and whether to log.
pub const Plan = struct { failures: u32, sleep_us: u32, log: bool };

/// Maps an outcome to the writer reaction. Only `failed` escalates and logs; `muted` sleeps one period.
pub fn plan(outcome: Outcome, consecutive_failures: u32, period_us: u32) Plan {
    switch (outcome) {
        .sent => return .{ .failures = 0, .sleep_us = 0, .log = false },
        .muted => return .{ .failures = 0, .sleep_us = period_us, .log = false },
        .failed => {
            const n = consecutive_failures +| 1;
            return .{ .failures = n, .sleep_us = delayUs(n, period_us), .log = shouldLog(n) };
        },
    }
}
