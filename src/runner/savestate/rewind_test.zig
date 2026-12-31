//! Exercises rewind capture, the background writer and shutdown ordering.

const subject = @import("rewind.zig");
const rewind_store = @import("rewind_store.zig");
const libretro = @import("libretro");
const std = @import("std");

const testing = std.testing;
const alloc = testing.allocator;
const s = std.time.ns_per_s;
const t0: u64 = 500 * s;

/// A store that records calls and can hold a write open.
const FakeStore = struct {
    var gate_closed: std.atomic.Value(bool) = .init(false);
    var write_ok = true;
    var calls: [32]u8 = undefined;
    var call_count: usize = 0;
    var written: [8]u8 = undefined;
    var written_id: u64 = 0;
    var had_frame = false;
    var sidecar_len: ?usize = null;
    var saved_ms: ?u64 = null;
    var stored_ms: ?u64 = null;
    var listing: rewind_store.Listing = .{};

    fn reset() void {
        gate_closed.store(false, .release);
        write_ok = true;
        call_count = 0;
        written = @splat(0);
        written_id = 0;
        had_frame = false;
        sidecar_len = null;
        saved_ms = null;
        stored_ms = null;
        listing = .{};
    }
    fn rec(call: u8) void {
        calls[call_count] = call;
        call_count += 1;
    }
    fn log() []const u8 {
        return calls[0..call_count];
    }

    pub fn newest(_: [:0]const u8) rewind_store.Listing {
        return listing;
    }
    pub fn loadPlayMs(_: [:0]const u8) ?u64 {
        return stored_ms;
    }
    pub fn savePlayMs(_: [:0]const u8, ms: u64) bool {
        rec('t');
        saved_ms = ms;
        return true;
    }
    pub fn prune(_: std.mem.Allocator, _: [:0]const u8) void {
        rec('p');
    }
    pub fn write(_: std.mem.Allocator, _: [:0]const u8, id: u64, state: []const u8, frame: ?[]const u8, sidecar: ?[]const u8) bool {
        while (gate_closed.load(.acquire)) std.Thread.yield() catch {};
        @memcpy(written[0..state.len], state);
        written_id = id;
        had_frame = frame != null;
        sidecar_len = if (sidecar) |bytes| bytes.len else null;
        rec('w');
        return write_ok;
    }
};

const Core = struct {
    var fill: u8 = 'A';
    var size: usize = 8;
    var ok = true;
    var serialized: usize = 0;

    fn reset() void {
        fill = 'A';
        size = 8;
        ok = true;
        serialized = 0;
    }
    fn sizeFn() usize {
        return size;
    }
    fn serialize(data: [*]u8, len: usize) bool {
        serialized += 1;
        @memset(data[0..len], fill);
        return ok;
    }
    const fns = libretro.CoreFns{ .retro_serialize_size = sizeFn, .retro_serialize = serialize };
};

const Recorder = subject.RecorderWith(FakeStore);

fn start() Recorder {
    FakeStore.reset();
    Core.reset();
    return Recorder.init(alloc, &Core.fns, "/slot");
}

test "a due state is pruned for, written with its play time, and saved play time follows" {
    var rec = start();
    defer rec.deinit();
    try testing.expect(!rec.tick(t0));
    try testing.expect(rec.tick(t0 + 30 * s));
    const pixels = [_]u8{ 1, 2, 3, 4 };
    rec.capture(.{ .width = 2, .height = 1, .format = .rgb565, .pixels = &pixels }, try alloc.dupe(u8, "A\n"));
    rec.finish();
    // Pruning first leaves three states on the card if the write then fails.
    try testing.expectEqualStrings("pwt", FakeStore.log());
    try testing.expectEqual(@as(u64, 30_000), FakeStore.written_id);
    try testing.expectEqualStrings("AAAAAAAA", &FakeStore.written);
    try testing.expect(FakeStore.had_frame);
    try testing.expectEqual(@as(?usize, 2), FakeStore.sidecar_len);
    try testing.expectEqual(@as(?u64, 30_000), FakeStore.saved_ms);
}

