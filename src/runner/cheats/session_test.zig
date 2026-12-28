//! Exercises the cheat session against a recording fake core.
const std = @import("std");
const builtin = @import("builtin");
const libretro = @import("libretro");
const subject = @import("session.zig");
const cheat_set = @import("cheat_set.zig");

const Call = struct { kind: enum { reset, set }, idx: c_uint = 0, enable: bool = false, code: [16]u8 = undefined, len: usize = 0 };
var calls: [32]Call = undefined;
var n_calls: usize = 0;

fn fakeReset() callconv(.c) void {
    calls[n_calls] = .{ .kind = .reset };
    n_calls += 1;
}

fn fakeSet(idx: c_uint, enable: bool, code: [*c]const u8) callconv(.c) void {
    var c: Call = .{ .kind = .set, .idx = idx, .enable = enable };
    const s = std.mem.span(code);
    @memcpy(c.code[0..s.len], s);
    c.len = s.len;
    calls[n_calls] = c;
    n_calls += 1;
}

fn fns() libretro.CoreFns {
    n_calls = 0;
    return .{ .retro_cheat_reset = fakeReset, .retro_cheat_set = fakeSet };
}

fn expectSet(i: usize, idx: c_uint, code: []const u8) !void {
    try std.testing.expectEqual(.set, calls[i].kind);
    try std.testing.expectEqual(idx, calls[i].idx);
    try std.testing.expect(calls[i].enable);
    try std.testing.expectEqualStrings(code, calls[i].code[0..calls[i].len]);
}

const cht_text = "cheats = 2\ncheat0_desc = \"A\"\ncheat0_code = \"11\"\ncheat1_desc = \"B\"\ncheat1_code = \"22\"\n";

/// Temp card: `<root>/g.gb` ROM path, optional Cheats/g.cht, and `<root>/slot` dir.
const Fixture = struct {
    tmp: std.testing.TmpDir,
    root: [std.fs.max_path_bytes]u8 = undefined,
    root_len: usize = 0,
    rom: [std.fs.max_path_bytes]u8 = undefined,
    rom_len: usize = 0,
    slot: [std.fs.max_path_bytes]u8 = undefined,
    slot_len: usize = 0,

    fn make(with_cht: bool) !*Fixture {
        const f = try std.testing.allocator.create(Fixture);
        f.* = .{ .tmp = std.testing.tmpDir(.{}) };
        f.root_len = try f.tmp.dir.realPath(std.testing.io, &f.root);
        const r = f.root[0..f.root_len];
        const rom = try std.fmt.bufPrint(&f.rom, "{s}/g.gb", .{r});
        f.rom_len = rom.len;
        const slot = try std.fmt.bufPrintZ(&f.slot, "{s}/slot", .{r});
        f.slot_len = slot.len;
        try f.tmp.dir.createDirPath(std.testing.io, "slot");
        if (with_cht) {
            try f.tmp.dir.createDirPath(std.testing.io, "Cheats");
            try f.tmp.dir.writeFile(std.testing.io, .{ .sub_path = "Cheats/g.cht", .data = cht_text });
        }
        return f;
    }

    fn destroy(f: *Fixture) void {
        f.tmp.cleanup();
        std.testing.allocator.destroy(f);
    }

    fn romPath(f: *Fixture) []const u8 {
        return f.rom[0..f.rom_len];
    }

    fn slotZ(f: *Fixture) [:0]const u8 {
        return f.slot[0..f.slot_len :0];
    }

    fn enabled(f: *Fixture) ?[]u8 {
        var b: [std.fs.max_path_bytes]u8 = undefined;
        const p = cheat_set.enabledPath(&b, f.slotZ()) orelse return null;
        return cheat_set.readFile(std.testing.allocator, p);
    }

    fn put(f: *Fixture, path: [:0]const u8, bytes: []const u8) !void {
        _ = f;
        try std.testing.expect(cheat_set.writeFile(path, bytes));
    }
};

const linux = builtin.os.tag == .linux;

test "unavailable without symbols" {
    const f = try Fixture.make(true);
    defer f.destroy();
    const none = libretro.CoreFns{};
    var s = subject.Session.init(std.testing.allocator, std.testing.io, &none, "gambatte", f.romPath(), f.slotZ());
    defer s.deinit();
    try std.testing.expect(!s.available());
    try std.testing.expectEqual(@as(usize, 0), s.count());
    s.toggle(0);
    s.allOff();
    s.applyStartup();
    s.reapply();
    try std.testing.expect(s.sidecarBytes(std.testing.allocator) == null);
}

test "unavailable for dsperate" {
    const f = try Fixture.make(true);
    defer f.destroy();
    const c = fns();
    var s = subject.Session.init(std.testing.allocator, std.testing.io, &c, "dsperate", f.romPath(), f.slotZ());
    defer s.deinit();
    try std.testing.expect(!s.available());
    s.toggle(0);
    try std.testing.expectEqual(@as(usize, 0), n_calls);
}

test "unavailable without cht" {
    const f = try Fixture.make(false);
    defer f.destroy();
    const c = fns();
    var s = subject.Session.init(std.testing.allocator, std.testing.io, &c, "gambatte", f.romPath(), f.slotZ());
    defer s.deinit();
    try std.testing.expect(!s.available());
    try std.testing.expect(s.sidecarBytes(std.testing.allocator) == null);
}

