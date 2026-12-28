//! Shows XU Mini M frames by flipping between three DRM dumb buffers. The buffers are mapped back to
//! back so the display owner sees one tall three-page framebuffer; a pan becomes a page flip that
//! returns once the flip has completed, so a page is never rewritten while it can still be on screen.

const std = @import("std");
const linux = std.os.linux;
const fb_mod = @import("fb");
const display = @import("../display/display.zig");
const abi = @import("drm_abi.zig");
const config = @import("device.zig").config;

pub const Fb = display.Fb;

/// System calls the screen makes; host tests supply a fake. Every `isize` is a result or `-errno`.
pub const Ops = struct {
    context: *anyopaque,
    /// Opens /dev/dri/card0 and returns the fd.
    openFn: *const fn (*anyopaque) isize,
    ioctlFn: *const fn (*anyopaque, fd: i32, request: u32, arg: usize) isize,
    /// Reserves an inaccessible address range of `len` bytes and returns its address.
    reserveFn: *const fn (*anyopaque, len: usize) isize,
    /// Maps `len` bytes of `fd` at `offset` exactly at `addr`, inside the reserved range.
    mapFixedFn: *const fn (*anyopaque, addr: usize, len: usize, fd: i32, offset: u64) isize,
    unmapFn: *const fn (*anyopaque, addr: usize, len: usize) void,
    /// Waits for a flip-complete event; false on timeout or error. Other events are skipped.
    waitFlipFn: *const fn (*anyopaque, fd: i32, timeout_ms: u32) bool,
    closeFn: *const fn (*anyopaque, fd: i32) void,
    /// Blanks the fbdev framebuffer.
    clearFbdevFn: *const fn (*anyopaque) isize,
    logFn: *const fn (*anyopaque, message: []const u8) void,
};

/// Names the start step that failed in the `unavailable` log line.
pub const Step = enum { open, master, resources, crtc, connector, dumb, map, addfb, setcrtc };

/// Gives the longest a pan waits for its flip to complete.
pub const flip_timeout_ms: u32 = 50;

