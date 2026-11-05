//! Exercises art worker behavior and regression cases.

const subject = @import("art_worker.zig");
const processRequest = subject.TestAccess.processRequest;
const processArtPhase = subject.TestAccess.processArtPhase;
const takeRequest = subject.TestAccess.takeRequest;
const requeue = subject.TestAccess.requeue;
const ArtSlotReq = subject.ArtSlotReq;
const ArtWorker = subject.ArtWorker;
const Request = subject.Request;
const art_mod = subject.TestAccess.art_mod;
const std = @import("std");

const testing = std.testing;

const fixture_png = @embedFile("testdata/art_fixture_quad.png");

const TestRom = struct { file_path: []const u8 };

test "art worker loads adjacent Imgs covers and reuses resolved entries" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const names = [_][]const u8{ "Game.rev.gb", "Corrupt.gb", "Missing.gb", "Dotted.dir/NoExtension" };
    try std.Io.Dir.createDirPath(tmp.dir, testing.io, "Roms/Imgs");
    try std.Io.Dir.createDirPath(tmp.dir, testing.io, "Roms/Dotted.dir/Imgs");
    for ([_][]const u8{ "Roms/Imgs/Game.rev.png", "Roms/Corrupt.png", "Roms/Dotted.dir/Imgs/NoExtension.png" }) |path| {
        try std.Io.Dir.writeFile(tmp.dir, testing.io, .{ .sub_path = path, .data = fixture_png });
    }
    try std.Io.Dir.writeFile(tmp.dir, testing.io, .{ .sub_path = "Roms/Imgs/Corrupt.png", .data = "invalid image" });
    const fixture = try makeRoms(&tmp, &names);
    defer testing.allocator.free(fixture.roms);
    defer testing.allocator.free(fixture.paths);
    defer for (fixture.paths) |path| testing.allocator.free(path);
    var worker = ArtWorker{};
    initWorker(&worker);
    defer worker.stop();
    worker.post(makeWindowRequest(1, fixture.roms));
    processPosted(&worker);
    for ([_]usize{ 0, 1, 3 }) |index| {
        try testing.expect(worker.frontWindow().getSource(index, fixture.paths[index]) != null);
    }
    try testing.expect(worker.frontWindow().isResolved(2, fixture.paths[2]));
    try testing.expect(worker.frontWindow().getSource(2, fixture.paths[2]) == null);
    const source = worker.frontWindow().getSource(0, fixture.paths[0]).?;
    worker.post(makeWindowRequest(2, fixture.roms));
    processPosted(&worker);
    try testing.expectEqual(@as(u32, 4), totalDecodes(&worker));
    try testing.expect(source == worker.frontWindow().getSource(0, fixture.paths[0]).?);

    var cwd_buf: [std.fs.max_path_bytes]u8 = undefined;
    var cwd = try std.Io.Dir.cwd().openDir(testing.io, ".", .{});
    defer cwd.close(testing.io);
    const cwd_len = try cwd.realPath(testing.io, &cwd_buf);
    const relative_path = try std.fs.path.relative(testing.allocator, cwd_buf[0..cwd_len], null, cwd_buf[0..cwd_len], fixture.paths[0]);
    defer testing.allocator.free(relative_path);
    var cache = art_mod.ArtCache.init(testing.allocator);
    defer cache.deinit();
    cache.loadArt(&cache.entries[0], 0, relative_path);
    try testing.expect(cache.getSource(0, relative_path) != null);
}

test "Imgs cover takes priority over a different valid art sidecar" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try std.Io.Dir.createDirPath(tmp.dir, testing.io, "Roms/Imgs");
    try std.Io.Dir.writeFile(tmp.dir, testing.io, .{ .sub_path = "Roms/Game.png", .data = fixture_png });
    const bmp = [_]u8{
        0x42, 0x4d, 58, 0, 0, 0, 0, 0, 0, 0, 54, 0, 0,   0,
        40,   0,    0,  0, 1, 0, 0, 0, 1, 0, 0,  0, 1,   0,
        24,   0,    0,  0, 0, 0, 4, 0, 0, 0, 0,  0, 0,   0,
        0,    0,    0,  0, 0, 0, 0, 0, 0, 0, 0,  0, 255, 0,
        0,    0,
    };
    try std.Io.Dir.writeFile(tmp.dir, testing.io, .{ .sub_path = "Roms/Imgs/Game.png", .data = &bmp });
    try std.Io.Dir.writeFile(tmp.dir, testing.io, .{ .sub_path = "Roms/Imgs/Other.png", .data = &bmp });
    try std.Io.Dir.writeFile(tmp.dir, testing.io, .{ .sub_path = "Roms/Reference.png", .data = fixture_png });
    const names = [_][]const u8{ "Game.gb", "Other.gb", "Reference.gb" };
    const fixture = try makeRoms(&tmp, &names);
    defer testing.allocator.free(fixture.roms);
    defer testing.allocator.free(fixture.paths);
    defer for (fixture.paths) |path| testing.allocator.free(path);
    var worker = ArtWorker{};
    initWorker(&worker);
    defer worker.stop();
    worker.post(makeWindowRequest(1, fixture.roms));
    processPosted(&worker);
    const preferred = worker.frontWindow().getPixels(0, fixture.paths[0]).?;
    const alternative = worker.frontWindow().getPixels(1, fixture.paths[1]).?;
    const reference = worker.frontWindow().getPixels(2, fixture.paths[2]).?;
    try testing.expectEqualSlices(u8, alternative, preferred);
    try testing.expect(!std.mem.eql(u8, reference, preferred));
}

fn writeArtFixture(tmp: *std.testing.TmpDir, names: []const []const u8, missing_art: []const usize) !void {
    try std.Io.Dir.createDirPath(tmp.dir, std.testing.io, "Roms");
    for (names, 0..) |nm, i| {
        const gb_path = try std.fmt.allocPrint(std.testing.allocator, "Roms/{s}", .{nm});
        defer std.testing.allocator.free(gb_path);
        try std.Io.Dir.writeFile(tmp.dir, std.testing.io, .{ .sub_path = gb_path, .data = "x" });

        var has_art = true;
        for (missing_art) |m| {
            if (m == i) has_art = false;
        }
        if (has_art) {
            const png_name = try std.fmt.allocPrint(std.testing.allocator, "Roms/{s}.png", .{nm[0 .. nm.len - 3]});
            defer std.testing.allocator.free(png_name);
            try std.Io.Dir.writeFile(tmp.dir, std.testing.io, .{ .sub_path = png_name, .data = fixture_png });
        }
    }
}

