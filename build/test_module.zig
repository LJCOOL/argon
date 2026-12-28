//! Creates sibling test roots while preserving implementation module settings.

const std = @import("std");

/// Copies build settings and dependency owners into a separate test entry point.
pub fn create(b: *std.Build, source: *std.Build.Module, path: std.Build.LazyPath) *std.Build.Module {
    const module = b.allocator.create(std.Build.Module) catch @panic("OOM");
    module.* = source.*;
    module.root_source_file = path;
    module.cached_graph = .{ .modules = &.{}, .names = &.{} };
    module.import_table = .empty;
    for (source.import_table.keys(), source.import_table.values()) |name, dependency| {
        module.addImport(name, dependency);
    }
    return module;
}
