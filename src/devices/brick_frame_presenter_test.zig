//! Checks the Brick frame presenter and its display-engine session against a recording fake.

const std = @import("std");
const disp = @import("brick_disp");
const fb = @import("fb");
const output_contract = @import("output_contract.zig");
const fr = @import("frame_request.zig");
const presenter = @import("brick/brick_frame_presenter.zig");
const de_session = @import("brick/de_session.zig");
const layer_plan = @import("brick/layer_plan.zig");
const frame_slots = @import("brick/frame_slots.zig");

const Call = union(enum) {
    protect: bool,
    set: struct { channel: u32, layer_id: u32, enable: bool, fd: i32 },
    put_var: u32,
    pan: u32,
    unblank,
};

/// Lines in the shape of the Brick's /sys/class/disp/disp/attr/sys, every position mapped.
const sys_all_mapped =
    "   BUF    enable ch[0] lyr[0] z[4] addr[fbf80000,       0,       0]\n" ++
    "   BUF    enable ch[2] lyr[0] z[8] addr[fbf90000,       0,       0]\n" ++
    "   BUF    enable ch[3] lyr[0] z[12] addr[fba00000,       0,       0]\n" ++
    "   BUF    enable ch[3] lyr[1] z[13] addr[fbb00000,       0,       0]\n" ++
    "   BUF    enable ch[3] lyr[2] z[14] addr[fbc00000,       0,       0]\n";

/// The same table with the game position enabled but given no buffer address.
const sys_game_unmapped =
    "   BUF    enable ch[0] lyr[0] z[4] addr[       0,       0,       0]\n" ++
    sys_all_mapped[std.mem.indexOf(u8, sys_all_mapped, "\n").? + 1 ..];