test "a state due during a write is skipped and leaves that write's bytes alone" {
    var rec = start();
    defer rec.deinit();
    _ = rec.tick(t0);
    _ = rec.tick(t0 + 30 * s);
    FakeStore.gate_closed.store(true, .release);
    rec.capture(null, null);
    try testing.expect(rec.tick(t0 + 60 * s));
    Core.fill = 'B';
    rec.capture(null, try alloc.dupe(u8, "A\n"));
    FakeStore.gate_closed.store(false, .release);
    rec.finish();
    try testing.expectEqual(@as(usize, 1), Core.serialized);
    try testing.expectEqualStrings("pwt", FakeStore.log());
    try testing.expectEqualStrings("AAAAAAAA", &FakeStore.written);
    try testing.expectEqual(@as(u64, 30_000), FakeStore.written_id);
}

test "finish waits for the write in progress" {
    var rec = start();
    defer rec.deinit();
    _ = rec.tick(t0);
    _ = rec.tick(t0 + 30 * s);
    FakeStore.gate_closed.store(true, .release);
    rec.capture(null, null);
    const Opener = struct {
        fn run() void {
            for (0..1000) |_| std.Thread.yield() catch {};
            FakeStore.gate_closed.store(false, .release);
        }
    };
    const opener = try std.Thread.spawn(.{}, Opener.run, .{});
    defer opener.join();
    rec.finish();
    try testing.expectEqualStrings("pwt", FakeStore.log());
}

test "the next state is still taken after a failed write" {
    var rec = start();
    defer rec.deinit();
    FakeStore.write_ok = false;
    _ = rec.tick(t0);
    _ = rec.tick(t0 + 30 * s);
    rec.capture(null, null);
    rec.finish();
    FakeStore.write_ok = true;
    Core.fill = 'B';
    try testing.expect(rec.tick(t0 + 60 * s));
    rec.capture(null, null);
    rec.finish();
    try testing.expectEqualStrings("pwtpwt", FakeStore.log());
    try testing.expectEqual(@as(u64, 60_000), FakeStore.written_id);
    try testing.expectEqualStrings("BBBBBBBB", &FakeStore.written);
}

test "a core that cannot serialize gets no rewind states" {
    var rec = start();
    defer rec.deinit();
    Core.size = 0;
    _ = rec.tick(t0);
    _ = rec.tick(t0 + 30 * s);
    rec.capture(null, try alloc.dupe(u8, "A\n"));
    Core.size = 8;
    Core.ok = false;
    rec.capture(null, try alloc.dupe(u8, "A\n"));
    rec.finish();
    try testing.expectEqual(@as(usize, 1), Core.serialized);
    try testing.expectEqualStrings("t", FakeStore.log());
}

test "a state that grows between captures is written whole" {
    var rec = start();
    defer rec.deinit();
    Core.size = 4;
    _ = rec.tick(t0);
    _ = rec.tick(t0 + 30 * s);
    Core.size = 8;
    rec.capture(null, null);
    rec.finish();
    try testing.expectEqualStrings("AAAAAAAA", &FakeStore.written);
}

test "play time continues from the card and pausing and restarting reach the clock" {
    FakeStore.reset();
    Core.reset();
    FakeStore.stored_ms = 10;
    FakeStore.listing = .{ .ids = .{ 30_000, 60_000, 90_000 }, .len = 3 };
    var rec = Recorder.init(alloc, &Core.fns, "/slot");
    defer rec.deinit();
    try testing.expectEqual(@as(u64, 90_000), rec.playMs());
    _ = rec.tick(t0);
    _ = rec.tick(t0 + 20 * s);
    rec.pause();
    _ = rec.tick(t0 + 100 * s);
    try testing.expectEqual(@as(u64, 110_000), rec.playMs());
    rec.restartInterval();
    try testing.expect(!rec.tick(t0 + 129 * s));
    try testing.expect(rec.tick(t0 + 130 * s));
}
