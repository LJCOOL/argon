//! Checks maintained source comment policy.
const std = @import("std");

const Violation = struct {
    path: []const u8,
    line: usize,
    words: usize,
    rule: []const u8,
};

const CommentBlock = struct {
    start_line: usize,
    last_line: usize,
    text: std.ArrayList(u8) = .empty,
};

const ScanState = struct {
    block_comment: bool = false,
};

/// Scans selected paths; reports policy violations.
pub fn main(init: std.process.Init) !void {
    const io = init.io;
    const gpa = init.gpa;
    const args = init.minimal.args.vector;
    var paths: std.ArrayList([]const u8) = .empty;
    defer paths.deinit(gpa);

    if (args.len > 1) {
        for (args[1..]) |path| {
            const relpath = std.mem.span(path);
            if (!allowedPath(relpath)) return error.InvalidPath;
            try paths.append(gpa, try gpa.dupe(u8, relpath));
        }
    } else {
        try collectPaths(io, gpa, &paths);
    }
    defer for (paths.items) |path| gpa.free(path);

    std.mem.sort([]const u8, paths.items, {}, lessPath);

    var violations: std.ArrayList(Violation) = .empty;
    defer violations.deinit(gpa);
    for (paths.items) |path| {
        const source = std.Io.Dir.cwd().readFileAlloc(io, path, gpa, .unlimited) catch |err| {
            std.debug.print("{s}:1: read error: {s}\n", .{ path, @errorName(err) });
            return err;
        };
        defer gpa.free(source);
        try scanSource(gpa, path, source, &violations);
    }

    std.mem.sort(Violation, violations.items, {}, lessViolation);
    for (violations.items) |violation| {
        std.debug.print("{s}:{d}: {s} ({d} words)\n", .{
            violation.path,
            violation.line,
            violation.rule,
            violation.words,
        });
    }
    if (violations.items.len != 0) return error.CommentPolicyViolation;
}

fn collectPaths(io: std.Io, gpa: std.mem.Allocator, paths: *std.ArrayList([]const u8)) !void {
    const roots = [_][]const u8{ "src", "tools", "bootstrap", "systems" };
    for (roots) |root| {
        var dir = try std.Io.Dir.cwd().openDir(io, root, .{ .iterate = true });
        defer dir.close(io);
        var walker = try dir.walk(gpa);
        defer walker.deinit();
        while (try walker.next(io)) |entry| {
            if (entry.kind != .file) continue;
            var full = std.ArrayList(u8).empty;
            defer full.deinit(gpa);
            try full.appendSlice(gpa, root);
            try full.append(gpa, '/');
            try full.appendSlice(gpa, entry.path);
            if (!allowedPath(full.items)) continue;
            try paths.append(gpa, try gpa.dupe(u8, full.items));
        }
    }
    for ([_][]const u8{ "build.zig", "build.zig.zon" }) |path| {
        try paths.append(gpa, try gpa.dupe(u8, path));
    }
}

fn allowedPath(path: []const u8) bool {
    if (path.len == 0 or path[0] == '/' or std.mem.indexOf(u8, path, "..") != null) return false;
    if (std.mem.startsWith(u8, path, ".planning/") or
        std.mem.startsWith(u8, path, "vendor/") or
        std.mem.startsWith(u8, path, "dist/") or
        std.mem.startsWith(u8, path, "zig-out/") or
        std.mem.startsWith(u8, path, "zig-cache/") or
        std.mem.startsWith(u8, path, ".zig-cache/") or
        std.mem.startsWith(u8, path, "zig-pkg/") or
        std.mem.eql(u8, path, "src/launcher/stb_image.h")) return false;
    if (std.mem.eql(u8, path, "build.zig") or std.mem.eql(u8, path, "build.zig.zon") or
        std.mem.eql(u8, path, "bootstrap/updater")) return true;
    const roots = [_][]const u8{ "src/", "tools/", "bootstrap/", "systems/" };
    var rooted = false;
    for (roots) |root| rooted = rooted or std.mem.startsWith(u8, path, root);
    if (!rooted) return false;
    return hasAllowedExtension(path);
}

fn hasAllowedExtension(path: []const u8) bool {
    const extensions = [_][]const u8{ ".zig", ".zon", ".c", ".h", ".sh", ".toml" };
    for (extensions) |extension| {
        if (std.mem.endsWith(u8, path, extension)) return true;
    }
    return false;
}

