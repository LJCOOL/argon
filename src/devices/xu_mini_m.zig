//! Defines XU Mini M hardware paths.

const Config = @import("config.zig");
const _shared = @import("shared.zig");
const linux = @import("std").os.linux;
const evdev = @import("linux_input/evdev.zig");

/// Supplies the XU Mini M hardware configuration.
pub const config = Config.DeviceConfig{
    .screen_width = 640,
    .screen_height = 480,
    .default_ui_scale = 2,
    .bytes_per_pixel = 4,
    .fb_device = "/dev/fb0",
    // The merged "Argon Input" device that `input.start` publishes.
    .input_device = "/tmp/argon-input",
    // The 480x640 portrait panel shows the 640x480 logical screen a quarter turn clockwise; the display applies it.
    .panel_orientation = .rotated_90,
    .device_display_name = "XU MINI M",
    .capabilities = .{
        // "rockchip,rk817-codec Headphones" reports SW_HEADPHONE_INSERT, inverted (see `pluggedFromSwitches`).
        .headphone_jack = true,
        // The codec's Playback Path boots OFF; the backend's writeMuteGpio routes it once the jack state is known.
        .speaker_amp = false,
        .lid_sensor = false,
        .overclock = false,
        .rgb_lights = false,
        .suspend_to_ram = false,
    },

    // GO-Super Gamepad codes from the device probe; the merger emits these (see xu_mini_m/input_layout.zig).
    .KEY_L = 310,
    .KEY_L2 = 313,
    .KEY_R2 = 312,
    .KEY_R = 311,
    // From the stock device tree's "rg351-keys" gpio-keys node.
    .KEY_VOL_UP = 115,
    .KEY_VOL_DOWN = 114,
    // BTN_TRIGGER_HAPPY1.
    .KEY_MENU = 704,
    // The merger turns the hat into these d-pad keys.
    .KEY_UP = 544,
    .KEY_RIGHT = 547,
    .KEY_DOWN = 545,
    .KEY_LEFT = 546,
    .KEY_X = 307,
    .KEY_A = 308,
    .KEY_B = 305,
    .KEY_Y = 304,
    .KEY_SELECT = 314,
    .KEY_START = 315,
    .KEY_POWER = 116,
    // Unused BTN_TRIGGER_HAPPY codes the merger emits for stick pushes.
    .stick_keys = .{
        .left = .{ .up = 736, .down = 737, .left = 738, .right = 739 },
        .right = .{ .up = 740, .down = 741, .left = 742, .right = 743 },
    },
};

/// Names the release profile this build belongs to.
pub const profile_id: []const u8 = "aarch64-a35-gnu-glibc217";

/// Is empty: the XU Mini M has no lid sensor.
pub const hall_sensor_sysfs = "";

/// Selects the backlight level node (max_brightness 100).
pub const brightness_path = "/sys/class/backlight/backlight/brightness";

/// Identifies the ALSA card directory.
pub const alsa_card_dir = "/proc/asound";

/// Identifies the mixer executable.
pub const amixer_path = "/usr/bin/amixer";

/// Is empty: the XU Mini M has no power-management test executable.
pub const axp_test_path = "";

/// Names the device for diagnostics.
pub const device_display_name: []const u8 = "XU MINI M";

/// Exposes cpufreq clock limits; the PLL overclock path is unsupported.
pub const cpu_clock = @import("xu_mini_m_cpu_clock.zig");

/// Does nothing: the backend routes the codec output (see `audio.writeMuteGpio`).
pub fn enableSpeakerAmp() void {}

/// Names the battery charge file (percent).
pub const battery_capacity_path = "/sys/class/power_supply/battery/capacity";
/// Is empty: this device does not suspend.
pub const suspend_state_path = "";
/// Names the battery status file.
pub const battery_status_path = "/sys/class/power_supply/battery/status";

const jack_name = "rockchip,rk817-codec Headphones";
var jack_path_buf: [32]u8 = undefined;
var jack_path: ?[:0]const u8 = null;

