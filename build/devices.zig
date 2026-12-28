//! Describes each supported device to the build: its compile target, start script and private modules.

const std = @import("std");
const modules = @import("modules.zig");
const identities = .{
    @import("../src/devices/flip/identity.zig"),
    @import("../src/devices/brick/identity.zig"),
    @import("../src/devices/xu_mini_m/identity.zig"),
};

/// Selects the supported device configuration.
pub const Device = enum { flip, brick, xu_mini_m };

/// Describes how to compile application and core code for one device.
pub const Profile = struct {
    /// Identifies the device; equals its `Device` tag.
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
pub fn profileFor(device: Device) Profile {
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
    for (std.enums.values(Device)) |device| {
        if (!std.mem.eql(u8, @tagName(device), profileFor(device).device_id)) @compileError("identity.zig names another device than " ++ @tagName(device));
    }
}

/// Names the modules one executable's device module is built from.
pub const Wiring = struct {
    b: *std.Build,
    target: std.Build.ResolvedTarget,
    optimize: std.builtin.OptimizeMode,
    /// Receives the device's private imports.
    device: *std.Build.Module,
    log: *std.Build.Module,
    fb: *std.Build.Module,
    /// Is null for the updater, which draws without presenters or audio.
    launcher: ?Launcher,

    /// Names the modules only the launcher's presenters, audio and backend use.
    pub const Launcher = struct {
        backend: *std.Build.Module,
        z2d: *std.Build.Module,
        art_frame_plan: *std.Build.Module,
        display_effect: *std.Build.Module,
        presenter_types: *std.Build.Module,
        audio_periods: *std.Build.Module,
    };

    fn module(self: Wiring, spec: modules.ModuleSpec) *std.Build.Module {
        return modules.appModule(self.b, self.target, self.optimize, spec);
    }
};

/// Returns the module root of the device's hardware controls.
pub fn backendRoot(b: *std.Build, device: Device) []const u8 {
    return b.fmt("src/devices/{s}/backend.zig", .{@tagName(device)});
}

/// Adds the modules only `device` uses, so no other device's build graph contains them.
pub fn wire(device: Device, w: Wiring) void {
    switch (device) {
        .flip => wireFlip(w),
        .brick => wireBrick(w),
        // Its presenters are shared code inside the device module.
        .xu_mini_m => {},
    }
}

fn wireFlip(w: Wiring) void {
    // The updater needs MI GFX too: it turns frames onto the upside-down panel.
    const gfx_backend = w.module(.{ .root = "src/devices/flip/flip_gfx_backend.zig", .libc = true, .imports = &.{
        .{ .name = "device", .module = w.device },
        .{ .name = "log", .module = w.log },
    } });
    w.device.addImport("flip_gfx_backend", gfx_backend);
    const launcher = w.launcher orelse return;
    w.device.addImport("flip_gfx_presenter", w.module(.{ .root = "src/devices/flip/flip_gfx_presenter.zig", .libc = true, .imports = &.{
        .{ .name = "device", .module = w.device },
        .{ .name = "fb", .module = w.fb },
        .{ .name = "flip_gfx_backend", .module = gfx_backend },
        .{ .name = "art_frame_plan", .module = launcher.art_frame_plan },
        .{ .name = "z2d", .module = launcher.z2d },
        .{ .name = "presenter_types", .module = launcher.presenter_types },
        .{ .name = "log", .module = w.log },
    } }));
    w.device.addImport("flip_gfx", w.module(.{ .root = "src/devices/flip/flip_gfx.zig", .libc = true, .imports = &.{
        .{ .name = "flip_gfx_queue", .module = w.module(.{ .root = "src/devices/flip/flip_gfx_queue.zig" }) },
        .{ .name = "source_lease", .module = w.module(.{ .root = "src/runner/rom/source_lease.zig" }) },
        .{ .name = "display_effect", .module = launcher.display_effect },
        .{ .name = "flip_gfx_backend", .module = gfx_backend },
        .{ .name = "device", .module = w.device },
        .{ .name = "fb", .module = w.fb },
        .{ .name = "log", .module = w.log },
        .{ .name = "presenter_types", .module = launcher.presenter_types },
    } }));
    w.device.addImport("flip_ao", w.module(.{ .root = "src/devices/flip/flip_ao.zig", .libc = true, .imports = &.{
        .{ .name = "audio_periods", .module = launcher.audio_periods },
        .{ .name = "log", .module = w.log },
    } }));
}

fn wireBrick(w: Wiring) void {
    const launcher = w.launcher orelse return;
    // One module for disp.zig, shared by the backend and the presenters.
    const disp = w.module(.{ .root = "src/devices/brick/disp.zig" });
    launcher.backend.addImport("brick_disp", disp);
    w.device.addImport("brick_disp", disp);
    // The presenters load the GPU libraries and read ARGON_* settings through libc.
    w.device.link_libc = true;
}