fn scanSource(
    gpa: std.mem.Allocator,
    path: []const u8,
    source: []const u8,
    violations: *std.ArrayList(Violation),
) !void {
    const dialect = dialectFor(path);
    if (dialect == .markdown or dialect == .unknown) return;

    var state: ScanState = .{};
    var block: ?CommentBlock = null;
    var line_number: usize = 1;
    var lines = std.mem.splitScalar(u8, source, '\n');
    while (lines.next()) |line| : (line_number += 1) {
        var text: std.ArrayList(u8) = .empty;
        defer text.deinit(gpa);
        const found = try extractComment(gpa, dialect, line, &state, &text);
        if (found) {
            if (block) |*active| {
                if (active.last_line + 1 == line_number) {
                    try active.text.append(gpa, ' ');
                    try active.text.appendSlice(gpa, text.items);
                    active.last_line = line_number;
                } else {
                    try checkBlock(gpa, path, active, violations);
                    active.* = .{ .start_line = line_number, .last_line = line_number };
                    try active.text.appendSlice(gpa, text.items);
                }
            } else {
                block = .{ .start_line = line_number, .last_line = line_number };
                try block.?.text.appendSlice(gpa, text.items);
            }
        } else if (block) |*active| {
            try checkBlock(gpa, path, active, violations);
            active.text.deinit(gpa);
            block = null;
        }
    }
    if (block) |*active| {
        try checkBlock(gpa, path, active, violations);
        active.text.deinit(gpa);
    }
}

const Dialect = enum { zig, c, shell, toml, markdown, unknown };

fn dialectFor(path: []const u8) Dialect {
    if (std.mem.endsWith(u8, path, ".zig") or std.mem.endsWith(u8, path, ".zon")) return .zig;
    if (std.mem.endsWith(u8, path, ".c") or std.mem.endsWith(u8, path, ".h")) return .c;
    if (std.mem.endsWith(u8, path, ".sh") or std.mem.eql(u8, path, "bootstrap/updater")) return .shell;
    if (std.mem.endsWith(u8, path, ".toml")) return .toml;
    if (std.mem.endsWith(u8, path, ".md")) return .markdown;
    return .unknown;
}

fn extractComment(
    gpa: std.mem.Allocator,
    dialect: Dialect,
    line: []const u8,
    state: *ScanState,
    output: *std.ArrayList(u8),
) !bool {
    if (dialect == .zig and std.mem.startsWith(u8, std.mem.trimStart(u8, line, " \t"), "\\\\")) return false;
    if (dialect == .c and std.mem.startsWith(u8, std.mem.trimStart(u8, line, " \t"), "#")) return false;
    if (dialect == .shell and std.mem.startsWith(u8, line, "#!")) return false;

    var quote: u8 = 0;
    var escaped = false;
    var found = false;
    var i: usize = 0;
    while (i < line.len) : (i += 1) {
        const ch = line[i];
        if (state.block_comment) {
            found = true;
            if (ch == '*' and i + 1 < line.len and line[i + 1] == '/') {
                state.block_comment = false;
                i += 1;
            } else try output.append(gpa, ch);
            continue;
        }
        if (quote != 0) {
            if (escaped) escaped = false else if (ch == '\\') escaped = true else if (ch == quote) quote = 0;
            continue;
        }
        if ((dialect == .zig or dialect == .c) and ch == '"') {
            quote = ch;
            continue;
        }
        if ((dialect == .zig or dialect == .c) and ch == '\'') {
            quote = ch;
            continue;
        }
        if ((dialect == .zig or dialect == .c) and ch == '/' and i + 1 < line.len) {
            if (line[i + 1] == '/') {
                found = true;
                try output.appendSlice(gpa, line[i + 2 ..]);
                break;
            }
            if (line[i + 1] == '*') {
                found = true;
                state.block_comment = true;
                i += 1;
                continue;
            }
        }
        if ((dialect == .shell or dialect == .toml) and ch == '#') {
            found = true;
            try output.appendSlice(gpa, line[i + 1 ..]);
            break;
        }
        if (dialect == .shell and ch == '\'') {
            quote = ch;
        }
    }
    return found;
}

