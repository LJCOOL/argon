//! Presents runner frames on the Brick's display-engine layers, beneath fbdev's own top layer.
//! A hardware frame shows through fb0's transparent reserved page; a software frame pans fb0 to
//! an opaque page that covers the layers. Frame slots keep every buffer that may be on screen
//! untouched until a vblank has passed.

const std = @import("std");
const shared_log = @import("log");
const disp = @import("brick_disp");
const frame_request = @import("../frame_request.zig");
const compose = @import("compose.zig");
const de_session = @import("de_session.zig");
const frame_slots = @import("frame_slots.zig");
const layer_plan = @import("layer_plan.zig");
const lcd_mask = @import("../lcd_mask.zig");

const Slot = frame_slots.Slot;
const screen_width = de_session.screen_width;
const screen_height = de_session.screen_height;

/// Describes one frame for the presenter.
pub const FrameRequest = frame_request.FrameRequest;
/// Names a retained composition layer: overlay, osd, or badge.
pub const Layer = enum { overlay, osd, badge };
/// Holds one prepared frame: its slot, target page and layer plan.
pub const Frame = struct { slot: Slot, page: u32, plan: layer_plan.Plan };
/// Reports how a presentation attempt ended.
pub const Status = enum { presented, unavailable, failed };
/// Describes the framebuffer the runner set up.
pub const DisplayLayout = struct {
    /// Gives the open framebuffer descriptor.
    fd: i32,
    /// Counts display pages available for page flipping.
    page_count: u32,
    /// Gives the framebuffer row stride in bytes.
    line_length_bytes: u32,
    /// Gives the visible row count of one page.
    rows: u32,
    /// Gives the total row count across all pages.
    virtual_rows: u32,
    /// Reports whether the framebuffer is memory-mapped.
    mapped: bool,
    /// Reports whether pages are flipped by an asynchronous worker.
    buffered: bool,
};
/// Reports that presented frames reach the screen on layers, not in framebuffer pages.
pub const composes_pages = false;

