//! Exercises the production XRGB scaler with host-side pixel fixtures.
const std = @import("std");
const scale_xrgb = @import("scale_xrgb");

test "effect-off scaling fills only a reversed offset viewport" {
    const source = [_]u8{
        10, 20, 30, 0x11,
        40, 50, 60, 0x22,
    };
    var destination = [_]u8{0xA5} ** (5 * 3 * 4);
    const col_lut = [_]u32{ 0, 0, 1 };
    const col_lut_rev = [_]u32{ 1, 0, 0 };
    const row_lut = [_]u32{0};

    scale_xrgb.scaleXrgb8888(source[0..], 8, destination[0..], .{
        .frame_width = 5,
        .frame_height = 3,
        .source_width = 2,
        .source_height = 1,
        .draw_width = 3,
        .draw_height = 1,
        .x_offset = 1,
        .y_offset = 1,
        .col_lut = col_lut[0..],
        .col_lut_rev = col_lut_rev[0..],
        .row_lut = row_lut[0..],
        .effect = .off,
    });

    try std.testing.expectEqualSlices(u8, &[_]u8{
        0xA5, 0xA5, 0xA5, 0xA5, 0xA5, 0xA5, 0xA5, 0xA5, 0xA5, 0xA5,
        0xA5, 0xA5, 0xA5, 0xA5, 0xA5, 0xA5, 0xA5, 0xA5, 0xA5, 0xA5,
        0xA5, 0xA5, 0xA5, 0xA5, 40,   50,   60,   0xFF, 10,   20,
        30,   0xFF, 10,   20,   30,   0xFF, 0xA5, 0xA5, 0xA5, 0xA5,
        0xA5, 0xA5, 0xA5, 0xA5, 0xA5, 0xA5, 0xA5, 0xA5, 0xA5, 0xA5,
        0xA5, 0xA5, 0xA5, 0xA5, 0xA5, 0xA5, 0xA5, 0xA5, 0xA5, 0xA5,
    }, destination[0..]);
}

test "XRGB scaling applies source-row scanlines through reversed output addressing" {
    const source = [_]u8{
        100, 80,  60,  0x12,
        200, 150, 100, 0x34,
        200, 150, 100, 0x56,
        200, 150, 100, 0x78,
    };
    var destination = [_]u8{0xA5} ** (6 * 3 * 4);
    const col_lut = [_]u32{ 0, 0, 1, 1 };
    const col_lut_rev = [_]u32{ 1, 1, 0, 0 };
    const row_lut = [_]u32{ 0, 1 };

    scale_xrgb.scaleXrgb8888(source[0..], 8, destination[0..], .{
        .frame_width = 6,
        .frame_height = 3,
        .source_width = 2,
        .source_height = 2,
        .draw_width = 4,
        .draw_height = 2,
        .x_offset = 1,
        .y_offset = 0,
        .col_lut = col_lut[0..],
        .col_lut_rev = col_lut_rev[0..],
        .row_lut = row_lut[0..],
        .effect = .scanlines,
    });

    try std.testing.expectEqualSlices(u8, &[_]u8{ 100, 80, 60, 0xFF }, destination[64..68]);
    try std.testing.expectEqualSlices(u8, &[_]u8{ 100, 80, 60, 0xFF }, destination[60..64]);
    try std.testing.expectEqualSlices(u8, &[_]u8{ 200, 150, 100, 0xFF }, destination[56..60]);
    try std.testing.expectEqualSlices(u8, &[_]u8{ 200, 150, 100, 0xFF }, destination[52..56]);
    try std.testing.expectEqualSlices(u8, &[_]u8{ 150, 112, 75, 0xFF }, destination[40..44]);
    try std.testing.expectEqualSlices(u8, &[_]u8{ 150, 112, 75, 0xFF }, destination[36..40]);
    try std.testing.expectEqualSlices(u8, &[_]u8{ 150, 112, 75, 0xFF }, destination[32..36]);
    try std.testing.expectEqualSlices(u8, &[_]u8{ 150, 112, 75, 0xFF }, destination[28..32]);

    try std.testing.expectEqual(@as(u8, 0xA5), destination[24]);
    try std.testing.expectEqual(@as(u8, 0xA5), destination[0]);
}

