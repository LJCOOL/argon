//! Defines XU Mini M hardware paths.

const Config = @import("../config.zig");
const paths = @import("../paths.zig");
const identity = @import("identity.zig");
const linux = @import("std").os.linux;
const evdev = @import("../linux_input/evdev.zig");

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
    .device_display_name = identity.display_name,
    .capabilities = .{
        // "rockchip,rk817-codec Headphones" reports SW_HEADPHONE_INSERT, inverted (see `jack`).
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

/// Identifies the device.
pub const id = identity.id;
/// Names the release profile this build belongs to.
pub const profile_id = identity.profile_id;

/// Is empty: the XU Mini M has no lid sensor.
pub const hall_sensor_sysfs = "";

/// Identifies the ALSA card directory.
pub const alsa_card_dir = "/proc/asound";

/// Is empty: the XU Mini M has no power-management test executable.
pub const axp_test_path = "";

/// Names the device for diagnostics.
pub const device_display_name: []const u8 = identity.display_name;

/// Exposes inert clock controls; the RK3326 has no SigmaStar PLL.
pub const cpu_clock = @import("../common/no_overclock.zig");

/// Does nothing: the backend routes the codec output (see `audio.writeMuteGpio`).
pub fn enableSpeakerAmp() void {}

/// Names the battery charge file (percent).
pub const battery_capacity_path = "/sys/class/power_supply/battery/capacity";
/// Is empty: this device does not suspend.
pub const suspend_state_path = "";
/// Names the battery status file.
pub const battery_status_path = "/sys/class/power_supply/battery/status";

// The device tree inverts the detect pin, so the switch clears on insertion.
const jack = @import("../linux_input/jack.zig").Jack(evdev.SystemOps, .{ .name = "rockchip,rk817-codec Headphones", .inverted = true });
/// Reads the jack switch; null when the jack device or its switch state is unreadable.
pub const readHeadphonePlugged = jack.read;

/// Keeps XU Mini M brightness apart from other devices' on a shared card.
pub const brightness_persist_path = paths.levelPath("brightness", identity.storage_tag);
/// Keeps XU Mini M volume apart from other devices' on a shared card.
pub const volume_persist_path = paths.levelPath("volume", identity.storage_tag);

/// Keeps the XU Mini M UI scale apart in the shared settings file.
pub const ui_scale_setting_key = paths.uiScaleKey(identity.storage_tag);

/// Re-exports the held-key query.
pub const isKeyHeld = @import("../linux_input/held_key.zig").isKeyHeld;

/// Reads the analog sticks from the gamepad, which stays open until `close`.
pub const sticks = @import("../linux_input/stick_reader.zig").StickReader(evdev.SystemOps, input.xu_layout.layout);

/// Merges the XU Mini M input devices into one device at `config.input_device`.
pub const input = struct {
    const merger = @import("../linux_input/input_merger.zig");
    const xu_layout = @import("input_layout.zig");

    /// Starts the merger with the XU Mini M's sources and key codes.
    pub fn start() error{InputUnavailable}!void {
        return merger.start(xu_layout.layout);
    }
};

const rga_rotator = @import("rga_rotator.zig");
/// Holds the process's RGA rotator; it opens `/dev/rga` on the first quarter-turn present.
pub var display_rotator: rga_rotator.RgaRotator = .{};

/// Returns the RGA quarter-turn rotator; it falls back to the CPU when `/dev/rga` is unusable.
pub fn displayRotator() ?@import("../display/display.zig").Rotator {
    return display_rotator.rotator();
}

const drm_screen = @import("drm_screen.zig");
const hand_back = @import("../hand_back.zig");
const fb_mod = @import("fb");

/// Tracks the process-wide DRM screen: opened on first use, never retried after a failure.
pub const ScreenState = enum { untried, active, unavailable };
pub var screen_state: ScreenState = .untried;
var screen: drm_screen.DrmScreen = undefined;
/// Set by the launcher only; the power daemon and updater processes keep drawing to fbdev.
pub var screen_wanted = false;

/// Owns the panel through DRM for the whole launcher process.
pub const shared_screen = struct {
    /// Lets this process take the panel over with the DRM screen on its next display open.
    pub fn use() void {
        screen_wanted = true;
    }

    /// Returns the three-page DRM screen every display in this process shares, opening it on the first
    /// call; null when DRM is unavailable, in which case displays use fbdev as before.
    pub fn current() ?@import("../display/display.zig").Fb {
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

    /// Blanks the fbdev page and hands scanout back to it, then frees the DRM screen; no-op when inactive.
    pub fn close() void {
        if (screen_state != .active) return;
        clearFbdev();
        screen.close();
        screen_state = .unavailable;
    }

    /// Runs in the power daemon: when `owner` holds the panel through DRM, waits for it to play the
    /// power-off animation and release the panel.
    pub fn take(owner: linux.pid_t, _: hand_back.LogFn) hand_back.HandBack {
        var target = owner;
        return drm_screen.askHandBack(drm_screen.DrmScreen.systemOps(), .{ .context = &target, .signalFn = signalOwner, .sleepFn = sleepMs });
    }
};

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

/// Selects the presenters, audio output and artwork memory.
pub const outputs = @import("outputs.zig");
