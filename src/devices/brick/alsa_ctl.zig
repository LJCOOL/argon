//! Writes ALSA mixer controls through the kernel control device.

const std = @import("std");
const linux = std.os.linux;

/// Mirrors `struct snd_ctl_elem_id`.
pub const ElemId = extern struct {
    numid: u32,
    iface: i32,
    device: u32,
    subdevice: u32,
    name: [44]u8,
    index: u32,
};

/// Mirrors `struct snd_ctl_elem_value`.
pub const ElemValue = extern struct {
    id: ElemId,
    indirect: u32,
    value: extern union {
        integer: [128]c_long,
        integer64: [64]i64,
        bytes: [512]u8,
    },
    tstamp: linux.timespec,
    reserved: [128 - @sizeOf(linux.timespec)]u8,
};

/// Writes one control element's value.
pub const ELEM_WRITE: u32 = linux.IOCTL.IOWR('U', 0x13, ElemValue);

const SNDRV_CTL_ELEM_IFACE_MIXER = 2;

/// Fills `value` to set the mixer switch `name` to `on`, matched by name.
pub fn fillBool(value: *ElemValue, name: []const u8, on: bool) void {
    value.* = std.mem.zeroes(ElemValue);
    value.id.numid = 0;
    value.id.iface = SNDRV_CTL_ELEM_IFACE_MIXER;
    const len = @min(name.len, value.id.name.len - 1);
    @memcpy(value.id.name[0..len], name[0..len]);
    value.value.integer[0] = @intFromBool(on);
}

/// Sets the mixer switch `name` on the control device `card` to `on`.
pub fn writeBool(card: [*:0]const u8, name: []const u8, on: bool) error{IO}!void {
    const rc: isize = @bitCast(linux.open(card, .{ .ACCMODE = .RDWR, .CLOEXEC = true }, 0));
    if (rc < 0) return error.IO;
    const fd: i32 = @intCast(rc);
    defer _ = linux.close(fd);
    var value: ElemValue = undefined;
    fillBool(&value, name, on);
    if (@as(isize, @bitCast(linux.ioctl(fd, ELEM_WRITE, @intFromPtr(&value)))) < 0) return error.IO;
}