fn makeRoms(tmp: *std.testing.TmpDir, names: []const []const u8) !struct { roms: []TestRom, paths: [][]const u8 } {
    var abs_buf: [std.fs.max_path_bytes]u8 = undefined;
    const n = try tmp.dir.realPath(std.testing.io, &abs_buf);
    const paths = try std.testing.allocator.alloc([]const u8, names.len);
    errdefer std.testing.allocator.free(paths);
    const roms = try std.testing.allocator.alloc(TestRom, names.len);
    errdefer std.testing.allocator.free(roms);
    for (names, 0..) |nm, i| {
        paths[i] = try std.fmt.allocPrint(std.testing.allocator, "{s}/Roms/{s}", .{ abs_buf[0..n], nm });
        roms[i] = .{ .file_path = paths[i] };
    }
    return .{ .roms = roms, .paths = paths };
}

fn makeWindowRequest(selected: usize, roms: []const TestRom) Request {
    return makeWindowRequestRadius(selected, roms, 3);
}

fn makeWindowRequestRadius(selected: usize, roms: []const TestRom, radius: usize) Request {
    var req = Request{
        .art = .{
            .selected = selected,
            .entries = std.mem.zeroes([art_mod.CACHE_SIZE]ArtSlotReq),
        },
    };
    const start: usize = if (selected >= radius) selected - radius else 0;
    const end: usize = @min(selected + radius + 1, roms.len);
    var slot: usize = 0;
    var idx = start;
    while (idx < end and slot < art_mod.CACHE_SIZE) : (idx += 1) {
        const fp = roms[idx].file_path;
        const n = @min(fp.len, 511);
        @memcpy(req.art.entries[slot].path[0..n], fp[0..n]);
        req.art.entries[slot].path[n] = 0;
        req.art.entries[slot].rom_index = idx;
        req.art.entries[slot].valid = true;
        slot += 1;
    }
    return req;
}

fn initWorker(worker: *ArtWorker) void {
    worker.* = ArtWorker{};
    worker.io = std.testing.io;
    worker.win0 = art_mod.ArtCache.init(std.testing.allocator);
    worker.win1 = art_mod.ArtCache.init(std.testing.allocator);
    worker.win_paths = std.mem.zeroes([2][art_mod.CACHE_SIZE][512:0]u8);
    worker.win_path_valid = std.mem.zeroes([2][art_mod.CACHE_SIZE]bool);
    worker.started = true;
}

test "art targets and byte budgets follow largest offered UI scale" {
    const flip = art_mod.targetForScale(2);
    const large = art_mod.targetForScale(3);
    try testing.expectEqual(@as(u32, 360), flip.width);
    try testing.expectEqual(@as(u32, 360), flip.height);
    try testing.expectEqual(@as(u32, 540), large.width);
    try testing.expectEqual(@as(u32, 540), large.height);
    try testing.expectEqual(@as(usize, 518_400), flip.bytes_per_source);
    try testing.expectEqual(@as(usize, 1_166_400), large.bytes_per_source);
    try testing.expectEqual(flip.bytes_per_source * art_mod.CACHE_SIZE, flip.window_budget);
    try testing.expectEqual(large.bytes_per_source * art_mod.CACHE_SIZE, large.window_budget);
}

test "art worker reuses sliding windows at Flip and 1024x768 layout decode targets" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const names = [_][]const u8{ "A.gb", "B.gb", "C.gb", "D.gb", "E.gb", "F.gb", "G.gb", "H.gb" };
    try writeArtFixture(&tmp, &names, &.{});
    const fixture = try makeRoms(&tmp, &names);
    defer std.testing.allocator.free(fixture.roms);
    defer std.testing.allocator.free(fixture.paths);
    defer for (fixture.paths) |p| std.testing.allocator.free(p);

    for ([_]u8{ 2, 3 }) |scale| {
        var worker = ArtWorker{ .max_ui_scale = scale };
        worker.io = std.testing.io;
        worker.win0 = art_mod.ArtCache.initForScale(std.testing.allocator, scale);
        worker.win1 = art_mod.ArtCache.initForScale(std.testing.allocator, scale);
        worker.win_paths = std.mem.zeroes([2][art_mod.CACHE_SIZE][512:0]u8);
        worker.started = true;
        defer worker.stop();
        worker.post(makeWindowRequest(3, fixture.roms));
        processPosted(&worker);
        try testing.expectEqual(@as(u32, 7), totalDecodes(&worker));
        const source = worker.frontWindow().getSource(3, fixture.paths[3]).?;
        try testing.expectEqual(art_mod.targetForScale(scale).width, source.width);
        try testing.expectEqual(art_mod.targetForScale(scale).height, source.height);
        try testing.expectEqual(art_mod.targetForScale(scale).bytes_per_source, source.byte_len);
        worker.post(makeWindowRequest(4, fixture.roms));
        processPosted(&worker);
        try testing.expectEqual(@as(u32, 8), totalDecodes(&worker));
        try testing.expect(source == worker.frontWindow().getSource(3, fixture.paths[3]).?);
    }
}

fn processPosted(worker: *ArtWorker) void {
    const idx = worker.pending.load(.acquire);
    worker.pending.store(-1, .release);
    worker.request = worker.ring[@intCast(idx)];
    processRequest(worker);
}

fn totalDecodes(worker: *const ArtWorker) u32 {
    return worker.win0.decode_count.load(.monotonic) +% worker.win1.decode_count.load(.monotonic);
}

fn waitForFlip(worker: *ArtWorker, timeout_ns: i64) bool {
    const front_before = worker.newest_ready.load(.acquire);
    const deadline = art_mod.monotonicNs() + timeout_ns;
    while (art_mod.monotonicNs() < deadline) {
        if (worker.newest_ready.load(.acquire) != front_before) return true;
        std.Io.sleep(std.testing.io, std.Io.Duration.fromMilliseconds(1), .awake) catch {};
    }
    return false;
}

fn waitForDecodes(worker: *const ArtWorker, expected: u32, timeout_ns: i64) bool {
    const deadline = art_mod.monotonicNs() + timeout_ns;
    while (art_mod.monotonicNs() < deadline) {
        if (totalDecodes(worker) >= expected) return true;
        std.Io.sleep(std.testing.io, std.Io.Duration.fromMilliseconds(1), .awake) catch {};
    }
    return false;
}

fn waitForArtSelection(worker: *ArtWorker, selected: usize, timeout_ns: i64) bool {
    const deadline = art_mod.monotonicNs() + timeout_ns;
    while (art_mod.monotonicNs() < deadline) {
        if (worker.frontArtIdentity().selected == selected) return true;
        std.Io.sleep(std.testing.io, std.Io.Duration.fromMilliseconds(1), .awake) catch {};
    }
    return false;
}

test "art worker: seed fills all available artwork slots and flips" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const names = [_][]const u8{ "A.gb", "B.gb", "C.gb", "D.gb", "E.gb" };
    try writeArtFixture(&tmp, &names, &.{});
    const fixture = try makeRoms(&tmp, &names);
    defer std.testing.allocator.free(fixture.roms);
    defer std.testing.allocator.free(fixture.paths);
    defer for (fixture.paths) |p| std.testing.allocator.free(p);

    var worker = ArtWorker{};
    initWorker(&worker);
    defer worker.stop();

    worker.post(makeWindowRequest(2, fixture.roms));
    processPosted(&worker);
    try testing.expectEqual(@as(u32, 5), totalDecodes(&worker));
    try testing.expectEqual(@as(u8, 1), worker.newest_ready.load(.acquire));
}

