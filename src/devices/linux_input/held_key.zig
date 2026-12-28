//! Answers whether a key is down right now, without reading events.

const linux = @import("std").os.linux;

/// Reports whether evdev key `code` is currently held on `fd`; false when the query fails.
pub fn isKeyHeld(fd: i32, code: u16) bool {
    const key_max = 0x2ff;
    var bits = [_]u8{0} ** (key_max / 8 + 1);
    if (code > key_max) return false;
    // EVIOCGKEY(len) = _IOC(_IOC_READ, 'E', 0x18, len)
    const req: u32 = (2 << 30) | (@as(u32, bits.len) << 16) | ('E' << 8) | 0x18;
    const rc: isize = @bitCast(linux.ioctl(fd, req, @intFromPtr(&bits)));
    if (rc < 0) return false;
    return bits[code / 8] & (@as(u8, 1) << @intCast(code % 8)) != 0;
}
