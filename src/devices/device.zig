//! Selects device and re-exports shared paths.

const build_ops = @import("build_options");
const ConfigType = @import("config.zig");

/// Re-exports the optional-hardware flags shape.
pub const Capabilities = ConfigType.Capabilities;
/// Re-exports the compile-time device configuration shape.
pub const DeviceConfig = ConfigType.DeviceConfig;

/// Re-exports both sticks' direction codes.
pub const StickKeys = ConfigType.StickKeys;
/// Re-exports both sticks' scaled positions.
pub const StickPositions = ConfigType.StickPositions;

/// Selects values for the active target.
pub const config: DeviceConfig = switch (build_ops.device) {
    .flip => @import("flip.zig").config,
    .brick => @import("brick.zig").config,
    .xu_mini_m => @import("xu_mini_m.zig").config,
};

/// Re-exports the panel orientation enumeration.
pub const PanelOrientation = ConfigType.PanelOrientation;
/// Maps logical pixels to physical panel order for a build-time orientation.
pub const panel_order = @import("panel_order.zig");
/// Owns the framebuffer and puts upright logical frames on the panel in its orientation.
pub const display = @import("display/display.zig");
/// Selects the display type for this device's panel orientation.
pub const device_display = display.Display(config.panel_orientation);
/// Returns the device's hardware rotator, or null when the display copies on the CPU.
pub const displayRotator = _hw.displayRotator;
/// Reads the analog sticks' current positions; null without sticks or when the gamepad is unreadable.
pub fn readSticks() ?StickPositions {
    if (comptime @hasDecl(_hw, "readSticks")) return _hw.readSticks();
    return null;
}
/// Releases the gamepad that `readSticks` opened; no-op without one.
pub fn closeSticks() void {
    if (comptime @hasDecl(_hw, "closeSticks")) _hw.closeSticks();
}
/// Opens the configured framebuffer as this device's display.
pub fn openDisplay() display.Error!device_display {
    if (sharedScreen()) |screen| return device_display.openFb(screen, displayRotator());
    // display-owner-exception: the device module is the display factory
    return device_display.open(config.fb_device, displayRotator());
}
/// Opens the configured framebuffer after asking the driver for `page_count` pages.
pub fn openDisplayPaged(page_count: u32) display.Error!device_display {
    if (sharedScreen()) |screen| return device_display.openFb(screen, displayRotator());
    // display-owner-exception: the device module is the display factory
    return device_display.openPaged(config.fb_device, displayRotator(), page_count);
}
/// Returns the device's process-wide screen when it has one (the XU's DRM pages), else null.
pub fn sharedScreen() ?display.Fb {
    if (comptime @hasDecl(_hw, "displayScreen")) return _hw.displayScreen();
    return null;
}
/// Lets this process (the launcher) use the device's shared screen; other processes stay on fbdev.
pub fn useSharedScreen() void {
    if (comptime @hasDecl(_hw, "useDisplayScreen")) _hw.useDisplayScreen();
}
/// Hands the panel back from the device's shared screen at process exit; no-op without one.
pub fn closeDisplayScreen() void {
    if (comptime @hasDecl(_hw, "closeDisplayScreen")) _hw.closeDisplayScreen();
}

/// Runs in the power daemon: when `owner` holds the panel through a shared screen, waits for it to
/// play the power-off animation there and release the panel. Null on devices without a shared screen.
pub fn awaitOwnerAnimation(owner: @import("std").os.linux.pid_t) ?struct { name: []const u8, played: bool } {
    if (comptime !@hasDecl(_hw, "requestScreenHandBack")) return null;
    const outcome = _hw.requestScreenHandBack(owner);
    return .{ .name = @tagName(outcome), .played = outcome == .handed_back };
}
comptime {
    // Compile the display's device path on every target before its callers migrate to it.
    if (@import("builtin").os.tag == .linux) {
        _ = &openDisplay;
        _ = &openDisplayPaged;
    }
}

/// Describes frames in device-neutral terms for the frame presenter.
pub const frame_request = @import("frame_request.zig");

