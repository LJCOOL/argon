//! Loads system package metadata.

const std = @import("std");
const platform = @import("toml");
const device = @import("device");
const overlays = @import("overlays.zig");

/// Re-exports parsed core option entries.
pub const CoreOption = platform.CoreOption;

/// Records where a system package was found.
pub const Origin = enum { builtin, user };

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
    /// Names the display effect matching the system's original screen.
    display_effect: ?[]u8 = null,
    /// Stores the absolute fit-mode overlay path at the device resolution.
    overlay_fit: ?[:0]u8 = null,
    /// Stores the absolute integer-mode overlay path at the device resolution.
    overlay_integer: ?[:0]u8 = null,
    /// Stores the absolute overscale-mode overlay path at the device resolution.
    overlay_overscale: ?[:0]u8 = null,
    core_options: []platform.CoreOption,
    requires_bios: bool,
    /// Reports whether L2 can control touch input for the system.
    touch_controls: bool = false,
    /// Reports whether L2 switches N64 layouts and R2 shifts C buttons.
    n64_control_layouts: bool = false,
    /// Reports whether the core reads analog stick positions on devices with sticks.
    analog_sticks: bool = false,
    /// Reports whether Overscale is offered at the device resolution.
    overscale: bool = false,
    /// Reports whether Integer is offered.
    integer: bool = true,
    /// Records whether the package ships in the release or on the SD card.
    origin: Origin = .builtin,
    /// Stores the absolute package folder.
    dir: []u8 = &.{},
};

/// Scans directories into sorted entries.
pub fn scanSystems(allocator: std.mem.Allocator, io: std.Io, path: []const u8, origin: Origin) ![]System {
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

        var system = parseSystem(allocator, io, system_dir_path, tag_raw) catch |err| {
            std.debug.print("argon: skipping {s}: {}\n", .{ entry.name, err });
            continue;
        };
        system.origin = origin;
        system.dir = allocator.dupe(u8, system_dir_path) catch |err| {
            freeSystem(allocator, &system);
            return err;
        };

        systems.append(allocator, system) catch |err| {
            freeSystem(allocator, &system);
            return err;
        };

        try seen_tags.put(systems.items[systems.items.len - 1].tag, {});
    }

    sortByTag(systems.items);
    return systems.toOwnedSlice(allocator);
}

/// Scans release systems, then lets SD card systems replace same-tag entries.
pub fn scanAllSystems(allocator: std.mem.Allocator, io: std.Io, builtin_path: []const u8, user_path: []const u8) ![]System {
    const user = try scanSystems(allocator, io, user_path, .user);
    defer allocator.free(user);
    errdefer for (user) |*system| freeSystem(allocator, system);

    const builtin = try scanSystems(allocator, io, builtin_path, .builtin);
    defer allocator.free(builtin);

    var merged: std.ArrayList(System) = try .initCapacity(allocator, user.len + builtin.len);
    merged.appendSliceAssumeCapacity(user);
    for (builtin) |*system| {
        if (overriding(merged.items[0..user.len], system.tag)) |replacement| {
            // Keep the release spelling so tag-keyed saves and recents stay put.
            allocator.free(replacement.tag);
            replacement.tag = system.tag;
            system.tag = &.{};
            freeSystem(allocator, system);
        } else {
            merged.appendAssumeCapacity(system.*);
        }
    }

    sortByTag(merged.items);
    return merged.toOwnedSlice(allocator);
}

fn overriding(user: []System, tag: []const u8) ?*System {
    for (user) |*system| if (std.ascii.eqlIgnoreCase(system.tag, tag)) return system;
    return null;
}

fn sortByTag(systems: []System) void {
    std.mem.sort(System, systems, {}, struct {
        fn lessThan(_: void, a: System, b: System) bool {
            return std.mem.lessThan(u8, a.tag, b.tag);
        }
    }.lessThan);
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

    const display_effect = if (parsed.display_effect) |de| try allocator.dupe(u8, de) else null;
    errdefer if (display_effect) |de| allocator.free(de);

    const scale_mode = if (parsed.scale_mode) |sm| try allocator.dupe(u8, sm) else null;
    errdefer if (scale_mode) |sm| allocator.free(sm);

    const overlay_fit = try resolveOverlay(allocator, io, system_dir_path, tag_raw, .fit);
    errdefer if (overlay_fit) |path| allocator.free(path);

    const overlay_integer = try resolveOverlay(allocator, io, system_dir_path, tag_raw, .integer);
    errdefer if (overlay_integer) |path| allocator.free(path);

    const overlay_overscale = try resolveOverlay(allocator, io, system_dir_path, tag_raw, .overscale);
    errdefer if (overlay_overscale) |path| allocator.free(path);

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
        .display_effect = display_effect,
        .overlay_fit = overlay_fit,
        .overlay_integer = overlay_integer,
        .overlay_overscale = overlay_overscale,
        .core_options = core_options,
        .requires_bios = parsed.requires_bios,
        .touch_controls = parsed.touch_controls,
        .n64_control_layouts = parsed.n64_control_layouts,
        .analog_sticks = parsed.analog_sticks,
        .overscale = parsed.overscale,
        .integer = parsed.integer,
    };
}

fn resolveOverlay(allocator: std.mem.Allocator, io: std.Io, system_dir_path: []const u8, tag: []const u8, mode: overlays.Mode) !?[:0]u8 {
    return overlays.resolve(allocator, io, device.overlays_user_path, system_dir_path, tag, device.config.screen_width, device.config.screen_height, mode);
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
    if (system.display_effect) |de| allocator.free(de);
    if (system.overlay_fit) |path| allocator.free(path);
    if (system.overlay_integer) |path| allocator.free(path);
    if (system.overlay_overscale) |path| allocator.free(path);
    for (system.core_options) |co| {
        allocator.free(co.key);
        allocator.free(co.value);
    }
    allocator.free(system.core_options);
    allocator.free(system.dir);
}

/// Frees systems and every nested allocation.
pub fn freeSystems(allocator: std.mem.Allocator, systems: []System) void {
    for (systems) |*system| {
        freeSystem(allocator, system);
    }
    allocator.free(systems);
}