test "toggle applies reset then each enabled code with gap-free indices" {
    const f = try Fixture.make(true);
    defer f.destroy();
    const c = fns();
    var s = subject.Session.init(std.testing.allocator, std.testing.io, &c, "gambatte", f.romPath(), f.slotZ());
    defer s.deinit();
    try std.testing.expect(s.available());
    try std.testing.expectEqual(@as(usize, 2), s.count());
    try std.testing.expectEqualStrings("B", s.desc(1));
    s.toggle(1);
    try std.testing.expect(s.isOn(1));
    try std.testing.expect(!s.isOn(0));
    try std.testing.expectEqual(@as(usize, 2), n_calls);
    try std.testing.expectEqual(.reset, calls[0].kind);
    // Only B is on: it goes in core slot 0 so no core sees an empty slot.
    try expectSet(1, 0, "22");
    const sc = s.sidecarBytes(std.testing.allocator).?;
    defer std.testing.allocator.free(sc);
    try std.testing.expectEqualStrings("B\n", sc);
    if (linux) {
        const got = f.enabled().?;
        defer std.testing.allocator.free(got);
        try std.testing.expectEqualStrings("B\n", got);
    }
}

test "allOff resets core and removes enabled file" {
    const f = try Fixture.make(true);
    defer f.destroy();
    const c = fns();
    var s = subject.Session.init(std.testing.allocator, std.testing.io, &c, "gambatte", f.romPath(), f.slotZ());
    defer s.deinit();
    s.toggle(0);
    s.toggle(1);
    n_calls = 0;
    s.allOff();
    try std.testing.expectEqual(@as(usize, 1), n_calls);
    try std.testing.expectEqual(.reset, calls[0].kind);
    try std.testing.expect(!s.isOn(0) and !s.isOn(1));
    if (linux) try std.testing.expect(f.enabled() == null);
}

test "startup applies stored set" {
    if (!linux) return error.SkipZigTest;
    const f = try Fixture.make(true);
    defer f.destroy();
    var b: [std.fs.max_path_bytes]u8 = undefined;
    try f.put(cheat_set.enabledPath(&b, f.slotZ()).?, "A\nB\n");
    const c = fns();
    var s = subject.Session.init(std.testing.allocator, std.testing.io, &c, "gambatte", f.romPath(), f.slotZ());
    defer s.deinit();
    s.applyStartup();
    try std.testing.expectEqual(@as(usize, 3), n_calls);
    try std.testing.expectEqual(.reset, calls[0].kind);
    try expectSet(1, 0, "11");
    try expectSet(2, 1, "22");
}

test "adopt from missing sidecar turns all off and persists" {
    if (!linux) return error.SkipZigTest;
    const f = try Fixture.make(true);
    defer f.destroy();
    const c = fns();
    var s = subject.Session.init(std.testing.allocator, std.testing.io, &c, "gambatte", f.romPath(), f.slotZ());
    defer s.deinit();
    s.toggle(0);
    n_calls = 0;
    var pb: [std.fs.max_path_bytes]u8 = undefined;
    const state = try std.fmt.bufPrintZ(&pb, "{s}/slot/none.state", .{f.root[0..f.root_len]});
    s.adoptFromSidecar(state);
    try std.testing.expect(!s.isOn(0));
    try std.testing.expectEqual(@as(usize, 1), n_calls);
    try std.testing.expectEqual(.reset, calls[0].kind);
    try std.testing.expect(f.enabled() == null);
}

test "adopt from sidecar replaces current set" {
    if (!linux) return error.SkipZigTest;
    const f = try Fixture.make(true);
    defer f.destroy();
    const c = fns();
    var s = subject.Session.init(std.testing.allocator, std.testing.io, &c, "gambatte", f.romPath(), f.slotZ());
    defer s.deinit();
    s.toggle(0);
    var pb: [std.fs.max_path_bytes]u8 = undefined;
    const state = try std.fmt.bufPrintZ(&pb, "{s}/slot/s1.state", .{f.root[0..f.root_len]});
    var sb: [std.fs.max_path_bytes]u8 = undefined;
    try f.put(cheat_set.sidecarPath(&sb, state).?, "B\n");
    n_calls = 0;
    s.adoptFromSidecar(state);
    try std.testing.expect(!s.isOn(0));
    try std.testing.expect(s.isOn(1));
    try std.testing.expectEqual(@as(usize, 2), n_calls);
    try expectSet(1, 0, "22");
    const got = f.enabled().?;
    defer std.testing.allocator.free(got);
    try std.testing.expectEqualStrings("B\n", got);
}

test "adopt bytes replaces the set and null turns all off" {
    if (!linux) return error.SkipZigTest;
    const f = try Fixture.make(true);
    defer f.destroy();
    const c = fns();
    var s = subject.Session.init(std.testing.allocator, std.testing.io, &c, "gambatte", f.romPath(), f.slotZ());
    defer s.deinit();
    s.toggle(0);
    s.adoptBytes("B\n");
    try std.testing.expect(!s.isOn(0));
    try std.testing.expect(s.isOn(1));
    const got = f.enabled().?;
    defer std.testing.allocator.free(got);
    try std.testing.expectEqualStrings("B\n", got);
    s.adoptBytes(null);
    try std.testing.expect(!s.isOn(1));
    try std.testing.expect(f.enabled() == null);
}
