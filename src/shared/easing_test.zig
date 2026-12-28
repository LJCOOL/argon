//! Verifies the shared cubic easing curves.
const std = @import("std");
const easing = @import("easing");

test "easeInCubic reference values for f32 and f64" {
    inline for (.{ f32, f64 }) |T| {
        try std.testing.expectEqual(@as(T, 0), easing.easeInCubic(@as(T, 0)));
        try std.testing.expectEqual(@as(T, 1), easing.easeInCubic(@as(T, 1)));
        try std.testing.expectEqual(@as(T, 0.125), easing.easeInCubic(@as(T, 0.5)));
    }
}

test "easeOutCubic reference values for f32 and f64" {
    inline for (.{ f32, f64 }) |T| {
        try std.testing.expectEqual(@as(T, 0), easing.easeOutCubic(@as(T, 0)));
        try std.testing.expectEqual(@as(T, 0.875), easing.easeOutCubic(@as(T, 0.5)));
        try std.testing.expectEqual(@as(T, 1), easing.easeOutCubic(@as(T, 1)));
    }
}
