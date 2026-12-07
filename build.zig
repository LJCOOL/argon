//! Selects build configuration and coordinates application and tooling commands.

const std = @import("std");
const modules = @import("build/modules.zig");
const tests = @import("build/tests.zig");
const boot = @import("build/boot.zig");
const package = @import("build/package.zig");
const device_profiles = @import("build/device_profiles.zig");
const brick_probe = @import("build/brick_probe.zig");
const xu_boot = @import("build/xu_boot.zig");
const savestate_roundtrip = @import("build/savestate_roundtrip.zig");

/// Registers application builds, host checks, core commands, and release packaging.
pub fn build(b: *std.Build) void {
    const Device = modules.Device;
    const device = b.option(Device, "device", "Target device") orelse .flip;
    const version = b.option([]const u8, "version", "Release version") orelse "0.0.0";

    const build_options = b.addOptions();
    build_options.addOption(Device, "device", device);

    const profile = device_profiles.profileFor(device);
    const target = b.resolveTargetQuery(profile.targetQuery());

    const optimize = b.standardOptimizeOption(.{});

    const host_z2d_dep = b.dependency("z2d", .{ .target = b.graph.host, .optimize = optimize });
    const host_z2d_mod = host_z2d_dep.module("z2d");
    const z2d_dep = b.dependency("z2d", .{ .target = target, .optimize = optimize });
    const config = modules.Config{
        .device = device,
        .target = target,
        .optimize = optimize,
        .version = version,
        .build_options = build_options,
        .z2d = z2d_dep.module("z2d"),
        .host_z2d = host_z2d_mod,
    };
    boot.register(b, target, optimize);
    brick_probe.register(b);
    savestate_roundtrip.register(b);
    const production = modules.createProduction(b, config);
    b.installArtifact(production.launcher);
    b.installArtifact(production.updater);
    const host = tests.register(b, config);
    const xu_init = xu_boot.register(b);
    const tools = package.createTools(b, config);

    // A release carries every device, whichever one -Ddevice installs.
    var releases: std.EnumArray(Device, modules.Production) = undefined;
    for (std.enums.values(Device)) |release_device| {
        if (release_device == device) {
            releases.set(release_device, production);
            continue;
        }
        const release_options = b.addOptions();
        release_options.addOption(Device, "device", release_device);
        const release_target = b.resolveTargetQuery(device_profiles.profileFor(release_device).targetQuery());
        var release_config = config;
        release_config.device = release_device;
        release_config.target = release_target;
        release_config.build_options = release_options;
        release_config.z2d = b.dependency("z2d", .{ .target = release_target, .optimize = optimize }).module("z2d");
        releases.set(release_device, modules.createProduction(b, release_config));
    }
    package.register(b, config, releases, tools, host, xu_init);

    const atlas_gen = b.addExecutable(.{
        .name = "gen_atlas",
        .root_module = b.createModule(.{
            .root_source_file = b.path("tools/gen_atlas.zig"),
            .target = b.graph.host,
            .optimize = optimize,
            .link_libc = true,
        }),
    });

    atlas_gen.root_module.addImport("z2d", host_z2d_mod);

    b.installArtifact(atlas_gen);

    const atlas_step = b.step("atlas", "Generate font atlas files in src/ui/assets/");
    const run_atlas = b.addRunArtifact(atlas_gen);
    run_atlas.addArg("src/ui/assets/");
    atlas_step.dependOn(&run_atlas.step);

    const run_msg = b.addSystemCommand(&.{ "sh", "-c", "echo 'argon is an ARM binary and cannot run on the host. Build with: zig build -Doptimize=ReleaseFast, then copy zig-out/bin/argon to the device (e.g. /mnt/SDCARD/argon) and launch it there.'; exit 1" });
    const run_step = b.step("run", "Explain how to copy the build to the device (cannot run on host)");
    run_step.dependOn(&run_msg.step);

    const scale_neon_target_test = b.step("scale-neon-target-test", "Build and install the ARM NEON scaler comparison harness");
    scale_neon_target_test.dependOn(&b.addInstallArtifact(production.scale_neon_harness, .{}).step);

    // Lays out an SD-card root whose boot updater benchmarks the scaler.
    const scale_neon_bench = b.step("scale-neon-bench-sd", "Install an SD-card .tmp_update that runs and logs the NEON scaler harness");
    scale_neon_bench.dependOn(&b.addInstallArtifact(production.scale_neon_harness, .{
        .dest_dir = .{ .override = .{ .custom = "scale-neon-sd/.tmp_update" } },
    }).step);
    scale_neon_bench.dependOn(&b.addInstallFile(b.path("tools/scale_neon_bench/updater"), "scale-neon-sd/.tmp_update/updater").step);
}