pub const DrmScreen = struct {
    pub const page_count = 3;

    ops: Ops,
    fd: i32 = -1,
    mastered: bool = false,
    crtc_id: u32 = 0,
    connector_id: u32 = 0,
    mode: abi.DrmModeInfo = .{},
    /// Gives the fbdev framebuffer shown before open; close shows it again.
    fbdev_fb: u32 = 0,
    handles: [page_count]u32 = @splat(0),
    fb_ids: [page_count]u32 = @splat(0),
    offsets: [page_count]u64 = @splat(0),
    pitch: u32 = 0,
    page_bytes: usize = 0,
    base: usize = 0,
    shown: u32 = 0,
    /// Set when a flip's wait timed out: its event is still due, and the page it showed may be on screen.
    flip_pending: bool = false,
    pending_page: u32 = 0,

    /// Takes over the display: finds the connected output, creates and maps three pages and shows
    /// page 0. On failure logs the step and errno once and releases everything it created.
    pub fn open(ops: Ops) error{Unavailable}!DrmScreen {
        var self = DrmScreen{ .ops = ops };
        if (self.start()) |failure| {
            self.release();
            var buf: [96]u8 = undefined;
            const line = std.fmt.bufPrint(&buf, "xu drm: unavailable step={s} errno={d}", .{ @tagName(failure.step), failure.errno }) catch "xu drm: unavailable";
            ops.logFn(ops.context, line);
            return error.Unavailable;
        }
        var buf: [96]u8 = undefined;
        const line = std.fmt.bufPrint(&buf, "xu drm: active pages={d} crtc={d} connector={d} mode={d}x{d}@{d}", .{
            page_count, self.crtc_id, self.connector_id, self.mode.hdisplay, self.mode.vdisplay, self.mode.vrefresh,
        }) catch "xu drm: active";
        ops.logFn(ops.context, line);
        // Whatever was on screen before is still in fbdev, and the kernel shows fbdev again when this
        // process ends, even killed. Blanked here, where it is off the panel, no exit can reveal it.
        self.clearFbdev();
        return self;
    }

    const Failure = struct { step: Step, errno: isize };

    fn ioctl(self: *DrmScreen, request: u32, arg: anytype) isize {
        return self.ops.ioctlFn(self.ops.context, self.fd, request, @intFromPtr(arg));
    }

    fn start(self: *DrmScreen) ?Failure {
        const fd = self.ops.openFn(self.ops.context);
        if (fd < 0) return .{ .step = .open, .errno = -fd };
        self.fd = @intCast(fd);

        var rc = self.ops.ioctlFn(self.ops.context, self.fd, abi.DRM_IOCTL_SET_MASTER, 0);
        if (rc < 0) return .{ .step = .master, .errno = -rc };
        self.mastered = true;

        var crtcs: [8]u32 = @splat(0);
        var connectors: [8]u32 = @splat(0);
        var res = abi.DrmCardRes{
            .crtc_id_ptr = @intFromPtr(&crtcs),
            .count_crtcs = crtcs.len,
            .connector_id_ptr = @intFromPtr(&connectors),
            .count_connectors = connectors.len,
        };
        rc = self.ioctl(abi.DRM_IOCTL_MODE_GETRESOURCES, &res);
        if (rc < 0) return .{ .step = .resources, .errno = -rc };
        if (res.count_crtcs == 0 or res.count_connectors == 0) return .{ .step = .resources, .errno = 0 };
        self.crtc_id = crtcs[0];

        var crtc = abi.DrmCrtc{ .crtc_id = self.crtc_id };
        rc = self.ioctl(abi.DRM_IOCTL_MODE_GETCRTC, &crtc);
        if (rc < 0) return .{ .step = .crtc, .errno = -rc };
        if (crtc.mode_valid == 0 or crtc.mode.hdisplay == 0 or crtc.mode.vdisplay == 0) return .{ .step = .crtc, .errno = 0 };
        self.mode = crtc.mode;
        self.fbdev_fb = crtc.fb_id;

        for (connectors[0..@min(res.count_connectors, connectors.len)]) |id| {
            var conn = abi.DrmModeGetConnector{ .connector_id = id };
            if (self.ioctl(abi.DRM_IOCTL_MODE_GETCONNECTOR, &conn) == 0 and conn.connection == abi.DRM_MODE_CONNECTED) {
                self.connector_id = id;
                break;
            }
        }
        if (self.connector_id == 0) return .{ .step = .connector, .errno = 0 };

        for (0..page_count) |i| {
            var c = abi.DrmCreateDumb{ .width = self.mode.hdisplay, .height = self.mode.vdisplay, .bpp = 32 };
            rc = self.ioctl(abi.DRM_IOCTL_MODE_CREATE_DUMB, &c);
            if (rc < 0) return .{ .step = .dumb, .errno = -rc };
            self.handles[i] = c.handle;
            if (i == 0) {
                self.pitch = c.pitch;
                self.page_bytes = @intCast(c.size);
            } else if (c.pitch != self.pitch or c.size != self.page_bytes) return .{ .step = .dumb, .errno = 0 };
            var m = abi.DrmMapDumb{ .handle = c.handle };
            rc = self.ioctl(abi.DRM_IOCTL_MODE_MAP_DUMB, &m);
            if (rc < 0) return .{ .step = .dumb, .errno = -rc };
            self.offsets[i] = m.offset;
        }

        const base = self.ops.reserveFn(self.ops.context, page_count * self.page_bytes);
        if (base < 0) return .{ .step = .map, .errno = -base };
        self.base = @intCast(base);
        for (0..page_count) |i| {
            rc = self.ops.mapFixedFn(self.ops.context, self.base + i * self.page_bytes, self.page_bytes, self.fd, self.offsets[i]);
            if (rc < 0) return .{ .step = .map, .errno = -rc };
        }

        for (0..page_count) |i| {
            var f = abi.DrmFbCmd{ .width = self.mode.hdisplay, .height = self.mode.vdisplay, .pitch = self.pitch, .bpp = 32, .depth = 24, .handle = self.handles[i] };
            rc = self.ioctl(abi.DRM_IOCTL_MODE_ADDFB, &f);
            if (rc < 0) return .{ .step = .addfb, .errno = -rc };
            self.fb_ids[i] = f.fb_id;
        }

        @memset(self.mapped(), 0);
        rc = self.setCrtc(self.fb_ids[0]);
        if (rc < 0) return .{ .step = .setcrtc, .errno = -rc };
        self.shown = 0;
        return null;
    }

    fn setCrtc(self: *DrmScreen, fb_id: u32) isize {
        var connector = self.connector_id;
        var set = abi.DrmCrtc{
            .crtc_id = self.crtc_id,
            .fb_id = fb_id,
            .set_connectors_ptr = @intFromPtr(&connector),
            .count_connectors = 1,
            .mode_valid = 1,
            .mode = self.mode,
        };
        return self.ioctl(abi.DRM_IOCTL_MODE_SETCRTC, &set);
    }

    fn mapped(self: *DrmScreen) []u8 {
        const ptr: [*]u8 = @ptrFromInt(self.base);
        return ptr[0 .. page_count * self.page_bytes];
    }

    /// Frees framebuffers, dumb buffers, the mapping, master and the fd, whichever exist.
    fn release(self: *DrmScreen) void {
        for (&self.fb_ids) |*id| if (id.* != 0) {
            _ = self.ioctl(abi.DRM_IOCTL_MODE_RMFB, id);
            id.* = 0;
        };
        for (&self.handles) |*h| if (h.* != 0) {
            var d = abi.DrmDestroyDumb{ .handle = h.* };
            _ = self.ioctl(abi.DRM_IOCTL_MODE_DESTROY_DUMB, &d);
            h.* = 0;
        };
        if (self.base != 0) {
            self.ops.unmapFn(self.ops.context, self.base, page_count * self.page_bytes);
            self.base = 0;
        }
        if (self.mastered) {
            _ = self.ops.ioctlFn(self.ops.context, self.fd, abi.DRM_IOCTL_DROP_MASTER, 0);
            self.mastered = false;
        }
        if (self.fd >= 0) {
            self.ops.closeFn(self.ops.context, self.fd);
            self.fd = -1;
        }
    }

    /// Returns the display-owner seam over the three mapped pages. `self` must not move afterwards.
    pub fn fb(self: *DrmScreen) Fb {
        return .{ .context = self, .getVarFn = getVar, .panFn = pan, .mapped = self.mapped(), .line_length = self.pitch };
    }

    /// Blanks the fbdev framebuffer, shows it again and frees every DRM resource.
    pub fn close(self: *DrmScreen) void {
        self.clearFbdev();
        if (self.fbdev_fb != 0 and self.fd >= 0) self.logFailure("restored", self.setCrtc(self.fbdev_fb));
        self.release();
    }

    fn clearFbdev(self: *DrmScreen) void {
        self.logFailure("blanked", self.ops.clearFbdevFn(self.ops.context));
    }

    fn logFailure(self: *DrmScreen, what: []const u8, rc: isize) void {
        if (rc >= 0) return;
        var buf: [64]u8 = undefined;
        self.ops.logFn(self.ops.context, std.fmt.bufPrint(&buf, "xu drm: fbdev not {s} errno={d}", .{ what, -rc }) catch return);
    }

    fn getVar(context: *anyopaque, out: *fb_mod.FbVarScreenInfo) bool {
        const self: *DrmScreen = @ptrCast(@alignCast(context));
        out.* = std.mem.zeroes(fb_mod.FbVarScreenInfo);
        out.xres = self.mode.hdisplay;
        out.yres = self.mode.vdisplay;
        out.xres_virtual = self.mode.hdisplay;
        out.yres_virtual = @as(u32, self.mode.vdisplay) * page_count;
        out.yoffset = self.shown * self.mode.vdisplay;
        out.bits_per_pixel = 32;
        return true;
    }

    fn pan(context: *anyopaque, info: *const fb_mod.FbVarScreenInfo) bool {
        const self: *DrmScreen = @ptrCast(@alignCast(context));
        const page = info.yoffset / self.mode.vdisplay;
        if (page >= page_count or info.yoffset % self.mode.vdisplay != 0) return false;
        // A late event must not be taken for this flip's, and the driver refuses a second flip meanwhile.
        if (self.flip_pending) {
            if (!self.ops.waitFlipFn(self.ops.context, self.fd, flip_timeout_ms)) return false;
            self.flip_pending = false;
            self.shown = self.pending_page;
        }
        var flip = abi.DrmPageFlip{ .crtc_id = self.crtc_id, .fb_id = self.fb_ids[page], .flags = abi.DRM_MODE_PAGE_FLIP_EVENT };
        if (self.ioctl(abi.DRM_IOCTL_MODE_PAGE_FLIP, &flip) < 0) return false;
        if (!self.ops.waitFlipFn(self.ops.context, self.fd, flip_timeout_ms)) {
            self.flip_pending = true;
            self.pending_page = page;
            return false;
        }
        self.shown = page;
        return true;
    }

    /// Returns the real system calls.
    pub fn systemOps() Ops {
        return .{
            .context = @ptrFromInt(@alignOf(usize)),
            .openFn = sysOpen,
            .ioctlFn = sysIoctl,
            .reserveFn = sysReserve,
            .mapFixedFn = sysMapFixed,
            .unmapFn = sysUnmap,
            .waitFlipFn = sysWaitFlip,
            .closeFn = sysClose,
            .clearFbdevFn = sysClearFbdev,
            .logFn = sysLog,
        };
    }
};