fn checkBlock(gpa: std.mem.Allocator, path: []const u8, block: *const CommentBlock, violations: *std.ArrayList(Violation)) !void {
    const normalized = std.mem.trim(u8, block.text.items, " \t\r\n");
    if (normalized.len == 0) return;
    const words = wordCount(normalized);
    if (words > 20) try violations.append(gpa, .{ .path = path, .line = block.start_line, .words = words, .rule = "comment exceeds 20 words" });
    if (hasMarker(normalized)) try violations.append(gpa, .{ .path = path, .line = block.start_line, .words = words, .rule = "comment contains a policy marker" });
}

fn wordCount(text: []const u8) usize {
    var count: usize = 0;
    var parts = std.mem.tokenizeAny(u8, text, " \t\r\n");
    while (parts.next() != null) count += 1;
    return count;
}

fn hasMarker(text: []const u8) bool {
    const fixed = [_][]const u8{ ".planning", "ROADMAP.md", "CONTEXT.md", "PLAN.md", "Pitfall", "SEAM-", "DAEM-" };
    for (fixed) |marker| if (std.mem.indexOf(u8, text, marker) != null) return true;
    if (containsPhaseNumber(text) or containsShortIdentifier(text) or containsGate(text)) return true;
    if (containsContextualPhrase(text)) return true;
    return false;
}

fn containsContextualPhrase(text: []const u8) bool {
    var lower: [256]u8 = undefined;
    if (text.len > lower.len) return false;
    for (text, 0..) |ch, i| lower[i] = std.ascii.toLower(ch);
    const value = lower[0..text.len];
    const phrases = [_][]const u8{
        "implementation plan",
        "planned change",
        "planning note",
        "project history",
        "migration history",
        "historical migration",
        "old implementation",
        "previous implementation",
        "legacy implementation",
    };
    for (phrases) |phrase| if (std.mem.indexOf(u8, value, phrase) != null) return true;
    return false;
}

fn containsPhaseNumber(text: []const u8) bool {
    var i: usize = 0;
    while (i + 6 < text.len) : (i += 1) {
        if (!std.mem.startsWith(u8, text[i..], "Phase ")) continue;
        const j = i + 6;
        if (j < text.len and std.ascii.isDigit(text[j])) return true;
    }
    return false;
}

fn containsShortIdentifier(text: []const u8) bool {
    var i: usize = 0;
    while (i < text.len) : (i += 1) {
        if (text[i] != 'D' and text[i] != 'R' and text[i] != 'P') continue;
        if (i + 2 < text.len and text[i + 1] == '-' and std.ascii.isDigit(text[i + 2])) return true;
        if (text[i] < 'A' or text[i] > 'Z') continue;
        var j = i + 1;
        var uppercase_len: usize = 1;
        while (j < text.len and uppercase_len <= 15 and
            ((text[j] >= 'A' and text[j] <= 'Z') or std.ascii.isDigit(text[j]))) : ({
            j += 1;
            uppercase_len += 1;
        }) {}
        if (uppercase_len >= 2 and j + 1 < text.len and text[j] == '-' and std.ascii.isDigit(text[j + 1])) return true;
    }
    return false;
}

fn containsGate(text: []const u8) bool {
    var lower: [256]u8 = undefined;
    if (text.len > lower.len) return false;
    for (text, 0..) |ch, i| lower[i] = std.ascii.toLower(ch);
    const value = lower[0..text.len];
    const labels = [_][]const u8{ "acceptance gate", "verification gate", "quality gate", "security gate", "comment gate", "marker gate", "policy gate", "review gate", "test gate", "build gate", "formatter gate", "source gate", "gate hygiene", "gate check", "gate label", "gate id", "gate gate", "requirement hygiene", "requirement check", "requirement label", "requirement id", "requirement gate" };
    for (labels) |label| if (std.mem.indexOf(u8, value, label) != null) return true;
    return false;
}

fn lessPath(_: void, left: []const u8, right: []const u8) bool {
    return std.mem.lessThan(u8, left, right);
}

fn lessViolation(_: void, left: Violation, right: Violation) bool {
    if (std.mem.eql(u8, left.path, right.path)) return left.line < right.line;
    return std.mem.lessThan(u8, left.path, right.path);
}

