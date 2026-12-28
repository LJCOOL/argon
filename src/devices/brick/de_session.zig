//! Drives the Brick display engine for the frame presenter: ION buffers, fb0's reserved
//! transparent page, the per-buffer mapping guard, plan commits and teardown. Hardware calls go
//! through `Ops`, so host tests can record them.

const std = @import("std");
const builtin = @import("builtin");
const linux = std.os.linux;
const disp = @import("brick_disp");
const fb = @import("fb");
const frame_request = @import("../frame_request.zig");
const frame_slots = @import("frame_slots.zig");
const layer_plan = @import("layer_plan.zig");
const compose = @import("compose.zig");

const Slot = frame_slots.Slot;
const slot_count = frame_slots.slot_count;

/// Brick panel width in pixels.
pub const screen_width: u32 = 1024;
/// Brick panel height in pixels.
pub const screen_height: u32 = 768;
const screen_bytes: usize = screen_width * screen_height * 4;
/// OSD layer rows: `osdLayerDimensions(1024, 3)`, tall enough for the Cheats card.
pub const osd_rows: u32 = 666;
/// Badge layer size in pixels, as `osd.FF_BADGE_W` and `osd.BADGE_H`.
pub const badge_width: u32 = 80;
/// Badge layer rows.
pub const badge_rows: u32 = 32;

/// The buffers every plan is checked against.
pub const limits: layer_plan.Limits = .{
    .screen_width = screen_width,
    .screen_height = screen_height,
    .osd_rows = osd_rows,
    .badge_width = badge_width,
    .badge_rows = badge_rows,
};

/// Describes fb0 as the runner set it up.
pub const Display = struct { fd: i32, page_count: u32, rows: u32, line_length_bytes: u32 };

/// Names the frame the layers show, so closing can leave it on an opaque page.
pub const Showing = struct { plan: layer_plan.Plan, slot: Slot };

/// fbdev's layer as read back when `open` refused it.
pub const Fb0Layer = struct { enable: bool, zorder: u8, alpha_mode: u8 };

/// Reports which plan positions reached the engine.
pub const Commit = struct {
    /// At least one layer call succeeded, so that frame's buffers may now be on screen.
    any_set: bool,
    /// Every call succeeded.
    ok: bool,
};

const FBIOBLANK: u32 = 0x4611;
const FB_BLANK_UNBLANK: usize = 0;
const sys_path = "/sys/class/disp/disp/attr/sys";