test "art worker: seed fills the seven-image artwork window" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const names = [_][]const u8{ "A.gb", "B.gb", "C.gb", "D.gb", "E.gb", "F.gb", "G.gb" };
    try writeArtFixture(&tmp, &names, &.{});
    const fixture = try makeRoms(&tmp, &names);
    defer std.testing.allocator.free(fixture.roms);
    defer std.testing.allocator.free(fixture.paths);
    defer for (fixture.paths) |p| std.testing.allocator.free(p);

    var worker = ArtWorker{};
    initWorker(&worker);
    defer worker.stop();

    worker.post(makeWindowRequest(3, fixture.roms));
    processPosted(&worker);

    try testing.expectEqual(@as(u32, 7), totalDecodes(&worker));
    for (fixture.paths, 0..) |path, index| {
        try testing.expect(worker.frontWindow().getPixels(index, path) != null);
    }
}

test "art worker: selected artwork publishes before neighboring misses" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const names = [_][]const u8{ "A.gb", "B.gb", "C.gb" };
    try writeArtFixture(&tmp, &names, &.{});
    const fixture = try makeRoms(&tmp, &names);
    defer std.testing.allocator.free(fixture.roms);
    defer std.testing.allocator.free(fixture.paths);
    defer for (fixture.paths) |p| std.testing.allocator.free(p);

    var worker = ArtWorker{};
    initWorker(&worker);
    defer worker.stop();

    worker.request = makeWindowRequest(1, fixture.roms);
    worker.pending.store(-1, .release);
    _ = processArtPhase(&worker, .selected);
    try testing.expectEqual(@as(u32, 1), totalDecodes(&worker));
    try testing.expect(worker.frontWindow().getPixels(1, fixture.paths[1]) != null);
    try testing.expect(worker.frontWindow().getPixels(0, fixture.paths[0]) == null);
    try testing.expect(worker.frontWindow().getPixels(2, fixture.paths[2]) == null);
}

test "art worker: neighbor phases preserve selected artwork in order" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const names = [_][]const u8{ "A.gb", "B.gb", "C.gb" };
    try writeArtFixture(&tmp, &names, &.{});
    const fixture = try makeRoms(&tmp, &names);
    defer std.testing.allocator.free(fixture.roms);
    defer std.testing.allocator.free(fixture.paths);
    defer for (fixture.paths) |p| std.testing.allocator.free(p);

    var worker = ArtWorker{};
    initWorker(&worker);
    defer worker.stop();

    worker.request = makeWindowRequest(1, fixture.roms);
    worker.pending.store(-1, .release);
    _ = processArtPhase(&worker, .selected);
    const selected = worker.frontWindow().getPixels(1, fixture.paths[1]) orelse return error.TestUnexpectedResult;
    _ = processArtPhase(&worker, .preceding);
    try testing.expectEqual(@as(u32, 2), totalDecodes(&worker));
    try testing.expect(worker.frontWindow().getPixels(0, fixture.paths[0]) != null);
    try testing.expectEqualSlices(u8, selected, worker.frontWindow().getPixels(1, fixture.paths[1]).?);
    _ = processArtPhase(&worker, .following);
    try testing.expectEqual(@as(u32, 3), totalDecodes(&worker));
    try testing.expect(worker.frontWindow().getPixels(2, fixture.paths[2]) != null);
    try testing.expectEqualSlices(u8, selected, worker.frontWindow().getPixels(1, fixture.paths[1]).?);
}

test "art worker: pending request stops stale neighbor publication" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const names = [_][]const u8{ "A.gb", "B.gb", "C.gb", "D.gb" };
    try writeArtFixture(&tmp, &names, &.{});
    const fixture = try makeRoms(&tmp, &names);
    defer std.testing.allocator.free(fixture.roms);
    defer std.testing.allocator.free(fixture.paths);
    defer for (fixture.paths) |p| std.testing.allocator.free(p);

    var worker = ArtWorker{};
    initWorker(&worker);
    defer worker.stop();

    worker.request = makeWindowRequest(1, fixture.roms);
    worker.pending.store(-1, .release);
    _ = processArtPhase(&worker, .selected);
    const before = worker.newest_ready.load(.acquire);
    worker.request = makeWindowRequest(2, fixture.roms);
    worker.pending.store(0, .release);
    try testing.expect(!processArtPhase(&worker, .preceding));
    try testing.expectEqual(before, worker.newest_ready.load(.acquire));
    try testing.expectEqual(@as(u32, 1), totalDecodes(&worker));
}

test "art worker: single-step slide decodes exactly one new entry" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const names = [_][]const u8{ "A.gb", "B.gb", "C.gb", "D.gb", "E.gb", "F.gb", "G.gb", "H.gb" };
    try writeArtFixture(&tmp, &names, &.{});
    const fixture = try makeRoms(&tmp, &names);
    defer std.testing.allocator.free(fixture.roms);
    defer std.testing.allocator.free(fixture.paths);
    defer for (fixture.paths) |p| std.testing.allocator.free(p);

    var worker = ArtWorker{};
    initWorker(&worker);
    defer worker.stop();

    worker.post(makeWindowRequest(3, fixture.roms));
    processPosted(&worker);
    try testing.expectEqual(@as(u32, 7), totalDecodes(&worker));
    worker.post(makeWindowRequest(4, fixture.roms));
    processPosted(&worker);
    try testing.expectEqual(@as(u32, 8), totalDecodes(&worker));
}

test "art worker: resident slide decodes zero and does not flip" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const names = [_][]const u8{ "A.gb", "B.gb", "C.gb" };
    try writeArtFixture(&tmp, &names, &.{});
    const fixture = try makeRoms(&tmp, &names);
    defer std.testing.allocator.free(fixture.roms);
    defer std.testing.allocator.free(fixture.paths);
    defer for (fixture.paths) |p| std.testing.allocator.free(p);

    var worker = ArtWorker{};
    initWorker(&worker);
    defer worker.stop();

    worker.post(makeWindowRequest(1, fixture.roms));
    processPosted(&worker);
    try testing.expectEqual(@as(u32, 3), totalDecodes(&worker));
    const before = worker.newest_ready.load(.acquire);
    worker.post(makeWindowRequest(0, fixture.roms));
    processPosted(&worker);
    try testing.expectEqual(@as(u32, 3), totalDecodes(&worker));
    try testing.expectEqual(before, worker.newest_ready.load(.acquire));
}

test "art worker: empty ROM list is a no-op" {
    const empty: [0]TestRom = .{};
    var worker = ArtWorker{};
    initWorker(&worker);
    defer worker.stop();

    worker.post(makeWindowRequest(0, &empty));
    processPosted(&worker);
    try testing.expectEqual(@as(u32, 0), totalDecodes(&worker));
    try testing.expectEqual(@as(u8, 0), worker.newest_ready.load(.acquire));
}

