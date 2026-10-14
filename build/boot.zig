//! Registers experimental startup coordination builds and host checks.
const std = @import("std");

/// Adds isolated coordinator binaries and process integration checks.
pub fn register(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode) void {
    const unit = b.addTest(.{ .root_module = b.createModule(.{
        .root_source_file = b.path("src/boot/ownership_test.zig"),
        .target = b.graph.host,
        .optimize = optimize,
    }) });
    const unit_step = b.step("boot-coordination-tests", "Check startup completion validation");
    unit_step.dependOn(&b.addRunArtifact(unit).step);
    const native = b.addExecutable(.{ .name = "argon-boot-host", .root_module = b.createModule(.{
        .root_source_file = b.path("src/boot/main.zig"),
        .target = b.graph.host,
        .optimize = optimize,
        .link_libc = true,
    }) });
    const integration = b.addSystemCommand(&.{ "python3", "bootstrap/early_boot_test.py" });
    integration.addFileArg(native.getEmittedBin());
    b.step("boot-integration-tests", "Exercise native startup ownership and signals").dependOn(&integration.step);
    const arm = b.addExecutable(.{ .name = "argon-boot", .root_module = b.createModule(.{
        .root_source_file = b.path("src/boot/main.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    }) });
    b.step("boot-coordinator", "Build the experimental ARM startup coordinator").dependOn(&b.addInstallArtifact(arm, .{}).step);
}