/// The presenter state over one set of display-engine calls.
pub fn Core(comptime Ops: type) type {
    return struct {
        const Self = @This();

        session: de_session.Session(Ops),
        io: ?std.Io = null,
        /// Guards `slots` and `begun` between the runner and the blit worker.
        mutex: std.Io.Mutex = .init,
        active: bool = false,
        slots: frame_slots.Slots = .{},
        frames: [frame_slots.slot_count]Frame = undefined,
        /// The frame being prepared, whose OSD and badge buffers `layerBytes` hands out.
        begun: ?Slot = null,
        lcd_key: ?lcd_mask.Key = null,
        /// The plan last committed in full, or null when the engine state is unknown. Worker-owned.
        last_plan: ?layer_plan.Plan = null,
        last_slot: Slot = 0,
        /// Content keys for each slot's staging, OSD and badge buffers; zero means unknown.
        /// Slots rotate, so a key lets a reused slot skip recopying pixels it already holds.
        staging_keys: [frame_slots.slot_count]u32 = @splat(0),
        osd_keys: [frame_slots.slot_count]u32 = @splat(0),
        badge_keys: [frame_slots.slot_count]u32 = @splat(0),

        fn lock(self: *Self) void {
            if (self.io) |io| self.mutex.lockUncancelable(io);
        }

        fn unlock(self: *Self) void {
            if (self.io) |io| self.mutex.unlock(io);
        }

        /// Opens the display-engine session for a runner framebuffer, or returns false.
        pub fn start(self: *Self, layout: DisplayLayout) bool {
            if (self.active) return true;
            if (self.io == null or !layout.buffered or !layout.mapped or layout.page_count < 2) return false;
            if (layout.rows != screen_height or layout.line_length_bytes != screen_width * 4) return false;
            if (!self.session.open(.{ .fd = layout.fd, .page_count = layout.page_count, .rows = layout.rows, .line_length_bytes = layout.line_length_bytes })) return false;
            self.slots = .{};
            self.begun = null;
            self.lcd_key = null;
            self.last_plan = null;
            self.forgetContent();
            self.active = true;
            return true;
        }

        /// Leaves the shown frame on an opaque fb0 page, turns every position off and releases the session.
        pub fn stop(self: *Self) void {
            if (!self.active) return;
            self.active = false;
            const showing: ?de_session.Showing = if (self.shownFrame()) |frame| .{ .plan = frame.plan, .slot = frame.slot } else null;
            self.session.closeShowing(showing);
        }

        fn shownFrame(self: *Self) ?*const Frame {
            self.lock();
            defer self.unlock();
            const slot = self.slots.shown() orelse return null;
            return &self.frames[slot];
        }

        fn acquireSlot(self: *Self) ?Slot {
            self.lock();
            defer self.unlock();
            const now = self.session.ops.nowNs();
            if (self.slots.acquire(now)) |slot| return slot;
            const deadline = self.slots.nextFreeAt() orelse return null;
            // Wait once for the earliest cooling slot, with the worker free to finish meanwhile.
            self.unlock();
            if (deadline > now) self.session.ops.sleepNs(@min(deadline - now, frame_slots.cool_ns));
            self.lock();
            return self.slots.acquire(self.session.ops.nowNs());
        }

        /// Builds the LCD mask a core frame needs, unless the mask already holds its geometry.
        fn prepareEffect(self: *Self, request: *const FrameRequest) bool {
            const core = switch (request.content) {
                .core => |core| core,
                else => return true,
            };
            const lcd = switch (core.effect) {
                .none => return true,
                .lcd => |lcd| lcd,
            };
            const v = core.viewport;
            if (lcd.source_columns.len < v.safe_width or lcd.source_rows.len < v.safe_height) return false;
            const key: lcd_mask.Key = .{
                .source_w = core.source_width,
                .source_h = core.source_height,
                .draw_w = v.draw_width,
                .draw_h = v.draw_height,
                .rect = .{ .x = v.x_offset, .y = v.y_offset, .width = v.safe_width, .height = v.safe_height },
            };
            if (self.lcd_key) |cached| if (std.meta.eql(cached, key)) return true;
            var cols: [screen_width]u32 = undefined;
            var rows: [screen_height]u32 = undefined;
            for (cols[0..v.safe_width], lcd.source_columns[0..v.safe_width]) |*c, s| c.* = @min(s, core.source_width - 1);
            for (rows[0..v.safe_height], lcd.source_rows[0..v.safe_height]) |*r, s| r.* = @min(s, core.source_height - 1);
            self.lcd_key = null;
            if (!lcd_mask.build(self.session.bytes(.lcd, 0), screen_width * 4, screen_height, key, cols[0..v.safe_width], rows[0..v.safe_height])) return false;
            self.lcd_key = key;
            return true;
        }

        /// Takes a slot and plans the request, or returns null when the layers cannot show it.
        pub fn beginFrame(self: *Self, request: *const FrameRequest) ?*Frame {
            if (!self.active) return null;
            const slot = self.acquireSlot() orelse return null;
            const plan = layer_plan.plan(request, de_session.limits) orelse return self.decline(slot);
            if (!self.prepareEffect(request)) return self.decline(slot);
            self.lock();
            defer self.unlock();
            self.frames[slot] = .{ .slot = slot, .page = request.page, .plan = plan };
            self.begun = slot;
            return &self.frames[slot];
        }

        fn decline(self: *Self, slot: Slot) ?*Frame {
            self.lock();
            defer self.unlock();
            self.slots.cancel(slot);
            return null;
        }

        /// Returns an unsubmitted frame's slot.
        pub fn cancelFrame(self: *Self, frame: *Frame) void {
            self.lock();
            defer self.unlock();
            self.slots.cancel(frame.slot);
            if (self.begun == frame.slot) self.begun = null;
        }

        /// Hands a prepared frame to the worker.
        pub fn submit(self: *Self, frame: *Frame) void {
            self.lock();
            defer self.unlock();
            self.slots.submit(frame.slot);
            if (self.begun == frame.slot) self.begun = null;
        }

        /// Commits a frame's layers and shows fb0's reserved page; false on any failure.
        pub fn run(self: *Self, frame: *const Frame) bool {
            const result = self.session.commit(self.last_plan, self.last_slot, frame.plan, frame.slot);
            const shown = self.session.showReservedPage();
            const now = self.session.ops.nowNs();
            self.lock();
            defer self.unlock();
            // Any successful call may have put this frame's buffers on screen.
            if (result.any_set) self.slots.committed(frame.slot, now);
            self.last_plan = if (result.ok) frame.plan else null;
            self.last_slot = frame.slot;
            return result.ok and shown;
        }

        /// Finishes the worker's job for a frame.
        pub fn complete(self: *Self, frame: *const Frame) void {
            self.lock();
            defer self.unlock();
            self.slots.complete(frame.slot);
        }

        /// Returns the overlay buffer, or the begun frame's OSD or badge buffer, and forgets its key.
        pub fn layerBytes(self: *Self, layer: Layer) ?[]u8 {
            if (!self.active) return null;
            if (layer == .overlay) return self.session.bytes(.overlay, 0);
            const slot = self.begunSlot() orelse return null;
            self.layerKeys(layer)[slot] = 0;
            return self.session.bytes(if (layer == .osd) .osd else .badge, slot);
        }

        fn begunSlot(self: *Self) ?Slot {
            self.lock();
            defer self.unlock();
            return self.begun;
        }

        fn layerKeys(self: *Self, layer: Layer) *[frame_slots.slot_count]u32 {
            return switch (layer) {
                .osd => &self.osd_keys,
                // The overlay is one shared buffer; its writers never use keys.
                .badge, .overlay => &self.badge_keys,
            };
        }

        /// Reports whether the begun frame's staging holds the content marked with nonzero `key`.
        pub fn stagingHolds(self: *Self, key: u32) bool {
            const slot = self.begunSlot() orelse return false;
            return key != 0 and self.staging_keys[slot] == key;
        }

        /// Records that the begun frame's staging holds the content named by `key`.
        pub fn markStaging(self: *Self, key: u32) void {
            const slot = self.begunSlot() orelse return;
            self.staging_keys[slot] = key;
        }

        /// Reports whether the begun frame's `layer` buffer holds the content marked with nonzero `key`.
        pub fn layerHolds(self: *Self, layer: Layer, key: u32) bool {
            if (layer == .overlay) return false;
            const slot = self.begunSlot() orelse return false;
            return key != 0 and self.layerKeys(layer)[slot] == key;
        }

        /// Records that the begun frame's `layer` buffer holds the content named by `key`.
        pub fn markLayer(self: *Self, layer: Layer, key: u32) void {
            if (layer == .overlay) return;
            const slot = self.begunSlot() orelse return;
            self.layerKeys(layer)[slot] = key;
        }

        fn forgetContent(self: *Self) void {
            self.staging_keys = @splat(0);
            self.osd_keys = @splat(0);
            self.badge_keys = @splat(0);
        }

        /// Returns a frame's staging pixels and forgets its key.
        pub fn stagingPixels(self: *Self, frame: *const Frame) ?[]u32 {
            if (!self.active) return null;
            self.staging_keys[frame.slot] = 0;
            const bytes: []align(4) u8 = @alignCast(self.session.bytes(.staging, frame.slot));
            return std.mem.bytesAsSlice(u32, bytes);
        }

        /// Rebuilds a frame's final pixels into a tight software page.
        pub fn recover(self: *Self, maybe_frame: ?*const Frame, page: []u8) bool {
            const frame = maybe_frame orelse return false;
            if (!self.active) return false;
            return compose.composePlan(page, screen_width, screen_height, frame.plan, .{
                .staging = self.session.bytes(.staging, frame.slot),
                .osd = self.session.bytes(.osd, frame.slot),
                .badge = self.session.bytes(.badge, frame.slot),
                .overlay = self.session.bytes(.overlay, 0),
                .lcd = self.session.bytes(.lcd, 0),
            });
        }

        /// Rebuilds the frame the layers currently show into a tight software page.
        pub fn recoverShown(self: *Self, page: []u8) bool {
            if (!self.active) return false;
            return self.recover(self.shownFrame() orelse return false, page);
        }

        /// Holds the most recently submitted frame's buffers against reuse.
        pub fn pin(self: *Self) void {
            self.lock();
            defer self.unlock();
            self.slots.pin();
        }

        /// Releases the pin.
        pub fn unpin(self: *Self) void {
            self.lock();
            defer self.unlock();
            self.slots.unpin();
        }
    };
}

