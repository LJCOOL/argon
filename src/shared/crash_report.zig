//! Writes where a crash happened to stderr: the mapping holding the faulting
//! address, program counter and link register, and the code words at the
//! program counter. The default handler's trace cannot name JIT or core code.

const std = @import("std");
const builtin = @import("builtin");

/// Describes one line of /proc/self/maps.
pub const Mapping = struct {
    /// Gives the first mapped address.
    start: usize,
    /// Gives the first address past the mapping.
    end: usize,
    /// Gives the permission field, such as "r-xp".
    perms: []const u8,
    /// Gives the file offset of `start`.
    offset: usize,
    /// Gives the mapped file or pseudo-name; empty for anonymous memory.
    path: []const u8,
};

/// Describes a run of words to dump around an address.
pub const Window = struct {
    /// Gives the address of the first word.
    first: usize,
    /// Counts the words.
    count: usize,
};

const window_words = 4;

/// Returns the complete maps line whose range holds `addr`.
pub fn findMapping(maps: []const u8, addr: usize) ?Mapping {
    var lines = std.mem.splitScalar(u8, maps, '\n');
    while (lines.next()) |line| {
        const m = parseLine(line) orelse continue;
        if (addr >= m.start and addr < m.end) return m;
    }
    return null;
}

fn parseLine(line: []const u8) ?Mapping {
    var fields = std.mem.tokenizeScalar(u8, line, ' ');
    const range = fields.next() orelse return null;
    const perms = fields.next() orelse return null;
    const offset = fields.next() orelse return null;
    _ = fields.next() orelse return null; // device
    _ = fields.next() orelse return null; // inode
    const dash = std.mem.indexOfScalar(u8, range, '-') orelse return null;
    return .{
        .start = std.fmt.parseInt(usize, range[0..dash], 16) catch return null,
        .end = std.fmt.parseInt(usize, range[dash + 1 ..], 16) catch return null,
        .perms = perms,
        .offset = std.fmt.parseInt(usize, offset, 16) catch return null,
        .path = std.mem.trim(u8, fields.rest(), " "),
    };
}

/// Writes one line naming the mapping and file offset that hold `addr`.
pub fn writeLocation(w: *std.Io.Writer, label: []const u8, addr: usize, maps: []const u8) std.Io.Writer.Error!void {
    const m = findMapping(maps, addr) orelse {
        return w.print("crash: {s}=0x{x} not mapped\n", .{ label, addr });
    };
    const path = if (m.path.len == 0) "[anon]" else m.path;
    try w.print("crash: {s}=0x{x} in {x}-{x} {s} {s}+0x{x}\n", .{
        label, addr, m.start, m.end, m.perms, path, addr - m.start + m.offset,
    });
}

/// Returns up to four words either side of `addr`, clipped to a readable mapping.
pub fn wordWindow(m: Mapping, addr: usize) ?Window {
    if (m.perms.len == 0 or m.perms[0] != 'r') return null;
    const at = addr & ~@as(usize, 3);
    const first = @max(m.start, at -| window_words * 4);
    const last = @min(m.end - 4, at + window_words * 4);
    if (last < first) return null;
    return .{ .first = first, .count = (last - first) / 4 + 1 };
}

/// Writes the words starting at `first`, bracketing the one that holds `addr`.
pub fn writeWords(w: *std.Io.Writer, first: usize, words: []const u32, addr: usize) std.Io.Writer.Error!void {
    try w.print("crash: code@0x{x}:", .{first});
    for (words, 0..) |word, i| {
        const word_addr = first + i * 4;
        if (addr >= word_addr and addr < word_addr + 4) {
            try w.print(" [{x:0>8}]", .{word});
        } else {
            try w.print(" {x:0>8}", .{word});
        }
    }
    try w.writeByte('\n');
}

var maps_buf: [128 * 1024]u8 = undefined;
var out_buf: [2048]u8 = undefined;
var entered = false;

/// Writes the crash report for a fault at `addr` with CPU context `ctx`; runs once.
pub fn report(addr: ?usize, ctx: ?std.debug.CpuContextPtr) void {
    if (builtin.os.tag != .linux) return;
    if (entered) return;
    entered = true;

    const linux = std.os.linux;
    const maps = readMaps();
    const regs = registers(ctx);
    var w: std.Io.Writer = .fixed(&out_buf);
    if (addr) |a| {
        if (regs.pc == null or regs.pc.? != a) writeLocation(&w, "addr", a, maps) catch {};
    }
    if (regs.pc) |pc| writeLocation(&w, "pc", pc, maps) catch {};
    if (regs.lr) |lr| writeLocation(&w, "lr", lr, maps) catch {};
    if (regs.pc orelse addr) |code| {
        if (findMapping(maps, code)) |m| {
            if (wordWindow(m, code)) |win| {
                const words: [*]const u32 = @ptrFromInt(win.first);
                writeWords(&w, win.first, words[0..win.count], code) catch {};
            }
        }
    }
    const bytes = w.buffered();
    _ = linux.write(2, bytes.ptr, bytes.len);
}

fn readMaps() []const u8 {
    const linux = std.os.linux;
    const fd_rc = linux.open("/proc/self/maps", .{ .ACCMODE = .RDONLY }, 0);
    if (linux.errno(fd_rc) != .SUCCESS) return "";
    const fd: i32 = @intCast(fd_rc);
    defer _ = linux.close(fd);
    var len: usize = 0;
    while (len < maps_buf.len) {
        const rc = linux.read(fd, maps_buf[len..].ptr, maps_buf.len - len);
        if (linux.errno(rc) != .SUCCESS or rc == 0) break;
        len += rc;
    }
    return maps_buf[0..len];
}

const Registers = struct { pc: ?usize = null, lr: ?usize = null };

fn registers(ctx: ?std.debug.CpuContextPtr) Registers {
    const c = ctx orelse return .{};
    return switch (builtin.cpu.arch) {
        .aarch64 => .{ .pc = @intCast(c.pc), .lr = @intCast(c.x[30]) },
        .arm, .thumb => .{ .pc = c.r[15], .lr = c.r[14] },
        else => .{},
    };
}
