//! Names the XU Mini M. The build and the device module both read this file, so it has no imports.

/// Identifies the device in the build, matching its `-Ddevice` name.
pub const id: []const u8 = "xu_mini_m";
/// Names the release profile this device's binaries belong to.
pub const profile_id: []const u8 = "aarch64-a35-gnu-glibc217";
/// Names the device on screen and in diagnostics.
pub const display_name: [:0]const u8 = "XU MINI M";
/// Keeps this device's saved levels and UI scale apart from other devices' on a shared card.
pub const storage_tag: ?[]const u8 = "xu_mini_m";