const Fake = struct {
    allocator: std.mem.Allocator = std.testing.allocator,
    calls: [256]Call = undefined,
    len: usize = 0,
    sys_text: []const u8 = sys_all_mapped,
    fb0_enabled: bool = true,
    fb0_zorder: u8 = 16,
    fb0_alpha_mode: u8 = 0,
    get_var_ok: bool = true,
    /// The first pixel of the last fb0 region unmapped, to see what was drawn there.
    unmapped_first_pixel: ?u32 = null,
    var_info: fb.FbVarScreenInfo = blk: {
        var info = std.mem.zeroes(fb.FbVarScreenInfo);
        info.xres = 1024;
        info.yres = 768;
        info.yres_virtual = 768 * 3;
        break :blk info;
    },
    next_fd: i32 = 100,
    now: u64 = 1_000_000_000,

    fn record(self: *Fake, call: Call) void {
        if (self.len < self.calls.len) self.calls[self.len] = call;
        self.len += 1;
    }

    fn recorded(self: *const Fake) []const Call {
        return self.calls[0..@min(self.len, self.calls.len)];
    }

    fn sets(self: *const Fake, enable: bool) usize {
        var n: usize = 0;
        for (self.recorded()) |call| switch (call) {
            .set => |s| if (s.enable == enable) {
                n += 1;
            },
            else => {},
        };
        return n;
    }

    fn count(self: *const Fake, tag: std.meta.Tag(Call)) usize {
        var n: usize = 0;
        for (self.recorded()) |call| {
            if (call == tag) n += 1;
        }
        return n;
    }

    pub fn openDisp(_: *Fake) ?i32 {
        return 10;
    }
    pub fn openIon(_: *Fake) ?i32 {
        return 11;
    }
    pub fn close(_: *Fake, _: i32) void {}
    pub fn ionAlloc(self: *Fake, _: i32, len: usize, _: u32) ?disp.IonBuffer {
        const bytes = self.allocator.alignedAlloc(u8, .fromByteUnits(4096), len) catch return null;
        self.next_fd += 1;
        return .{ .handle = self.next_fd, .fd = self.next_fd, .bytes = bytes };
    }
    pub fn ionFree(self: *Fake, _: i32, buffer: disp.IonBuffer) void {
        self.allocator.free(buffer.bytes);
    }
    pub fn setLayer(self: *Fake, _: i32, cfg: disp.LayerConfig2) bool {
        self.record(.{ .set = .{ .channel = cfg.channel, .layer_id = cfg.layer_id, .enable = cfg.enable, .fd = cfg.info.fb.fd } });
        return true;
    }
    pub fn shadowProtect(self: *Fake, _: i32, on: bool) bool {
        self.record(.{ .protect = on });
        return true;
    }
    pub fn getLayer(self: *Fake, _: i32, channel: u32, layer_id: u32) ?disp.LayerConfig2 {
        var cfg = std.mem.zeroes(disp.LayerConfig2);
        cfg.channel = channel;
        cfg.layer_id = layer_id;
        const fb0 = channel == disp.fb0_channel and layer_id == disp.fb0_layer;
        cfg.enable = fb0 and self.fb0_enabled;
        if (fb0) {
            cfg.info.zorder = self.fb0_zorder;
            cfg.info.alpha_mode = self.fb0_alpha_mode;
        }
        return cfg;
    }
    pub fn readSys(self: *Fake, buf: []u8) []const u8 {
        const n = @min(buf.len, self.sys_text.len);
        @memcpy(buf[0..n], self.sys_text[0..n]);
        return buf[0..n];
    }
    pub fn getVar(self: *Fake, _: i32, info: *fb.FbVarScreenInfo) bool {
        info.* = self.var_info;
        return self.get_var_ok;
    }
    pub fn putVar(self: *Fake, _: i32, info: *fb.FbVarScreenInfo) bool {
        self.record(.{ .put_var = info.yres_virtual });
        self.var_info.yres_virtual = info.yres_virtual;
        return true;
    }
    pub fn pan(self: *Fake, _: i32, info: *fb.FbVarScreenInfo) bool {
        self.record(.{ .pan = info.yoffset });
        self.var_info.yoffset = info.yoffset;
        return true;
    }
    pub fn unblank(self: *Fake, _: i32) bool {
        self.record(.unblank);
        self.fb0_enabled = true;
        return true;
    }
    pub fn mapFb(self: *Fake, _: i32, _: usize, len: usize) ?[]u8 {
        return self.allocator.alloc(u8, len) catch null;
    }
    pub fn unmapFb(self: *Fake, bytes: []u8) void {
        self.unmapped_first_pixel = std.mem.readInt(u32, bytes[0..4], .little);
        self.allocator.free(bytes);
    }
    pub fn nowNs(self: *Fake) u64 {
        return self.now;
    }
    pub fn sleepNs(self: *Fake, ns: u64) void {
        self.now += ns;
    }
};

const Session = de_session.Session(*Fake);
const display: de_session.Display = .{ .fd = 5, .page_count = 3, .rows = 768, .line_length_bytes = 4096 };

fn openSession(fake: *Fake) !Session {
    var session: Session = .{ .ops = fake };
    if (!session.open(display)) return error.OpenFailed;
    return session;
}

fn position(p: layer_plan.Position) layer_plan.Placement {
    return layer_plan.placements[@intFromEnum(p)];
}

fn cpuRequest() fr.FrameRequest {
    return .{ .content = .{ .core = .{
        .source_width = 256,
        .source_height = 224,
        .source_format = .rgb565,
        .staged = .{ .width = 1024, .height = 768, .stride_bytes = 4096 },
        .staging = .cpu_scaled,
        .viewport = .{ .x_offset = 128, .y_offset = 48, .draw_width = 768, .draw_height = 672, .safe_width = 768, .safe_height = 672 },
        .effect = .none,
    } } };
}

fn planFor(request: fr.FrameRequest) layer_plan.Plan {
    return layer_plan.plan(&request, de_session.limits).?;
}

test "Brick presenter satisfies the frame presenter contract" {
    comptime output_contract.require("FramePresenter", presenter, &output_contract.frame_presenter);
    try std.testing.expect(!presenter.composes_pages);
}