test "art worker: single-ROM list loads exactly once" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const names = [_][]const u8{"A.gb"};
    try writeArtFixture(&tmp, &names, &.{});
    const fixture = try makeRoms(&tmp, &names);
    defer std.testing.allocator.free(fixture.roms);
    defer std.testing.allocator.free(fixture.paths);
    defer for (fixture.paths) |p| std.testing.allocator.free(p);

    var worker = ArtWorker{};
    initWorker(&worker);
    defer worker.stop();

    worker.post(makeWindowRequest(0, fixture.roms));
    processPosted(&worker);
    try testing.expectEqual(@as(u32, 1), totalDecodes(&worker));
    worker.post(makeWindowRequest(0, fixture.roms));
    processPosted(&worker);
    try testing.expectEqual(@as(u32, 1), totalDecodes(&worker));
}

test "art worker: all slots load at SEL 240x360 (relocated T6)" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const names = [_][]const u8{ "A.gb", "B.gb", "C.gb", "D.gb", "E.gb" };
    try writeArtFixture(&tmp, &names, &.{});
    const fixture = try makeRoms(&tmp, &names);
    defer std.testing.allocator.free(fixture.roms);
    defer std.testing.allocator.free(fixture.paths);
    defer for (fixture.paths) |p| std.testing.allocator.free(p);

    var worker = ArtWorker{};
    initWorker(&worker);
    defer worker.stop();

    worker.post(makeWindowRequest(2, fixture.roms));
    processPosted(&worker);
    const front = worker.frontWindow();
    const dims_1 = front.getDimensions(1);
    const dims_2 = front.getDimensions(2);
    const dims_3 = front.getDimensions(3);
    try testing.expectEqual(@as(u32, art_mod.CARD_SEL_W), dims_1.w);
    try testing.expectEqual(@as(u32, art_mod.CARD_SEL_H), dims_1.h);
    try testing.expectEqual(@as(u32, art_mod.CARD_SEL_W), dims_2.w);
    try testing.expectEqual(@as(u32, art_mod.CARD_SEL_H), dims_2.h);
    try testing.expectEqual(@as(u32, art_mod.CARD_SEL_W), dims_3.w);
    try testing.expectEqual(@as(u32, art_mod.CARD_SEL_H), dims_3.h);
}

test "art worker: bilinear 180-degree rotation carries quadrant colors (relocated T7)" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const names = [_][]const u8{"A.gb"};
    try writeArtFixture(&tmp, &names, &.{});
    const fixture = try makeRoms(&tmp, &names);
    defer std.testing.allocator.free(fixture.roms);
    defer std.testing.allocator.free(fixture.paths);
    defer for (fixture.paths) |p| std.testing.allocator.free(p);

    var worker = ArtWorker{};
    initWorker(&worker);
    defer worker.stop();

    worker.post(makeWindowRequest(0, fixture.roms));
    processPosted(&worker);
    const pix = worker.frontWindow().getPixels(0, fixture.paths[0]) orelse return error.TestUnexpectedResult;

    const white = [4]u8{ 255, 255, 255, 255 };
    const blue = [4]u8{ 255, 0, 0, 255 };
    const green = [4]u8{ 0, 255, 0, 255 };
    const red = [4]u8{ 0, 0, 255, 255 };

    const fitted_left = 60;
    const fitted_right = art_mod.CARD_SEL_W - fitted_left - 1;
    try testing.expectEqualSlices(u8, &white, pix[fitted_left * 4 ..][0..4]);
    try testing.expectEqualSlices(u8, &blue, pix[fitted_right * 4 ..][0..4]);
    try testing.expectEqualSlices(u8, &green, pix[((art_mod.CARD_SEL_H - 1) * art_mod.CARD_SEL_W + fitted_left) * 4 ..][0..4]);
    try testing.expectEqualSlices(u8, &red, pix[((art_mod.CARD_SEL_H - 1) * art_mod.CARD_SEL_W + fitted_right) * 4 ..][0..4]);
}

test "art worker: jump slide decodes exactly the new window" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const names = [_][]const u8{ "A.gb", "B.gb", "C.gb", "D.gb", "E.gb", "F.gb", "G.gb" };
    try writeArtFixture(&tmp, &names, &.{});
    const fixture = try makeRoms(&tmp, &names);
    defer std.testing.allocator.free(fixture.roms);
    defer std.testing.allocator.free(fixture.paths);
    defer for (fixture.paths) |p| std.testing.allocator.free(p);

    var worker = ArtWorker{};
    initWorker(&worker);
    defer worker.stop();

    worker.post(makeWindowRequest(0, fixture.roms));
    processPosted(&worker);
    try testing.expectEqual(@as(u32, 4), totalDecodes(&worker));
    worker.post(makeWindowRequest(4, fixture.roms));
    processPosted(&worker);
    try testing.expectEqual(@as(u32, 7), totalDecodes(&worker));
}

test "art worker: negative entry stays resident across slides (T5 semantics)" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const names = [_][]const u8{ "A.gb", "B.gb", "C.gb", "D.gb" };
    try writeArtFixture(&tmp, &names, &.{1});
    const fixture = try makeRoms(&tmp, &names);
    defer std.testing.allocator.free(fixture.roms);
    defer std.testing.allocator.free(fixture.paths);
    defer for (fixture.paths) |p| std.testing.allocator.free(p);

    var worker = ArtWorker{};
    initWorker(&worker);
    defer worker.stop();

    worker.post(makeWindowRequest(0, fixture.roms));
    processPosted(&worker);
    try testing.expectEqual(@as(u32, 4), totalDecodes(&worker));
    worker.post(makeWindowRequest(1, fixture.roms));
    processPosted(&worker);
    try testing.expectEqual(@as(u32, 4), totalDecodes(&worker));
    worker.post(makeWindowRequest(2, fixture.roms));
    processPosted(&worker);
    try testing.expectEqual(@as(u32, 4), totalDecodes(&worker));
    worker.post(makeWindowRequest(3, fixture.roms));
    processPosted(&worker);
    try testing.expectEqual(@as(u32, 4), totalDecodes(&worker));
    worker.post(makeWindowRequest(0, fixture.roms));
    processPosted(&worker);
    try testing.expectEqual(@as(u32, 4), totalDecodes(&worker));
}

