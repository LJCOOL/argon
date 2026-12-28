//! Captures development-only launcher and runner frames as numbered PNG files.

const std = @import("std");
const device = @import("device");
const z2d = @import("z2d");

const request_pending: u8 = 1 << 0;
const request_claimed: u8 = 1 << 1;

var request_state = std.atomic.Value(u8).init(0);
var next_index: u32 = 1;

/// Describes how captured pixels are arranged before PNG normalization.
pub const CaptureOrientation = enum {
    /// Indicates that pixels already use logical top-left screen coordinates.
    logical,
    /// Indicates that pixels use the panel's reversed physical scan order.
    panel_reversed,

    /// Selects the capture orientation for pixels stored in the given panel orientation.
    pub fn forPanel(comptime panel: device.PanelOrientation) CaptureOrientation {
        return switch (panel) {
            .upright => .logical,
            .rotated_180 => .panel_reversed,
            .rotated_90, .rotated_270 => @compileError("quarter-turn panels use the xu_mini_m presenter"),
        };
    }
};

/// Marker file whose existence enables developer mode.
pub const dev_mode_path = device.data_path ++ "/dev_mode";

const dev_mode_unknown: u8 = 0;
const dev_mode_off: u8 = 1;
const dev_mode_on: u8 = 2;

var dev_mode_state = std.atomic.Value(u8).init(dev_mode_unknown);

/// Returns whether a file exists at the given path.
pub fn devModeEnabledAt(path: [*:0]const u8) bool {
    return std.c.access(path, std.c.F_OK) == 0;
}

/// Returns whether the developer mode marker exists, checking once per process.
pub fn devModeEnabled() bool {
    const state = dev_mode_state.load(.acquire);
    if (state != dev_mode_unknown) return state == dev_mode_on;
    const enabled = devModeEnabledAt(dev_mode_path);
    dev_mode_state.store(if (enabled) dev_mode_on else dev_mode_off, .release);
    return enabled;
}

/// Queues one pending development screenshot request.
pub fn request() void {
    _ = request_state.fetchOr(request_pending, .release);
}

/// Reports whether a development screenshot is waiting for a rendered frame.
pub fn pending() bool {
    return request_state.load(.acquire) & request_pending != 0;
}

/// Claims one pending development screenshot for a single capture consumer.
pub fn claim() bool {
    var state = request_state.load(.acquire);
    while (state & request_pending != 0 and state & request_claimed == 0) {
        const claimed_state = (state & ~request_pending) | request_claimed;
        if (request_state.cmpxchgWeak(state, claimed_state, .acq_rel, .acquire)) |observed| {
            state = observed;
        } else {
            return true;
        }
    }
    return false;
}

/// Completes a previously claimed screenshot after a successful capture.
pub fn completeClaim() void {
    _ = request_state.fetchAnd(~request_claimed, .acq_rel);
}

/// Restores a previously claimed screenshot after a failed or discarded capture.
pub fn restoreClaim() void {
    var state = request_state.load(.acquire);
    while (state & request_claimed != 0) {
        const restored_state = (state | request_pending) & ~request_claimed;
        if (request_state.cmpxchgWeak(state, restored_state, .acq_rel, .acquire)) |observed| {
            state = observed;
        } else {
            return;
        }
    }
}

/// Clears an unclaimed pending development screenshot request.
pub fn complete() void {
    var state = request_state.load(.acquire);
    while (state & request_pending != 0 and state & request_claimed == 0) {
        const completed_state = state & ~request_pending;
        if (request_state.cmpxchgWeak(state, completed_state, .acq_rel, .acquire)) |observed| {
            state = observed;
        } else {
            return;
        }
    }
}

/// Exports a rendered surface, normalizing framebuffer-oriented pixels before PNG encoding.
pub fn capture(io: std.Io, surface: z2d.surface.Surface, orientation: CaptureOrientation) !void {
    try captureInDirectory(io, surface, device.data_path ++ "/screenshots", orientation);
}

fn captureInDirectory(
    io: std.Io,
    surface: z2d.surface.Surface,
    directory: []const u8,
    orientation: CaptureOrientation,
) !void {
    std.Io.Dir.createDirAbsolute(io, directory, .default_dir) catch |err| switch (err) {
        error.PathAlreadyExists => {},
        else => return err,
    };

    var path_buf: [std.fs.max_path_bytes]u8 = undefined;
    var candidate = next_index;
    while (true) : (candidate += 1) {
        const path = try std.fmt.bufPrint(&path_buf, "{s}/argon-{d:0>4}.png", .{ directory, candidate });
        std.Io.Dir.accessAbsolute(io, path, .{}) catch |err| switch (err) {
            error.FileNotFound => {
                const rotate_for_export = orientation == .panel_reversed;
                if (rotate_for_export) {
                    try rotateSurface180(surface);
                }
                defer if (rotate_for_export) rotateSurface180(surface) catch unreachable;
                try z2d.png_exporter.writeToPNGFile(io, surface, path, .{});
                next_index = candidate + 1;
                return;
            },
            else => return err,
        };
    }
}

fn rotateSurface180(surface: z2d.surface.Surface) !void {
    switch (surface) {
        .image_surface_argb => |image| rotatePixels180(image.buf),
        else => return error.UnsupportedSurfaceFormat,
    }
}

fn rotatePixels180(pixels: []z2d.pixel.ARGB) void {
    var index: usize = 0;
    while (index < pixels.len / 2) : (index += 1) {
        const opposite = pixels.len - 1 - index;
        std.mem.swap(z2d.pixel.ARGB, &pixels[index], &pixels[opposite]);
    }
}

const ModuleTestOwner = @This();

/// Exposes required internals only to regression test builds.
pub const TestAccess = if (@import("builtin").is_test) struct {
    /// Provides the original declaration for regression tests.
    pub const captureInDirectory = ModuleTestOwner.captureInDirectory;
    /// Borrows original mutable storage for regression tests.
    pub const next_index = &ModuleTestOwner.next_index;
    /// Provides the original declaration for regression tests.
    pub const rotatePixels180 = ModuleTestOwner.rotatePixels180;
    /// Provides the original declaration for regression tests.
    pub const z2d = ModuleTestOwner.z2d;

    /// Forces the cached developer mode result; null restores the file check.
    pub fn setDevMode(enabled: ?bool) void {
        const state = if (enabled) |on| (if (on) dev_mode_on else dev_mode_off) else dev_mode_unknown;
        dev_mode_state.store(state, .release);
    }
} else struct {};
