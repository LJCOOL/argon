//! Reuses CPU-rendered ROM list rows as MI GFX layer sources.

const std = @import("std");
const art = @import("art");

/// Limits cached label storage to 128 bytes.
pub const MAX_LABEL_BYTES: usize = 128;
/// Limits the number of allocated row sources.
pub const MAX_CACHE_ROWS: usize = 12;
/// Identifies the font style used to render cached rows.
pub const FontStyle = enum(u8) { regular };

/// Captures every rendering input that can change the cached row pixels.
pub const RenderInputs = struct {
    foreground: u32,
    width: u32,
    height: u32,
    clip_left: u32,
    clip_right: u32,
    origin_x: u32,
    origin_y: u32,
    selected: bool,
    font_style: FontStyle,
    font_size: u16,
};

/// Stores label bytes and rendering inputs for exact cache matching.
pub const Key = struct {
    text: [MAX_LABEL_BYTES]u8 = undefined,
    text_len: u8 = 0,
    render: RenderInputs,

    /// Copies label bytes and rendering inputs; returns null when the label exceeds storage.
    pub fn make(text: []const u8, render: RenderInputs) ?Key {
        if (text.len > MAX_LABEL_BYTES) return null;
        var key = Key{ .render = render };
        @memcpy(key.text[0..text.len], text);
        key.text_len = @intCast(text.len);
        return key;
    }

    /// Compares label bytes and all rendering inputs.
    pub fn eql(self: Key, other: Key) bool {
        return std.meta.eql(self.render, other.render) and self.text_len == other.text_len and
            std.mem.eql(u8, self.text[0..self.text_len], other.text[0..other.text_len]);
    }
};

/// Pairs an owned row source with its optional rendered-content key.
pub const Entry = struct {
    source: *art.ArtSource,
    key: ?Key = null,
};

/// Reports a cached source, an available render slot, or unavailable storage.
pub const Lookup = union(enum) {
    hit: *art.ArtSource,
    render: *Entry,
    unavailable,
};

/// Owns reusable row sources and avoids overwriting externally retained pixels.
pub const RowCache = struct {
    allocator: std.mem.Allocator,
    entries: []Entry,
    width: u32,
    height: u32,

    /// Allocates row sources; rejects invalid dimensions or capacity and fails if requested MMA storage is unavailable.
    pub fn init(
        allocator: std.mem.Allocator,
        capacity: usize,
        width: u32,
        height: u32,
        use_mma: bool,
    ) !RowCache {
        if (capacity == 0 or capacity > MAX_CACHE_ROWS or width == 0 or height == 0) return error.InvalidGeometry;
        const entries = try allocator.alloc(Entry, capacity);
        var initialized: usize = 0;
        errdefer {
            for (entries[0..initialized]) |entry| entry.source.release();
            allocator.free(entries);
        }

        const pixel_count = try std.math.mul(usize, width, height);
        const byte_count = try std.math.mul(usize, pixel_count, @sizeOf(u32));
        if (byte_count > std.math.maxInt(u32)) return error.InvalidGeometry;

        for (entries) |*entry| {
            const pixels = try allocator.alloc(u8, byte_count);
            @memset(pixels, 0);
            const source = allocator.create(art.ArtSource) catch |err| {
                allocator.free(pixels);
                return err;
            };
            source.* = .{
                .allocator = allocator,
                .pixels = pixels,
                .byte_len = byte_count,
                .width = width,
                .height = height,
                .stride_bytes = width * @sizeOf(u32),
            };
            if (use_mma and !source.promoteToMma()) {
                source.release();
                return error.MmaUnavailable;
            }
            entry.* = .{ .source = source };
            initialized += 1;
        }

        return .{ .allocator = allocator, .entries = entries, .width = width, .height = height };
    }

    /// Releases owned sources and entry storage.
    pub fn deinit(self: *RowCache) void {
        for (self.entries) |entry| entry.source.release();
        self.allocator.free(self.entries);
        self.entries = &.{};
    }

    /// Returns an exact hit or unpinned render slot; rejects incompatible dimensions.
    pub fn lookup(self: *RowCache, key: Key) Lookup {
        if (key.render.width != self.width or key.render.height != self.height) return .unavailable;

        for (self.entries) |*entry| {
            if (entry.key) |cached_key| {
                if (cached_key.eql(key)) return .{ .hit = entry.source };
            }
        }

        for (self.entries) |*entry| {
            if (entry.source.references.load(.acquire) == 1) return .{ .render = entry };
        }
        return .unavailable;
    }

    /// Records the rendered key and marks source pixels dirty for device synchronization.
    pub fn commit(_: *RowCache, entry: *Entry, key: Key) void {
        entry.key = key;
        entry.source.dirty.store(true, .release);
    }
};