test "init refuses when the display engine is absent" {
    presenter.setIo(std.testing.io);
    try std.testing.expect(!presenter.init(.{ .fd = -1, .page_count = 3, .line_length_bytes = 4096, .rows = 768, .virtual_rows = 2304, .mapped = true, .buffered = true }));
    try std.testing.expect(!presenter.isInitialized());
    try std.testing.expect(!presenter.displayReady());
    try std.testing.expectEqual(@as(?[]u8, null), presenter.layerBytes(.osd));
}

test "ARGON_DE_LAYERS=0 keeps the presenter off" {
    defer _ = unsetenv("ARGON_DE_LAYERS");
    try std.testing.expect(presenter.layersEnabledByEnv());
    _ = setenv("ARGON_DE_LAYERS", "0", 1);
    try std.testing.expect(!presenter.layersEnabledByEnv());
    _ = setenv("ARGON_DE_LAYERS", "1", 1);
    try std.testing.expect(presenter.layersEnabledByEnv());
}

extern "c" fn setenv(name: [*:0]const u8, value: [*:0]const u8, overwrite: c_int) c_int;
extern "c" fn unsetenv(name: [*:0]const u8) c_int;

test "open grows fb0 by one reserved page and leaves every position off" {
    var fake: Fake = .{};
    var session = try openSession(&fake);
    defer session.close();
    try std.testing.expectEqual(@as(u32, 768 * 4), fake.var_info.yres_virtual);
    // 4 staging + lcd + 4 inset staging + overlay + 4 OSD + 4 badge buffers each pass the guard.
    try std.testing.expectEqual(@as(usize, 18), fake.sets(true));
    var last_off: [5]bool = @splat(false);
    for (fake.recorded()) |call| switch (call) {
        .set => |s| for (layer_plan.placements, 0..) |p, i| {
            if (p.channel == s.channel and p.layer_id == s.layer_id) last_off[i] = !s.enable;
        },
        else => {},
    };
    try std.testing.expectEqual([5]bool{ true, true, true, true, true }, last_off);
}

test "open keeps a virtual size that already holds the reserved page" {
    var fake: Fake = .{};
    fake.var_info.yres_virtual = 768 * 21;
    var session = try openSession(&fake);
    try std.testing.expectEqual(@as(usize, 0), fake.count(.put_var));
    session.close();
    try std.testing.expectEqual(@as(usize, 0), fake.count(.put_var));
}

test "init refuses when any position fails the mapping guard" {
    var fake: Fake = .{ .sys_text = sys_game_unmapped };
    var session: Session = .{ .ops = &fake };
    try std.testing.expect(!session.open(display));
    var game_disabled = false;
    for (fake.recorded()) |call| switch (call) {
        .set => |s| if (s.channel == 0 and s.layer_id == 0 and !s.enable) {
            game_disabled = true;
        },
        else => {},
    };
    try std.testing.expect(game_disabled);
    // The failed open restores fb0's page count; the testing allocator checks every buffer was freed.
    try std.testing.expectEqual(@as(u32, 768 * 3), fake.var_info.yres_virtual);
}

test "deinit disables every position and restores the page count" {
    var fake: Fake = .{};
    var session = try openSession(&fake);
    fake.len = 0;
    session.close();
    try std.testing.expectEqual(@as(usize, 5), fake.sets(false));
    try std.testing.expectEqual(@as(usize, 0), fake.sets(true));
    try std.testing.expectEqual(@as(usize, 1), fake.count(.put_var));
    for (fake.recorded()) |call| switch (call) {
        .put_var => |rows| try std.testing.expectEqual(@as(u32, 768 * 3), rows),
        else => {},
    };
}

