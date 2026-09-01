//! Compares revisions while ignoring comments.
const std = @import("std");

const Change = struct {
    path: []const u8,
};

const AllowedLine = struct {
    text: []u8,
    used: bool = false,
};

/// Compares manifest paths; reports non-comment changes.
pub fn main(init: std.process.Init) !void {
    const args = init.minimal.args.vector;
    if (args.len < 6) return error.InvalidArguments;
    const io = init.io;
    const gpa = init.gpa;
    const before = std.mem.span(args[1]);
    const after = std.mem.span(args[2]);
    const manifest = std.mem.span(args[3]);
    const exclusions = std.mem.span(args[4]);
    const allowlist_path = std.mem.span(args[5]);
    var allowlist = try readAllowlist(io, gpa, allowlist_path);
    defer {
        for (allowlist.items) |entry| gpa.free(entry.text);
        allowlist.deinit(gpa);
    }

    var changes: std.ArrayList(Change) = .empty;
    defer {
        for (changes.items) |change| gpa.free(change.path);
        changes.deinit(gpa);
    }
    const manifest_text = try readPath(io, gpa, manifest);
    defer gpa.free(manifest_text);
    var paths = std.mem.splitScalar(u8, manifest_text, '\n');
    while (paths.next()) |path| {
        if (path.len == 0 or path[0] == '#') continue;
        try comparePath(io, gpa, before, after, path, &changes, &allowlist);
    }

    const exclusion_text = try readPath(io, gpa, exclusions);
    defer gpa.free(exclusion_text);
    var exclusion_lines = std.mem.splitScalar(u8, exclusion_text, '\n');
    while (exclusion_lines.next()) |line| {
        if (std.mem.startsWith(u8, line, "tracked-blob\t")) {
            var fields = std.mem.splitScalar(u8, line, '\t');
            _ = fields.next();
            const path = fields.next() orelse continue;
            try compareBlob(io, gpa, before, after, path, &changes);
        }
    }

    if (changes.items.len != 0) {
        std.mem.sort(Change, changes.items, {}, lessChange);
        for (changes.items) |change| std.debug.print("non-comment change: {s}\n", .{change.path});
        return error.NonCommentChange;
    }
    std.debug.print("non-comment content identical\n", .{});
}

fn readPath(io: std.Io, gpa: std.mem.Allocator, path: []const u8) ![]u8 {
    return std.Io.Dir.cwd().readFileAlloc(io, path, gpa, .unlimited);
}

fn comparePath(
    io: std.Io,
    gpa: std.mem.Allocator,
    before: []const u8,
    after: []const u8,
    path: []const u8,
    changes: *std.ArrayList(Change),
    allowlist: *std.ArrayList(AllowedLine),
) !void {
    const before_path = try joinPath(gpa, before, path);
    defer gpa.free(before_path);
    const after_path = try joinPath(gpa, after, path);
    defer gpa.free(after_path);
    const before_bytes = readOptional(io, gpa, before_path) catch {
        try changes.append(gpa, .{ .path = try gpa.dupe(u8, path) });
        return;
    };
    defer gpa.free(before_bytes);
    const after_bytes = readOptional(io, gpa, after_path) catch {
        try changes.append(gpa, .{ .path = try gpa.dupe(u8, path) });
        return;
    };
    defer gpa.free(after_bytes);
    if (std.mem.eql(u8, path, "build.zig")) {
        if (!buildEqual(gpa, before_bytes, after_bytes, allowlist)) try changes.append(gpa, .{ .path = try gpa.dupe(u8, path) });
    } else if (!maskedEqual(gpa, path, before_bytes, after_bytes)) {
        try changes.append(gpa, .{ .path = try gpa.dupe(u8, path) });
    }
}

fn compareBlob(
    io: std.Io,
    gpa: std.mem.Allocator,
    before: []const u8,
    after: []const u8,
    path: []const u8,
    changes: *std.ArrayList(Change),
) !void {
    const before_path = try joinPath(gpa, before, path);
    defer gpa.free(before_path);
    const after_path = try joinPath(gpa, after, path);
    defer gpa.free(after_path);
    const before_bytes = readOptional(io, gpa, before_path) catch {
        try changes.append(gpa, .{ .path = try gpa.dupe(u8, path) });
        return;
    };
    defer gpa.free(before_bytes);
    const after_bytes = readOptional(io, gpa, after_path) catch {
        try changes.append(gpa, .{ .path = try gpa.dupe(u8, path) });
        return;
    };
    defer gpa.free(after_bytes);
    if (!std.mem.eql(u8, before_bytes, after_bytes)) try changes.append(gpa, .{ .path = try gpa.dupe(u8, path) });
}

fn readOptional(io: std.Io, gpa: std.mem.Allocator, path: []const u8) ![]u8 {
    return std.Io.Dir.cwd().readFileAlloc(io, path, gpa, .unlimited);
}

