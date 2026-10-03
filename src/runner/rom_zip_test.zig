//! Exercises cartridge archive loading with ordinary ZIP writer fixtures.
const std = @import("std");
const subject = @import("rom_zip.zig");
const extensions: []const []const u8 = &.{ ".gb", ".gbc", ".zip" };

fn writeFixture(tmp: *std.testing.TmpDir, bytes: []const u8) ![:0]u8 {
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "Outer.zip", .data = bytes });
    return tmp.dir.realPathFileAlloc(std.testing.io, "Outer.zip", std.testing.allocator);
}

test "stored and deflated archives select nested ROM and ignore sidecars" {
    for ([_][]const u8{
        @embedFile("testing/zip/stored.zip"),
        @embedFile("testing/zip/deflated.zip"),
        @embedFile("testing/zip/descriptor.zip"),
        @embedFile("testing/zip/metadata.zip"),
    }) |bytes| {
        var tmp = std.testing.tmpDir(.{});
        defer tmp.cleanup();
        const path = try writeFixture(&tmp, bytes);
        defer std.testing.allocator.free(path);
        var content = try subject.load(std.testing.allocator, std.testing.io, path, extensions, false);
        defer content.deinit();
        try std.testing.expectEqualStrings("cartridge payload", content.data.?);
        try std.testing.expectEqualStrings("Outer.GB", std.fs.path.basename(content.path));
    }
}

test "fullpath ROM remains available until cleanup and uses archive stem" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try writeFixture(&tmp, @embedFile("testing/zip/deflated.zip"));
    defer std.testing.allocator.free(path);
    var content = try subject.load(std.testing.allocator, std.testing.io, path, extensions, true);
    var content_live = true;
    defer if (content_live) content.deinit();
    const extracted_path = try std.testing.allocator.dupe(u8, content.path);
    defer std.testing.allocator.free(extracted_path);
    try std.testing.expect(content.data == null);
    try std.testing.expectEqualStrings("Outer.GB", std.fs.path.basename(extracted_path));
    const file = try std.Io.Dir.openFileAbsolute(std.testing.io, extracted_path, .{});
    var buf: [32]u8 = undefined;
    var reader = file.reader(std.testing.io, &buf);
    var actual: [17]u8 = undefined;
    try reader.interface.readSliceAll(&actual);
    file.close(std.testing.io);
    try std.testing.expectEqualStrings("cartridge payload", &actual);
    content.deinit();
    content_live = false;
    try std.testing.expectError(error.FileNotFound, std.Io.Dir.openFileAbsolute(std.testing.io, extracted_path, .{}));
}

test "archives reject ambiguity wrong systems unsafe paths corruption and excessive size" {
    const cases = .{
        .{ @embedFile("testing/zip/multiple.zip"), error.MultipleRoms },
        .{ @embedFile("testing/zip/wrong-system.zip"), error.NoMatchingRom },
        .{ @embedFile("testing/zip/unsafe.zip"), error.UnsafePath },
        .{ @embedFile("testing/zip/empty.zip"), error.InvalidRomSize },
        .{ @embedFile("testing/zip/bad-crc.zip"), error.CrcMismatch },
        .{ @embedFile("testing/zip/oversized.zip"), error.InvalidRomSize },
        .{ @embedFile("testing/zip/truncated.zip"), error.ZipNoEndRecord },
        .{ @embedFile("testing/zip/unsupported.zip"), error.UnsupportedCompression },
        .{ @embedFile("testing/zip/encrypted.zip"), error.ZipEncryptionUnsupported },
        .{ @embedFile("testing/zip/mismatched-header.zip"), error.InvalidArchive },
        .{ @embedFile("testing/zip/extra-output.zip"), error.SizeMismatch },
    };
    inline for (cases) |case| {
        var tmp = std.testing.tmpDir(.{});
        defer tmp.cleanup();
        const path = try writeFixture(&tmp, case[0]);
        defer std.testing.allocator.free(path);
        for ([_]bool{ false, true }) |fullpath| {
            try std.testing.expectError(case[1], subject.load(std.testing.allocator, std.testing.io, path, extensions, fullpath));
        }
    }
}

test "DSperate retains native ZIP handling" {
    try std.testing.expect(subject.useNativeZip("dsperate", "nds|zip"));
    try std.testing.expect(!subject.useNativeZip("gambatte", "gb|gbc|zip"));
    try std.testing.expect(!subject.useNativeZip("dsperate", "nds"));
}

test "ZIP loading works without the modern file length syscall" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try writeFixture(&tmp, @embedFile("testing/zip/stored.zip"));
    defer std.testing.allocator.free(path);
    var vtable = std.testing.io.vtable.*;
    vtable.fileLength = std.Io.failingFileLength;
    vtable.fileStat = std.Io.failingFileStat;
    const io = std.Io{ .userdata = std.testing.io.userdata, .vtable = &vtable };
    var content = try subject.load(std.testing.allocator, io, path, extensions, false);
    defer content.deinit();
    try std.testing.expectEqualStrings("cartridge payload", content.data.?);
}
