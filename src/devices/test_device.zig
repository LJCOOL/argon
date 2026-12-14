//! Supplies host-test device values and paths.

const Config = @import("config.zig");
/// Resolves files in the selected versioned release.
pub const release_paths = @import("release_paths");

/// Re-exports the panel orientation enumeration.
pub const PanelOrientation = Config.PanelOrientation;
/// Maps logical pixels to physical panel order for a build-time orientation.
pub const panel_order = @import("panel_order.zig");
/// Owns the framebuffer and puts upright logical frames on the panel in its orientation.
pub const display = @import("display/display.zig");
/// Selects the display type for this device's panel orientation.
pub const device_display = display.Display(config.panel_orientation);
/// Has no hardware rotator: host tests use the display's CPU copy.
pub fn displayRotator() ?display.Rotator {
    return null;
}
/// Opens the configured framebuffer as this device's display.
pub fn openDisplay() display.Error!device_display {
    return device_display.open(config.fb_device, displayRotator());
}
/// Opens the configured framebuffer after asking the driver for `page_count` pages.
pub fn openDisplayPaged(page_count: u32) display.Error!device_display {
    return device_display.openPaged(config.fb_device, displayRotator(), page_count);
}

/// Has no shared screen: host displays map the configured framebuffer.
pub fn sharedScreen() ?display.Fb {
    return null;
}
/// Has no shared screen to enable.
pub fn useSharedScreen() void {}
/// Has no shared screen to hand back.
pub fn closeDisplayScreen() void {}

/// Describes frames in device-neutral terms for the frame presenter.
pub const frame_request = @import("frame_request.zig");

const outputs = @import("host_outputs.zig");
/// Resolves the inert launcher presenter stub for host tests.
pub const Presenter = outputs.Presenter;
/// Resolves the presenter frame-submission descriptor.
pub const PresenterSubmitInfo = outputs.PresenterSubmitInfo;
/// Resolves the presenter per-frame slot lease.
pub const PresenterLease = outputs.PresenterLease;
/// Resolves the presenter frame-completion report.
pub const PresenterCompletion = outputs.PresenterCompletion;
/// Resolves the runner frame composition backend.
pub const FramePresenter = outputs.FramePresenter;
/// Resolves the runner audio output.
pub const AudioSink = outputs.AudioSink;
/// Resolves the display-memory allocator for artwork.
pub const DisplayMemory = outputs.DisplayMemory;

const output_contract = @import("output_contract.zig");
comptime {
    output_contract.requireAll(Presenter, PresenterLease, PresenterSubmitInfo, PresenterCompletion, FramePresenter, AudioSink, DisplayMemory);
}

/// Re-exports both sticks' direction codes.
pub const StickKeys = Config.StickKeys;
/// Re-exports both sticks' scaled positions.
pub const StickPositions = Config.StickPositions;
/// Simulated stick positions for host tests; null means the gamepad is unreadable.
pub var test_sticks: ?StickPositions = null;
/// Returns the simulated stick positions.
pub fn readSticks() ?StickPositions {
    return test_sticks;
}
/// Has no gamepad to release.
pub fn closeSticks() void {}

/// Re-exports configuration shape for host tests.
pub const DeviceConfig = Config.DeviceConfig;