/// Reads the jack switch; null when the jack device or its switch state is unreadable.
pub fn readHeadphonePlugged() ?bool {
    if (jack_path == null) jack_path = evdev.findByName(jack_name, &jack_path_buf);
    const path = jack_path orelse return null;
    const rc: isize = @bitCast(linux.open(path, .{ .ACCMODE = .RDONLY, .NONBLOCK = true, .CLOEXEC = true }, 0));
    if (rc < 0) {
        jack_path = null;
        return null;
    }
    const fd: i32 = @intCast(rc);
    defer _ = linux.close(fd);
    const bits = evdev.switchBits(fd) orelse return null;
    return pluggedFromSwitches(bits);
}

/// Decodes the jack state from the evdev switch bitmap.
pub fn pluggedFromSwitches(bits: [8]u8) bool {
    // SW_HEADPHONE_INSERT is bit 2. The device tree inverts the detect pin, so the switch clears on insertion.
    return bits[0] & (1 << 2) == 0;
}

/// Keeps XU Mini M brightness apart from other devices' on a shared card.
pub const brightness_persist_path = _shared.data_path ++ "/brightness-xu_mini_m";
/// Keeps XU Mini M volume apart from other devices' on a shared card.
pub const volume_persist_path = _shared.data_path ++ "/volume-xu_mini_m";

/// Keeps the XU Mini M UI scale apart in the shared settings file.
pub const ui_scale_setting_key = "ui_scale_xu_mini_m";

/// Re-exports the held-key query.
pub const isKeyHeld = _shared.isKeyHeld;

const sticks = @import("linux_input/sticks.zig");
const stick_retry_ms = 1000;
var stick_fd: i32 = -1;
var stick_retry_at_ms: i64 = 0;

/// Reads both sticks' current positions from the gamepad, which stays open until `closeSticks`.
/// Null when the gamepad is missing; a lookup repeats at most once a second.
pub fn readSticks() ?Config.StickPositions {
    const layout = comptime input.xu_layout.layout;
    if (stick_fd < 0 and !openSticks(layout)) return null;
    var positions: [4]i16 = undefined;
    for (layout.sticks.?.axes(), &positions) |axis, *position| {
        const state = evdev.readAxis(stick_fd, axis.code) orelse {
            closeSticks();
            return null;
        };
        position.* = sticks.scale(state, axis.invert);
    }
    return .{ .left_x = positions[0], .left_y = positions[1], .right_x = positions[2], .right_y = positions[3] };
}

/// Closes the gamepad `readSticks` opened.
pub fn closeSticks() void {
    if (stick_fd >= 0) _ = linux.close(stick_fd);
    stick_fd = -1;
}

fn openSticks(comptime layout: @import("linux_input/input_translate.zig").Layout) bool {
    var ts: linux.timespec = undefined;
    _ = linux.clock_gettime(.MONOTONIC, &ts);
    const now_ms = @as(i64, ts.sec) * 1000 + @divTrunc(@as(i64, ts.nsec), 1_000_000);
    if (now_ms < stick_retry_at_ms) return false;
    stick_retry_at_ms = now_ms + stick_retry_ms;
    const name = comptime for (layout.sources) |s| {
        if (s.source == .player) break s.name;
    } else unreachable;
    var path_buf: [32]u8 = undefined;
    const path = evdev.findByName(name, &path_buf) orelse return false;
    const rc: isize = @bitCast(linux.open(path, .{ .ACCMODE = .RDONLY, .NONBLOCK = true, .CLOEXEC = true }, 0));
    if (rc < 0) return false;
    stick_fd = @intCast(rc);
    return true;
}

/// Merges the XU Mini M input devices into one device at `config.input_device`.
pub const input = struct {
    const merger = @import("linux_input/input_merger.zig");
    const xu_layout = @import("xu_mini_m/input_layout.zig");

    /// Starts the merger with the XU Mini M's sources and key codes.
    pub fn start() error{InputUnavailable}!void {
        return merger.start(xu_layout.layout);
    }
};

const rga_rotator = @import("xu_mini_m/rga_rotator.zig");
/// Holds the process's RGA rotator; it opens `/dev/rga` on the first quarter-turn present.
pub var display_rotator: rga_rotator.RgaRotator = .{};

