//! Tests the XU Mini M DRM screen: discovery, the three-page seam, blocking flips, every start
//! failure and the restore on close, against a scripted fake DRM device.

const std = @import("std");
const fb_mod = @import("fb");
const abi = @import("drm_abi.zig");
const subject = @import("drm_screen.zig");
const HandBack = @import("../hand_back.zig").HandBack;

const page_bytes: usize = 1228800;
/// Backs the fake reservation with real memory, since open clears the pages.
var backing: ?[]align(std.heap.page_size_min) u8 = null;
var base_addr: usize = 0;

const Call = union(enum) {
    open,
    ioctl: u32,
    reserve: usize,
    map_fixed: struct { addr: usize, offset: u64 },
    unmap: struct { addr: usize, len: usize },
    wait: u32,
    close: i32,
    clear_fbdev,
};

const FakeDrm = struct {
    fail: ?subject.Step = null,
    flip_rc: isize = 0,
    flip_event: bool = true,
    clear_rc: isize = 0,
    /// Fails SETCRTC calls that show the fbdev framebuffer.
    restore_rc: isize = 0,
    /// Result of SET_MASTER calls after open succeeded.
    retake_rc: isize = 0,
    opened: bool = false,
    calls: [512]Call = undefined,
    n: usize = 0,
    last_setcrtc: abi.DrmCrtc = .{},
    setcrtc_connector: u32 = 0,
    last_flip: abi.DrmPageFlip = .{},
    next_handle: u32 = 1,
    next_fb: u32 = 70,
    live_dumbs: i32 = 0,
    live_fbs: i32 = 0,
    mapped: i32 = 0,
    reserved: bool = false,
    open_fd: bool = false,
    log: [256]u8 = undefined,
    log_len: usize = 0,

    fn record(self: *FakeDrm, c: Call) void {
        self.calls[self.n] = c;
        self.n += 1;
    }

    fn of(ctx: *anyopaque) *FakeDrm {
        return @ptrCast(@alignCast(ctx));
    }

    fn openFn(ctx: *anyopaque) isize {
        const self = of(ctx);
        self.record(.open);
        if (self.fail == .open) return -2;
        self.open_fd = true;
        return 7;
    }

    fn ioctlFn(ctx: *anyopaque, fd: i32, request: u32, arg: usize) isize {
        const self = of(ctx);
        std.debug.assert(fd == 7);
        self.record(.{ .ioctl = request });
        switch (request) {
            abi.DRM_IOCTL_SET_MASTER => {
                if (self.fail == .master) return -13;
                if (self.opened) return self.retake_rc;
            },
            abi.DRM_IOCTL_DROP_MASTER => {},
            abi.DRM_IOCTL_MODE_GETRESOURCES => {
                if (self.fail == .resources) return -22;
                const r: *abi.DrmCardRes = @ptrFromInt(arg);
                if (r.count_crtcs >= 1 and r.crtc_id_ptr != 0) @as([*]u32, @ptrFromInt(r.crtc_id_ptr))[0] = 60;
                if (r.count_connectors >= 2 and r.connector_id_ptr != 0) {
                    const ids: [*]u32 = @ptrFromInt(r.connector_id_ptr);
                    ids[0] = 65;
                    ids[1] = 66;
                }
                r.count_crtcs = 1;
                r.count_connectors = 2;
            },
            abi.DRM_IOCTL_MODE_GETCRTC => {
                if (self.fail == .crtc) return -22;
                const c: *abi.DrmCrtc = @ptrFromInt(arg);
                std.debug.assert(c.crtc_id == 60);
                c.fb_id = 69;
                c.mode_valid = 1;
                c.mode = .{ .clock = 25000, .hdisplay = 480, .vdisplay = 640, .htotal = 604, .vtotal = 690, .vrefresh = 60 };
            },
            abi.DRM_IOCTL_MODE_GETCONNECTOR => {
                const c: *abi.DrmModeGetConnector = @ptrFromInt(arg);
                c.connection = if (c.connector_id == 66 and self.fail != .connector) 1 else 2;
            },
            abi.DRM_IOCTL_MODE_CREATE_DUMB => {
                if (self.fail == .dumb and self.live_dumbs == 1) return -12;
                const d: *abi.DrmCreateDumb = @ptrFromInt(arg);
                std.debug.assert(d.width == 480 and d.height == 640 and d.bpp == 32);
                d.handle = self.next_handle;
                self.next_handle += 1;
                d.pitch = 1920;
                d.size = page_bytes;
                self.live_dumbs += 1;
            },
            abi.DRM_IOCTL_MODE_MAP_DUMB => {
                const m: *abi.DrmMapDumb = @ptrFromInt(arg);
                m.offset = @as(u64, m.handle) << 20;
            },
            abi.DRM_IOCTL_MODE_DESTROY_DUMB => self.live_dumbs -= 1,
            abi.DRM_IOCTL_MODE_ADDFB => {
                if (self.fail == .addfb and self.live_fbs == 2) return -28;
                const f: *abi.DrmFbCmd = @ptrFromInt(arg);
                f.fb_id = self.next_fb;
                self.next_fb += 1;
                self.live_fbs += 1;
            },
            abi.DRM_IOCTL_MODE_RMFB => self.live_fbs -= 1,
            abi.DRM_IOCTL_MODE_SETCRTC => {
                if (self.fail == .setcrtc) return -22;
                const c: *const abi.DrmCrtc = @ptrFromInt(arg);
                if (c.fb_id == 69 and self.restore_rc < 0) return self.restore_rc;
                self.last_setcrtc = c.*;
                self.setcrtc_connector = if (c.count_connectors == 1) @as(*const u32, @ptrFromInt(c.set_connectors_ptr)).* else 0;
            },
            abi.DRM_IOCTL_MODE_PAGE_FLIP => {
                self.last_flip = @as(*const abi.DrmPageFlip, @ptrFromInt(arg)).*;
                return self.flip_rc;
            },
            else => return -25,
        }
        return 0;
    }

    fn reserveFn(ctx: *anyopaque, len: usize) isize {
        const self = of(ctx);
        self.record(.{ .reserve = len });
        if (self.fail == .map) return -12;
        self.reserved = true;
        if (backing == null) backing = std.heap.page_allocator.alignedAlloc(u8, .fromByteUnits(std.heap.page_size_min), len) catch return -12;
        base_addr = @intFromPtr(backing.?.ptr);
        @memset(backing.?, 0xaa);
        return @intCast(base_addr);
    }

    fn mapFixedFn(ctx: *anyopaque, addr: usize, len: usize, fd: i32, offset: u64) isize {
        const self = of(ctx);
        _ = len;
        _ = fd;
        self.record(.{ .map_fixed = .{ .addr = addr, .offset = offset } });
        self.mapped += 1;
        return 0;
    }

    fn unmapFn(ctx: *anyopaque, addr: usize, len: usize) void {
        const self = of(ctx);
        self.record(.{ .unmap = .{ .addr = addr, .len = len } });
        self.reserved = false;
        self.mapped = 0;
    }

    fn waitFlipFn(ctx: *anyopaque, fd: i32, timeout_ms: u32) bool {
        const self = of(ctx);
        _ = fd;
        self.record(.{ .wait = timeout_ms });
        return self.flip_event;
    }

    fn closeFn(ctx: *anyopaque, fd: i32) void {
        const self = of(ctx);
        self.record(.{ .close = fd });
        self.open_fd = false;
    }

    fn clearFbdevFn(ctx: *anyopaque) isize {
        const self = of(ctx);
        self.record(.clear_fbdev);
        return self.clear_rc;
    }

    fn logFn(ctx: *anyopaque, message: []const u8) void {
        const self = of(ctx);
        @memcpy(self.log[0..message.len], message);
        self.log_len = message.len;
    }

    fn ops(self: *FakeDrm) subject.Ops {
        return .{
            .context = self,
            .openFn = openFn,
            .ioctlFn = ioctlFn,
            .reserveFn = reserveFn,
            .mapFixedFn = mapFixedFn,
            .unmapFn = unmapFn,
            .waitFlipFn = waitFlipFn,
            .closeFn = closeFn,
            .clearFbdevFn = clearFbdevFn,
            .logFn = logFn,
        };
    }

    fn logged(self: *const FakeDrm) []const u8 {
        return self.log[0..self.log_len];
    }

    fn countIoctl(self: *const FakeDrm, request: u32) usize {
        var k: usize = 0;
        for (self.calls[0..self.n]) |c| switch (c) {
            .ioctl => |r| if (r == request) {
                k += 1;
            },
            else => {},
        };
        return k;
    }
};