/// Supplies deterministic settings for host tests.
pub const config = DeviceConfig{
    .screen_width = 752,
    .screen_height = 560,
    .default_ui_scale = 2,
    .bytes_per_pixel = 4,
    .fb_device = "/dev/fb0",
    .input_device = "/dev/input/event0",
    .panel_orientation = .rotated_180,
    .device_display_name = "TEST HOST",
    .capabilities = .{
        .headphone_jack = false,
        .speaker_amp = false,
        .lid_sensor = false,
        .overclock = false,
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
    .stick_keys = .{
        .left = .{ .up = 736, .down = 737, .left = 738, .right = 739 },
        .right = .{ .up = 740, .down = 741, .left = 742, .right = 743 },
    },
};

/// Identifies the host-test SD-card root.
pub const sdcard_path = "/mnt/SDCARD";
/// Identifies the host-test ROM collection.
pub const roms_path = sdcard_path ++ "/Roms";
/// Identifies the host-test system collection.
pub const systems_path = sdcard_path ++ "/.systems";
/// Holds user system packages dropped onto the SD card.
pub const systems_user_path = sdcard_path ++ "/Systems";
/// Holds user themes added to the SD card root.
pub const themes_user_file = sdcard_path ++ "/themes.toml";
/// Holds per-system overlay overrides in `<TAG>/<W>x<H>.<mode>.png` files.
pub const overlays_user_path = sdcard_path ++ "/Overlays";
/// Identifies the host-test saved-game directory.
pub const saves_path = sdcard_path ++ "/Saves";
/// Identifies the host-test savestate directory.
pub const savestates_path = sdcard_path ++ "/.data/savestates";
/// Identifies the host-test BIOS directory.
pub const bios_path = sdcard_path ++ "/Bios";
/// Identifies the host-test log directory.
pub const logs_path = sdcard_path ++ "/.logs";
/// Identifies the host-test data directory.
pub const data_path = sdcard_path ++ "/.data";
/// Identifies the host-test system directory.
pub const system_path = sdcard_path ++ "/.system";
/// Identifies the host-test emulator PID file.
pub const emulator_pid_file = "/tmp/argon-emulator.pid";
pub const sleep_ready_tmpfs_path = "/tmp/argon-sleep-ready";
/// Identifies the host-test launcher singleton lock.
pub const launcher_lock_path = "/tmp/argon-launcher.lock";
/// Identifies the host-test shutdown-request publication lock.
pub const shutdown_request_lock_path = "/tmp/argon-shutdown-request.lock";
/// Identifies transient host-test brightness state.
pub const brightness_tmpfs_path = "/tmp/argon-brightness";
/// Identifies transient host-test volume state.
pub const volume_tmpfs_path = "/tmp/argon-volume";
/// Identifies transient host-test battery state.
pub const battery_tmpfs_path = "/tmp/argon-battery";
/// Identifies transient host-test charging state.
pub const charging_tmpfs_path = "/tmp/argon-charging";
/// Identifies transient host-test internal-mute state.
pub const internal_audio_mute_tmpfs_path = "/tmp/argon-internal-audio-mute";
/// Identifies the host-test shutdown request.
pub const shutdown_requested_tmpfs_path = "/tmp/argon-shutdown-requested";
/// Identifies the host-test shutdown staging path.
pub const shutdown_requested_staging_tmpfs_path = "/tmp/argon-shutdown-requested.tmp";
/// Identifies persistent host-test brightness state.
pub const brightness_persist_path = data_path ++ "/brightness";
/// Identifies persistent host-test volume state.
pub const volume_persist_path = data_path ++ "/volume";
/// Identifies persistent host-test browse mode.
pub const browse_mode_path = data_path ++ "/browse_mode";
/// Identifies the host-test last-game file.
pub const last_game_path = data_path ++ "/last_game";
/// Identifies the host-test latest-autosave file.
pub const last_autosave_path = data_path ++ "/last_autosave";
/// Identifies the host-test recents file.
pub const recents_path = data_path ++ "/recents";
/// Identifies the host-test update archive.
pub const update_archive_path = sdcard_path ++ "/argon.zip";
/// Identifies host-test update state.
pub const update_dir_path = sdcard_path ++ "/.updates";
/// Identifies host-test update staging.
pub const update_staging_path = update_dir_path ++ "/staging";
/// Identifies host-test update rollback.
pub const update_rollback_path = update_dir_path ++ "/rollback";
/// Identifies host-test rejected archives.
pub const update_rejected_path = update_dir_path ++ "/rejected";
/// Identifies host-test transaction state.
pub const update_transaction_path = update_dir_path ++ "/transaction";
/// Identifies host-test installed version state.
pub const update_installed_version_path = update_dir_path ++ "/installed-version";
/// Identifies host-test boot acknowledgement.
/// Identifies host-test update status.
pub const update_status_path = update_dir_path ++ "/status";
/// Identifies the host-test hall-sensor node.
pub const hall_sensor_sysfs = "/sys/devices/soc0/soc/soc:hall-mh248/hallvalue";
/// Identifies the host-test brightness control node.
pub const brightness_path = "/sys/class/pwm/pwmchip0/pwm0/duty_cycle";
/// Identifies the host-test ALSA card directory.
pub const alsa_card_dir = "/proc/asound";
/// Identifies the host-test mixer executable.
pub const amixer_path = "/usr/bin/amixer";
/// Identifies the host-test power-management executable.
pub const axp_test_path = "/customer/app/axp_test";
/// Names the host-test device in diagnostics.
pub const device_display_name: []const u8 = "TEST HOST";
/// Names the release profile the host test device stands in for.
pub const profile_id: []const u8 = "armv7-neon-gnueabihf-glibc217";

/// Exposes the CPU clock helpers for host tests.
pub const cpu_clock = @import("flip_cpu_clock.zig");

/// Has nothing to start: host tests read one simulated input device.
pub const input = struct {
    /// Returns at once.
    pub fn start() error{InputUnavailable}!void {}
};

/// Does nothing on the host.
pub fn enableSpeakerAmp() void {}

/// Is empty: this device reads its battery through `axp_test_path`.
pub const battery_capacity_path = "";
pub const suspend_state_path = "";
/// Is empty: this device reads its battery through `axp_test_path`.
pub const battery_status_path = "";

/// Names the settings key that stores the UI scale.
pub const ui_scale_setting_key = "ui_scale";

/// Reports no headphone line on the host.
pub fn readHeadphonePlugged() ?bool {
    return null;
}

/// Simulated held key for host tests; null means no key is held.
pub var test_held_key: ?u16 = null;

/// Reports whether `code` matches the simulated held key.
pub fn isKeyHeld(fd: i32, code: u16) bool {
    _ = fd;
    return test_held_key == code;
}

test "host device declares no optional hardware" {
    try @import("std").testing.expectEqual(@as(?bool, null), readHeadphonePlugged());
    try @import("std").testing.expect(!config.capabilities.overclock);
    try @import("std").testing.expect(!config.capabilities.headphone_jack);
    try @import("std").testing.expect(!config.capabilities.speaker_amp);
    try @import("std").testing.expect(!config.capabilities.lid_sensor);
    try @import("std").testing.expect(!config.capabilities.rgb_lights);
    try @import("std").testing.expect(!config.capabilities.suspend_to_ram);
    enableSpeakerAmp();
    try @import("std").testing.expectEqual(error{InputUnavailable}!void, @typeInfo(@TypeOf(input.start)).@"fn".return_type.?);
}
