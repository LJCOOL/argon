//! Exercises video frame behavior and regression cases.

const subject = @import("video_frame.zig");
const copyRawCoreFrame = subject.copyRawCoreFrame;
const libretro = subject.TestAccess.libretro;
const std = @import("std");
const validateSoftwareFrame = subject.validateSoftwareFrame;

test "copyRawCoreFrame packs active rows without source padding" {
    const source = [_]u8{
        0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07, 0x08, 0xee, 0xef,
        0x11, 0x12, 0x13, 0x14, 0x15, 0x16, 0x17, 0x18, 0xfe, 0xff,
    };
    var destination = [_]u8{0xa5} ** 20;
    const expected = [_]u8{
        0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07, 0x08,
        0x11, 0x12, 0x13, 0x14, 0x15, 0x16, 0x17, 0x18,
        0xa5, 0xa5, 0xa5, 0xa5,
    };

    copyRawCoreFrame(destination[0..], source[0..], 10, 2, 2, 4);

    try std.testing.expectEqualSlices(u8, &expected, &destination);
}

test "copyRawCoreFrame leaves the destination unchanged for empty dimensions" {
    const source = [_]u8{ 0x01, 0x02, 0x03, 0x04 };
    const expected = [_]u8{0xa5} ** 8;
    var destination = expected;

    copyRawCoreFrame(destination[0..], source[0..], 4, 0, 1, 4);
    copyRawCoreFrame(destination[0..], source[0..], 4, 1, 0, 4);

    try std.testing.expectEqualSlices(u8, &expected, &destination);
}

test "software frame validation rejects an overflowing presentation span" {
    const pixel: u32 = 0;
    const oversized_pitch = std.math.maxInt(usize) / 2 + 1;

    try std.testing.expect(validateSoftwareFrame(
        &pixel,
        1,
        2,
        oversized_pitch,
        libretro.RETRO_PIXEL_FORMAT_XRGB8888,
    ) == null);
}
