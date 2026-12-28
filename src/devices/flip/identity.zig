//! Names the Mini Flip. The build and the device module both read this file, so it has no imports.

/// Identifies the device in the build, matching its `-Ddevice` name.
pub const id: []const u8 = "flip";
/// Names the release profile this device's binaries belong to.
pub const profile_id: []const u8 = "armv7-neon-gnueabihf-glibc217";
/// Names the device on screen and in diagnostics.
pub const display_name: [:0]const u8 = "MINI FLIP";
/// Is null: the first device keeps the untagged names.
pub const storage_tag: ?[]const u8 = null;
