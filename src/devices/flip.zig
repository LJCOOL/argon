//! Defines Mini Flip hardware paths.

const std = @import("std");
const linux = std.os.linux;
const Config = @import("config.zig");

/// Supplies the Mini Flip hardware configuration.
pub const config = Config.DeviceConfig{
    .screen_width = 752,
    .screen_height = 560,
    .default_ui_scale = 2,
    .bytes_per_pixel = 4,
    .fb_device = "/dev/fb0",
    .input_device = "/dev/input/event0",
    .panel_orientation = .rotated_180,
    .device_display_name = "MINI FLIP",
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

/// Gives display width in pixels.
pub const screen_width: u32 = 752;
/// Gives display height in pixels.
pub const screen_height: u32 = 560;
/// Gives framebuffer bytes per pixel.
pub const bytes_per_pixel: u32 = 4;
/// Selects the Mini Flip framebuffer node.
pub const fb_device = "/dev/fb0";
/// Selects the input event node.
pub const input_device = "/dev/input/event0";

/// Gives Linux keycode for left shoulder.
pub const KEY_L: u16 = 18;
/// Gives Linux keycode for left trigger.
pub const KEY_L2: u16 = 15;
/// Gives Linux keycode for right trigger.
pub const KEY_R2: u16 = 14;
/// Gives Linux keycode for right shoulder.
pub const KEY_R: u16 = 20;
/// Gives Linux keycode for volume increase.
pub const KEY_VOL_UP: u16 = 115;
/// Gives Linux keycode for volume decrease.
pub const KEY_VOL_DOWN: u16 = 114;
/// Gives Linux keycode for menu.
pub const KEY_MENU: u16 = 1;
/// Gives Linux keycode for up.
pub const KEY_UP: u16 = 103;
/// Gives Linux keycode for right.
pub const KEY_RIGHT: u16 = 106;
/// Gives Linux keycode for down.
pub const KEY_DOWN: u16 = 108;
/// Gives Linux keycode for left.
pub const KEY_LEFT: u16 = 105;
/// Gives Linux keycode for X.
pub const KEY_X: u16 = 42;
/// Gives Linux keycode for A.
pub const KEY_A: u16 = 57;
/// Gives Linux keycode for B.
pub const KEY_B: u16 = 29;
/// Gives Linux keycode for Y.
pub const KEY_Y: u16 = 56;
/// Gives Linux keycode for select.
pub const KEY_SELECT: u16 = 97;
/// Gives Linux keycode for start.
pub const KEY_START: u16 = 28;
/// Gives Linux keycode for power.
pub const KEY_POWER: u16 = 116;

const _shared = @import("shared.zig");
/// Re-exports the mounted SD-card root path.
pub const sdcard_path = _shared.sdcard_path;
/// Re-exports the ROM collection directory.
pub const roms_path = _shared.roms_path;
/// Re-exports the system collection directory.
pub const systems_path = _shared.systems_path;
pub const systems_user_path = _shared.systems_user_path;
pub const themes_user_file = _shared.themes_user_file;
pub const overlays_user_path = _shared.overlays_user_path;
/// Re-exports the saved-game directory.
pub const saves_path = _shared.saves_path;
/// Re-exports the savestate directory.
pub const savestates_path = _shared.savestates_path;
/// Re-exports the BIOS directory.
pub const bios_path = _shared.bios_path;
/// Re-exports the launcher log directory.
pub const logs_path = _shared.logs_path;
/// Re-exports the Argon data directory.
pub const data_path = _shared.data_path;
/// Re-exports the installed system directory.
pub const system_path = _shared.system_path;
/// Re-exports the emulator PID file path.
pub const emulator_pid_file = _shared.emulator_pid_file;
/// Re-exports the runner sleep-ready marker path.
pub const sleep_ready_tmpfs_path = _shared.sleep_ready_tmpfs_path;
/// Re-exports the launcher singleton lock path.
pub const launcher_lock_path = _shared.launcher_lock_path;
/// Re-exports the shutdown-request publication lock path.
pub const shutdown_request_lock_path = _shared.shutdown_request_lock_path;
/// Re-exports the transient brightness value path.
pub const brightness_tmpfs_path = _shared.brightness_tmpfs_path;
/// Re-exports the transient volume value path.
pub const volume_tmpfs_path = _shared.volume_tmpfs_path;
/// Re-exports the transient battery value path.
pub const battery_tmpfs_path = _shared.battery_tmpfs_path;
/// Re-exports the transient charging state path.
pub const charging_tmpfs_path = _shared.charging_tmpfs_path;
/// Re-exports the transient internal-mute state path.
pub const internal_audio_mute_tmpfs_path = _shared.internal_audio_mute_tmpfs_path;
/// Re-exports the transient shutdown-request path.
pub const shutdown_requested_tmpfs_path = _shared.shutdown_requested_tmpfs_path;
/// Re-exports the shutdown-request staging path.
pub const shutdown_requested_staging_tmpfs_path = _shared.shutdown_requested_staging_tmpfs_path;
/// Identifies persistent brightness state.
pub const brightness_persist_path = _shared.data_path ++ "/brightness";
/// Identifies persistent volume state.
pub const volume_persist_path = _shared.data_path ++ "/volume";
/// Re-exports the browse-mode persistence path.
pub const browse_mode_path = _shared.browse_mode_path;
/// Re-exports the last-game persistence path.
pub const last_game_path = _shared.last_game_path;
/// Re-exports the latest-autosave persistence path.
pub const last_autosave_path = _shared.last_autosave_path;
/// Re-exports the recents persistence path.
pub const recents_path = _shared.recents_path;

/// Names the release profile this build belongs to.
pub const profile_id: []const u8 = "armv7-neon-gnueabihf-glibc217";

/// Identifies Mini Flip hall-sensor sysfs node.
pub const hall_sensor_sysfs = "/sys/devices/soc0/soc/soc:hall-mh248/hallvalue";

/// Identifies Mini Flip brightness control node.
pub const brightness_path = "/sys/class/pwm/pwmchip0/pwm0/duty_cycle";

/// Identifies Mini Flip ALSA card directory.
pub const alsa_card_dir = "/proc/asound";

/// Identifies the Mini Flip mixer executable.
pub const amixer_path = "/usr/bin/amixer";

/// Identifies Mini Flip power-management executable.
pub const axp_test_path = "/customer/app/axp_test";

/// Names the device for diagnostics.
pub const device_display_name: []const u8 = "MINI FLIP";

/// Exposes the SigmaStar PLL clock controls.
pub const cpu_clock = @import("flip_cpu_clock.zig");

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
pub const ui_scale_setting_key = "ui_scale";

/// Re-exports the held-key query.
pub const isKeyHeld = _shared.isKeyHeld;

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

const display = @import("display/display.zig");
const flip_display_rotator = @import("flip/flip_display_rotator.zig");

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
