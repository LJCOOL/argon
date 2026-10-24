//! Copies core frames into retained settings-preview and Save States storage.

const std = @import("std");
const linux = std.os.linux;
const device = @import("device");
const core_frame = @import("core_frame");
const clock = @import("video_clock.zig");
const frame_ops = @import("video_frame.zig");
const video_state = @import("video_state.zig");

const SoftwareFrame = frame_ops.SoftwareFrame;

/// Copies a requested core frame into the raw snapshot buffer; returns the copy time, or null on failure.
pub fn captureRawCoreFrame(frame: SoftwareFrame) ?u64 {
    const osd_state = &video_state.current().osd_state;
    if (osd_state.raw_snapshot_state != .requested) return null;
    const copy_width = @min(frame.width, @as(u32, device.config.screen_width));
    const copy_height = @min(frame.height, @as(u32, device.config.screen_height));
    const row_bytes = std.math.mul(usize, @as(usize, copy_width), frame.bytes_per_pixel) catch {
        return null;
    };
    const packed_bytes = std.math.mul(usize, row_bytes, @as(usize, copy_height)) catch {
        return null;
    };
    if (packed_bytes > osd_state.raw_core_buf.len) {
        return null;
    }

    const capture_start_ns = clock.nowNs();
    var row: u32 = 0;
    while (row < copy_height) : (row += 1) {
        const source_offset = std.math.mul(usize, @as(usize, row), frame.pitch) catch {
            return null;
        };
        const destination_offset = std.math.mul(usize, @as(usize, row), row_bytes) catch {
            return null;
        };
        @memcpy(
            osd_state.raw_core_buf[destination_offset..][0..row_bytes],
            frame.bytes[source_offset..][0..row_bytes],
        );
    }
    const elapsed_ns = clock.nowNs() -| capture_start_ns;
    osd_state.raw_core_w = copy_width;
    osd_state.raw_core_h = copy_height;
    osd_state.raw_core_format = frame.format;
    osd_state.raw_core_pitch = row_bytes;
    osd_state.raw_snapshot_state = .ready;
    return elapsed_ns;
}

/// Retains the frame for Save States when tracking; returns false when nothing was retained.
pub fn captureSaveStateFrame(frame: SoftwareFrame) bool {
    const state = &video_state.current().save_state_frame;
    if (!state.tracking) return false;
    const allocator = state.allocator orelse {
        state.tracking = false;
        return false;
    };

    const row_bytes = std.math.mul(usize, @as(usize, frame.width), frame.bytes_per_pixel) catch {
        return false;
    };
    const packed_bytes = std.math.mul(usize, row_bytes, @as(usize, frame.height)) catch {
        return false;
    };
    const native_format: core_frame.PixelFormat = switch (frame.format) {
        .rgb565 => .rgb565,
        .xrgb8888 => .xrgb8888,
    };

    if (state.frame) |*retained| {
        if (retained.width == frame.width and retained.height == frame.height and
            retained.format == native_format and
            retained.pixels.len == packed_bytes)
        {
            var row: u32 = 0;
            while (row < frame.height) : (row += 1) {
                const source_offset = std.math.mul(usize, @as(usize, row), frame.pitch) catch return false;
                const destination_offset = std.math.mul(usize, @as(usize, row), row_bytes) catch return false;
                @memcpy(retained.pixels[destination_offset..][0..row_bytes], frame.bytes[source_offset..][0..row_bytes]);
            }
            return true;
        }
    }

    const pixels = allocator.alloc(u8, packed_bytes) catch {
        return false;
    };

    var row: u32 = 0;
    while (row < frame.height) : (row += 1) {
        const source_offset = std.math.mul(usize, @as(usize, row), frame.pitch) catch {
            allocator.free(pixels);
            return false;
        };
        const destination_offset = std.math.mul(usize, @as(usize, row), row_bytes) catch {
            allocator.free(pixels);
            return false;
        };
        @memcpy(pixels[destination_offset..][0..row_bytes], frame.bytes[source_offset..][0..row_bytes]);
    }

    state.capture(.{
        .width = frame.width,
        .height = frame.height,
        .format = native_format,
        .pixels = pixels,
    });
    return true;
}

/// Writes `encoded` to `path` through a synced temporary file and rename; returns false on any failure.
pub fn writeFileAtomically(path: [:0]const u8, encoded: []const u8) bool {
    var temp_buf: [1024]u8 = undefined;
    const temp_path = std.fmt.bufPrintZ(&temp_buf, "{s}.tmp", .{path}) catch return false;
    _ = linux.unlinkat(linux.AT.FDCWD, temp_path.ptr, 0);

    const fd_raw: isize = @bitCast(linux.open(temp_path.ptr, .{ .ACCMODE = .WRONLY, .CREAT = true, .TRUNC = true, .CLOEXEC = true }, 0o644));
    if (fd_raw < 0) return false;
    const fd: i32 = @intCast(fd_raw);

    const file_ok = blk: {
        defer _ = linux.close(fd);
        var written: usize = 0;
        while (written < encoded.len) {
            const n: isize = @bitCast(linux.write(fd, encoded.ptr + written, encoded.len - written));
            if (n <= 0) break :blk false;
            written += @intCast(n);
        }

        const sync_result: isize = @bitCast(linux.syscall1(.fsync, @intCast(fd)));
        if (sync_result < 0) break :blk false;
        break :blk true;
    };
    if (!file_ok) {
        _ = linux.unlinkat(linux.AT.FDCWD, temp_path.ptr, 0);
        return false;
    }

    const rename_result: isize = @bitCast(linux.renameat(linux.AT.FDCWD, temp_path.ptr, linux.AT.FDCWD, path.ptr));
    if (rename_result < 0) {
        _ = linux.unlinkat(linux.AT.FDCWD, temp_path.ptr, 0);
        return false;
    }
    return true;
}
