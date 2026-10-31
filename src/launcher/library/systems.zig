//! Loads system package metadata.

const std = @import("std");
const platform = @import("toml");
const device = @import("device");

/// Re-exports parsed core option entries.
pub const CoreOption = platform.CoreOption;

/// Owns one parsed system package.
pub const System = struct {
    tag: []u8,
    /// Stores alternate ROM folder tags.
    tags: [][]u8 = &.{},
    name: []u8,
    core: []u8,
    extensions: [][]u8,
    aspect_ratio: ?[]u8,
    scale_mode: ?[]u8,
    overlays_fit: [][]u8,
    overlays_integer: [][]u8,
    core_options: []platform.CoreOption,
    requires_bios: bool,
    /// Reports whether L2 can control touch input for the system.
    touch_controls: bool = false,
    /// Reports whether L2 switches N64 layouts and R2 shifts C buttons.
    n64_control_layouts: bool = false,
    /// Reports whether Overscale is offered at the device resolution.
    overscale: bool = false,
};

/// Scans directories into sorted entries.
pub fn scanSystems(allocator: std.mem.Allocator, io: std.Io, path: []const u8) ![]System {
    var dir = std.Io.Dir.openDirAbsolute(io, path, .{ .iterate = true }) catch |err| switch (err) {
        error.FileNotFound, error.NotDir, error.AccessDenied => return allocator.dupe(System, &.{}),
        else => return err,
    };
    defer dir.close(io);

    var systems: std.ArrayList(System) = .empty;
    errdefer {
        for (systems.items) |*c| freeSystem(allocator, c);
        systems.deinit(allocator);
    }

    var seen_tags = std.StringHashMap(void).init(allocator);
    defer seen_tags.deinit();

    var iter = dir.iterate();
    while (try iter.next(io)) |entry| {
        if (entry.name.len == 0 or entry.name[0] == '.') continue;

        if (entry.kind != .directory) continue;
        if (!std.mem.endsWith(u8, entry.name, ".system")) continue;

        const tag_raw = entry.name[0 .. entry.name.len - ".system".len];
        if (tag_raw.len == 0) continue;

        if (seen_tags.contains(tag_raw)) continue;

        const system_dir_path = try std.fmt.allocPrint(allocator, "{s}/{s}", .{ path, entry.name });
        defer allocator.free(system_dir_path);

        const system = parseSystem(allocator, io, system_dir_path, tag_raw) catch |err| {
            std.debug.print("argon: skipping {s}: {}\n", .{ entry.name, err });
            continue;
        };

        systems.append(allocator, system) catch |err| {
            freeSystem(allocator, @constCast(&system));
            return err;
        };

        try seen_tags.put(systems.items[systems.items.len - 1].tag, {});
    }

    std.mem.sort(System, systems.items, {}, struct {
        fn lessThan(_: void, a: System, b: System) bool {
            return std.mem.lessThan(u8, a.tag, b.tag);
        }
    }.lessThan);

    return systems.toOwnedSlice(allocator);
}