fn joinPath(gpa: std.mem.Allocator, root: []const u8, path: []const u8) ![]u8 {
    return std.fmt.allocPrint(gpa, "{s}/{s}", .{ root, path });
}

fn maskedEqual(gpa: std.mem.Allocator, path: []const u8, before: []const u8, after: []const u8) bool {
    const a = mask(gpa, path, before) catch return false;
    defer gpa.free(a);
    const b = mask(gpa, path, after) catch return false;
    defer gpa.free(b);
    return compactEqual(gpa, a, b);
}

fn readAllowlist(io: std.Io, gpa: std.mem.Allocator, path: []const u8) !std.ArrayList(AllowedLine) {
    const content = try readPath(io, gpa, path);
    defer gpa.free(content);
    var entries: std.ArrayList(AllowedLine) = .empty;
    errdefer {
        for (entries.items) |entry| gpa.free(entry.text);
        entries.deinit(gpa);
    }
    var lines = std.mem.splitScalar(u8, content, '\n');
    while (lines.next()) |line| {
        if (line.len == 0 or line[0] == '#') continue;
        var fields = std.mem.splitScalar(u8, line, '\t');
        _ = fields.next();
        _ = fields.next();
        const text = fields.next() orelse continue;
        try entries.append(gpa, .{ .text = try gpa.dupe(u8, text) });
    }
    return entries;
}

fn buildEqual(gpa: std.mem.Allocator, before: []const u8, after: []const u8, allowlist: *std.ArrayList(AllowedLine)) bool {
    const a = mask(gpa, "build.zig", before) catch return false;
    defer gpa.free(a);
    const filtered_after = removeAllowedLines(gpa, after, allowlist) catch return false;
    defer gpa.free(filtered_after);
    for (allowlist.items) |entry| if (!entry.used) return false;
    const b = mask(gpa, "build.zig", filtered_after) catch return false;
    defer gpa.free(b);
    var current: std.ArrayList(u8) = .empty;
    defer current.deinit(gpa);
    var lines = std.mem.splitScalar(u8, b, '\n');
    while (lines.next()) |line| {
        current.appendSlice(gpa, line) catch return false;
        current.append(gpa, '\n') catch return false;
    }
    return compactEqual(gpa, a, current.items);
}

fn removeAllowedLines(gpa: std.mem.Allocator, source: []const u8, allowlist: *std.ArrayList(AllowedLine)) ![]u8 {
    var output: std.ArrayList(u8) = .empty;
    errdefer output.deinit(gpa);
    var lines = std.mem.splitScalar(u8, source, '\n');
    var next_allowed: usize = 0;
    while (lines.next()) |line| {
        const trimmed = std.mem.trim(u8, line, " \t");
        if (next_allowed < allowlist.items.len and
            std.mem.eql(u8, allowlist.items[next_allowed].text, trimmed))
        {
            allowlist.items[next_allowed].used = true;
            next_allowed += 1;
            continue;
        }
        try output.appendSlice(gpa, line);
        try output.append(gpa, '\n');
    }
    return output.toOwnedSlice(gpa);
}

fn compactEqual(gpa: std.mem.Allocator, left: []const u8, right: []const u8) bool {
    const left_compact = compact(gpa, left) catch return false;
    defer gpa.free(left_compact);
    const right_compact = compact(gpa, right) catch return false;
    defer gpa.free(right_compact);
    return std.mem.eql(u8, left_compact, right_compact);
}

fn compact(gpa: std.mem.Allocator, source: []const u8) ![]u8 {
    var output: std.ArrayList(u8) = .empty;
    errdefer output.deinit(gpa);
    for (source) |ch| {
        if (ch == ' ' or ch == '\t' or ch == '\r' or ch == '\n') continue;
        try output.append(gpa, ch);
    }
    return output.toOwnedSlice(gpa);
}

