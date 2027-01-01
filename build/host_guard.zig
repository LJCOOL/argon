//! Stops macOS from building Argon and points to ./dev.

const std = @import("std");
const Step = std.Build.Step;

const message = "Argon builds on Linux. Run this through ./dev, for example: ./dev zig build test";

/// Makes every registered step fail when run on macOS. Call it after all other steps exist.
///
/// Configuration still succeeds, because the Zig language server evaluates build.zig on the
/// developer's own machine to find modules.
pub fn register(b: *std.Build) void {
    if (b.graph.host.result.os.tag != .macos) return;
    const fail = &b.addFail(message).step;
    var seen: std.AutoArrayHashMapUnmanaged(*Step, void) = .empty;
    for (b.top_level_steps.values()) |top_level| add(b, &seen, &top_level.step);
    var index: usize = 0;
    while (index < seen.count()) : (index += 1) {
        const step = seen.keys()[index];
        for (step.dependencies.items) |dependency| add(b, &seen, dependency);
        // Libraries linked through modules join the graph only after configuration.
        if (step.cast(Step.Compile)) |compile| {
            for (compile.getCompileDependencies(true)) |linked| add(b, &seen, &linked.step);
        }
    }
    for (seen.keys()) |step| switch (step.id) {
        .top_level, .compile, .run => step.dependOn(fail),
        else => {},
    };
}

fn add(b: *std.Build, seen: *std.AutoArrayHashMapUnmanaged(*Step, void), step: *Step) void {
    seen.put(b.allocator, step, {}) catch @panic("OOM");
}
