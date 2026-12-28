//! Applies the enabled cheats through the libretro core and persists them.
const std = @import("std");
const libretro = @import("libretro");
const cht = @import("cht.zig");
const cheat_set = @import("cheat_set.zig");

/// Cores whose cheat entry points are known not to work.
pub const unsupported_cores = [_][]const u8{"dsperate"};

const max_code_bytes = 4096;

/// Cheat state for one running game; inert when the core or ROM has no cheats.
pub const Session = struct {
    allocator: std.mem.Allocator,
    io: std.Io,
    fns: *const libretro.CoreFns,
    cht: ?cht.Cht,
    set: cheat_set.Set,
    enabled_path_buf: [std.fs.max_path_bytes]u8 = undefined,
    enabled_path_len: usize = 0,

    /// Loads the ROM's cheat file when the core supports cheats; otherwise returns an inert session.
    pub fn init(
        allocator: std.mem.Allocator,
        io: std.Io,
        fns: *const libretro.CoreFns,
        core_name: []const u8,
        rom_path: []const u8,
        slot_dir: [:0]const u8,
    ) Session {
        var s: Session = .{ .allocator = allocator, .io = io, .fns = fns, .cht = null, .set = .{ .on = &.{} } };
        if (fns.retro_cheat_reset == null or fns.retro_cheat_set == null) return s;
        for (unsupported_cores) |name| if (std.mem.eql(u8, name, core_name)) return s;
        var loaded = cht.load(allocator, io, rom_path) orelse return s;
        s.set = cheat_set.Set.init(allocator, loaded.cheats.len) catch {
            loaded.deinit(allocator);
            return s;
        };
        s.cht = loaded;
        if (cheat_set.enabledPath(&s.enabled_path_buf, slot_dir)) |p| s.enabled_path_len = p.len;
        return s;
    }

    /// Frees the cheats and flags.
    pub fn deinit(self: *Session) void {
        if (self.cht) |*c| {
            c.deinit(self.allocator);
            self.set.deinit(self.allocator);
        }
        self.cht = null;
    }

    /// True when cheats can be toggled for this game.
    pub fn available(self: *const Session) bool {
        return self.cht != null;
    }

    /// Number of cheats.
    pub fn count(self: *const Session) usize {
        return if (self.cht) |c| c.cheats.len else 0;
    }

    /// Description of cheat `i`.
    pub fn desc(self: *const Session, i: usize) []const u8 {
        return self.cht.?.cheats[i].desc;
    }

    /// True when cheat `i` is enabled.
    pub fn isOn(self: *const Session, i: usize) bool {
        return i < self.set.on.len and self.set.on[i];
    }

    /// Applies the set persisted in `cheats.enabled`.
    pub fn applyStartup(self: *Session) void {
        const c = self.cht orelse return;
        if (self.enabledPath()) |p| {
            if (cheat_set.readFile(self.allocator, p)) |bytes| {
                defer self.allocator.free(bytes);
                cheat_set.decodeInto(&c, &self.set, bytes);
            }
        }
        self.reapply();
    }

    /// Flips cheat `i`, applies the set and persists it.
    pub fn toggle(self: *Session, i: usize) void {
        if (self.cht == null) return;
        self.set.toggle(i);
        self.reapply();
        self.persist();
    }

    /// Turns every cheat off, resets the core's cheats and removes `cheats.enabled`.
    pub fn allOff(self: *Session) void {
        if (self.cht == null) return;
        self.set.clear();
        self.reapply();
        self.persist();
    }

    /// Encodes the current set for a savestate sidecar; null when unavailable.
    pub fn sidecarBytes(self: *const Session, allocator: std.mem.Allocator) ?[]u8 {
        const c = self.cht orelse return null;
        return cheat_set.encode(allocator, &c, &self.set) catch null;
    }

    /// Replaces the set with the one saved beside `state_path` (none means all off), applies and persists it.
    pub fn adoptFromSidecar(self: *Session, state_path: [:0]const u8) void {
        if (self.cht == null) return;
        var buf: [std.fs.max_path_bytes]u8 = undefined;
        const bytes = if (cheat_set.sidecarPath(&buf, state_path)) |p| cheat_set.readFile(self.allocator, p) else null;
        defer if (bytes) |b| self.allocator.free(b);
        self.adoptBytes(bytes);
    }

    /// Replaces the set with encoded sidecar bytes (null means all off), applies and persists it.
    pub fn adoptBytes(self: *Session, bytes: ?[]const u8) void {
        const c = self.cht orelse return;
        if (bytes) |b| {
            cheat_set.decodeInto(&c, &self.set, b);
        } else {
            self.set.clear();
        }
        self.reapply();
        self.persist();
    }

    /// Clears the core's cheats and installs each enabled code in core slots 0, 1, 2…
    /// Slots carry no meaning to cores; some (Supafaust) fail on the empty slots a gap leaves.
    pub fn reapply(self: *Session) void {
        const c = self.cht orelse return;
        const reset = self.fns.retro_cheat_reset orelse return;
        const set_fn = self.fns.retro_cheat_set orelse return;
        reset();
        var scratch: [max_code_bytes]u8 = undefined;
        var slot: c_uint = 0;
        for (c.cheats, 0..) |cheat, i| {
            if (!self.set.on[i] or cheat.code.len >= scratch.len) continue;
            @memcpy(scratch[0..cheat.code.len], cheat.code);
            scratch[cheat.code.len] = 0;
            set_fn(slot, true, &scratch);
            slot += 1;
        }
    }

    fn enabledPath(self: *Session) ?[:0]const u8 {
        if (self.enabled_path_len == 0) return null;
        return self.enabled_path_buf[0..self.enabled_path_len :0];
    }

    fn persist(self: *Session) void {
        const c = self.cht orelse return;
        const path = self.enabledPath() orelse return;
        if (!self.set.anyOn()) {
            std.Io.Dir.deleteFileAbsolute(self.io, path) catch {};
            return;
        }
        const bytes = cheat_set.encode(self.allocator, &c, &self.set) catch return;
        defer self.allocator.free(bytes);
        _ = cheat_set.writeFile(path, bytes);
    }
};