var state: Core(de_session.RealOps) = .{ .session = .{ .ops = .{} } };

/// Reports whether `ARGON_DE_LAYERS` leaves the display-engine layers on (anything but `0`).
pub fn layersEnabledByEnv() bool {
    const value = std.c.getenv("ARGON_DE_LAYERS") orelse return true;
    return !std.mem.eql(u8, std.mem.span(value), "0");
}

/// Opens display-engine presentation for a framebuffer layout and returns whether it runs.
pub fn init(layout: DisplayLayout) bool {
    if (!layersEnabledByEnv()) {
        shared_log.info("video: display-engine layers disabled by ARGON_DE_LAYERS=0");
        return false;
    }
    var buf: [128]u8 = undefined;
    if (!state.start(layout)) {
        if (state.session.fb0_seen) |fb0| {
            shared_log.info(std.fmt.bufPrint(&buf, "video: fbdev layer enable={} z={d} alpha_mode={d}; need it above z14 with per-pixel alpha", .{ fb0.enable, fb0.zorder, fb0.alpha_mode }) catch "video: fbdev layer not on top");
        }
        const step = if (state.session.failed_step.len != 0) state.session.failed_step else "framebuffer layout";
        shared_log.info(std.fmt.bufPrint(&buf, "video: display-engine layers unavailable (step={s} errno={d})", .{ step, disp.last_errno }) catch "video: display-engine layers unavailable");
        return false;
    }
    shared_log.info(std.fmt.bufPrint(&buf, "video: display-engine layers active (slots={d} heap={s})", .{ frame_slots.slot_count, state.session.heap }) catch "video: display-engine layers active");
    return true;
}