/// Returns the RGA quarter-turn rotator; it falls back to the CPU when `/dev/rga` is unusable.
pub fn displayRotator() ?@import("display/display.zig").Rotator {
    return display_rotator.rotator();
}

const drm_screen = @import("xu_mini_m/drm_screen.zig");
const fb_mod = @import("fb");

/// Tracks the process-wide DRM screen: opened on first use, never retried after a failure.
pub const ScreenState = enum { untried, active, unavailable };
pub var screen_state: ScreenState = .untried;
var screen: drm_screen.DrmScreen = undefined;
/// Set by the launcher only; the power daemon and updater processes keep drawing to fbdev.
pub var screen_wanted = false;

/// Lets this process take the panel over with the DRM screen on its next display open.
pub fn useDisplayScreen() void {
    screen_wanted = true;
}

/// Returns the three-page DRM screen every display in this process shares, opening it on the first
/// call; null when DRM is unavailable, in which case displays use fbdev as before.
pub fn displayScreen() ?@import("display/display.zig").Fb {
    switch (screen_state) {
        .active => return screen.fb(),
        .unavailable => return null,
        .untried => if (!screen_wanted) return null,
    }
    screen_state = .unavailable;
    if (comptime @import("builtin").os.tag != .linux) return null;
    screen = drm_screen.DrmScreen.open(drm_screen.DrmScreen.systemOps()) catch return null;
    screen_state = .active;
    return screen.fb();
}

/// Runs in the power daemon: when `owner` holds the panel through DRM, waits for it to play the
/// power-off animation and release the panel.
pub fn requestScreenHandBack(owner: linux.pid_t) drm_screen.HandBack {
    if (comptime @import("builtin").os.tag != .linux) return .not_held;
    var target = owner;
    return drm_screen.askHandBack(drm_screen.DrmScreen.systemOps(), .{ .context = &target, .signalFn = signalOwner, .sleepFn = sleepMs });
}

/// SIGUSR1 is the launcher's notification latch: it ends an idle input wait, so the frame loop polls
/// the power worker and sees the power-off at once.
fn signalOwner(context: *anyopaque) bool {
    const owner: *const linux.pid_t = @ptrCast(@alignCast(context));
    return @as(isize, @bitCast(linux.kill(owner.*, linux.SIG.USR1))) >= 0;
}

fn sleepMs(_: *anyopaque, ms: u32) void {
    const req: linux.timespec = .{ .sec = 0, .nsec = @intCast(ms * 1_000_000) };
    _ = linux.nanosleep(&req, null);
}

/// Blanks the fbdev page and hands scanout back to it, then frees the DRM screen; no-op when inactive.
pub fn closeDisplayScreen() void {
    if (screen_state != .active) return;
    clearFbdev();
    screen.close();
    screen_state = .unavailable;
}

/// Clears fbdev's page to black so no stale frame shows when scanout returns to it.
fn clearFbdev() void {
    // display-owner-exception: the XU device module blanks fbdev before handing scanout back from DRM
    const raw = linux.open(config.fb_device, .{ .ACCMODE = .RDWR, .CLOEXEC = true }, 0);
    if (@as(isize, @bitCast(raw)) < 0) return;
    const fd: i32 = @intCast(raw);
    defer _ = linux.close(fd);
    var fixed: fb_mod.FbFixScreenInfo = undefined;
    if (@as(isize, @bitCast(linux.ioctl(fd, fb_mod.FBIOGET_FSCREENINFO, @intFromPtr(&fixed)))) < 0 or fixed.smem_len == 0) return;
    const map = linux.mmap(null, fixed.smem_len, .{ .READ = true, .WRITE = true }, .{ .TYPE = .SHARED }, fd, 0);
    if (map >= @import("std").math.maxInt(usize) - 4095) return;
    const bytes: [*]u8 = @ptrFromInt(map);
    @memset(bytes[0..fixed.smem_len], 0);
    _ = linux.munmap(bytes, fixed.smem_len);
}