test "commit sends one call per changed position inside one shadow block" {
    var fake: Fake = .{};
    var session = try openSession(&fake);
    defer session.close();
    var request = cpuRequest();
    request.osd = .{ .x = 100, .y = 600, .width = 824, .height = 156 };
    const p = planFor(request);
    _ = session.commit(null, 0, p, 0);
    fake.len = 0;
    // The same layers from another slot read other buffers, so both per-slot positions change.
    const result = session.commit(p, 0, p, 1);
    try std.testing.expect(result.any_set and result.ok);
    const calls = fake.recorded();
    try std.testing.expectEqual(@as(usize, 4), calls.len);
    try std.testing.expectEqual(Call{ .protect = true }, calls[0]);
    try std.testing.expectEqual(position(.game).channel, calls[1].set.channel);
    try std.testing.expectEqual(session.fd(.staging, 1), calls[1].set.fd);
    try std.testing.expectEqual(position(.osd).layer_id, calls[2].set.layer_id);
    try std.testing.expectEqual(position(.osd).channel, calls[2].set.channel);
    try std.testing.expectEqual(Call{ .protect = false }, calls[3]);
}

test "commit on the same slot sends only the position whose layer moved" {
    var fake: Fake = .{};
    var session = try openSession(&fake);
    defer session.close();
    var request = cpuRequest();
    request.osd = .{ .x = 100, .y = 600, .width = 824, .height = 156 };
    const a = planFor(request);
    request.osd.?.y = 590;
    const b = planFor(request);
    _ = session.commit(null, 2, a, 2);
    fake.len = 0;
    _ = session.commit(a, 2, b, 2);
    try std.testing.expectEqual(@as(usize, 3), fake.len);
    try std.testing.expectEqual(position(.osd).layer_id, fake.calls[1].set.layer_id);
}

test "commit unblanks fb0 after disabling a layer when fb0 reads disabled" {
    var fake: Fake = .{};
    var session = try openSession(&fake);
    defer session.close();
    var request = cpuRequest();
    request.osd = .{ .x = 100, .y = 600, .width = 824, .height = 156 };
    const with_osd = planFor(request);
    request.osd = null;
    const without_osd = planFor(request);
    _ = session.commit(null, 0, with_osd, 0);

    fake.len = 0;
    _ = session.commit(with_osd, 0, without_osd, 0);
    try std.testing.expectEqual(@as(usize, 0), fake.count(.unblank));

    _ = session.commit(without_osd, 0, with_osd, 0);
    fake.len = 0;
    fake.fb0_enabled = false;
    _ = session.commit(with_osd, 0, without_osd, 0);
    try std.testing.expectEqual(@as(usize, 1), fake.count(.unblank));
}

test "showing the reserved page pans fb0 once" {
    var fake: Fake = .{};
    var session = try openSession(&fake);
    defer session.close();
    fake.len = 0;
    try std.testing.expect(session.showReservedPage());
    try std.testing.expect(session.showReservedPage());
    try std.testing.expectEqual(@as(usize, 1), fake.count(.pan));
    try std.testing.expectEqual(@as(u32, 768 * 3), fake.var_info.yoffset);
}

const Core = presenter.Core(*Fake);

fn openCore(fake: *Fake) !Core {
    var core: Core = .{ .session = .{ .ops = fake }, .io = std.testing.io };
    if (!core.start(.{ .fd = 5, .page_count = 3, .line_length_bytes = 4096, .rows = 768, .virtual_rows = 2304, .mapped = true, .buffered = true })) return error.StartFailed;
    return core;
}

test "a submitted frame commits its layers, shows the reserved page and stays on screen" {
    var fake: Fake = .{};
    var core = try openCore(&fake);
    defer core.stop();
    const request = cpuRequest();
    const frame = core.beginFrame(&request) orelse return error.NoFrame;
    core.submit(frame);
    fake.len = 0;
    try std.testing.expect(core.run(frame));
    core.complete(frame);
    try std.testing.expectEqual(@as(usize, 1), fake.sets(true));
    try std.testing.expectEqual(@as(usize, 1), fake.count(.pan));
    try std.testing.expectEqual(@as(?frame_slots.Slot, frame.slot), core.slots.shown());
}

test "the OSD layer bytes belong to the frame being prepared" {
    var fake: Fake = .{};
    var core = try openCore(&fake);
    defer core.stop();
    try std.testing.expectEqual(@as(?[]u8, null), core.layerBytes(.osd));
    const request = cpuRequest();
    const a = core.beginFrame(&request) orelse return error.NoFrame;
    const a_osd = core.layerBytes(.osd).?;
    core.submit(a);
    try std.testing.expectEqual(@as(?[]u8, null), core.layerBytes(.osd));
    const b = core.beginFrame(&request) orelse return error.NoFrame;
    try std.testing.expect(core.layerBytes(.osd).?.ptr != a_osd.ptr);
    core.cancelFrame(b);
    try std.testing.expectEqual(@as(?[]u8, null), core.layerBytes(.osd));
}