const HandBack = @import("../hand_back.zig").HandBack;

/// Reaches the process holding the panel; host tests supply a fake.
pub const Peer = struct {
    context: *anyopaque,
    /// Wakes the holder so it sees the power-off; false when it cannot be reached.
    signalFn: *const fn (*anyopaque) bool,
    sleepFn: *const fn (*anyopaque, ms: u32) void,
};

const hand_back_poll_ms: u32 = 5;
/// Covers the launcher's half-second animation plus the frame it was drawing.
const hand_back_timeout_ms: u32 = 1500;

/// Runs in the power daemon: wakes `peer`, which plays the power-off animation on its own pages, and
/// waits for it to release master, its last step. Scanout changing proves nothing, since flips do that too.
pub fn askHandBack(ops: Ops, peer: Peer) HandBack {
    const raw = ops.openFn(ops.context);
    if (raw < 0) return .failed;
    const fd: i32 = @intCast(raw);
    defer ops.closeFn(ops.context, fd);
    if (masterFree(ops, fd)) return .not_needed;
    if (!peer.signalFn(peer.context)) return .failed;
    var waited_ms: u32 = 0;
    while (waited_ms < hand_back_timeout_ms) : (waited_ms += hand_back_poll_ms) {
        peer.sleepFn(peer.context, hand_back_poll_ms);
        if (masterFree(ops, fd)) return .animation_played;
    }
    return .no_answer;
}

