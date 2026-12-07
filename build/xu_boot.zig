//! Registers host checks and the initramfs /init for the Magicx XU Mini M boot chain.
const std = @import("std");

/// Adds the `xu-boot-tests` step (attached to the aggregate `test` step) and
/// the `argon-xu-init` step installing the static aarch64 /init.
pub fn register(b: *std.Build) void {
    const step = b.step("xu-boot-tests", "Run XU Mini M boot chain host tests");
    for ([_][]const u8{ "src/boot/xu/cards_test.zig", "src/boot/xu/init_test.zig", "src/boot/xu/probe_test.zig" }) |path| {
        const unit = b.addTest(.{ .root_module = b.createModule(.{
            .root_source_file = b.path(path),
            .target = b.graph.host,
        }) });
        step.dependOn(&b.addRunArtifact(unit).step);
    }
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
    const init_step = b.step("argon-xu-init", "Build the XU Mini M initramfs /init");
    init_step.dependOn(&b.addInstallArtifact(exe, .{}).step);
}
