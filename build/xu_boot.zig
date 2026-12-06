//! Registers host checks for the Magicx XU Mini M boot chain.
const std = @import("std");

/// Adds the `xu-boot-tests` step and makes the aggregate `test` step depend on it.
pub fn register(b: *std.Build) void {
    const unit = b.addTest(.{ .root_module = b.createModule(.{
        .root_source_file = b.path("src/boot/xu/cards_test.zig"),
        .target = b.graph.host,
    }) });
    const step = b.step("xu-boot-tests", "Run XU Mini M boot chain host tests");
    step.dependOn(&b.addRunArtifact(unit).step);
    if (b.top_level_steps.get("test")) |test_step| test_step.step.dependOn(step);
}