/// Reports whether nobody else holds master, taking and dropping it to find out.
fn masterFree(ops: Ops, fd: i32) bool {
    if (ops.ioctlFn(ops.context, fd, abi.DRM_IOCTL_SET_MASTER, 0) < 0) return false;
    _ = ops.ioctlFn(ops.context, fd, abi.DRM_IOCTL_DROP_MASTER, 0);
    return true;
}

fn result(rc: usize) isize {
    return @bitCast(rc);
}

fn sysOpen(_: *anyopaque) isize {
    return result(linux.open("/dev/dri/card0", .{ .ACCMODE = .RDWR, .CLOEXEC = true }, 0));
}

fn sysIoctl(_: *anyopaque, fd: i32, request: u32, arg: usize) isize {
    while (true) {
        const rc = result(linux.ioctl(fd, request, arg));
        if (rc != -@as(isize, @intFromEnum(linux.E.INTR))) return rc;
    }
}

fn sysReserve(_: *anyopaque, len: usize) isize {
    return result(linux.mmap(null, len, .{}, .{ .TYPE = .PRIVATE, .ANONYMOUS = true }, -1, 0));
}

fn sysMapFixed(_: *anyopaque, addr: usize, len: usize, fd: i32, offset: u64) isize {
    const rc = result(linux.mmap(@ptrFromInt(addr), len, .{ .READ = true, .WRITE = true }, .{ .TYPE = .SHARED, .FIXED = true }, fd, @intCast(offset)));
    return if (rc < 0) rc else 0;
}