test "beginFrame waits for a cooling slot instead of reusing one on screen" {
    var fake: Fake = .{};
    var core = try openCore(&fake);
    defer core.stop();
    const request = cpuRequest();
    // Four frames shown back to back: one is on screen and the rest cool.
    for (0..4) |_| {
        const frame = core.beginFrame(&request) orelse return error.NoFrame;
        core.submit(frame);
        try std.testing.expect(core.run(frame));
        core.complete(frame);
    }
    const before = fake.now;
    const frame = core.beginFrame(&request) orelse return error.NoFrame;
    try std.testing.expect(fake.now >= before + frame_slots.cool_ns);
    try std.testing.expect(core.slots.shown() != frame.slot);
    core.cancelFrame(frame);
}

test "a declined plan cancels its slot" {
    var fake: Fake = .{};
    var core = try openCore(&fake);
    defer core.stop();
    var request = cpuRequest();
    request.osd = .{ .x = 0, .y = 0, .width = 1024, .height = de_session.osd_rows + 1 };
    try std.testing.expectEqual(@as(?*presenter.Frame, null), core.beginFrame(&request));
    var free: usize = 0;
    while (core.slots.acquire(fake.now)) |_| free += 1;
    try std.testing.expectEqual(@as(usize, frame_slots.slot_count), free);
}

test "recovering a frame rebuilds its staged pixels" {
    var fake: Fake = .{};
    var core = try openCore(&fake);
    defer core.stop();
    const request: fr.FrameRequest = .{ .content = .display_image };
    const frame = core.beginFrame(&request) orelse return error.NoFrame;
    const pixels = core.stagingPixels(frame).?;
    @memset(pixels, 0x00123456);
    const page = try std.testing.allocator.alloc(u8, 1024 * 768 * 4);
    defer std.testing.allocator.free(page);
    try std.testing.expect(core.recover(frame, page));
    try std.testing.expectEqual(@as(u32, 0xff123456), std.mem.readInt(u32, page[0..4], .little));
    try std.testing.expect(!core.recover(null, page));
    core.cancelFrame(frame);
}

test "open refuses when fbdev's layer is not on top with per-pixel alpha" {
    inline for (.{ .{ 4, 0 }, .{ 16, 1 } }) |case| {
        var fake: Fake = .{ .fb0_zorder = case[0], .fb0_alpha_mode = case[1] };
        var session: Session = .{ .ops = &fake };
        try std.testing.expect(!session.open(display));
        try std.testing.expectEqualStrings("fb0 layer", session.failed_step);
    }
}

test "a failed open that set no layer sends no layer calls" {
    var fake: Fake = .{ .get_var_ok = false };
    var session: Session = .{ .ops = &fake };
    try std.testing.expect(!session.open(display));
    try std.testing.expectEqual(@as(usize, 0), fake.sets(true) + fake.sets(false));
}

test "disabling a position replays its last enabled buffer" {
    var fake: Fake = .{};
    var session = try openSession(&fake);
    var request = cpuRequest();
    request.osd = .{ .x = 100, .y = 600, .width = 824, .height = 156 };
    const with_osd = planFor(request);
    request.osd = null;
    _ = session.commit(null, 0, with_osd, 0);
    _ = session.commit(with_osd, 0, planFor(request), 0);
    fake.len = 0;
    session.close();
    for (fake.recorded()) |call| switch (call) {
        .set => |s| try std.testing.expect(s.fd > 0),
        else => {},
    };
    try std.testing.expectEqual(@as(usize, 5), fake.sets(false));
}

