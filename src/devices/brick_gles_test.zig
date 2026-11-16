//! Checks that the EGL/GLES symbol table loads whole or not at all.

const std = @import("std");
const gles = @import("brick/gles.zig");

/// Answers every name with a distinct pointer, except `missing`.
const FakeOpener = struct {
    missing: ?[]const u8 = null,
    names: [128][]const u8 = undefined,
    count: usize = 0,

    fn sym(ctx: *anyopaque, lib: gles.Lib, name: [:0]const u8) ?*anyopaque {
        _ = lib;
        const self: *FakeOpener = @ptrCast(@alignCast(ctx));
        if (self.missing) |m| if (std.mem.eql(u8, m, name)) return null;
        return @ptrFromInt(0x1000 + 0x10 * self.indexOf(name));
    }

    fn indexOf(self: *FakeOpener, name: []const u8) usize {
        for (self.names[0..self.count], 0..) |n, i| if (std.mem.eql(u8, n, name)) return i;
        self.names[self.count] = name;
        self.count += 1;
        return self.count - 1;
    }

    fn opener(self: *FakeOpener) gles.Opener {
        return .{ .ctx = self, .sym = sym };
    }
};

test "load fills every field from the opener" {
    var fake: FakeOpener = .{};
    const api = gles.load(fake.opener()) orelse return error.NotLoaded;
    inline for (@typeInfo(gles.Api).@"struct".fields) |f| {
        try std.testing.expect(@intFromPtr(@field(api, f.name)) != 0);
    }
    try std.testing.expectEqual(@as(usize, 0x1000 + 0x10 * fake.indexOf("glDrawArrays")), @intFromPtr(api.glDrawArrays));
}

test "missing symbol leaves the table unloaded" {
    var fake: FakeOpener = .{ .missing = "eglCreateImageKHR" };
    try std.testing.expect(gles.load(fake.opener()) == null);
}