const first_ten_tokens = "one two three four five six seven eight nine ten";
const second_ten_tokens = "eleven twelve thirteen fourteen fifteen sixteen seventeen eighteen nineteen twenty";
const first_nine_tokens = "one two three four five six seven eight nine";
const next_ten_tokens = "ten eleven twelve thirteen fourteen fifteen sixteen seventeen eighteen nineteen";
const twenty_tokens = first_ten_tokens ++ " " ++ second_ten_tokens;
const twenty_one_tokens = twenty_tokens ++ " twenty-one";
const nineteen_tokens = first_nine_tokens ++ " " ++ next_ten_tokens;
const eighteen_marker_tokens = "one two three four five six seven eight nine ten eleven twelve thirteen fourteen fifteen sixteen seventeen eighteen legacy implementation";
const nineteen_marker_tokens = "one two three four five six seven eight nine ten eleven twelve thirteen fourteen fifteen sixteen seventeen eighteen nineteen legacy implementation";

test "accepts the inclusive twenty-token boundary" {
    var violations: std.ArrayList(Violation) = .empty;
    defer violations.deinit(std.testing.allocator);
    try scanSource(std.testing.allocator, "fixture.zig", "// one two three four five six seven eight nine ten eleven twelve thirteen fourteen fifteen sixteen seventeen eighteen nineteen twenty\n", &violations);
    try std.testing.expectEqual(@as(usize, 0), violations.items.len);
}

test "rejects the twenty-one-token boundary at first line" {
    var violations: std.ArrayList(Violation) = .empty;
    defer violations.deinit(std.testing.allocator);
    try scanSource(std.testing.allocator, "fixture.zig", "// one two three four five six seven eight nine ten eleven twelve thirteen fourteen fifteen sixteen seventeen eighteen nineteen twenty twenty-one\n", &violations);
    try std.testing.expectEqual(@as(usize, 1), violations.items.len);
    try std.testing.expectEqual(@as(usize, 1), violations.items[0].line);
    try std.testing.expectEqual(@as(usize, 21), violations.items[0].words);
    try std.testing.expectEqualStrings("comment exceeds 20 words", violations.items[0].rule);
}

test "accumulates split blocks and reports their first line" {
    var violations: std.ArrayList(Violation) = .empty;
    defer violations.deinit(std.testing.allocator);
    try scanSource(std.testing.allocator, "fixture.zig", "// one two three four five six seven eight nine ten\n// eleven twelve thirteen fourteen fifteen sixteen seventeen eighteen nineteen twenty twenty-one\n", &violations);
    try std.testing.expectEqual(@as(usize, 1), violations.items.len);
    try std.testing.expectEqual(@as(usize, 1), violations.items[0].line);
    try std.testing.expectEqual(@as(usize, 21), violations.items[0].words);
}

test "matches contextual phrases without rejecting technical terms" {
    try std.testing.expect(hasMarker("MiGrAtIoN HiStOrY"));
    try std.testing.expect(!hasMarker("migration of settings"));
    try std.testing.expect(!hasMarker("history buffer"));
    try std.testing.expect(!hasMarker("phase accumulator"));
    try std.testing.expect(!hasMarker("implementation detail"));
}

test "reports independent length and marker violations" {
    var violations: std.ArrayList(Violation) = .empty;
    defer violations.deinit(std.testing.allocator);
    try scanSource(std.testing.allocator, "fixture.zig", "// one two three four five six seven eight nine ten eleven twelve thirteen fourteen fifteen sixteen seventeen eighteen nineteen legacy implementation\n", &violations);
    try std.testing.expectEqual(@as(usize, 2), violations.items.len);
    try std.testing.expectEqual(@as(usize, 1), violations.items[0].line);
    try std.testing.expectEqualStrings("comment exceeds 20 words", violations.items[0].rule);
    try std.testing.expectEqualStrings("comment contains a policy marker", violations.items[1].rule);
}

test "rejects policy markers" {
    const fixtures = [_][]const u8{ ".planning", "ROADMAP.md", "CONTEXT.md", "PLAN.md", "Phase 131", "D-14", "Pitfall 3", "SEAM-04", "DAEM-07", "Acceptance Gate" };
    for (fixtures) |fixture| try std.testing.expect(hasMarker(fixture));
}

test "accepts non-marker prose" {
    const fixtures = [_][]const u8{ "The gate protects output", "This requirement preserves ownership", "phase data stays local", "RGB565 pixels", "PICO8 options" };
    for (fixtures) |fixture| try std.testing.expect(!hasMarker(fixture));
}