fn varOf(fb: subject.Fb) fb_mod.FbVarScreenInfo {
    var v: fb_mod.FbVarScreenInfo = std.mem.zeroes(fb_mod.FbVarScreenInfo);
    std.debug.assert(fb.getVar(&v));
    return v;
}

test "open discovers crtc and connector and shows page 0" {
    var fake = FakeDrm{};
    var screen = try subject.DrmScreen.open(fake.ops());
    defer screen.close();
    try std.testing.expectEqual(@as(u32, 60), fake.last_setcrtc.crtc_id);
    try std.testing.expectEqual(@as(u32, 66), fake.setcrtc_connector);
    try std.testing.expectEqual(@as(u32, 70), fake.last_setcrtc.fb_id);
    try std.testing.expectEqual(@as(u32, 1), fake.last_setcrtc.mode_valid);
    try std.testing.expectEqual(@as(u16, 480), fake.last_setcrtc.mode.hdisplay);
    const fb = screen.fb();
    try std.testing.expectEqual(@as(usize, 3 * page_bytes), fb.mapped.len);
    try std.testing.expectEqual(base_addr, @intFromPtr(fb.mapped.ptr));
    try std.testing.expectEqual(@as(u32, 1920), fb.line_length);
    try std.testing.expectEqual(@as(i32, 3), fake.mapped);
    for (fake.calls[0..fake.n]) |c| switch (c) {
        .map_fixed => |m| {
            const i = (m.addr - base_addr) / page_bytes;
            try std.testing.expectEqual(base_addr + i * page_bytes, m.addr);
            try std.testing.expectEqual(@as(u64, i + 1) << 20, m.offset);
        },
        else => {},
    };
    for (fb.mapped) |b| try std.testing.expectEqual(@as(u8, 0), b);
    try std.testing.expectEqualStrings("xu drm: active pages=3 crtc=60 connector=66 mode=480x640@60", fake.logged());
}