test "art worker: path dedupe — cross-list requests never serve wrong pixels" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const names = [_][]const u8{ "A.gb", "B.gb", "C.gb", "D.gb", "E.gb", "F.gb", "G.gb", "H.gb", "I.gb", "J.gb" };
    try writeArtFixture(&tmp, &names, &.{});
    const fixture = try makeRoms(&tmp, &names);
    defer std.testing.allocator.free(fixture.roms);
    defer std.testing.allocator.free(fixture.paths);
    defer for (fixture.paths) |p| std.testing.allocator.free(p);

    var worker = ArtWorker{};
    initWorker(&worker);
    defer worker.stop();

    worker.post(makeWindowRequest(1, fixture.roms));
    processPosted(&worker);
    try testing.expectEqual(@as(u32, 5), totalDecodes(&worker));
    worker.post(makeWindowRequest(8, fixture.roms));
    processPosted(&worker);
    try testing.expectEqual(@as(u32, 10), totalDecodes(&worker));

    try testing.expect(worker.frontWindow().getPixels(0, fixture.paths[0]) == null);
    worker.post(makeWindowRequest(1, fixture.roms));
    processPosted(&worker);
    try testing.expectEqual(@as(u32, 15), totalDecodes(&worker));
    try testing.expect(worker.frontWindow().getPixels(0, fixture.paths[0]) != null);
}

test "art worker: publish-on-settle flips exactly once per changed request" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const names = [_][]const u8{ "A.gb", "B.gb", "C.gb" };
    try writeArtFixture(&tmp, &names, &.{});
    const fixture = try makeRoms(&tmp, &names);
    defer std.testing.allocator.free(fixture.roms);
    defer std.testing.allocator.free(fixture.paths);
    defer for (fixture.paths) |p| std.testing.allocator.free(p);

    var worker = ArtWorker{};
    initWorker(&worker);
    defer worker.stop();

    worker.post(makeWindowRequest(1, fixture.roms));
    processPosted(&worker);
    try testing.expectEqual(@as(u8, 1), worker.newest_ready.load(.acquire));
    worker.post(makeWindowRequest(1, fixture.roms));
    processPosted(&worker);
    try testing.expectEqual(@as(u8, 1), worker.newest_ready.load(.acquire));
}

test "art worker: decode_count counts every attempt including negative ones" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const names = [_][]const u8{ "A.gb", "B.gb", "C.gb", "D.gb", "E.gb", "F.gb", "G.gb", "H.gb", "I.gb", "J.gb" };
    try writeArtFixture(&tmp, &names, &.{1});
    const fixture = try makeRoms(&tmp, &names);
    defer std.testing.allocator.free(fixture.roms);
    defer std.testing.allocator.free(fixture.paths);
    defer for (fixture.paths) |p| std.testing.allocator.free(p);

    var worker = ArtWorker{};
    initWorker(&worker);
    defer worker.stop();

    worker.post(makeWindowRequest(0, fixture.roms));
    processPosted(&worker);
    try testing.expectEqual(@as(u32, 4), totalDecodes(&worker));
    worker.post(makeWindowRequest(9, fixture.roms));
    processPosted(&worker);
    try testing.expectEqual(@as(u32, 8), totalDecodes(&worker));
    worker.post(makeWindowRequest(0, fixture.roms));
    processPosted(&worker);
    try testing.expectEqual(@as(u32, 12), totalDecodes(&worker));
}

test "art worker: real-thread post -> decode -> flip -> park -> resume -> stop" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const names = [_][]const u8{ "A.gb", "B.gb", "C.gb", "D.gb", "E.gb" };
    try writeArtFixture(&tmp, &names, &.{});
    const fixture = try makeRoms(&tmp, &names);
    defer std.testing.allocator.free(fixture.roms);
    defer std.testing.allocator.free(fixture.paths);
    defer for (fixture.paths) |p| std.testing.allocator.free(p);

    var worker = ArtWorker{};
    defer worker.stop();
    try testing.expect(worker.start(std.testing.allocator, std.testing.io));

    worker.post(makeWindowRequest(2, fixture.roms));
    try testing.expect(waitForFlip(&worker, 2 * std.time.ns_per_s));
    try testing.expect(waitForDecodes(&worker, 5, 2 * std.time.ns_per_s));
    try testing.expectEqual(@as(u32, 5), totalDecodes(&worker));

    worker.park();
    try testing.expect(worker.thread == null);
    worker.post(makeWindowRequest(3, fixture.roms));
    try testing.expect(!waitForFlip(&worker, 250 * std.time.ns_per_ms));

    try testing.expect(worker.@"resume"());
    try testing.expectEqual(@as(u8, 1), worker.newest_ready.load(.acquire));
    var resumed = makeWindowRequest(3, fixture.roms);
    resumed.art.identity.selected = 3;
    worker.post(resumed);
    try testing.expect(waitForArtSelection(&worker, 3, 2 * std.time.ns_per_s));
    try testing.expectEqual(@as(u32, 5), totalDecodes(&worker));
}

test "art worker: frame lease keeps prior cache readable during publication" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const names = [_][]const u8{ "A.gb", "B.gb", "C.gb", "D.gb", "E.gb" };
    try writeArtFixture(&tmp, &names, &.{});
    const fixture = try makeRoms(&tmp, &names);
    defer std.testing.allocator.free(fixture.roms);
    defer std.testing.allocator.free(fixture.paths);
    defer for (fixture.paths) |p| std.testing.allocator.free(p);

    var worker = ArtWorker{};
    defer worker.stop();
    initWorker(&worker);
    worker.request = makeWindowRequest(2, fixture.roms);
    processRequest(&worker);

    const RequestThread = struct {
        worker: *ArtWorker,
        request: Request,

        fn run(ctx: *@This()) void {
            ctx.worker.request = ctx.request;
            processRequest(ctx.worker);
        }
    };
    var request_thread: ?std.Thread = null;
    defer {
        if (request_thread) |thread| thread.join();
    }

    const before = worker.newest_ready.load(.acquire);
    {
        const snapshot = worker.beginArtFrame();
        defer worker.endArtFrame();
        try testing.expect(snapshot.cache.getPixels(1, fixture.paths[1]) != null);

        var request_context = RequestThread{ .worker = &worker, .request = makeWindowRequest(4, fixture.roms) };
        request_thread = try std.Thread.spawn(.{}, RequestThread.run, .{&request_context});
        try testing.expect(waitForDecodes(&worker, 4, 2 * std.time.ns_per_s));
        std.Io.sleep(std.testing.io, std.Io.Duration.fromMilliseconds(10), .awake) catch {};

        try testing.expectEqual(before, worker.newest_ready.load(.acquire));
        try testing.expect(snapshot.cache.getPixels(1, fixture.paths[1]) != null);
    }
    if (request_thread) |thread| {
        thread.join();
        request_thread = null;
    }
    try testing.expect(worker.frontWindow().getPixels(4, fixture.paths[4]) != null);
}