/// Parses TOML into owned system data.
pub fn parseSystem(allocator: std.mem.Allocator, io: std.Io, system_dir_path: []const u8, tag_raw: []const u8) !System {
    const toml_path = try std.fmt.allocPrint(allocator, "{s}/system.toml", .{system_dir_path});
    defer allocator.free(toml_path);

    const toml_file = try std.Io.Dir.openFileAbsolute(io, toml_path, .{});
    defer toml_file.close(io);

    var buf: [4096]u8 = undefined;
    const n = try toml_file.readPositionalAll(io, &buf, 0);
    const content = buf[0..n];

    const parsed = try platform.parseForResolution(allocator, content, .{
        .width = device.config.screen_width,
        .height = device.config.screen_height,
    });
    defer platform.freeParseResult(allocator, parsed);

    const tag = try allocator.dupe(u8, tag_raw);
    errdefer allocator.free(tag);

    const tags = try allocator.alloc([]u8, parsed.tags.len);
    errdefer allocator.free(tags);
    var tags_idx: usize = 0;
    errdefer {
        for (tags[0..tags_idx]) |alias| allocator.free(alias);
    }
    for (parsed.tags) |alias| {
        tags[tags_idx] = try allocator.dupe(u8, alias);
        tags_idx += 1;
    }

    const name = if (parsed.name) |n_str| try allocator.dupe(u8, n_str) else try allocator.dupe(u8, tag_raw);
    errdefer allocator.free(name);

    const core = if (parsed.core) |c_str| try allocator.dupe(u8, c_str) else try allocator.dupe(u8, "");
    errdefer allocator.free(core);

    const extensions = try allocator.alloc([]u8, parsed.extensions.len);
    errdefer allocator.free(extensions);
    var ext_idx: usize = 0;
    errdefer {
        for (extensions[0..ext_idx]) |ext| allocator.free(ext);
    }
    for (parsed.extensions) |ext| {
        extensions[ext_idx] = try allocator.dupe(u8, ext);
        ext_idx += 1;
    }

    const aspect_ratio = if (parsed.aspect_ratio) |ar| try allocator.dupe(u8, ar) else null;
    errdefer if (aspect_ratio) |ar| allocator.free(ar);

    const scale_mode = if (parsed.scale_mode) |sm| try allocator.dupe(u8, sm) else null;
    errdefer if (scale_mode) |sm| allocator.free(sm);

    const overlays_fit = try allocator.alloc([]u8, parsed.overlays_fit.len);
    errdefer allocator.free(overlays_fit);
    var ov_fit_idx: usize = 0;
    errdefer {
        for (overlays_fit[0..ov_fit_idx]) |path| allocator.free(path);
    }
    for (parsed.overlays_fit) |path| {
        overlays_fit[ov_fit_idx] = try allocator.dupe(u8, path);
        ov_fit_idx += 1;
    }

    const overlays_integer = try allocator.alloc([]u8, parsed.overlays_integer.len);
    errdefer allocator.free(overlays_integer);
    var ov_int_idx: usize = 0;
    errdefer {
        for (overlays_integer[0..ov_int_idx]) |path| allocator.free(path);
    }
    for (parsed.overlays_integer) |path| {
        overlays_integer[ov_int_idx] = try allocator.dupe(u8, path);
        ov_int_idx += 1;
    }

    const core_options = try allocator.alloc(platform.CoreOption, parsed.core_options.len);
    errdefer allocator.free(core_options);
    var co_idx: usize = 0;
    errdefer {
        for (core_options[0..co_idx]) |co| {
            allocator.free(co.key);
            allocator.free(co.value);
        }
    }
    for (parsed.core_options) |src_co| {
        core_options[co_idx] = .{
            .key = try allocator.dupe(u8, src_co.key),
            .value = try allocator.dupe(u8, src_co.value),
        };
        co_idx += 1;
    }

    return System{
        .tag = tag,
        .tags = tags,
        .name = name,
        .core = core,
        .extensions = extensions,
        .aspect_ratio = aspect_ratio,
        .scale_mode = scale_mode,
        .overlays_fit = overlays_fit,
        .overlays_integer = overlays_integer,
        .core_options = core_options,
        .requires_bios = parsed.requires_bios,
        .touch_controls = parsed.touch_controls,
        .n64_control_layouts = parsed.n64_control_layouts,
        .overscale = parsed.overscale,
    };
}

fn freeSystem(allocator: std.mem.Allocator, system: *System) void {
    allocator.free(system.tag);
    for (system.tags) |alias| allocator.free(alias);
    allocator.free(system.tags);
    allocator.free(system.name);
    allocator.free(system.core);
    for (system.extensions) |ext| allocator.free(ext);
    allocator.free(system.extensions);
    if (system.aspect_ratio) |ar| allocator.free(ar);
    if (system.scale_mode) |sm| allocator.free(sm);
    for (system.overlays_fit) |path| allocator.free(path);
    allocator.free(system.overlays_fit);
    for (system.overlays_integer) |path| allocator.free(path);
    allocator.free(system.overlays_integer);
    for (system.core_options) |co| {
        allocator.free(co.key);
        allocator.free(co.value);
    }
    allocator.free(system.core_options);
}

/// Frees systems and every nested allocation.
pub fn freeSystems(allocator: std.mem.Allocator, systems: []System) void {
    for (systems) |*system| {
        freeSystem(allocator, system);
    }
    allocator.free(systems);
}