/// Calls the kernel directly; on other hosts every call fails, so the presenter stays off.
pub const RealOps = struct {
    const on_linux = builtin.os.tag == .linux;

    fn ok(rc: usize) bool {
        return @as(isize, @bitCast(rc)) >= 0;
    }

    fn openRw(path: [*:0]const u8) ?i32 {
        if (!on_linux) return null;
        const rc = linux.open(path, .{ .ACCMODE = .RDWR, .CLOEXEC = true }, 0);
        return if (ok(rc)) @intCast(rc) else null;
    }

    /// Opens `/dev/disp`.
    pub fn openDisp(_: RealOps) ?i32 {
        return openRw("/dev/disp");
    }
    /// Opens `/dev/ion`.
    pub fn openIon(_: RealOps) ?i32 {
        return openRw("/dev/ion");
    }
    /// Closes a descriptor this session opened.
    pub fn close(_: RealOps, fd: i32) void {
        if (on_linux) _ = linux.close(fd);
    }
    /// Allocates and maps an ION buffer.
    pub fn ionAlloc(_: RealOps, ion_fd: i32, len: usize, heap_mask: u32) ?disp.IonBuffer {
        if (!on_linux) return null;
        return disp.ionAlloc(ion_fd, len, heap_mask) catch null;
    }
    /// Unmaps and frees an ION buffer.
    pub fn ionFree(_: RealOps, ion_fd: i32, buffer: disp.IonBuffer) void {
        if (on_linux) disp.ionFree(ion_fd, buffer);
    }
    /// Applies one layer config (gate rule 1).
    pub fn setLayer(_: RealOps, disp_fd: i32, cfg: disp.LayerConfig2) bool {
        if (!on_linux) return false;
        disp.setLayers(disp_fd, &.{cfg}) catch return false;
        return true;
    }
    /// Opens or closes a shadow-register block.
    pub fn shadowProtect(_: RealOps, disp_fd: i32, on: bool) bool {
        if (!on_linux) return false;
        disp.shadowProtect(disp_fd, on) catch return false;
        return true;
    }
    /// Reads one layer's config (gate rule 2 applied).
    pub fn getLayer(_: RealOps, disp_fd: i32, channel: u32, layer_id: u32) ?disp.LayerConfig2 {
        if (!on_linux) return null;
        return disp.getLayer(disp_fd, channel, layer_id) catch null;
    }
    /// Reads the kernel's layer table; empty when it cannot be read.
    pub fn readSys(_: RealOps, buf: []u8) []const u8 {
        if (!on_linux) return buf[0..0];
        const rc = linux.open(sys_path, .{ .ACCMODE = .RDONLY, .CLOEXEC = true }, 0);
        if (!ok(rc)) return buf[0..0];
        const fd: i32 = @intCast(rc);
        defer _ = linux.close(fd);
        var len: usize = 0;
        while (len < buf.len) {
            const n = linux.read(fd, buf[len..].ptr, buf.len - len);
            if (!ok(n) or n == 0) break;
            len += n;
        }
        return buf[0..len];
    }
    /// Reads fb0's variable screen info.
    pub fn getVar(_: RealOps, fd: i32, info: *fb.FbVarScreenInfo) bool {
        if (!on_linux) return false;
        return ok(linux.ioctl(fd, fb.FBIOGET_VSCREENINFO, @intFromPtr(info)));
    }
    /// Writes fb0's variable screen info.
    pub fn putVar(_: RealOps, fd: i32, info: *fb.FbVarScreenInfo) bool {
        if (!on_linux) return false;
        return ok(linux.ioctl(fd, fb.FBIOPUT_VSCREENINFO, @intFromPtr(info)));
    }
    /// Pans fb0 to `info.yoffset`.
    pub fn pan(_: RealOps, fd: i32, info: *fb.FbVarScreenInfo) bool {
        if (!on_linux) return false;
        return ok(linux.ioctl(fd, fb.FBIOPAN_DISPLAY, @intFromPtr(info)));
    }
    /// Turns fbdev's layer back on (gate rule 4).
    pub fn unblank(_: RealOps, fd: i32) bool {
        if (!on_linux) return false;
        return ok(linux.ioctl(fd, FBIOBLANK, FB_BLANK_UNBLANK));
    }
    /// Maps `len` bytes of fb0 memory from `offset`.
    pub fn mapFb(_: RealOps, fd: i32, offset: usize, len: usize) ?[]u8 {
        if (!on_linux) return null;
        const m = linux.mmap(null, len, .{ .READ = true, .WRITE = true }, .{ .TYPE = .SHARED }, fd, @intCast(offset));
        if (!ok(m)) return null;
        const ptr: [*]u8 = @ptrFromInt(m);
        return ptr[0..len];
    }
    /// Unmaps memory from `mapFb`.
    pub fn unmapFb(_: RealOps, bytes: []u8) void {
        if (on_linux) _ = linux.munmap(bytes.ptr, bytes.len);
    }
    /// Reads the monotonic clock.
    pub fn nowNs(_: RealOps) u64 {
        var ts: linux.timespec = undefined;
        if (!on_linux or !ok(linux.clock_gettime(.MONOTONIC, &ts))) return 0;
        return @as(u64, @intCast(ts.sec)) * std.time.ns_per_s + @as(u64, @intCast(ts.nsec));
    }
    /// Sleeps for `ns` nanoseconds.
    pub fn sleepNs(_: RealOps, ns: u64) void {
        if (!on_linux) return;
        const req: linux.timespec = .{ .sec = @intCast(ns / std.time.ns_per_s), .nsec = @intCast(ns % std.time.ns_per_s) };
        _ = linux.nanosleep(&req, null);
    }
};