test "getVar reports three pages" {
    var fake = FakeDrm{};
    var screen = try subject.DrmScreen.open(fake.ops());
    defer screen.close();
    const fb = screen.fb();
    var v = varOf(fb);
    try std.testing.expectEqual(@as(u32, 480), v.xres);
    try std.testing.expectEqual(@as(u32, 640), v.yres);
    try std.testing.expectEqual(@as(u32, 480), v.xres_virtual);
    try std.testing.expectEqual(@as(u32, 1920), v.yres_virtual);
    try std.testing.expectEqual(@as(u32, 32), v.bits_per_pixel);
    try std.testing.expectEqual(@as(u32, 0), v.yoffset);
    v.yoffset = 1280;
    try std.testing.expect(fb.pan(&v));
    try std.testing.expectEqual(@as(u32, 1280), varOf(fb).yoffset);
}

test "pan waits for the flip event" {
    var fake = FakeDrm{};
    var screen = try subject.DrmScreen.open(fake.ops());
    defer screen.close();
    const fb = screen.fb();
    var v = varOf(fb);
    v.yoffset = 1280;
    const before = fake.n;
    try std.testing.expect(fb.pan(&v));
    try std.testing.expectEqual(@as(usize, before + 2), fake.n);
    try std.testing.expectEqual(Call{ .ioctl = abi.DRM_IOCTL_MODE_PAGE_FLIP }, fake.calls[before]);
    try std.testing.expectEqual(Call{ .wait = 50 }, fake.calls[before + 1]);
    try std.testing.expectEqual(@as(u32, 72), fake.last_flip.fb_id);
    try std.testing.expectEqual(@as(u32, 60), fake.last_flip.crtc_id);
    try std.testing.expectEqual(@as(u32, 1), fake.last_flip.flags);
}