test "art worker: park twice and resume do not double-spawn" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const names = [_][]const u8{ "A.gb", "B.gb", "C.gb", "D.gb", "E.gb" };
    try writeArtFixture(&tmp, &names, &.{});
    const fixture = try makeRoms(&tmp, &names);
    defer std.testing.allocator.free(fixture.roms);
    defer std.testing.allocator.free(fixture.paths);
    defer for (fixture.paths) |p| std.testing.allocator.free(p);

    var worker = ArtWorker{};
    defer worker.stop();
    try testing.expect(worker.start(std.testing.allocator, std.testing.io));

    worker.park();
    worker.park();
    try testing.expect(worker.thread == null);

    try testing.expect(worker.@"resume"());
    try testing.expect(worker.@"resume"());
    worker.post(makeWindowRequest(2, fixture.roms));
    try testing.expect(waitForDecodes(&worker, 5, 2 * std.time.ns_per_s));
    worker.park();

    try testing.expectEqual(@as(u32, 5), totalDecodes(&worker));
}

test "art worker: cache-hit publication advances identity without replacing pixels" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const names = [_][]const u8{ "A.gb", "B.gb", "C.gb" };
    try writeArtFixture(&tmp, &names, &.{});
    const fixture = try makeRoms(&tmp, &names);
    defer std.testing.allocator.free(fixture.roms);
    defer std.testing.allocator.free(fixture.paths);
    defer for (fixture.paths) |p| std.testing.allocator.free(p);

    var worker = ArtWorker{};
    initWorker(&worker);
    defer worker.stop();

    var first = makeWindowRequest(1, fixture.roms);
    first.art.identity = .{ .request_id = 10, .caller_id = 20, .selected = 1, .neighborhood_id = 30 };
    worker.post(first);
    processPosted(&worker);
    const old_identity = worker.frontArtIdentity();

    var repeat = makeWindowRequest(1, fixture.roms);
    repeat.art.identity = .{ .request_id = 11, .caller_id = 20, .selected = 1, .neighborhood_id = 30 };
    worker.post(repeat);
    processPosted(&worker);
    try testing.expect(!old_identity.eql(worker.frontArtIdentity()));
    try testing.expectEqual(@as(u64, 11), worker.frontArtIdentity().request_id);
    try testing.expect(worker.frontWindow().getPixels(1, fixture.paths[1]) != null);
}

test "art worker: resident final slide publishes its selection identity" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const names = [_][]const u8{ "A.gb", "B.gb", "C.gb" };
    try writeArtFixture(&tmp, &names, &.{});
    const fixture = try makeRoms(&tmp, &names);
    defer std.testing.allocator.free(fixture.roms);
    defer std.testing.allocator.free(fixture.paths);
    defer for (fixture.paths) |p| std.testing.allocator.free(p);

    var worker = ArtWorker{};
    initWorker(&worker);
    defer worker.stop();

    var first = makeWindowRequest(1, fixture.roms);
    first.art.identity = .{ .request_id = 20, .caller_id = 30, .selected = 1, .neighborhood_id = 40 };
    worker.post(first);
    processPosted(&worker);
    const decode_count = totalDecodes(&worker);

    var final = makeWindowRequest(2, fixture.roms);
    final.art.identity = .{ .request_id = 21, .caller_id = 30, .selected = 2, .neighborhood_id = 41 };
    worker.post(final);
    processPosted(&worker);

    try testing.expectEqual(decode_count, totalDecodes(&worker));
    try testing.expectEqual(@as(usize, 2), worker.frontArtIdentity().selected);
    try testing.expectEqual(@as(u64, 41), worker.frontArtIdentity().neighborhood_id);
    try testing.expect(worker.frontWindow().getPixels(2, fixture.paths[2]) != null);
}

test "art worker: disabled loading defers cache misses until re-enabled" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const names = [_][]const u8{ "A.gb", "B.gb", "C.gb", "D.gb", "E.gb", "F.gb" };
    try writeArtFixture(&tmp, &names, &.{});
    const fixture = try makeRoms(&tmp, &names);
    defer std.testing.allocator.free(fixture.roms);
    defer std.testing.allocator.free(fixture.paths);
    defer for (fixture.paths) |p| std.testing.allocator.free(p);

    var worker = ArtWorker{};
    initWorker(&worker);
    defer worker.stop();

    worker.post(makeWindowRequest(1, fixture.roms));
    processPosted(&worker);
    const decode_count = totalDecodes(&worker);

    worker.post(makeWindowRequest(2, fixture.roms));
    worker.setArtLoadingEnabled(false);
    processPosted(&worker);
    try testing.expectEqual(decode_count, totalDecodes(&worker));
    try testing.expect(worker.frontWindow().getPixels(5, fixture.paths[5]) == null);

    worker.setArtLoadingEnabled(true);
    worker.post(makeWindowRequest(2, fixture.roms));
    processPosted(&worker);
    try testing.expectEqual(decode_count + 1, totalDecodes(&worker));
    try testing.expect(worker.frontWindow().getPixels(5, fixture.paths[5]) != null);
}

test "art worker: rapid request decodes selected cover but defers neighbors" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const names = [_][]const u8{ "A.gb", "B.gb", "C.gb", "D.gb", "E.gb", "F.gb" };
    try writeArtFixture(&tmp, &names, &.{});
    const fixture = try makeRoms(&tmp, &names);
    defer std.testing.allocator.free(fixture.roms);
    defer std.testing.allocator.free(fixture.paths);
    defer for (fixture.paths) |p| std.testing.allocator.free(p);

    var worker = ArtWorker{};
    initWorker(&worker);
    defer worker.stop();
    worker.setArtLoadingEnabled(false);

    var request = makeWindowRequest(2, fixture.roms);
    request.art.selected_only = true;
    worker.post(request);
    processPosted(&worker);

    try testing.expect(worker.frontWindow().getPixels(2, fixture.paths[2]) != null);
    try testing.expect(worker.frontWindow().getPixels(1, fixture.paths[1]) == null);
    try testing.expectEqual(@as(u32, 1), totalDecodes(&worker));
}

test "art worker: disabled loading publishes cache-only identity updates" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const names = [_][]const u8{ "A.gb", "B.gb", "C.gb" };
    try writeArtFixture(&tmp, &names, &.{});
    const fixture = try makeRoms(&tmp, &names);
    defer std.testing.allocator.free(fixture.roms);
    defer std.testing.allocator.free(fixture.paths);
    defer for (fixture.paths) |p| std.testing.allocator.free(p);

    var worker = ArtWorker{};
    initWorker(&worker);
    defer worker.stop();

    var first = makeWindowRequest(1, fixture.roms);
    first.art.identity = .{ .request_id = 1, .caller_id = 2, .selected = 1, .neighborhood_id = 3 };
    worker.post(first);
    processPosted(&worker);
    const decodes = totalDecodes(&worker);

    worker.setArtLoadingEnabled(false);
    var repeat = makeWindowRequest(1, fixture.roms);
    repeat.art.identity = .{ .request_id = 4, .caller_id = 2, .selected = 1, .neighborhood_id = 3 };
    worker.post(repeat);
    processPosted(&worker);

    try testing.expectEqual(decodes, totalDecodes(&worker));
    try testing.expectEqual(@as(u64, 4), worker.frontArtIdentity().request_id);
}

