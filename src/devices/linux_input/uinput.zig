//! Creates a uinput key device and finds its event node.

const std = @import("std");
const linux = std.os.linux;
const IOCTL = linux.IOCTL;

/// Enables an event type on a uinput device.
pub const UI_SET_EVBIT: u32 = IOCTL.IOW('U', 100, c_int);
/// Enables a key code on a uinput device.
pub const UI_SET_KEYBIT: u32 = IOCTL.IOW('U', 101, c_int);
/// Sets a uinput device's identity and name.
pub const UI_DEV_SETUP: u32 = IOCTL.IOW('U', 3, Setup);
/// Registers a configured uinput device.
pub const UI_DEV_CREATE: u32 = IOCTL.IO('U', 1);
/// Requests a uinput device's sysfs name of up to 64 bytes.
pub const UI_GET_SYSNAME_64: u32 = IOCTL.IOR('U', 44, [64]u8);

/// Mirrors `struct uinput_setup`.
pub const Setup = extern struct {
    bustype: u16,
    vendor: u16,
    product: u16,
    version: u16,
    name: [80]u8,
    ff_effects_max: u32,
};

/// Mirrors the legacy `struct uinput_user_dev`, written to the device before `UI_DEV_CREATE` on kernels before 4.5.
pub const UserDev = extern struct {
    name: [80]u8,
    bustype: u16,
    vendor: u16,
    product: u16,
    version: u16,
    ff_effects_max: u32,
    absmax: [64]i32,
    absmin: [64]i32,
    absfuzz: [64]i32,
    absflat: [64]i32,
};

/// Builds the `UI_DEV_SETUP` argument for a device named `name`.
pub fn setupFor(name: []const u8) Setup {
    var setup: Setup = .{ .bustype = BUS_VIRTUAL, .vendor = 0, .product = 0, .version = 1, .name = @splat(0), .ff_effects_max = 0 };
    const len = @min(name.len, setup.name.len - 1);
    @memcpy(setup.name[0..len], name[0..len]);
    return setup;
}

/// Builds the legacy `uinput_user_dev` with the same identity as `setupFor`, every axis zero.
pub fn userDevFor(name: []const u8) UserDev {
    const setup = setupFor(name);
    return .{
        .name = setup.name,
        .bustype = setup.bustype,
        .vendor = setup.vendor,
        .product = setup.product,
        .version = setup.version,
        .ff_effects_max = 0,
        .absmax = @splat(0),
        .absmin = @splat(0),
        .absfuzz = @splat(0),
        .absflat = @splat(0),
    };
}

/// Reports whether a failed `UI_DEV_SETUP` means the kernel predates it (4.4 and older).
pub fn setupUnsupported(rc: usize) bool {
    const e: linux.E = linux.errno(rc);
    return e == .INVAL or e == .NOTTY;
}

const EV_SYN = 0;
const EV_KEY = 1;
const BUS_VIRTUAL = 0x06;

/// Returns the first entry that names an event node.
pub fn eventNode(entries: []const []const u8) ?[]const u8 {
    for (entries) |entry| {
        if (std.mem.startsWith(u8, entry, "event")) return entry;
    }
    return null;
}

fn ok(rc: usize) bool {
    return @as(isize, @bitCast(rc)) >= 0;
}

/// Creates a key device named `name` that emits `codes`; returns its write descriptor.
pub fn create(name: []const u8, codes: []const u16) ?i32 {
    const flags: linux.O = .{ .ACCMODE = .WRONLY, .NONBLOCK = true, .CLOEXEC = true };
    var rc = linux.open("/dev/uinput", flags, 0);
    if (!ok(rc)) rc = linux.open("/dev/input/uinput", flags, 0);
    if (!ok(rc)) return null;
    const fd: i32 = @intCast(rc);

    const configured = blk: {
        if (!ok(linux.ioctl(fd, UI_SET_EVBIT, EV_KEY))) break :blk false;
        if (!ok(linux.ioctl(fd, UI_SET_EVBIT, EV_SYN))) break :blk false;
        for (codes) |code| {
            if (!ok(linux.ioctl(fd, UI_SET_KEYBIT, code))) break :blk false;
        }
        var setup = setupFor(name);
        const setup_rc = linux.ioctl(fd, UI_DEV_SETUP, @intFromPtr(&setup));
        if (!ok(setup_rc)) {
            if (!setupUnsupported(setup_rc)) break :blk false;
            // Linux before 4.5 takes the identity as a written uinput_user_dev.
            const dev = userDevFor(name);
            if (linux.write(fd, @ptrCast(&dev), @sizeOf(UserDev)) != @sizeOf(UserDev)) break :blk false;
        }
        break :blk ok(linux.ioctl(fd, UI_DEV_CREATE, 0));
    };
    if (!configured) {
        _ = linux.close(fd);
        return null;
    }
    return fd;
}

/// Writes the `/dev/input/eventN` path of the uinput device on `fd` into `path_buf`.
pub fn eventPath(fd: i32, path_buf: *[32]u8) ?[:0]const u8 {
    var sysname: [64]u8 = @splat(0);
    if (!ok(linux.ioctl(fd, UI_GET_SYSNAME_64, @intFromPtr(&sysname)))) return null;
    var dir_buf: [96]u8 = undefined;
    const dir = std.fmt.bufPrintZ(&dir_buf, "/sys/class/input/{s}", .{std.mem.sliceTo(&sysname, 0)}) catch return null;
    const rc = linux.open(dir, .{ .ACCMODE = .RDONLY, .DIRECTORY = true, .CLOEXEC = true }, 0);
    if (!ok(rc)) return null;
    const dfd: i32 = @intCast(rc);
    defer _ = linux.close(dfd);

    var names: [32][]const u8 = undefined;
    var count: usize = 0;
    var buf: [2048]u8 align(8) = undefined;
    const n = linux.getdents64(dfd, &buf, buf.len);
    if (!ok(n)) return null;
    var off: usize = 0;
    while (off < n and count < names.len) {
        const entry: *align(1) const linux.dirent64 = @ptrCast(&buf[off]);
        const name_ptr: [*:0]const u8 = @ptrCast(&buf[off + @offsetOf(linux.dirent64, "name")]);
        names[count] = std.mem.span(name_ptr);
        count += 1;
        off += entry.reclen;
    }
    const node = eventNode(names[0..count]) orelse return null;
    return std.fmt.bufPrintZ(path_buf, "/dev/input/{s}", .{node}) catch null;
}