test "pan times out" {
    var fake = FakeDrm{ .flip_event = false };
    var screen = try subject.DrmScreen.open(fake.ops());
    defer screen.close();
    const fb = screen.fb();
    var v = varOf(fb);
    v.yoffset = 640;
    try std.testing.expect(!fb.pan(&v));
    try std.testing.expectEqual(@as(u32, 0), varOf(fb).yoffset);
}

test "pan fails on flip ioctl error" {
    var fake = FakeDrm{ .flip_rc = -16 };
    var screen = try subject.DrmScreen.open(fake.ops());
    defer screen.close();
    const fb = screen.fb();
    var v = varOf(fb);
    v.yoffset = 640;
    try std.testing.expect(!fb.pan(&v));
    try std.testing.expectEqual(Call{ .ioctl = abi.DRM_IOCTL_MODE_PAGE_FLIP }, fake.calls[fake.n - 1]);
    try std.testing.expectEqual(@as(u32, 0), varOf(fb).yoffset);
}

test "pan rejects an offset past the last page" {
    var fake = FakeDrm{};
    var screen = try subject.DrmScreen.open(fake.ops());
    defer screen.close();
    const fb = screen.fb();
    var v = varOf(fb);
    v.yoffset = 1920;
    const before = fake.n;
    try std.testing.expect(!fb.pan(&v));
    try std.testing.expectEqual(before, fake.n);
}

test "each failing step logs and undoes" {
    const expected = [_]struct { step: subject.Step, line: []const u8 }{
        .{ .step = .open, .line = "xu drm: unavailable step=open errno=2" },
        .{ .step = .master, .line = "xu drm: unavailable step=master errno=13" },
        .{ .step = .resources, .line = "xu drm: unavailable step=resources errno=22" },
        .{ .step = .crtc, .line = "xu drm: unavailable step=crtc errno=22" },
        .{ .step = .connector, .line = "xu drm: unavailable step=connector errno=0" },
        .{ .step = .dumb, .line = "xu drm: unavailable step=dumb errno=12" },
        .{ .step = .map, .line = "xu drm: unavailable step=map errno=12" },
        .{ .step = .addfb, .line = "xu drm: unavailable step=addfb errno=28" },
        .{ .step = .setcrtc, .line = "xu drm: unavailable step=setcrtc errno=22" },
    };
    for (expected) |e| {
        var fake = FakeDrm{ .fail = e.step };
        try std.testing.expectError(error.Unavailable, subject.DrmScreen.open(fake.ops()));
        try std.testing.expectEqualStrings(e.line, fake.logged());
        try std.testing.expectEqual(@as(i32, 0), fake.live_dumbs);
        try std.testing.expectEqual(@as(i32, 0), fake.live_fbs);
        try std.testing.expect(!fake.reserved);
        try std.testing.expect(!fake.open_fd);
        const mastered = e.step != .open and e.step != .master;
        try std.testing.expectEqual(@as(usize, if (mastered) 1 else 0), fake.countIoctl(abi.DRM_IOCTL_DROP_MASTER));
    }
}