test "art worker records missing artwork without creating a cover source" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const names = [_][]const u8{"Missing.gb"};
    try writeArtFixture(&tmp, &names, &.{0});
    const fixture = try makeRoms(&tmp, &names);
    defer std.testing.allocator.free(fixture.roms);
    defer std.testing.allocator.free(fixture.paths);
    defer for (fixture.paths) |path| std.testing.allocator.free(path);

    var worker = ArtWorker{};
    initWorker(&worker);
    defer worker.stop();

    worker.post(makeWindowRequest(1, fixture.roms));
    processPosted(&worker);

    const entry = worker.frontWindow().entries[0];
    try testing.expectEqual(art_mod.ArtStatus.missing, entry.status);
    try testing.expect(entry.source == null);
}

test "decoded covers never use display memory" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const names = [_][]const u8{"Game.gb"};
    try writeArtFixture(&tmp, &names, &.{});
    const fixture = try makeRoms(&tmp, &names);
    defer std.testing.allocator.free(fixture.roms);
    defer std.testing.allocator.free(fixture.paths);
    defer for (fixture.paths) |path| std.testing.allocator.free(path);

    var worker = ArtWorker{};
    initWorker(&worker);
    defer worker.stop();

    worker.post(makeWindowRequest(1, fixture.roms));
    processPosted(&worker);

    const source = worker.frontWindow().getSource(0, fixture.paths[0]).?;
    try testing.expect(source.physicalAddress() == null);
}

test "art worker: preloads twelve covers either side and reuses a sliding window" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var names: [27][]const u8 = undefined;
    var name_buffers: [27][16]u8 = undefined;
    for (&names, &name_buffers, 0..) |*name, *buffer, index| {
        name.* = try std.fmt.bufPrint(buffer, "cover-{d}.gb", .{index});
    }
    try writeArtFixture(&tmp, &names, &.{0});
    const fixture = try makeRoms(&tmp, &names);
    defer std.testing.allocator.free(fixture.roms);
    defer std.testing.allocator.free(fixture.paths);
    defer for (fixture.paths) |path| std.testing.allocator.free(path);
    var worker = ArtWorker{};
    initWorker(&worker);
    defer worker.stop();

    worker.post(makeWindowRequestRadius(12, fixture.roms, 12));
    processPosted(&worker);
    try testing.expectEqual(@as(u32, 25), totalDecodes(&worker));
    try testing.expect(worker.frontWindow().isResolved(0, fixture.paths[0]));
    for (1..25) |index| {
        try testing.expect(worker.frontWindow().getPixels(index, fixture.paths[index]) != null);
    }
    const retained = worker.frontWindow().getSource(20, fixture.paths[20]).?;
    worker.post(makeWindowRequestRadius(13, fixture.roms, 12));
    processPosted(&worker);
    try testing.expectEqual(@as(u32, 26), totalDecodes(&worker));
    try testing.expect(retained == worker.frontWindow().getSource(20, fixture.paths[20]).?);
}

test "art worker: visible neighbors publish before distant prefetch" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const names = [_][]const u8{ "A.gb", "B.gb", "C.gb", "D.gb", "E.gb", "F.gb", "G.gb", "H.gb", "I.gb", "J.gb", "K.gb", "L.gb", "M.gb" };
    try writeArtFixture(&tmp, &names, &.{});
    const fixture = try makeRoms(&tmp, &names);
    defer std.testing.allocator.free(fixture.roms);
    defer std.testing.allocator.free(fixture.paths);
    defer for (fixture.paths) |path| std.testing.allocator.free(path);
    var worker = ArtWorker{};
    initWorker(&worker);
    defer worker.stop();
    worker.request = makeWindowRequestRadius(6, fixture.roms, 12);
    try testing.expect(processArtPhase(&worker, .selected));
    try testing.expect(processArtPhase(&worker, .preceding));
    try testing.expectEqual(@as(u32, 4), totalDecodes(&worker));
    try testing.expect(worker.frontWindow().getPixels(3, fixture.paths[3]) != null);
    try testing.expect(worker.frontWindow().getPixels(2, fixture.paths[2]) == null);
    try testing.expect(processArtPhase(&worker, .following));
    try testing.expectEqual(@as(u32, 7), totalDecodes(&worker));
    try testing.expect(worker.frontWindow().getPixels(9, fixture.paths[9]) != null);
    try testing.expect(worker.frontWindow().getPixels(10, fixture.paths[10]) == null);
}

test "art worker: reordered lists reuse sources and missing artwork at their new indices" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const names = [_][]const u8{ "A.gb", "B.gb", "C.gb" };
    try writeArtFixture(&tmp, &names, &.{0});
    const fixture = try makeRoms(&tmp, &names);
    defer std.testing.allocator.free(fixture.roms);
    defer std.testing.allocator.free(fixture.paths);
    defer for (fixture.paths) |path| std.testing.allocator.free(path);
    var worker = ArtWorker{};
    initWorker(&worker);
    defer worker.stop();
    worker.post(makeWindowRequest(1, fixture.roms));
    processPosted(&worker);
    const source = worker.frontWindow().getSource(2, fixture.paths[2]).?;
    const reordered = [_]TestRom{ fixture.roms[2], fixture.roms[1], fixture.roms[0] };
    var request = makeWindowRequest(1, &reordered);
    request.art.identity.request_id = 2;
    worker.post(request);
    processPosted(&worker);
    try testing.expectEqual(@as(u32, 3), totalDecodes(&worker));
    const reused = worker.frontWindow().getSource(0, fixture.paths[2]) orelse return error.TestUnexpectedResult;
    try testing.expect(source == reused);
    try testing.expect(worker.frontWindow().isResolved(2, fixture.paths[0]));
}

test "art worker: wrapped posts hand the worker only the newest intact request" {
    var worker = ArtWorker{};
    initWorker(&worker);
    defer worker.stop();
    const roms = [_]TestRom{.{ .file_path = "A.gb" }};
    for (0..5) |n| worker.post(makeWindowRequest(n, &roms));
    try testing.expectEqual(@as(?usize, 1), takeRequest(&worker));
    try testing.expectEqual(@as(usize, 4), worker.request.art.selected);
    try testing.expectEqual(@as(?usize, null), takeRequest(&worker));
}

test "art worker: parking abandons a decode batch and keeps the request queued" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const names = [_][]const u8{ "A.gb", "B.gb", "C.gb", "D.gb" };
    try writeArtFixture(&tmp, &names, &.{});
    const fixture = try makeRoms(&tmp, &names);
    defer std.testing.allocator.free(fixture.roms);
    defer std.testing.allocator.free(fixture.paths);
    defer for (fixture.paths) |p| std.testing.allocator.free(p);

    var worker = ArtWorker{};
    initWorker(&worker);
    defer worker.stop();
    worker.request = makeWindowRequest(1, fixture.roms);
    worker.parking.store(true, .release);
    try testing.expect(!processArtPhase(&worker, .selected));
    try testing.expect(worker.interrupted_by_park);
    try testing.expectEqual(@as(u32, 0), totalDecodes(&worker));
}