fn sysUnmap(_: *anyopaque, addr: usize, len: usize) void {
    _ = linux.munmap(@ptrFromInt(addr), len);
}

fn nowMs() u64 {
    var ts: linux.timespec = undefined;
    _ = linux.clock_gettime(.MONOTONIC, &ts);
    return @as(u64, @intCast(ts.sec)) * 1000 + @as(u64, @intCast(ts.nsec)) / std.time.ns_per_ms;
}

fn sysWaitFlip(_: *anyopaque, fd: i32, timeout_ms: u32) bool {
    const deadline = nowMs() + timeout_ms;
    while (true) {
        const now = nowMs();
        if (now >= deadline) return false;
        var pfd = [_]linux.pollfd{.{ .fd = fd, .events = linux.POLL.IN, .revents = 0 }};
        const prc = result(linux.poll(&pfd, 1, @intCast(deadline - now)));
        if (prc == -@as(isize, @intFromEnum(linux.E.INTR))) continue;
        if (prc <= 0) return false;
        var buf: [256]u8 align(8) = undefined;
        const n = result(linux.read(fd, &buf, buf.len));
        if (n == -@as(isize, @intFromEnum(linux.E.INTR))) continue;
        if (n <= 0) return false;
        if (containsFlip(buf[0..@intCast(n)])) return true;
    }
}

/// Reports whether a read of DRM events holds a flip-complete event.
pub fn containsFlip(events: []const u8) bool {
    var off: usize = 0;
    while (off + 8 <= events.len) {
        const ty = std.mem.readInt(u32, events[off..][0..4], .little);
        const len = std.mem.readInt(u32, events[off + 4 ..][0..4], .little);
        if (ty == abi.DRM_EVENT_FLIP_COMPLETE) return true;
        if (len < 8) return false;
        off += len;
    }
    return false;
}

fn sysClose(_: *anyopaque, fd: i32) void {
    _ = linux.close(fd);
}

fn sysClearFbdev(_: *anyopaque) isize {
    // display-owner-exception: the DRM screen blanks fbdev, which its own pages cover
    const opened = result(linux.open(config.fb_device, .{ .ACCMODE = .RDWR, .CLOEXEC = true }, 0));
    if (opened < 0) return opened;
    const fd: i32 = @intCast(opened);
    defer _ = linux.close(fd);
    var fixed: fb_mod.FbFixScreenInfo = undefined;
    const rc = result(linux.ioctl(fd, fb_mod.FBIOGET_FSCREENINFO, @intFromPtr(&fixed)));
    if (rc < 0) return rc;
    const map = result(linux.mmap(null, fixed.smem_len, .{ .READ = true, .WRITE = true }, .{ .TYPE = .SHARED }, fd, 0));
    if (map < 0) return map;
    const bytes: [*]u8 = @ptrFromInt(@as(usize, @intCast(map)));
    @memset(bytes[0..fixed.smem_len], 0);
    _ = linux.munmap(bytes, fixed.smem_len);
    return 0;
}

fn sysLog(_: *anyopaque, message: []const u8) void {
    std.log.warn("{s}", .{message});
}