const BufferKind = layer_plan.BufferKind;
const buffer_count = 3 * slot_count + 2;

fn bufferIndex(kind: BufferKind, slot: Slot) usize {
    return switch (kind) {
        .staging => slot,
        .osd => slot_count + @as(usize, slot),
        .badge => 2 * slot_count + @as(usize, slot),
        .overlay => 3 * slot_count,
        .lcd => 3 * slot_count + 1,
    };
}

fn bufferLen(index: usize) usize {
    const len: usize = if (index < slot_count)
        screen_bytes
    else if (index < 2 * slot_count)
        @as(usize, screen_width) * 4 * osd_rows
    else if (index < 3 * slot_count)
        @as(usize, badge_width) * 4 * badge_rows
    else
        screen_bytes;
    return std.mem.alignForward(usize, len, 4096);
}

fn rect(r: frame_request.Rect) disp.Rect {
    return .{ .x = @intCast(r.x), .y = @intCast(r.y), .width = r.width, .height = r.height };
}

/// One display-engine session over fb0, generic over the calls it makes.
pub fn Session(comptime Ops: type) type {
    return struct {
        const Self = @This();

        ops: Ops,
        disp_fd: i32 = -1,
        ion_fd: i32 = -1,
        fb_fd: i32 = -1,
        buffers: [buffer_count]disp.IonBuffer = undefined,
        allocated: usize = 0,
        heap: []const u8 = "none",
        original_virtual_rows: u32 = 0,
        grew: bool = false,
        reserved_yoffset: u32 = 0,
        page_bytes: usize = 0,
        /// fbdev's layer as read when it failed the top-layer check.
        fb0_seen: ?Fb0Layer = null,
        /// The last enabled config per position, replayed with `enable = false` to disable it.
        last_config: [5]?disp.LayerConfig2 = @splat(null),
        /// Names the step that made `open` fail, for the log.
        failed_step: []const u8 = "",
        guard_failed: []const u8 = "",

        fn fail(self: *Self, step: []const u8) bool {
            const seen = self.fb0_seen;
            self.close();
            self.failed_step = step;
            self.fb0_seen = seen;
            return false;
        }

        /// Opens the engine, allocates every buffer, reserves and clears fb0's spare page and
        /// maps every buffer through the guard, leaving all positions off. False leaves nothing behind.
        pub fn open(self: *Self, display: Display) bool {
            self.disp_fd = self.ops.openDisp() orelse return self.fail("open /dev/disp");
            self.ion_fd = self.ops.openIon() orelse return self.fail("open /dev/ion");
            if (self.allocAll(disp.heap_dma)) {
                self.heap = "dma";
            } else if (self.allocAll(disp.heap_system)) {
                self.heap = "system";
            } else {
                return self.fail("ion alloc");
            }
            for (self.buffers[0..self.allocated]) |buffer| @memset(buffer.bytes, 0);

            self.fb_fd = display.fd;
            var info: fb.FbVarScreenInfo = undefined;
            if (!self.ops.getVar(display.fd, &info)) return self.fail("fb0 get var");
            self.original_virtual_rows = info.yres_virtual;
            const needed = display.rows * (display.page_count + 1);
            if (info.yres_virtual < needed) {
                info.yres_virtual = needed;
                info.activate = fb.FB_ACTIVATE_NOW;
                if (!self.ops.putVar(display.fd, &info)) return self.fail("fb0 grow virtual");
                self.grew = true;
            }
            self.reserved_yoffset = display.page_count * display.rows;
            self.page_bytes = @as(usize, display.rows) * display.line_length_bytes;
            const page = self.ops.mapFb(display.fd, @as(usize, display.page_count) * self.page_bytes, self.page_bytes) orelse
                return self.fail("fb0 map reserved page");
            @memset(page, 0);
            self.ops.unmapFb(page);

            if (!self.guardAll()) return self.fail(self.guard_failed);
            self.disableAll();
            // The reserved page only works while fbdev's layer sits above every position and
            // blends per pixel; otherwise hardware frames would show as opaque black.
            const fb0 = self.ops.getLayer(self.disp_fd, disp.fb0_channel, disp.fb0_layer) orelse return self.fail("fb0 layer read");
            const top = layer_plan.placements[layer_plan.placements.len - 1].zorder;
            if (!fb0.enable or fb0.info.alpha_mode != 0 or fb0.info.zorder <= top) {
                self.fb0_seen = .{ .enable = fb0.enable, .zorder = fb0.info.zorder, .alpha_mode = fb0.info.alpha_mode };
                return self.fail("fb0 layer");
            }
            return true;
        }

        fn allocAll(self: *Self, heap_mask: u32) bool {
            while (self.allocated < buffer_count) : (self.allocated += 1) {
                self.buffers[self.allocated] = self.ops.ionAlloc(self.ion_fd, bufferLen(self.allocated), heap_mask) orelse {
                    self.freeAll();
                    return false;
                };
            }
            return true;
        }

        fn freeAll(self: *Self) void {
            for (self.buffers[0..self.allocated]) |buffer| self.ops.ionFree(self.ion_fd, buffer);
            self.allocated = 0;
        }

        /// Disables every position, puts fb0 back on its first page and page count, and frees everything.
        pub fn close(self: *Self) void {
            self.closeShowing(null);
        }

        /// Closes as `close` does. When fb0 shows the reserved page, `showing` (or black) is first
        /// drawn into page 0 and fb0 pans there, so turning the layers off changes nothing on screen.
        pub fn closeShowing(self: *Self, showing: ?Showing) void {
            var info: fb.FbVarScreenInfo = undefined;
            const have_var = self.fb_fd >= 0 and self.ops.getVar(self.fb_fd, &info);
            if (have_var and self.reserved_yoffset != 0 and info.yoffset == self.reserved_yoffset) {
                if (self.ops.mapFb(self.fb_fd, 0, self.page_bytes)) |page| {
                    if (!self.composeShowing(showing, page)) {
                        @memset(std.mem.bytesAsSlice(u32, page), 0xff000000);
                    }
                    self.ops.unmapFb(page);
                }
                info.yoffset = 0;
                info.activate = fb.FB_ACTIVATE_NOW;
                _ = self.ops.pan(self.fb_fd, &info);
            }
            if (self.disp_fd >= 0) self.disableAll();
            if (have_var and self.grew) {
                info.yres_virtual = self.original_virtual_rows;
                info.activate = fb.FB_ACTIVATE_NOW;
                _ = self.ops.putVar(self.fb_fd, &info);
            }
            self.freeAll();
            if (self.ion_fd >= 0) self.ops.close(self.ion_fd);
            if (self.disp_fd >= 0) self.ops.close(self.disp_fd);
            self.* = .{ .ops = self.ops };
        }

        /// Returns the dma-buf descriptor of one buffer.
        pub fn fd(self: *const Self, kind: BufferKind, slot: Slot) i32 {
            return self.buffers[bufferIndex(kind, slot)].fd;
        }

        /// Returns the CPU mapping of one buffer, trimmed to the bytes a layer reads.
        pub fn bytes(self: *const Self, kind: BufferKind, slot: Slot) []u8 {
            const all = self.buffers[bufferIndex(kind, slot)].bytes;
            return switch (kind) {
                .staging, .overlay, .lcd => all[0..screen_bytes],
                .osd => all[0 .. @as(usize, screen_width) * 4 * osd_rows],
                .badge => all[0 .. @as(usize, badge_width) * 4 * badge_rows],
            };
        }

        fn config(self: *const Self, position: usize, layer: layer_plan.Layer, slot: Slot) ?disp.LayerConfig2 {
            const placement = layer_plan.placements[position];
            return disp.bufferLayer(.{
                .channel = placement.channel,
                .layer_id = placement.layer_id,
                .zorder = placement.zorder,
                .alpha_mode = if (layer.per_pixel_alpha) 0 else 1,
                .alpha_value = 255,
                .fd = self.fd(layer.buffer, slot),
                .format = switch (layer.format) {
                    .argb8888 => .argb8888,
                    .xrgb8888 => .xrgb8888,
                },
                .width = layer.buffer_width,
                .height = layer.buffer_height,
                .crop = rect(layer.crop),
                .screen = rect(layer.screen),
            }) catch null;
        }

        fn composeShowing(self: *const Self, showing: ?Showing, page: []u8) bool {
            const frame = showing orelse return false;
            if (self.allocated != buffer_count) return false;
            return compose.composePlan(page, screen_width, screen_height, frame.plan, .{
                .staging = self.bytes(.staging, frame.slot),
                .osd = self.bytes(.osd, frame.slot),
                .badge = self.bytes(.badge, frame.slot),
                .overlay = self.bytes(.overlay, 0),
                .lcd = self.bytes(.lcd, 0),
            });
        }

        /// Returns the position's last enabled config switched off, or null when it was never enabled.
        fn disabled(self: *const Self, position: usize) ?disp.LayerConfig2 {
            var cfg = self.last_config[position] orelse return null;
            cfg.enable = false;
            return cfg;
        }

        /// Turns fbdev's layer back on when disabling a layer switched it off (gate rule 4).
        fn reviveFb0(self: *Self) void {
            const cfg = self.ops.getLayer(self.disp_fd, disp.fb0_channel, disp.fb0_layer) orelse return;
            if (!cfg.enable) _ = self.ops.unblank(self.fb_fd);
        }

        fn disableAll(self: *Self) void {
            for (self.last_config) |cfg| {
                if (cfg != null) break;
            } else return; // nothing was ever enabled
            _ = self.ops.shadowProtect(self.disp_fd, true);
            for (0..layer_plan.placements.len) |position| {
                if (self.disabled(position)) |cfg| _ = self.ops.setLayer(self.disp_fd, cfg);
            }
            _ = self.ops.shadowProtect(self.disp_fd, false);
            self.reviveFb0();
        }

        /// Applies one layer and checks the kernel's layer table for its buffer address. A layer
        /// left without one is switched off before the engine fetches it (gate rule 5).
        fn guard(self: *Self, cfg: disp.LayerConfig2) bool {
            _ = self.ops.shadowProtect(self.disp_fd, true);
            if (!self.ops.setLayer(self.disp_fd, cfg)) {
                _ = self.ops.shadowProtect(self.disp_fd, false);
                return false;
            }
            var buf: [8192]u8 = undefined;
            var addr = disp.sysLayerAddr(self.ops.readSys(&buf), cfg.channel, cfg.layer_id);
            const pending_listed = addr != null;
            if (addr == null or addr.? != 0) {
                _ = self.ops.shadowProtect(self.disp_fd, false);
                // The table may list only committed layers: look again a frame later.
                if (addr == null) {
                    self.ops.sleepNs(20 * std.time.ns_per_ms);
                    addr = disp.sysLayerAddr(self.ops.readSys(&buf), cfg.channel, cfg.layer_id);
                }
            }
            if (addr == null or addr.? == 0) {
                var off = cfg;
                off.enable = false;
                _ = self.ops.setLayer(self.disp_fd, off);
                if (pending_listed) _ = self.ops.shadowProtect(self.disp_fd, false);
                return false;
            }
            return true;
        }

        fn guardOne(self: *Self, position: layer_plan.Position, kind: BufferKind, slot: Slot, per_pixel: bool, width: u32, height: u32) bool {
            const area: frame_request.Rect = .{ .x = 0, .y = 0, .width = width, .height = height };
            const cfg = self.config(@intFromEnum(position), .{
                .buffer = kind,
                .buffer_width = width,
                .buffer_height = height,
                .crop = area,
                .screen = area,
                .format = if (per_pixel) .argb8888 else .xrgb8888,
                .per_pixel_alpha = per_pixel,
            }, slot) orelse return false;
            if (!self.guard(cfg)) {
                self.guard_failed = switch (position) {
                    .game => "guard game",
                    .effect => "guard effect",
                    .overlay => "guard overlay",
                    .osd => "guard osd",
                    .badge => "guard badge",
                };
                return false;
            }
            self.last_config[@intFromEnum(position)] = cfg;
            return true;
        }

        /// Maps every buffer at every position that can show it through the guard.
        pub fn guardAll(self: *Self) bool {
            for (0..slot_count) |i| {
                const slot: Slot = @intCast(i);
                if (!self.guardOne(.game, .staging, slot, false, screen_width, screen_height)) return false;
            }
            if (!self.guardOne(.effect, .lcd, 0, true, screen_width, screen_height)) return false;
            for (0..slot_count) |i| {
                const slot: Slot = @intCast(i);
                if (!self.guardOne(.effect, .staging, slot, true, screen_width, screen_height)) return false;
            }
            if (!self.guardOne(.overlay, .overlay, 0, true, screen_width, screen_height)) return false;
            for (0..slot_count) |i| {
                const slot: Slot = @intCast(i);
                if (!self.guardOne(.osd, .osd, slot, true, screen_width, osd_rows)) return false;
            }
            for (0..slot_count) |i| {
                const slot: Slot = @intCast(i);
                if (!self.guardOne(.badge, .badge, slot, true, badge_width, badge_rows)) return false;
            }
            return true;
        }

        /// Commits the positions that differ from `previous` (all of them when null) inside one
        /// shadow block, one call each. A per-slot buffer counts as changed when the slot does.
        pub fn commit(self: *Self, previous: ?layer_plan.Plan, previous_slot: Slot, next: layer_plan.Plan, next_slot: Slot) Commit {
            var dirty: [5]bool = @splat(true);
            if (previous) |prev| {
                dirty = layer_plan.changed(prev, next);
                if (previous_slot != next_slot) {
                    for (next.layers, &dirty) |layer, *flag| {
                        if (layer) |l| switch (l.buffer) {
                            .staging, .osd, .badge => flag.* = true,
                            .overlay, .lcd => {},
                        };
                    }
                }
            }
            var result: Commit = .{ .any_set = false, .ok = true };
            if (std.mem.indexOfScalar(bool, &dirty, true) == null) return result;

            if (!self.ops.shadowProtect(self.disp_fd, true)) result.ok = false;
            var disabled_any = false;
            for (dirty, next.layers, 0..) |flag, layer, position| {
                if (!flag) continue;
                const cfg = if (layer) |l| (self.config(position, l, next_slot) orelse {
                    result.ok = false;
                    continue;
                }) else self.disabled(position) orelse continue; // never enabled, so already off
                if (self.ops.setLayer(self.disp_fd, cfg)) {
                    result.any_set = true;
                    if (cfg.enable) self.last_config[position] = cfg;
                } else {
                    result.ok = false;
                }
                if (!cfg.enable) disabled_any = true;
            }
            if (!self.ops.shadowProtect(self.disp_fd, false)) result.ok = false;
            if (disabled_any) self.reviveFb0();
            return result;
        }

        /// Points fb0 at the transparent reserved page, unless it is already there.
        pub fn showReservedPage(self: *Self) bool {
            var info: fb.FbVarScreenInfo = undefined;
            if (!self.ops.getVar(self.fb_fd, &info)) return false;
            if (info.yoffset == self.reserved_yoffset) return true;
            info.yoffset = self.reserved_yoffset;
            info.activate = fb.FB_ACTIVATE_NOW;
            return self.ops.pan(self.fb_fd, &info);
        }
    };
}