const _outputs = switch (build_ops.device) {
    .flip => @import("flip_outputs.zig"),
    // ALSA audio and display-engine runner frames; the launcher draws through the CPU fallback.
    .brick => @import("brick_outputs.zig"),
    // CPU framebuffer presenters that rotate into the quarter-turned panel, and ALSA audio.
    .xu_mini_m => @import("xu_mini_m_outputs.zig"),
};
/// Selects the launcher frame presenter for the build.
pub const Presenter = _outputs.Presenter;
/// Selects the presenter frame-submission descriptor.
pub const PresenterSubmitInfo = _outputs.PresenterSubmitInfo;
/// Selects the presenter per-frame slot lease.
pub const PresenterLease = _outputs.PresenterLease;
/// Selects the presenter frame-completion report.
pub const PresenterCompletion = _outputs.PresenterCompletion;
/// Selects the runner frame composition backend.
pub const FramePresenter = _outputs.FramePresenter;
/// Selects the runner audio output.
pub const AudioSink = _outputs.AudioSink;
/// Selects the display-memory allocator for artwork.
pub const DisplayMemory = _outputs.DisplayMemory;

/// Names the output members a device must provide; `requireAll` checks them in full.
pub const output_contract = @import("output_contract.zig");
comptime {
    output_contract.require("FramePresenter", FramePresenter, &output_contract.frame_presenter);
    output_contract.require("AudioSink", AudioSink, &output_contract.audio_sink);
}

const _shared = @import("shared.zig");
/// Resolves files in the selected versioned release.
pub const release_paths = @import("release_paths");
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
/// Re-exports the browse-mode persistence path.
pub const browse_mode_path = _shared.browse_mode_path;
/// Re-exports the last-game persistence path.
pub const last_game_path = _shared.last_game_path;
/// Re-exports the latest-autosave persistence path.
pub const last_autosave_path = _shared.last_autosave_path;
/// Re-exports the recents persistence path.
pub const recents_path = _shared.recents_path;
/// Re-exports the root-level update archive path.
pub const update_archive_path = _shared.update_archive_path;
/// Re-exports durable update transaction state.
pub const update_dir_path = _shared.update_dir_path;
/// Re-exports the update staging directory.
pub const update_staging_path = _shared.update_staging_path;
/// Re-exports the update rollback directory.
pub const update_rollback_path = _shared.update_rollback_path;
/// Re-exports quarantined update archives.
pub const update_rejected_path = _shared.update_rejected_path;
/// Re-exports the update transaction journal.
pub const update_transaction_path = _shared.update_transaction_path;
/// Re-exports the installed release version record.
pub const update_installed_version_path = _shared.update_installed_version_path;
/// Re-exports the successful-boot marker.
/// Re-exports the update status record.
pub const update_status_path = _shared.update_status_path;

const _hw = switch (build_ops.device) {
    .flip => @import("flip.zig"),
    .brick => @import("brick.zig"),
    .xu_mini_m => @import("xu_mini_m.zig"),
};
/// Re-exports the release profile this build belongs to.
pub const profile_id = _hw.profile_id;
/// Re-exports the device hall-sensor control path.
pub const hall_sensor_sysfs = _hw.hall_sensor_sysfs;
/// Re-exports the device brightness control path.
pub const brightness_path = _hw.brightness_path;
/// Re-exports the device ALSA card directory.
pub const alsa_card_dir = _hw.alsa_card_dir;
/// Re-exports the device mixer executable path.
pub const amixer_path = _hw.amixer_path;
/// Re-exports the device power-management test path.
pub const axp_test_path = _hw.axp_test_path;
/// Re-exports the device display name.
pub const device_display_name = _hw.device_display_name;
/// Re-exports the CPU PLL clock controls.
pub const cpu_clock = _hw.cpu_clock;
/// Re-exports the speaker amplifier enable operation.
pub const enableSpeakerAmp = _hw.enableSpeakerAmp;
/// Re-exports the battery charge file, empty when the battery is read through `axp_test_path`.
pub const battery_capacity_path = _hw.battery_capacity_path;
/// Selects the kernel suspend control file; empty when the device cannot suspend.
pub const suspend_state_path = _hw.suspend_state_path;
/// Re-exports the battery status file.
pub const battery_status_path = _hw.battery_status_path;
/// Re-exports the headphone jack read operation.
pub const readHeadphonePlugged = _hw.readHeadphonePlugged;
/// Re-exports the held-key query.
pub const isKeyHeld = _hw.isKeyHeld;
/// Re-exports the settings key that stores the UI scale.
pub const ui_scale_setting_key = _hw.ui_scale_setting_key;
/// Re-exports the persistent brightness value path.
pub const brightness_persist_path = _hw.brightness_persist_path;
/// Re-exports the persistent volume value path.
pub const volume_persist_path = _hw.volume_persist_path;
/// Re-exports the input setup run once at launcher start.
pub const input = _hw.input;
