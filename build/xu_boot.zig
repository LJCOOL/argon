//! Registers host checks, the static `argon-xu-init` binary and the device test kit
//! for the Magicx XU Mini M stock post-sysroot hook boot chain.
const std = @import("std");

/// Adds the `xu-boot-tests` step (attached to the aggregate `test` step), the
/// `argon-xu-init` step installing the static aarch64 init, and the `xu-kit` step
/// that writes the card-root device test kit to `dist/xu`. Returns the init so
/// packaging can stage it.
pub fn register(b: *std.Build) *std.Build.Step.Compile {
    const step = b.step("xu-boot-tests", "Run XU Mini M boot chain host tests");
    const unit = b.addTest(.{ .root_module = b.createModule(.{
        .root_source_file = b.path("src/boot/xu/init_test.zig"),
        .target = b.graph.host,
    }) });
    step.dependOn(&b.addRunArtifact(unit).step);
    if (b.top_level_steps.get("test")) |test_step| test_step.step.dependOn(step);

    const exe = b.addExecutable(.{
        .name = "argon-xu-init",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/boot/xu/main.zig"),
            .target = b.resolveTargetQuery(.{
                .cpu_arch = .aarch64,
                .os_tag = .linux,
                .abi = .musl,
                .cpu_model = .{ .explicit = &std.Target.aarch64.cpu.cortex_a35 },
            }),
            .optimize = .ReleaseSmall,
            .strip = true,
        }),
        .linkage = .static,
    });
    const init_step = b.step("argon-xu-init", "Build the XU Mini M init");
    init_step.dependOn(&b.addInstallArtifact(exe, .{}).step);

    const kit = b.addUpdateSourceFiles();
    kit.addCopyFileToSource(exe.getEmittedBin(), "dist/xu/boot/argon-xu-init");
    kit.addCopyFileToSource(b.path("bootstrap/argon-xu-start"), "dist/xu/boot/argon-xu-start");
    kit.addCopyFileToSource(b.path("bootstrap/argon-supervisor"), "dist/xu/boot/argon-supervisor");
    kit.addCopyFileToSource(b.path("bootstrap/xu/post-sysroot.sh"), "dist/xu/boot/xu/post-sysroot.sh");
    kit.addCopyFileToSource(b.path("bootstrap/xu/argon-xu-probe.sh"), "dist/xu/boot/xu/argon-xu-probe.sh");
    kit.addCopyFileToSource(b.path("bootstrap/xu/Install Argon.sh"), "dist/xu/ports/Install Argon.sh");
    b.step("xu-kit", "Write the XU Mini M device test kit to dist/xu").dependOn(&kit.step);

    // Throwaway RGA spike, copied to the card by hand (boot/xu/rga-spike); never packaged.
    const spike = b.addExecutable(.{
        .name = "rga-spike",
        .root_module = b.createModule(.{
            .root_source_file = b.path("tools/xu/rga_spike.zig"),
            .target = b.resolveTargetQuery(.{
                .cpu_arch = .aarch64,
                .os_tag = .linux,
                .abi = .gnu,
                .glibc_version = .{ .major = 2, .minor = 17, .patch = 0 },
                .cpu_model = .{ .explicit = &std.Target.aarch64.cpu.cortex_a35 },
            }),
            .optimize = .ReleaseFast,
            .strip = true,
        }),
    });
    b.step("xu-rga-spike", "Build the throwaway XU RGA rotate spike").dependOn(&b.addInstallArtifact(spike, .{}).step);
    return exe;
}