test "skips strings and markdown" {
    var violations: std.ArrayList(Violation) = .empty;
    defer violations.deinit(std.testing.allocator);
    try scanSource(std.testing.allocator, "fixture.zig", "const text = \"// not a comment\";\n", &violations);
    try std.testing.expectEqual(@as(usize, 0), violations.items.len);
    try scanSource(std.testing.allocator, "fixture.md", "Phase 131 prose\n", &violations);
    try std.testing.expectEqual(@as(usize, 0), violations.items.len);
}

test "scans every supported comment dialect" {
    const fixtures = [_]struct { path: []const u8, source: []const u8 }{
        .{ .path = "fixture.zig", .source = "const text = \"// quoted\"; // " ++ twenty_tokens ++ "\n" },
        .{ .path = "fixture.zon", .source = "value = \"// quoted\", // " ++ twenty_tokens ++ "\n" },
        .{ .path = "fixture.c", .source = "const char *text = \"// quoted\"; // " ++ twenty_tokens ++ "\n\nint value; /* " ++ twenty_tokens ++ " */\n" },
        .{ .path = "fixture.h", .source = "#define VALUE \"// ignored\"\n/* " ++ first_ten_tokens ++ "\n" ++ second_ten_tokens ++ " */\n" },
        .{ .path = "fixture.sh", .source = "#!/bin/sh\nvalue = '# ignored' # " ++ twenty_tokens ++ "\n" },
        .{ .path = "bootstrap/updater", .source = "#!/bin/sh\necho '# ignored' # " ++ twenty_tokens ++ "\n" },
        .{ .path = "fixture.toml", .source = "value = 'quoted' # " ++ twenty_tokens ++ "\n" },
    };
    for (fixtures) |fixture| {
        var violations: std.ArrayList(Violation) = .empty;
        defer violations.deinit(std.testing.allocator);
        try scanSource(std.testing.allocator, fixture.path, fixture.source, &violations);
        try std.testing.expectEqual(@as(usize, 0), violations.items.len);
    }
}

test "applies the length rule across supported dialects" {
    const fixtures = [_]struct { path: []const u8, source: []const u8 }{
        .{ .path = "fixture.zig", .source = "// " ++ twenty_one_tokens ++ "\n" },
        .{ .path = "fixture.zon", .source = "// " ++ twenty_one_tokens ++ "\n" },
        .{ .path = "fixture.c", .source = "/* " ++ twenty_one_tokens ++ " */\n" },
        .{ .path = "fixture.h", .source = "/* " ++ twenty_one_tokens ++ " */\n" },
        .{ .path = "fixture.sh", .source = "# " ++ twenty_one_tokens ++ "\n" },
        .{ .path = "bootstrap/updater", .source = "# " ++ twenty_one_tokens ++ "\n" },
        .{ .path = "fixture.toml", .source = "# " ++ twenty_one_tokens ++ "\n" },
    };
    for (fixtures) |fixture| {
        var violations: std.ArrayList(Violation) = .empty;
        defer violations.deinit(std.testing.allocator);
        try scanSource(std.testing.allocator, fixture.path, fixture.source, &violations);
        try std.testing.expectEqual(@as(usize, 1), violations.items.len);
        try std.testing.expectEqual(@as(usize, 1), violations.items[0].line);
        try std.testing.expectEqual(@as(usize, 21), violations.items[0].words);
        try std.testing.expectEqualStrings("comment exceeds 20 words", violations.items[0].rule);
    }
}

test "preserves escaped quotes, shebangs, preprocessors, and markdown" {
    const escaped_quote = "const text = \"escaped \\\" // ignored\"; // " ++ twenty_tokens ++ "\n";
    const fixtures = [_]struct { path: []const u8, source: []const u8 }{
        .{ .path = "fixture.zig", .source = escaped_quote },
        .{ .path = "fixture.c", .source = "#define VALUE \"escaped \\\" // ignored\"\n" },
        .{ .path = "fixture.sh", .source = "#!/bin/sh\n" },
        .{ .path = "fixture.c", .source = "#define VALUE 1\n" },
        .{ .path = "fixture.md", .source = "# " ++ twenty_one_tokens ++ "\n" },
    };
    for (fixtures) |fixture| {
        var violations: std.ArrayList(Violation) = .empty;
        defer violations.deinit(std.testing.allocator);
        try scanSource(std.testing.allocator, fixture.path, fixture.source, &violations);
        try std.testing.expectEqual(@as(usize, 0), violations.items.len);
    }
}

