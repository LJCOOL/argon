//! Maps each supported device to its compile target and core build settings.

const std = @import("std");
const modules = @import("modules.zig");
const identities = .{
    @import("../src/devices/flip/identity.zig"),
    @import("../src/devices/brick/identity.zig"),
    @import("../src/devices/xu_mini_m/identity.zig"),
};

/// Describes how to compile application and core code for one device.
pub const Profile = struct {
    /// Identifies the device; equals its `modules.Device` tag.
    device_id: []const u8,
    /// Names the release profile directory.
    id: []const u8,
    /// Names the script that starts Argon from stock firmware and sets its profile; null uses the supervisor's default.
    start_script: ?[]const u8,
    /// Selects the CPU architecture.
    cpu_arch: std.Target.Cpu.Arch,
    /// Selects the CPU model.
    cpu_model: *const std.Target.Cpu.Model,
    /// Selects the ABI.
    abi: std.Target.Abi,
    /// Selects the minimum supported glibc.
    glibc_version: std.SemanticVersion,
    /// Names the zig `-target` string used for core builds.
    core_target: []const u8,
    /// Lists C flags that enable SIMD and the float ABI.
    simd_cflags: []const []const u8,
    /// Names the C compiler flag that tunes code for the CPU.
    cpu_cflag: []const u8,

    /// Returns the target query for this profile.
    pub fn targetQuery(self: Profile) std.Target.Query {
        return .{
            .cpu_arch = self.cpu_arch,
            .os_tag = .linux,
            .abi = self.abi,
            .glibc_version = self.glibc_version,
            .cpu_model = .{ .explicit = self.cpu_model },
        };
    }
};

/// Returns the build profile for the selected device.
pub fn profileFor(device: modules.Device) Profile {
    return switch (device) {
        .flip => .{
            .device_id = identities[0].id,
            .id = identities[0].profile_id,
            .start_script = null,
            .cpu_arch = .arm,
            .cpu_model = &std.Target.arm.cpu.cortex_a7,
            .abi = .gnueabihf,
            .glibc_version = .{ .major = 2, .minor = 17, .patch = 0 },
            .core_target = "arm-linux-gnueabihf.2.17.0",
            .simd_cflags = &.{ "-mfpu=neon-vfpv4", "-mfloat-abi=hard", "-marm" },
            .cpu_cflag = "-mcpu=cortex_a7",
        },
        .brick => .{
            .device_id = identities[1].id,
            .id = identities[1].profile_id,
            .start_script = "bootstrap/argon-brick-hook",
            .cpu_arch = .aarch64,
            .cpu_model = &std.Target.aarch64.cpu.cortex_a53,
            .abi = .gnu,
            .glibc_version = .{ .major = 2, .minor = 17, .patch = 0 },
            .core_target = "aarch64-linux-gnu.2.17.0",
            .simd_cflags = &.{},
            .cpu_cflag = "-mcpu=cortex_a53",
        },
        .xu_mini_m => .{
            .device_id = identities[2].id,
            .id = identities[2].profile_id,
            .start_script = "bootstrap/argon-xu-start",
            .cpu_arch = .aarch64,
            .cpu_model = &std.Target.aarch64.cpu.cortex_a35,
            .abi = .gnu,
            .glibc_version = .{ .major = 2, .minor = 17, .patch = 0 },
            .core_target = "aarch64-linux-gnu.2.17.0",
            .simd_cflags = &.{},
            .cpu_cflag = "-mcpu=cortex_a35",
        },
    };
}

comptime {
    for (std.enums.values(modules.Device)) |device| {
        if (!std.mem.eql(u8, @tagName(device), profileFor(device).device_id)) @compileError("identity.zig names another device than " ++ @tagName(device));
    }
}
