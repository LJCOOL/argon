//! Owns shared storage and transient-state paths.

const std = @import("std");
const linux = std.os.linux;

/// Identifies the mounted SD-card root.
pub const sdcard_path = "/mnt/SDCARD";
/// Identifies the ROM collection directory.
pub const roms_path = sdcard_path ++ "/Roms";
/// Identifies the system collection directory.
pub const systems_path = sdcard_path ++ "/.systems";
/// Holds user system packages dropped onto the SD card.
pub const systems_user_path = sdcard_path ++ "/Systems";
/// Holds user themes added to the SD card root.
pub const themes_user_file = sdcard_path ++ "/themes.toml";
/// Holds per-system overlay overrides in `<TAG>/<W>x<H>.<mode>.png` files.
pub const overlays_user_path = sdcard_path ++ "/Overlays";
/// Identifies the saved-game directory.
pub const saves_path = sdcard_path ++ "/Saves";
/// Identifies the savestate directory.
pub const savestates_path = sdcard_path ++ "/.data/savestates";
/// Identifies the BIOS directory.
pub const bios_path = sdcard_path ++ "/Bios";
/// Identifies the launcher log directory.
pub const logs_path = sdcard_path ++ "/.logs";
/// Identifies the Argon data directory.
pub const data_path = sdcard_path ++ "/.data";
/// Identifies the installed system directory.
pub const system_path = sdcard_path ++ "/.system";

/// Identifies the transient emulator PID file.
pub const emulator_pid_file = "/tmp/argon-emulator.pid";
/// Identifies the transient launcher singleton lock.
pub const launcher_lock_path = "/tmp/argon-launcher.lock";
/// Identifies the shutdown-request publication lock.
pub const shutdown_request_lock_path = "/tmp/argon-shutdown-request.lock";
/// Identifies transient brightness state.
pub const brightness_tmpfs_path = "/tmp/argon-brightness";
/// Identifies transient volume state.
pub const volume_tmpfs_path = "/tmp/argon-volume";
/// Identifies transient battery state.
pub const battery_tmpfs_path = "/tmp/argon-battery";
/// Identifies transient charging state.
pub const charging_tmpfs_path = "/tmp/argon-charging";
/// Identifies transient internal-mute state.
pub const internal_audio_mute_tmpfs_path = "/tmp/argon-internal-audio-mute";

/// Identifies the transient shutdown request.
pub const shutdown_requested_tmpfs_path = "/tmp/argon-shutdown-requested";
/// Identifies the shutdown-request staging path.
pub const shutdown_requested_staging_tmpfs_path = "/tmp/argon-shutdown-requested.tmp";

/// Identifies persistent brightness state.
pub const brightness_persist_path = data_path ++ "/brightness";
/// Identifies persistent volume state.
pub const volume_persist_path = data_path ++ "/volume";
/// Identifies persistent browse-mode state.
pub const browse_mode_path = data_path ++ "/browse_mode";
/// Identifies the last-game persistence file.
pub const last_game_path = data_path ++ "/last_game";
/// Identifies the latest-autosave persistence file.
pub const last_autosave_path = data_path ++ "/last_autosave";
/// Identifies the recents persistence file.
pub const recents_path = data_path ++ "/recents";

/// Identifies the root-level update archive.
pub const update_archive_path = sdcard_path ++ "/argon.zip";
/// Identifies durable update transaction state.
pub const update_dir_path = sdcard_path ++ "/.updates";
/// Identifies the update staging directory.
pub const update_staging_path = update_dir_path ++ "/staging";
/// Identifies the update rollback directory.
pub const update_rollback_path = update_dir_path ++ "/rollback";
/// Identifies quarantined update archives.
pub const update_rejected_path = update_dir_path ++ "/rejected";
/// Identifies the update transaction journal.
pub const update_transaction_path = update_dir_path ++ "/transaction";
/// Identifies the installed release version record.
pub const update_installed_version_path = update_dir_path ++ "/installed-version";
/// Identifies the update status record.
pub const update_status_path = update_dir_path ++ "/status";

/// Reports whether evdev key `code` is currently held on `fd`; false when the query fails.
pub fn isKeyHeld(fd: i32, code: u16) bool {
    const key_max = 0x2ff;
    var bits = [_]u8{0} ** (key_max / 8 + 1);
    if (code > key_max) return false;
    // EVIOCGKEY(len) = _IOC(_IOC_READ, 'E', 0x18, len)
    const req: u32 = (2 << 30) | (@as(u32, bits.len) << 16) | ('E' << 8) | 0x18;
    const rc: isize = @bitCast(linux.ioctl(fd, req, @intFromPtr(&bits)));
    if (rc < 0) return false;
    return bits[code / 8] & (@as(u8, 1) << @intCast(code % 8)) != 0;
}