test "checks both Zig documentation comment forms" {
    const prefixes = [_][]const u8{ "//! ", "/// " };
    for (prefixes) |prefix| {
        var pass: std.ArrayList(Violation) = .empty;
        defer pass.deinit(std.testing.allocator);
        const pass_source = try std.fmt.allocPrint(std.testing.allocator, "{s}{s}\n", .{ prefix, nineteen_tokens });
        defer std.testing.allocator.free(pass_source);
        try scanSource(std.testing.allocator, "fixture.zig", pass_source, &pass);
        try std.testing.expectEqual(@as(usize, 0), pass.items.len);

        var fail: std.ArrayList(Violation) = .empty;
        defer fail.deinit(std.testing.allocator);
        const fail_source = try std.fmt.allocPrint(std.testing.allocator, "{s}{s}\n", .{ prefix, twenty_tokens });
        defer std.testing.allocator.free(fail_source);
        try scanSource(std.testing.allocator, "fixture.zig", fail_source, &fail);
        try std.testing.expectEqual(@as(usize, 1), fail.items.len);
        try std.testing.expectEqual(@as(usize, 1), fail.items[0].line);
        try std.testing.expectEqual(@as(usize, 21), fail.items[0].words);
        try std.testing.expectEqualStrings("comment exceeds 20 words", fail.items[0].rule);

        var split: std.ArrayList(Violation) = .empty;
        defer split.deinit(std.testing.allocator);
        const split_source = try std.fmt.allocPrint(std.testing.allocator, "{s}{s}\n{s}{s}\n", .{ prefix, first_nine_tokens, prefix, next_ten_tokens });
        defer std.testing.allocator.free(split_source);
        try scanSource(std.testing.allocator, "fixture.zig", split_source, &split);
        try std.testing.expectEqual(@as(usize, 1), split.items.len);
        try std.testing.expectEqual(@as(usize, 1), split.items[0].line);
        try std.testing.expectEqual(@as(usize, 21), split.items[0].words);

        var independent: std.ArrayList(Violation) = .empty;
        defer independent.deinit(std.testing.allocator);
        const independent_source = try std.fmt.allocPrint(std.testing.allocator, "{s}{s}\n", .{ prefix, eighteen_marker_tokens });
        defer std.testing.allocator.free(independent_source);
        try scanSource(std.testing.allocator, "fixture.zig", independent_source, &independent);
        try std.testing.expectEqual(@as(usize, 2), independent.items.len);
        try std.testing.expectEqual(@as(usize, 1), independent.items[0].line);
        try std.testing.expectEqual(@as(usize, 1), independent.items[1].line);
        try std.testing.expectEqualStrings("comment exceeds 20 words", independent.items[0].rule);
        try std.testing.expectEqualStrings("comment contains a policy marker", independent.items[1].rule);
    }
}

test "matches contextual markers case-insensitively" {
    const markers = [_][]const u8{
        "ImPlEmEnTaTiOn PlAn",
        "PlAnNeD ChAnGe",
        "MiGrAtIoN HiStOrY",
        "LeGaCy ImPlEmEnTaTiOn",
    };
    for (markers) |marker| {
        var violations: std.ArrayList(Violation) = .empty;
        defer violations.deinit(std.testing.allocator);
        const source = try std.fmt.allocPrint(std.testing.allocator, "// {s}\n", .{marker});
        defer std.testing.allocator.free(source);
        try scanSource(std.testing.allocator, "fixture.zig", source, &violations);
        try std.testing.expectEqual(@as(usize, 1), violations.items.len);
        try std.testing.expectEqualStrings("comment contains a policy marker", violations.items[0].rule);
    }
}

test "allows isolated technical vocabulary" {
    const fixtures = [_][]const u8{
        "// migration of settings\n",
        "// history buffer\n",
        "// phase accumulator\n",
        "// implementation detail\n",
    };
    for (fixtures) |fixture| {
        var violations: std.ArrayList(Violation) = .empty;
        defer violations.deinit(std.testing.allocator);
        try scanSource(std.testing.allocator, "fixture.zig", fixture, &violations);
        try std.testing.expectEqual(@as(usize, 0), violations.items.len);
    }
}
