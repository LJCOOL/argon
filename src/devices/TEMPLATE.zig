//! Provides device configuration placeholders.
















const Config = @import("config.zig");



/// Supplies placeholder display, input, keycode values.
pub const config = Config.DeviceConfig{

    .screen_width = ???, // e.g. 752 (pixels)
    .screen_height = ???,
    .bytes_per_pixel = ???,
    .fb_device = ???,
    .input_device = ???,
    .panel_orientation = ???, // .upright, .rotated_180, .rotated_90 or .rotated_270; quarter turns make the physical fb `h` by `w`
    .device_display_name = ???,
    .capabilities = .{
        .headphone_jack = ???,
        .speaker_amp = ???,
        .lid_sensor = ???,
        .overclock = ???,
        .rgb_lights = false,
        .suspend_to_ram = false,
    },




    .KEY_L = ???,
    .KEY_L2 = ???,
    .KEY_R2 = ???,
    .KEY_R = ???,
    .KEY_VOL_UP = ???,
    .KEY_VOL_DOWN = ???,
    .KEY_MENU = ???,
    .KEY_UP = ???,
    .KEY_RIGHT = ???,
    .KEY_DOWN = ???,
    .KEY_LEFT = ???,
    .KEY_X = ???,
    .KEY_A = ???,
    .KEY_B = ???,
    .KEY_Y = ???,
    .KEY_SELECT = ???,
    .KEY_START = ???,
    .KEY_POWER = ???,
    // Set to the codes the input merger emits for stick pushes when the device has analog sticks.
    .stick_keys = null,
};









/// Identifies the placeholder hall-sensor sysfs node.
pub const hall_sensor_sysfs: []const u8 = ???;



/// Identifies the placeholder brightness control path.
pub const brightness_path: []const u8 = ???;



/// Identifies the placeholder ALSA card directory.
pub const alsa_card_dir: []const u8 = ???;


/// Identifies the placeholder mixer executable path.
pub const amixer_path: []const u8 = ???;


/// Identifies the placeholder power-management executable.
pub const axp_test_path: []const u8 = ???;


/// Names the placeholder device for diagnostics.
pub const device_display_name: []const u8 = ???;

/// Names the placeholder release profile, matching `device_profiles.Profile.id`.
pub const profile_id: []const u8 = ???;



/// Exposes the placeholder CPU clock controls; reuse or replace the SigmaStar helpers.
pub const cpu_clock = ???;

/// Enables the placeholder speaker amplifier; called only when `capabilities.speaker_amp` is true.
pub fn enableSpeakerAmp() void {
    ???;
}

/// Names the placeholder power-supply capacity file, or "" to read the battery through `axp_test_path`.
pub const battery_capacity_path = ???;
/// Names the kernel suspend control file, or "" when `capabilities.suspend_to_ram` is false.
pub const suspend_state_path = "";
/// Names the placeholder power-supply status file, or "".
pub const battery_status_path = ???;

/// Reads the placeholder headphone line; null when unreadable or absent.
pub fn readHeadphonePlugged() ?bool {
    return ???;
}

/// Names the placeholder persistent brightness file; keep it apart from other devices' on a shared card.
pub const brightness_persist_path = ???;
/// Names the placeholder persistent volume file.
pub const volume_persist_path = ???;

/// Names the placeholder settings key for the UI scale; keep it apart from other devices' on a shared card.
pub const ui_scale_setting_key = ???;

/// Reports whether the key `code` is currently held on input fd `fd`.
pub fn isKeyHeld(fd: i32, code: u16) bool {
    return ???;
}

/// Prepares `config.input_device` once at launcher start; return at once when the hardware already has one input device.
pub const input = struct {
    /// Starts the placeholder input setup.
    pub fn start() error{InputUnavailable}!void {
        ???;
    }
};

/// Supplies the placeholder launcher presenter; see `output_contract.launcher_presenter`.
pub const Presenter = ???;
/// Supplies the placeholder presenter submission descriptor.
pub const PresenterSubmitInfo = ???;
/// Supplies the placeholder presenter slot lease.
pub const PresenterLease = ???;
/// Supplies the placeholder presenter completion report.
pub const PresenterCompletion = ???;
/// Supplies the placeholder runner frame presenter; see `output_contract.frame_presenter`.
pub const FramePresenter = ???;
/// Supplies the placeholder runner audio output; see `output_contract.audio_sink`.
pub const AudioSink = ???;
/// Supplies the placeholder artwork display memory; see `output_contract.display_memory`.
pub const DisplayMemory = ???;

/// Supplies the hardware rotator the display prefers over its CPU copy, or null when the panel needs none
/// or the device has no rotation hardware; see `display/display.zig` `Rotator`.
pub fn displayRotator() ?@import("display/display.zig").Rotator {
    return ???;
}

comptime {
    _ = @typeInfo(Config.DeviceConfig);
}
