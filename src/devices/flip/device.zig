//! Defines Mini Flip hardware paths.

const std = @import("std");
const linux = std.os.linux;
const Config = @import("../config.zig");

/// Supplies the Mini Flip hardware configuration.
pub const config = Config.DeviceConfig{
    .screen_width = 752,
    .screen_height = 560,
    .default_ui_scale = 2,
    .bytes_per_pixel = 4,
    .fb_device = "/dev/fb0",
    .input_device = "/dev/input/event0",
    .panel_orientation = .rotated_180,
    .device_display_name = identity.display_name,
    .capabilities = .{
        .headphone_jack = true,
        .speaker_amp = true,
        .lid_sensor = true,
        .overclock = @import("builtin").os.tag == .linux and @import("builtin").cpu.arch == .arm,
        .rgb_lights = false,
        .suspend_to_ram = false,
    },

    .KEY_L = 18,
    .KEY_L2 = 15,
    .KEY_R2 = 14,
    .KEY_R = 20,
    .KEY_VOL_UP = 115,
    .KEY_VOL_DOWN = 114,
    .KEY_BRIGHTNESS_UP = null,
    .KEY_BRIGHTNESS_DOWN = null,
    .KEY_MENU = 1,
    .KEY_UP = 103,
    .KEY_RIGHT = 106,
    .KEY_DOWN = 108,
    .KEY_LEFT = 105,
    .KEY_X = 42,
    .KEY_A = 57,
    .KEY_B = 29,
    .KEY_Y = 56,
    .KEY_SELECT = 97,
    .KEY_START = 28,
    .KEY_POWER = 116,
};

const paths = @import("../paths.zig");
const identity = @import("identity.zig");
/// Identifies persistent brightness state.
pub const brightness_persist_path = paths.levelPath("brightness", identity.storage_tag);
/// Identifies persistent volume state.
pub const volume_persist_path = paths.levelPath("volume", identity.storage_tag);

/// Identifies the device.
pub const id = identity.id;
/// Names the release profile this build belongs to.
pub const profile_id = identity.profile_id;

/// Identifies Mini Flip hall-sensor sysfs node.
pub const hall_sensor_sysfs = "/sys/devices/soc0/soc/soc:hall-mh248/hallvalue";

/// Identifies Mini Flip ALSA card directory.
pub const alsa_card_dir = "/proc/asound";

/// Identifies Mini Flip power-management executable.
pub const axp_test_path = "/customer/app/axp_test";

/// Names the device for diagnostics.
pub const device_display_name: []const u8 = identity.display_name;

/// Exposes the SigmaStar PLL clock controls.
pub const cpu_clock = @import("cpu_clock.zig");

/// Has nothing to start: every Flip button is on one input device.
pub const input = struct {
    /// Returns at once.
    pub fn start() error{InputUnavailable}!void {}
};

/// Exports GPIO44, configures it as an output and drives the speaker amplifier on.
/// Ignores sysfs failures.
pub fn enableSpeakerAmp() void {
    const dir_path: [*:0]const u8 = "/sys/class/gpio/gpio44/direction";
    const d_r = linux.open(dir_path, .{ .ACCMODE = .RDONLY, .CLOEXEC = true }, 0);
    if (@as(isize, @bitCast(d_r)) < 0) {
        const exp_path: [*:0]const u8 = "/sys/class/gpio/export";
        const xr = linux.open(exp_path, .{ .ACCMODE = .WRONLY, .CLOEXEC = true }, 0);
        if (@as(isize, @bitCast(xr)) >= 0) {
            const xf: i32 = @intCast(xr);
            _ = linux.write(xf, "44", 2);
            _ = linux.close(xf);
        }
    } else {
        _ = linux.close(@as(i32, @intCast(d_r)));
    }
    const dw = linux.open(dir_path, .{ .ACCMODE = .WRONLY, .CLOEXEC = true }, 0);
    if (@as(isize, @bitCast(dw)) >= 0) {
        const df: i32 = @intCast(dw);
        _ = linux.write(df, "out", 3);
        _ = linux.close(df);
    }
    const val_path: [*:0]const u8 = "/sys/class/gpio/gpio44/value";
    const vr = linux.open(val_path, .{ .ACCMODE = .WRONLY, .CLOEXEC = true }, 0);
    if (@as(isize, @bitCast(vr)) >= 0) {
        const vf: i32 = @intCast(vr);
        _ = linux.write(vf, "1", 1);
        _ = linux.close(vf);
    }
}

/// Names the settings key that stores the UI scale.
pub const ui_scale_setting_key = paths.uiScaleKey(identity.storage_tag);