/// Turns every layer off and releases the display-engine session.
pub fn deinit() void {
    state.stop();
}

/// Reports whether the display-engine session is open.
pub fn isInitialized() bool {
    return state.active;
}

/// Reports whether frames can be presented.
pub fn displayReady() bool {
    return state.active;
}

/// Supplies the I/O instance the presenter's lock uses.
pub fn setIo(io: std.Io) void {
    state.io = io;
}

/// Computes OSD layer geometry from screen width and scale without allocating.
pub fn osdLayerDimensions(width: u32, ui_scale: u8) struct { stride_bytes: u32, height: u32, bytes: u32 } {
    const stride_bytes = width * 4;
    const height = @max(@as(u32, 444), @as(u32, ui_scale) * 222);
    return .{ .stride_bytes = stride_bytes, .height = height, .bytes = stride_bytes * height };
}

/// Returns the overlay buffer, or the OSD or badge buffer of the frame being prepared.
pub fn layerBytes(layer: Layer) ?[]u8 {
    return state.layerBytes(layer);
}

/// Returns a layer buffer's row stride.
pub fn layerStrideBytes(layer: Layer) ?u32 {
    if (!state.active) return null;
    return switch (layer) {
        .overlay, .osd => screen_width * 4,
        .badge => de_session.badge_width * 4,
    };
}

/// Returns the staging row stride for `width` pixels.
pub fn stagingStrideBytes(width: u32) ?u32 {
    return layer_plan.stagingStrideBytes(width, screen_width);
}

/// Returns a frame's staging pixels.
pub fn stagingPixels(frame: *Frame) ?[]u32 {
    return state.stagingPixels(frame);
}

/// Copies one full-screen image into a frame's staging.
pub fn stageFullFrame(frame: *Frame, pixels: []const u8) bool {
    const staging = state.stagingPixels(frame) orelse return false;
    const bytes = std.mem.sliceAsBytes(staging);
    if (pixels.len < bytes.len) return false;
    @memcpy(bytes, pixels[0..bytes.len]);
    return true;
}

/// Reports whether the frame being prepared has staging that holds `key`'s content.
pub fn stagingHolds(key: u32) bool {
    return state.stagingHolds(key);
}

/// Records that the frame being prepared has staging holding `key`'s content.
pub fn markStaging(key: u32) void {
    state.markStaging(key);
}

/// Reports whether the frame being prepared has a `layer` buffer holding `key`'s content.
pub fn layerHolds(layer: Layer, key: u32) bool {
    return state.layerHolds(layer, key);
}

/// Records that the frame being prepared has a `layer` buffer holding `key`'s content.
pub fn markLayer(layer: Layer, key: u32) void {
    state.markLayer(layer, key);
}

/// Holds the most recently submitted frame's staging against reuse.
pub fn acquireStaging() void {
    state.pin();
}

/// Releases the staging hold.
pub fn releaseStaging() callconv(.c) void {
    state.unpin();
}

/// Takes a slot and plans the request, or returns null so the runner draws in software.
pub fn beginFrame(request: *const FrameRequest) ?*Frame {
    return state.beginFrame(request);
}

/// Returns an unsubmitted frame's slot.
pub fn cancelFrame(frame: *Frame) void {
    state.cancelFrame(frame);
}

fn runFrame(context: *anyopaque, token: u64) callconv(.c) i32 {
    _ = token;
    const frame: *const Frame = @ptrCast(@alignCast(context));
    if (state.run(frame)) return 0;
    var buf: [80]u8 = undefined;
    shared_log.err(std.fmt.bufPrint(&buf, "video: display-engine commit failed errno={d}", .{disp.last_errno}) catch "video: display-engine commit failed");
    return -1;
}

fn completeFrame(context: *anyopaque) callconv(.c) void {
    const frame: *const Frame = @ptrCast(@alignCast(context));
    state.complete(frame);
}

/// Hands a prepared frame to the worker, which shows it itself without a page flip.
pub fn submission(frame: *Frame) frame_request.Submission {
    state.submit(frame);
    return .{ .run = runFrame, .token = 0, .context = @ptrCast(frame), .complete = completeFrame, .presents = true };
}

/// Shows a prepared frame inline.
pub fn present(frame: *Frame) Status {
    const sub = submission(frame);
    const rc = sub.run(sub.context, sub.token);
    sub.complete(sub.context);
    return if (rc == 0) .presented else .failed;
}

/// Rebuilds a frame's final pixels into a software page.
pub fn recoverFrame(frame: ?*const Frame, page: []u8) bool {
    return state.recover(frame, page);
}

/// Rebuilds the frame the layers currently show, for a runner that needs it after the worker stopped.
pub fn recoverShownFrame(page: []u8) bool {
    return state.recoverShown(page);
}