test "normal and preview scaling share noninteger scanline output" {
    const source = [_]u8{
        100, 80,  60,  0x11,
        101, 81,  61,  0x12,
        102, 82,  62,  0x13,
        200, 160, 120, 0x21,
        201, 161, 121, 0x22,
        202, 162, 122, 0x23,
        40,  32,  24,  0x31,
        41,  33,  25,  0x32,
        42,  34,  26,  0x33,
    };
    var normal = [_]u8{0xA5} ** (7 * 7 * 4);
    var preview = [_]u8{0x5A} ** (7 * 7 * 4);
    const col_lut = [_]u32{ 0, 0, 1, 1, 2 };
    const col_lut_rev = [_]u32{ 2, 1, 1, 0, 0 };
    const row_lut = [_]u32{ 0, 0, 1, 1, 2 };
    const request = scale_xrgb.ScaleRequest{
        .frame_width = 7,
        .frame_height = 7,
        .source_width = 3,
        .source_height = 3,
        .draw_width = 5,
        .draw_height = 5,
        .x_offset = 1,
        .y_offset = 1,
        .col_lut = col_lut[0..],
        .col_lut_rev = col_lut_rev[0..],
        .row_lut = row_lut[0..],
        .effect = .scanlines,
    };

    scale_xrgb.scaleXrgb8888(source[0..], 12, normal[0..], request);
    scale_xrgb.scaleXrgb8888(source[0..], 12, preview[0..], request);

    var row: u32 = 0;
    while (row < request.draw_height) : (row += 1) {
        var col: u32 = 0;
        while (col < request.draw_width) : (col += 1) {
            const index = physicalPixelIndex(7, 7, 1, 1, col, row);
            try std.testing.expectEqualSlices(u8, normal[index .. index + 4], preview[index .. index + 4]);
        }
    }

    try expectPixel(normal[0..], physicalPixelIndex(7, 7, 1, 1, 0, 0), .{ 100, 80, 60, 0xFF });
    try expectPixel(normal[0..], physicalPixelIndex(7, 7, 1, 1, 4, 1), .{ 102, 82, 62, 0xFF });
    try expectPixel(normal[0..], physicalPixelIndex(7, 7, 1, 1, 3, 2), .{ 150, 120, 90, 0xFF });
    try expectPixel(normal[0..], physicalPixelIndex(7, 7, 1, 1, 4, 3), .{ 151, 121, 91, 0xFF });
    try expectPixel(normal[0..], physicalPixelIndex(7, 7, 1, 1, 2, 4), .{ 41, 33, 25, 0xFF });

    try std.testing.expectEqual(@as(u8, 0xA5), normal[0]);
    try std.testing.expectEqual(@as(u8, 0x5A), preview[0]);
}

test "effect-off scaling preserves source RGB and writes opaque alpha" {
    const source = [_]u8{ 12, 34, 56, 0x09 };
    var destination = [_]u8{0xCC} ** (3 * 3 * 4);
    const col_lut = [_]u32{0};
    const col_lut_rev = [_]u32{0};
    const row_lut = [_]u32{0};

    scale_xrgb.scaleXrgb8888(source[0..], 4, destination[0..], .{
        .frame_width = 3,
        .frame_height = 3,
        .source_width = 1,
        .source_height = 1,
        .draw_width = 1,
        .draw_height = 1,
        .x_offset = 1,
        .y_offset = 1,
        .col_lut = col_lut[0..],
        .col_lut_rev = col_lut_rev[0..],
        .row_lut = row_lut[0..],
        .effect = .off,
    });

    try expectPixel(destination[0..], physicalPixelIndex(3, 3, 1, 1, 0, 0), .{ 12, 34, 56, 0xFF });
    try std.testing.expectEqual(@as(u8, 0xCC), destination[0]);
}

fn physicalPixelIndex(frame_width: u32, frame_height: u32, x_offset: u32, y_offset: u32, col: u32, row: u32) usize {
    const physical_x = frame_width - 1 - (x_offset + col);
    const physical_y = frame_height - 1 - (y_offset + row);
    return (@as(usize, physical_y) * frame_width + physical_x) * 4;
}

fn expectPixel(frame: []const u8, index: usize, expected: [4]u8) !void {
    try std.testing.expectEqualSlices(u8, expected[0..], frame[index .. index + 4]);
}