/// Re-exports the held-key query.
pub const isKeyHeld = @import("../linux_input/held_key.zig").isKeyHeld;

/// Reads the headphone jack line, returning true when a plug is present.
/// Is empty: this device reads its battery through `axp_test_path`.
pub const battery_capacity_path = "";
/// Is empty: this device does not suspend.
pub const suspend_state_path = "";
/// Is empty: this device reads its battery through `axp_test_path`.
pub const battery_status_path = "";

/// Exports GPIO45 and returns null when the line is not yet readable.
pub fn readHeadphonePlugged() ?bool {
    const val_path: [*:0]const u8 = "/sys/class/gpio/gpio45/value";
    const fd_raw = linux.open(val_path, .{ .ACCMODE = .RDONLY, .CLOEXEC = true }, 0);
    const fd_i: isize = @bitCast(fd_raw);
    if (fd_i < 0) {
        const exp_raw = linux.open("/sys/class/gpio/export", .{ .ACCMODE = .WRONLY, .CLOEXEC = true }, 0);
        const exp_i: isize = @bitCast(exp_raw);
        if (exp_i >= 0) {
            const exp_fd: i32 = @intCast(exp_i);
            _ = linux.write(exp_fd, "45", 2);
            _ = linux.close(exp_fd);
        }
        return null;
    }
    const fd: i32 = @intCast(fd_i);
    defer _ = linux.close(fd);

    var buf: [4]u8 = undefined;
    const n_raw = linux.read(fd, &buf, buf.len);
    const n_i: isize = @bitCast(n_raw);
    if (n_i <= 0) return null;
    return buf[0] == '0';
}

const display = @import("../display/display.zig");
const flip_display_rotator = @import("flip_display_rotator.zig");

/// Binds the display rotator to the MI GFX backend.
const gfx_ops = struct {
    const backend = @import("flip_gfx_backend");

    fn isOpen() bool {
        return backend.isOpen();
    }

    fn flush(vadd: [*]const u8, bytes: u32) void {
        const region = backend.MmaBuffer{ .padd = 0, .vadd = @constCast(vadd), .alloc_bytes = bytes };
        backend.flushMmaRange(&region, 0, bytes);
    }

    fn blitRotate180(src_padd: u64, dst_padd: u64, w: u32, h: u32, stride_bytes: u32, fence: *u16) i32 {
        return backend.submitArgb8888PrimaryFromAddr(src_padd, dst_padd, w, h, stride_bytes, 0, 0, w, h, .rotate_180, fence);
    }

    fn waitFence(fence: u16) i32 {
        return backend.waitFence(fence);
    }
};

/// Holds the process's MI GFX display rotator; frame owners register their MMA buffers with it.
pub var display_rotator: flip_display_rotator.FlipRotator = .{ .screen = .{
    .width = config.screen_width,
    .height = config.screen_height,
    .stride_px = config.screen_width,
}, .gfx = .{
    .isOpen = gfx_ops.isOpen,
    .flush = gfx_ops.flush,
    .blitRotate180 = gfx_ops.blitRotate180,
    .waitFence = gfx_ops.waitFence,
} };

/// Returns the MI GFX `rotate_180` rotator, reading the fb's physical base on first use.
pub fn displayRotator() ?display.Rotator {
    // A racing second probe reads the same base, so duplicate work is harmless.
    if (!display_rotator.fb_probed.load(.acquire)) {
        display_rotator.fb_padd = fbPhysicalBase();
        display_rotator.fb_probed.store(true, .release);
    }
    return display_rotator.rotator();
}

fn fbPhysicalBase() ?u64 {
    const fb_mod = @import("fb");
    // display-owner-exception: read-only FBIOGET_FSCREENINFO for the rotator physical base; no mapping needed
    const rc = linux.open(config.fb_device, .{ .ACCMODE = .RDONLY, .CLOEXEC = true }, 0);
    if (@as(isize, @bitCast(rc)) < 0) return null;
    const fd: i32 = @intCast(rc);
    defer _ = linux.close(fd);
    var fixed: fb_mod.FbFixScreenInfo = undefined;
    if (@as(isize, @bitCast(linux.ioctl(fd, fb_mod.FBIOGET_FSCREENINFO, @intFromPtr(&fixed)))) < 0) return null;
    if (fixed.smem_start == 0) return null;
    return fixed.smem_start;
}

/// Has no analog sticks.
pub const sticks = @import("../common/no_sticks.zig");
/// Has no shared screen: every display maps fbdev.
pub const shared_screen = @import("../common/no_shared_screen.zig");

/// Selects the presenters, audio output and artwork memory.
pub const outputs = @import("outputs.zig");