test "close restores fbdev and frees buffers" {
    var fake = FakeDrm{};
    var screen = try subject.DrmScreen.open(fake.ops());
    const start = fake.n;
    screen.close();
    const got = fake.calls[start..fake.n];
    const want = [_]Call{
        .clear_fbdev,
        .{ .ioctl = abi.DRM_IOCTL_MODE_SETCRTC },
        .{ .ioctl = abi.DRM_IOCTL_MODE_RMFB },
        .{ .ioctl = abi.DRM_IOCTL_MODE_RMFB },
        .{ .ioctl = abi.DRM_IOCTL_MODE_RMFB },
        .{ .ioctl = abi.DRM_IOCTL_MODE_DESTROY_DUMB },
        .{ .ioctl = abi.DRM_IOCTL_MODE_DESTROY_DUMB },
        .{ .ioctl = abi.DRM_IOCTL_MODE_DESTROY_DUMB },
        .{ .unmap = .{ .addr = base_addr, .len = 3 * page_bytes } },
        .{ .ioctl = abi.DRM_IOCTL_DROP_MASTER },
        .{ .close = 7 },
    };
    try std.testing.expectEqual(want.len, got.len);
    for (want, got) |w, g| try std.testing.expectEqualDeep(w, g);
    try std.testing.expectEqual(@as(u32, 69), fake.last_setcrtc.fb_id);
    try std.testing.expectEqual(@as(u32, 66), fake.setcrtc_connector);
    try std.testing.expectEqual(@as(i32, 0), fake.live_dumbs);
    try std.testing.expectEqual(@as(i32, 0), fake.live_fbs);
}

test "open blanks fbdev once the panel has left it" {
    // The kernel shows fbdev again by itself when the launcher dies without closing the screen.
    var fake = FakeDrm{};
    var screen = try subject.DrmScreen.open(fake.ops());
    defer screen.close();
    try std.testing.expectEqual(Call{ .ioctl = abi.DRM_IOCTL_MODE_SETCRTC }, fake.calls[fake.n - 2]);
    try std.testing.expectEqual(Call.clear_fbdev, fake.calls[fake.n - 1]);
}

test "a failed open leaves the picture on fbdev" {
    for (std.enums.values(subject.Step)) |step| {
        var fake = FakeDrm{ .fail = step };
        try std.testing.expectError(error.Unavailable, subject.DrmScreen.open(fake.ops()));
        for (fake.calls[0..fake.n]) |c| try std.testing.expect(c != .clear_fbdev);
    }
}

test "a failed blank is logged and does not stop the screen" {
    var fake = FakeDrm{ .clear_rc = -12 };
    var screen = try subject.DrmScreen.open(fake.ops());
    defer screen.close();
    try std.testing.expectEqualStrings("xu drm: fbdev not blanked errno=12", fake.logged());
}

test "a failed restore is logged and still frees everything" {
    var fake = FakeDrm{ .restore_rc = -16 };
    var screen = try subject.DrmScreen.open(fake.ops());
    screen.close();
    try std.testing.expectEqualStrings("xu drm: fbdev not restored errno=16", fake.logged());
    try std.testing.expectEqual(@as(i32, 0), fake.live_fbs);
    try std.testing.expect(!fake.open_fd);
}

test "only flip-complete events count" {
    var vblank = [_]u8{0} ** 32;
    std.mem.writeInt(u32, vblank[0..4], 1, .little);
    std.mem.writeInt(u32, vblank[4..8], 32, .little);
    try std.testing.expect(!subject.containsFlip(&vblank));
    var both = [_]u8{0} ** 64;
    @memcpy(both[0..32], &vblank);
    std.mem.writeInt(u32, both[32..36], 2, .little);
    std.mem.writeInt(u32, both[36..40], 32, .little);
    try std.testing.expect(subject.containsFlip(&both));
    try std.testing.expect(!subject.containsFlip(both[0..4]));
}

test "a timed-out flip is waited out before the next flip" {
    var fake = FakeDrm{ .flip_event = false };
    var screen = try subject.DrmScreen.open(fake.ops());
    defer screen.close();
    const fb = screen.fb();
    var v = varOf(fb);
    v.yoffset = 640;
    try std.testing.expect(!fb.pan(&v));

    // The late event for page 1 arrives; the next pan must consume it before flipping to page 2,
    // then wait again for page 2's own event.
    fake.flip_event = true;
    const before = fake.n;
    v.yoffset = 1280;
    try std.testing.expect(fb.pan(&v));
    try std.testing.expectEqual(Call{ .wait = 50 }, fake.calls[before]);
    try std.testing.expectEqual(Call{ .ioctl = abi.DRM_IOCTL_MODE_PAGE_FLIP }, fake.calls[before + 1]);
    try std.testing.expectEqual(Call{ .wait = 50 }, fake.calls[before + 2]);
    try std.testing.expectEqual(@as(u32, 1280), varOf(fb).yoffset);
}