test "stopping leaves the last frame on an opaque page before the layers go off" {
    var fake: Fake = .{};
    var core = try openCore(&fake);
    const request: fr.FrameRequest = .{ .content = .display_image };
    const frame = core.beginFrame(&request) orelse return error.NoFrame;
    @memset(core.stagingPixels(frame).?, 0x00123456);
    core.submit(frame);
    try std.testing.expect(core.run(frame));
    core.complete(frame);
    fake.len = 0;
    core.stop();
    try std.testing.expectEqual(@as(?u32, 0xff123456), fake.unmapped_first_pixel);
    try std.testing.expectEqual(@as(u32, 0), fake.var_info.yoffset);
    // fb0 shows page 0 before any layer is switched off, so the screen never shows the black backdrop.
    const calls = fake.recorded();
    var pan_at: ?usize = null;
    var first_off: ?usize = null;
    for (calls, 0..) |call, i| switch (call) {
        .pan => if (pan_at == null) {
            pan_at = i;
        },
        .set => |s| if (!s.enable and first_off == null) {
            first_off = i;
        },
        else => {},
    };
    try std.testing.expect(pan_at.? < first_off.?);
}

test "the shown frame can be rebuilt after the worker stops" {
    var fake: Fake = .{};
    var core = try openCore(&fake);
    defer core.stop();
    const page = try std.testing.allocator.alloc(u8, 1024 * 768 * 4);
    defer std.testing.allocator.free(page);
    try std.testing.expect(!core.recoverShown(page));
    const request: fr.FrameRequest = .{ .content = .display_image };
    const frame = core.beginFrame(&request) orelse return error.NoFrame;
    @memset(core.stagingPixels(frame).?, 0x00abcdef);
    core.submit(frame);
    try std.testing.expect(core.run(frame));
    core.complete(frame);
    try std.testing.expect(core.recoverShown(page));
    try std.testing.expectEqual(@as(u32, 0xffabcdef), std.mem.readInt(u32, page[0..4], .little));
}

test "Brick OSD layer holds the 666-row Cheats card at scale 3" {
    const dims = presenter.osdLayerDimensions(de_session.screen_width, 3);
    try std.testing.expectEqual(@as(u32, 666), dims.height);
    try std.testing.expectEqual(dims.height, de_session.osd_rows);
    try std.testing.expectEqual(@as(u32, 444), presenter.osdLayerDimensions(de_session.screen_width, 2).height);
    var request = cpuRequest();
    request.osd = .{ .x = 166, .y = 51, .width = 692, .height = 666 };
    try std.testing.expect(layer_plan.plan(&request, de_session.limits) != null);
}

test "each slot remembers the content it holds, and a write without a mark forgets it" {
    var fake: Fake = .{};
    var core = try openCore(&fake);
    defer core.stop();
    const request = cpuRequest();
    var seen: [frame_slots.slot_count]?frame_slots.Slot = @splat(null);
    // Fill every slot with keyed backdrop and card.
    for (&seen) |*s| {
        const frame = core.beginFrame(&request) orelse return error.NoFrame;
        try std.testing.expect(!core.stagingHolds(7));
        try std.testing.expect(!core.layerHolds(.osd, 9));
        _ = core.stagingPixels(frame);
        core.markStaging(7);
        _ = core.layerBytes(.osd);
        core.markLayer(.osd, 9);
        s.* = frame.slot;
        core.submit(frame);
        try std.testing.expect(core.run(frame));
        core.complete(frame);
    }
    // A reused slot still holds both, so nothing needs copying.
    const frame = core.beginFrame(&request) orelse return error.NoFrame;
    try std.testing.expect(core.stagingHolds(7));
    try std.testing.expect(core.layerHolds(.osd, 9));
    try std.testing.expect(!core.stagingHolds(0));
    // Any write to the slot drops its key until it is marked again.
    _ = core.stagingPixels(frame);
    try std.testing.expect(!core.stagingHolds(7));
    _ = core.layerBytes(.osd);
    try std.testing.expect(!core.layerHolds(.osd, 9));
    core.cancelFrame(frame);
    // With no frame being prepared, nothing is held.
    try std.testing.expect(!core.stagingHolds(7));
}