test "art worker: park during a real-thread burst returns and resume reprocesses" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const names = [_][]const u8{ "A.gb", "B.gb", "C.gb", "D.gb" };
    try writeArtFixture(&tmp, &names, &.{});
    const fixture = try makeRoms(&tmp, &names);
    defer std.testing.allocator.free(fixture.roms);
    defer std.testing.allocator.free(fixture.paths);
    defer for (fixture.paths) |p| std.testing.allocator.free(p);

    var worker = ArtWorker{};
    initWorker(&worker);
    defer worker.stop();
    try testing.expect(worker.start(std.testing.allocator, std.testing.io));
    worker.post(makeWindowRequest(1, fixture.roms));
    worker.park();
    try testing.expect(worker.@"resume"());
    try testing.expect(waitForDecodes(&worker, 3, 2_000_000_000));
    worker.park();
}

test "art worker: park-interrupted request is re-queued for resume" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const names = [_][]const u8{ "A.gb", "B.gb", "C.gb", "D.gb" };
    try writeArtFixture(&tmp, &names, &.{});
    const fixture = try makeRoms(&tmp, &names);
    defer std.testing.allocator.free(fixture.roms);
    defer std.testing.allocator.free(fixture.paths);
    defer for (fixture.paths) |p| std.testing.allocator.free(p);

    var worker = ArtWorker{};
    initWorker(&worker);
    defer worker.stop();
    worker.post(makeWindowRequest(1, fixture.roms));
    const idx = takeRequest(&worker).?;
    try testing.expectEqual(@as(i32, -1), worker.pending.load(.acquire));
    worker.parking.store(true, .release);
    try testing.expect(!processArtPhase(&worker, .selected));
    try testing.expect(worker.interrupted_by_park);
    requeue(&worker, idx);
    try testing.expectEqual(@as(i32, @intCast(idx)), worker.pending.load(.acquire));
}

test "art worker: re-queue does not overwrite a newer post" {
    var worker = ArtWorker{};
    initWorker(&worker);
    defer worker.stop();
    const roms = [_]TestRom{.{ .file_path = "A.gb" }};
    worker.post(makeWindowRequest(1, &roms));
    const idx = takeRequest(&worker).?;
    worker.post(makeWindowRequest(2, &roms));
    const newer = worker.pending.load(.acquire);
    try testing.expect(newer >= 0 and newer != @as(i32, @intCast(idx)));
    requeue(&worker, idx);
    try testing.expectEqual(newer, worker.pending.load(.acquire));
}

var hook_decodes: u32 = 0;
var hook_roms: []const TestRom = &.{};

fn interruptOnSecondDecode(worker: *ArtWorker) void {
    hook_decodes += 1;
    if (hook_decodes != 2) return;
    worker.ring[0] = makeWindowRequest(2, hook_roms);
    worker.pending.store(0, .release);
}

fn parkOnFirstDecode(worker: *ArtWorker) void {
    worker.parking.store(true, .release);
}

test "art worker: each neighbor decode publishes immediately" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const names = [_][]const u8{ "A.gb", "B.gb", "C.gb" };
    try writeArtFixture(&tmp, &names, &.{});
    const fixture = try makeRoms(&tmp, &names);
    defer std.testing.allocator.free(fixture.roms);
    defer std.testing.allocator.free(fixture.paths);
    defer for (fixture.paths) |p| std.testing.allocator.free(p);

    var worker = ArtWorker{};
    initWorker(&worker);
    defer worker.stop();
    worker.post(makeWindowRequest(1, fixture.roms));
    processPosted(&worker);
    try testing.expectEqual(@as(u32, 3), totalDecodes(&worker));
    try testing.expectEqual(@as(u32, 3), worker.publish_count.load(.acquire));
}

test "art worker: decode finished before an interrupting post is kept" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const names = [_][]const u8{ "A.gb", "B.gb", "C.gb", "D.gb" };
    try writeArtFixture(&tmp, &names, &.{});
    const fixture = try makeRoms(&tmp, &names);
    defer std.testing.allocator.free(fixture.roms);
    defer std.testing.allocator.free(fixture.paths);
    defer for (fixture.paths) |p| std.testing.allocator.free(p);

    var worker = ArtWorker{};
    initWorker(&worker);
    defer worker.stop();
    hook_decodes = 0;
    hook_roms = fixture.roms;
    worker.test_after_decode = interruptOnSecondDecode;
    worker.post(makeWindowRequest(1, fixture.roms));
    processPosted(&worker);
    try testing.expectEqual(@as(u32, 2), totalDecodes(&worker));
    const selected = worker.frontWindow().getSource(1, fixture.paths[1]) orelse return error.TestUnexpectedResult;
    try testing.expect(worker.frontWindow().getSource(0, fixture.paths[0]) != null);

    worker.test_after_decode = null;
    processPosted(&worker);
    try testing.expectEqual(@as(u32, 4), totalDecodes(&worker));
    try testing.expect(selected == worker.frontWindow().getSource(1, fixture.paths[1]).?);
}

test "art worker: missing art does not publish per item" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const names = [_][]const u8{ "A.gb", "B.gb", "C.gb", "D.gb", "E.gb" };
    try writeArtFixture(&tmp, &names, &.{ 0, 1, 2, 3, 4 });
    const fixture = try makeRoms(&tmp, &names);
    defer std.testing.allocator.free(fixture.roms);
    defer std.testing.allocator.free(fixture.paths);
    defer for (fixture.paths) |p| std.testing.allocator.free(p);

    var worker = ArtWorker{};
    initWorker(&worker);
    defer worker.stop();
    worker.post(makeWindowRequest(2, fixture.roms));
    processPosted(&worker);
    try testing.expect(worker.publish_count.load(.acquire) <= 3);
    for (fixture.paths, 0..) |path, index| {
        try testing.expect(worker.frontWindow().isResolved(index, path));
    }
}

test "art worker: park after a decode keeps published cover and requeues" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const names = [_][]const u8{ "A.gb", "B.gb", "C.gb" };
    try writeArtFixture(&tmp, &names, &.{});
    const fixture = try makeRoms(&tmp, &names);
    defer std.testing.allocator.free(fixture.roms);
    defer std.testing.allocator.free(fixture.paths);
    defer for (fixture.paths) |p| std.testing.allocator.free(p);

    var worker = ArtWorker{};
    initWorker(&worker);
    defer worker.stop();
    worker.test_after_decode = parkOnFirstDecode;
    worker.request = makeWindowRequest(1, fixture.roms);
    processRequest(&worker);
    try testing.expect(worker.interrupted_by_park);
    try testing.expect(worker.frontWindow().getSource(1, fixture.paths[1]) != null);
    try testing.expectEqual(@as(u32, 1), worker.publish_count.load(.acquire));
}