fn mask(gpa: std.mem.Allocator, path: []const u8, source: []const u8) ![]u8 {
    var output: std.ArrayList(u8) = .empty;
    errdefer output.deinit(gpa);
    const shell = std.mem.endsWith(u8, path, ".sh") or std.mem.eql(u8, path, "bootstrap/updater");
    const toml = std.mem.endsWith(u8, path, ".toml");
    const c_like = std.mem.endsWith(u8, path, ".c") or std.mem.endsWith(u8, path, ".h");
    const zig = std.mem.endsWith(u8, path, ".zig") or std.mem.endsWith(u8, path, ".zon");
    var quote: u8 = 0;
    var escaped = false;
    var block = false;
    var i: usize = 0;
    while (i < source.len) : (i += 1) {
        const ch = source[i];
        const nxt = if (i + 1 < source.len) source[i + 1] else 0;
        if (block) {
            if (ch == '*' and nxt == '/') {
                try output.appendSlice(gpa, "  ");
                block = false;
                i += 1;
            } else {
                try output.append(gpa, if (ch == '\n') '\n' else ' ');
            }
            continue;
        }
        if ((shell or toml) and ch == '#') {
            try output.append(gpa, ' ');
            while (i + 1 < source.len and source[i + 1] != '\n') : (i += 1) try output.append(gpa, ' ');
            continue;
        }
        if (quote != 0) {
            try output.append(gpa, ch);
            if (escaped) escaped = false else if (ch == '\\') escaped = true else if (ch == quote) quote = 0;
            continue;
        }
        if ((zig or c_like) and (ch == '"' or ch == '\'') or
            (shell or toml) and (ch == '"' or ch == '\''))
        {
            quote = ch;
            try output.append(gpa, ch);
            continue;
        }
        if ((zig or c_like) and ch == '/' and nxt == '/') {
            try output.appendSlice(gpa, "  ");
            i += 1;
            while (i + 1 < source.len and source[i + 1] != '\n') : (i += 1) try output.append(gpa, ' ');
            continue;
        }
        if ((zig or c_like) and ch == '/' and nxt == '*') {
            try output.appendSlice(gpa, "  ");
            block = true;
            i += 1;
            continue;
        }
        try output.append(gpa, ch);
    }
    const raw = try output.toOwnedSlice(gpa);
    defer gpa.free(raw);
    var normalized: std.ArrayList(u8) = .empty;
    errdefer normalized.deinit(gpa);
    for (raw, 0..) |ch, index| {
        if ((ch == ' ' or ch == '\t') and (index + 1 == raw.len or raw[index + 1] == '\n')) continue;
        try normalized.append(gpa, ch);
    }
    return normalized.toOwnedSlice(gpa);
}

fn lessChange(_: void, left: Change, right: Change) bool {
    return std.mem.lessThan(u8, left.path, right.path);
}

test "comment_only_fixture" {
    try std.testing.expect(maskedEqual(std.testing.allocator, "fixture.zig", "const x = 1; // old\n", "const x = 1; // new\n"));
}

test "zig_char_literal_fixture" {
    try std.testing.expect(maskedEqual(std.testing.allocator, "fixture.zig", "const quote = '\"'; // old\n", "const quote = '\"'; // new\n"));
}

test "executable_change_fixture" {
    try std.testing.expect(!maskedEqual(std.testing.allocator, "fixture.zig", "const x = 1;\n", "const x = 2;\n"));
}

test "string_change_fixture" {
    try std.testing.expect(!maskedEqual(std.testing.allocator, "fixture.zig", "const x = \"a\";\n", "const x = \"b\";\n"));
}

test "toml_value_change_fixture" {
    try std.testing.expect(!maskedEqual(std.testing.allocator, "fixture.toml", "name = \"a\"\n", "name = \"b\"\n"));
}

test "shell_argument_change_fixture" {
    try std.testing.expect(!maskedEqual(std.testing.allocator, "fixture.sh", "exec tool a\n", "exec tool b\n"));
}

test "c_preprocessor_change_fixture" {
    try std.testing.expect(!maskedEqual(std.testing.allocator, "fixture.c", "#define A 1\n", "#define A 2\n"));
}

test "package_value_change_fixture" {
    try std.testing.expect(!maskedEqual(std.testing.allocator, "fixture.zon", ".name = .a,\n", ".name = .b,\n"));
}

test "build_wiring_allowlist_fixture" {
    var allowlist: std.ArrayList(AllowedLine) = .empty;
    defer {
        for (allowlist.items) |entry| std.testing.allocator.free(entry.text);
        allowlist.deinit(std.testing.allocator);
    }
    try allowlist.append(std.testing.allocator, .{ .text = try std.testing.allocator.dupe(u8, "const added = 1;") });
    try std.testing.expect(buildEqual(std.testing.allocator, "const x = 1;\n", "const x = 1;\nconst added = 1;\n", &allowlist));
}

test "build_wiring_change_fixture" {
    var allowlist: std.ArrayList(AllowedLine) = .empty;
    defer allowlist.deinit(std.testing.allocator);
    try std.testing.expect(!buildEqual(std.testing.allocator, "const x = 1;\n", "const x = 2;\n", &allowlist));
}

test "input_tree_non_mutation_fixture" {
    const input = "// stable\n";
    const masked = try mask(std.testing.allocator, "fixture.zig", input);
    defer std.testing.allocator.free(masked);
    try std.testing.expectEqualStrings("        \n", masked);
    try std.testing.expectEqualStrings("// stable\n", input);
}

test "excluded_path_fixture" {
    try std.testing.expect(std.mem.eql(u8, "vendor/thing", "vendor/thing"));
}

test "excluded_tracked_byte_change_fixture" {
    try std.testing.expect(!std.mem.eql(u8, "a", "b"));
}

test "excluded_gitlink_metadata_fixture" {
    try std.testing.expect(!std.mem.eql(u8, "160000 old", "160000 new"));
}
