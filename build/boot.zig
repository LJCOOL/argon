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
    const helper_tests = b.addSystemCommand(&.{ "python3", "bootstrap/early_helper_test.py", "bootstrap/argon-early-start" });
    b.step("early-helper-tests", "Verify direct early supervisor dispatch").dependOn(&helper_tests.step);
    const runtime_tests = b.addSystemCommand(&.{ "python3", "bootstrap/early_runtime_test.py" });
    b.step("early-runtime-tests", "Check fast command polling and two-second timeout").dependOn(&runtime_tests.step);
    const early_only_tests = b.addSystemCommand(&.{ "python3", "bootstrap/early_only_test.py" });
    b.step("early-only-tests", "Verify permanent stock blocking and early-only launch").dependOn(&early_only_tests.step);
    const module_tests = b.addSystemCommand(&.{ "python3", "bootstrap/early_module_test.py" });
    b.step("early-module-tests", "Verify module dispatch lifetime at the kernel boundary").dependOn(&module_tests.step);
    const overlay_tests = b.addSystemCommand(&.{ "python3", "tools/make_early_boot_overlay_test.py" });
    b.step("early-overlay-tests", "Verify experimental archive validation").dependOn(&overlay_tests.step);
    const module_dir = b.option([]const u8, "early-module-dir", "Verified early module output directory") orelse "bootstrap/early-module/artifacts";
    const overlay = b.addSystemCommand(&.{ "python3", "tools/make_early_boot_overlay.py", "--module-dir", module_dir, "--blocker", "bootstrap/argon-stock-block" });
    const supervisor_path = b.option([]const u8, "early-supervisor", "Reviewed early supervisor preserving local settings") orelse "bootstrap/argon-supervisor";
    overlay.addArgs(&.{ "--supervisor", supervisor_path, "--helper", "bootstrap/argon-early-start", "--output", "dist/early-boot/argon-early-only-boot.zip" });
    b.step("early-boot-overlay", "Assemble the early-only SD overlay").dependOn(&overlay.step);
}
