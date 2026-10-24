//! Computes bounded retry delays for the realtime audio writer after failed sends.

/// Maximum number of doublings applied to the base period.
const MAX_DOUBLINGS: u5 = 4;

/// Returns the sleep before the next send after `consecutive_failures` failures in a row.
/// Zero failures return zero; delay doubles from one period up to sixteen periods.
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
