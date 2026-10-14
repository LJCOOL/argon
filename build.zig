//! Selects build configuration and coordinates application and tooling commands.

const std = @import("std");
const modules = @import("build/modules.zig");
const tests = @import("build/tests.zig");
const cores = @import("build/cores.zig");
const boot = @import("build/boot.zig");
const package = @import("build/package.zig");

/// Registers application builds, host checks, core commands, and release packaging.
pub fn build(b: *std.Build) void {
    const Device = modules.Device;
    const device = b.option(Device, "device", "Target device") orelse .flip;
    const version = b.option([]const u8, "version", "Release version") orelse "0.0.0";

    const build_options = b.addOptions();
    build_options.addOption(Device, "device", device);

    const target = b.resolveTargetQuery(.{
        .cpu_arch = .arm,
        .os_tag = .linux,
        .abi = .gnueabihf,
        .glibc_version = .{ .major = 2, .minor = 17, .patch = 0 },
        .cpu_model = .{ .explicit = &std.Target.arm.cpu.cortex_a7 },
    });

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
    const production = modules.createProduction(b, config);
    b.installArtifact(production.launcher);
    b.installArtifact(production.updater);
    const host = tests.register(b, config);
    cores.register(b, config, host.aggregate);
    const tools = package.createTools(b, config);
    package.register(b, config, production, tools, host);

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

    const scale_neon_target_test = b.step("scale-neon-target-test", "Compile the ARM NEON scaler comparison harness");
    scale_neon_target_test.dependOn(&production.scale_neon_harness.step);
}