test "a flip still pending after its wait blocks the next flip" {
    var fake = FakeDrm{ .flip_event = false };
    var screen = try subject.DrmScreen.open(fake.ops());
    defer screen.close();
    const fb = screen.fb();
    var v = varOf(fb);
    v.yoffset = 640;
    try std.testing.expect(!fb.pan(&v));
    const before = fake.n;
    v.yoffset = 1280;
    try std.testing.expect(!fb.pan(&v));
    try std.testing.expectEqual(before + 1, fake.n);
    try std.testing.expectEqual(Call{ .wait = 50 }, fake.calls[before]);
}

/// Plays the launcher for the daemon's request: it keeps master until `release_after` waits.
const FakePeer = struct {
    drm: *FakeDrm,
    release_after: ?u32,
    signal_ok: bool = true,
    signals: u32 = 0,
    waits: u32 = 0,

    fn of(ctx: *anyopaque) *FakePeer {
        return @ptrCast(@alignCast(ctx));
    }

    fn signalFn(ctx: *anyopaque) bool {
        of(ctx).signals += 1;
        return of(ctx).signal_ok;
    }

    fn sleepFn(ctx: *anyopaque, _: u32) void {
        const self = of(ctx);
        self.waits += 1;
        if (self.release_after) |n| if (self.waits >= n) {
            self.drm.retake_rc = 0;
        };
    }

    fn peer(self: *FakePeer) subject.Peer {
        return .{ .context = self, .signalFn = signalFn, .sleepFn = sleepFn };
    }
};

test "the daemon waits out the launcher's half-second animation" {
    var fake = FakeDrm{ .opened = true, .retake_rc = -22 };
    var launcher = FakePeer{ .drm = &fake, .release_after = 120 };
    try std.testing.expectEqual(HandBack.animation_played, subject.askHandBack(fake.ops(), launcher.peer()));
    try std.testing.expectEqual(@as(u32, 1), launcher.signals);
    try std.testing.expectEqual(@as(u32, 120), launcher.waits);
    // The daemon must not keep master, or the launcher could not take the screen back.
    try std.testing.expectEqual(Call{ .ioctl = abi.DRM_IOCTL_DROP_MASTER }, fake.calls[fake.n - 2]);
    try std.testing.expect(!fake.open_fd);
}

test "the daemon gives up on a launcher that keeps master" {
    var fake = FakeDrm{ .opened = true, .retake_rc = -22 };
    var launcher = FakePeer{ .drm = &fake, .release_after = null };
    try std.testing.expectEqual(HandBack.no_answer, subject.askHandBack(fake.ops(), launcher.peer()));
    try std.testing.expectEqual(@as(u32, 300), launcher.waits);
    try std.testing.expect(!fake.open_fd);
}

test "a panel nobody holds is never asked for" {
    var fake = FakeDrm{ .opened = true };
    var launcher = FakePeer{ .drm = &fake, .release_after = null };
    try std.testing.expectEqual(HandBack.not_needed, subject.askHandBack(fake.ops(), launcher.peer()));
    try std.testing.expectEqual(@as(u32, 0), launcher.signals);
    try std.testing.expectEqual(@as(usize, 1), fake.countIoctl(abi.DRM_IOCTL_DROP_MASTER));
}

test "a failed open or signal reports failure" {
    var fake = FakeDrm{ .fail = .open };
    var launcher = FakePeer{ .drm = &fake, .release_after = null };
    try std.testing.expectEqual(HandBack.failed, subject.askHandBack(fake.ops(), launcher.peer()));
    var held = FakeDrm{ .opened = true, .retake_rc = -22 };
    var gone = FakePeer{ .drm = &held, .release_after = null, .signal_ok = false };
    try std.testing.expectEqual(HandBack.failed, subject.askHandBack(held.ops(), gone.peer()));
    try std.testing.expect(!held.open_fd);
}
