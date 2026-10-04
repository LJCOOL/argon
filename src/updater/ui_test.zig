//! Verifies updater progress state mapping and frame rendering.

const std = @import("std");
const atlas = @import("atlas");
const ui = @import("updater_ui");
const z2d = @import("z2d");
const transaction = @import("updater_transaction");
const Layout = @import("ui_layout");

const screen_width = 752;
const screen_height = 560;
const pixel_count = screen_width * screen_height;
const argon_dark_background = z2d.pixel.ARGB{ .a = 0xff, .r = 0x12, .g = 0x10, .b = 0x1a };
const argon_dark_foreground = z2d.pixel.ARGB{ .a = 0xff, .r = 0xc5, .g = 0xa8, .b = 0xff };
const argon_dark_accent = z2d.pixel.ARGB{ .a = 0xff, .r = 0xe1, .g = 0x4b, .b = 0x58 };

const RowRun = struct {
    first: usize,
    last: usize,
};

const Bounds = struct { left: usize, top: usize, right: usize, bottom: usize };

fn colorBounds(pixels: []const z2d.pixel.ARGB, width: usize, first_row: usize, last_row: usize, color: z2d.pixel.ARGB) ?Bounds {
    var bounds: ?Bounds = null;
    for (first_row..last_row + 1) |y| {
        for (0..width) |x| {
            if (!std.meta.eql(pixels[y * width + x], color)) continue;
            if (bounds) |*b| {
                b.left = @min(b.left, x);
                b.right = @max(b.right, x);
                b.top = @min(b.top, y);
                b.bottom = @max(b.bottom, y);
            } else bounds = .{ .left = x, .right = x, .top = y, .bottom = y };
        }
    }
    return bounds;
}

fn expectPixelPresent(pixels: []const z2d.pixel.ARGB, expected: z2d.pixel.ARGB) !void {
    for (pixels) |pixel| {
        if (std.meta.eql(pixel, expected)) return;
    }
    return error.ExpectedPixelNotFound;
}

fn countPixels(pixels: []const z2d.pixel.ARGB, expected: z2d.pixel.ARGB) usize {
    var count: usize = 0;
    for (pixels) |pixel| {
        if (std.meta.eql(pixel, expected)) count += 1;
    }
    return count;
}

fn countNonBackgroundInRows(pixels: []const z2d.pixel.ARGB, first_row: usize, last_row: usize) usize {
    var count: usize = 0;
    for (pixels[first_row * screen_width .. last_row * screen_width]) |pixel| {
        if (!std.meta.eql(pixel, argon_dark_background)) count += 1;
    }
    return count;
}

fn collectRowRuns(pixels: []const z2d.pixel.ARGB, expected: z2d.pixel.ARGB, runs: []RowRun) !usize {
    var run_count: usize = 0;
    var first_row: ?usize = null;

    for (0..screen_height) |row| {
        var present = false;
        for (pixels[row * screen_width .. (row + 1) * screen_width]) |pixel| {
            if (std.meta.eql(pixel, expected)) {
                present = true;
                break;
            }
        }

        if (present) {
            if (first_row == null) first_row = row;
        } else if (first_row) |first| {
            if (run_count == runs.len) return error.TooManyRowRuns;
            runs[run_count] = .{ .first = first, .last = row - 1 };
            run_count += 1;
            first_row = null;
        }
    }

    if (first_row) |first| {
        if (run_count == runs.len) return error.TooManyRowRuns;
        runs[run_count] = .{ .first = first, .last = screen_height - 1 };
        run_count += 1;
    }

    return run_count;
}

fn renderInto(pixels: []z2d.pixel.ARGB, state: ui.FrameState, phase: f64) !void {
    @memset(pixels, .{ .a = 0x12, .r = 0x34, .g = 0x56, .b = 0x78 });
    var surface = z2d.Surface{ .image_surface_argb = .{
        .buf = pixels,
        .width = screen_width,
        .height = screen_height,
    } };
    var ctx = z2d.Context.init(std.testing.io, std.testing.allocator, &surface);
    defer ctx.deinit();
    try ui.renderFrame(&ctx, &surface, state, phase);
}

fn renderIntoWithPalette(pixels: []z2d.pixel.ARGB, state: ui.FrameState, phase: f64, palette: ui.Palette) !void {
    @memset(pixels, .{ .a = 0x12, .r = 0x34, .g = 0x56, .b = 0x78 });
    var surface = z2d.Surface{ .image_surface_argb = .{
        .buf = pixels,
        .width = screen_width,
        .height = screen_height,
    } };
    var ctx = z2d.Context.init(std.testing.io, std.testing.allocator, &surface);
    defer ctx.deinit();
    try ui.renderFrameWithPalette(&ctx, &surface, state, phase, palette);
}

test "updater maps semantic progress events to approved copy" {
    var state = ui.FrameState{};
    try std.testing.expectEqualStrings("PREPARING ARGON", ui.title(state));
    try std.testing.expectEqualStrings("Preparing the updater", ui.summary(state));

    ui.applyEvent(&state, .{ .operation = .install });
    ui.applyEvent(&state, .{ .stage = .installing_files });
    try std.testing.expectEqualStrings("INSTALLING ARGON", ui.title(state));
    try std.testing.expectEqualStrings("Installing system files", ui.summary(state));

    ui.applyEvent(&state, .{ .operation = .update });
    try std.testing.expectEqualStrings("UPDATING ARGON", ui.title(state));

    const stages = [_]struct {
        event: transaction.ProgressStage,
        expected: []const u8,
    }{
        .{ .event = .checking_package, .expected = "Checking the update package" },
        .{ .event = .verifying_release, .expected = "Verifying the release" },
        .{ .event = .preparing_files, .expected = "Preparing the new files" },
        .{ .event = .installing_files, .expected = "Installing system files" },
        .{ .event = .activating_release, .expected = "Activating the new release" },
        .{ .event = .recovering_transaction, .expected = "Recovering the previous update" },
        .{ .event = .committing, .expected = "Finishing the update" },
        .{ .event = .ready_to_launch, .expected = "Starting Argon" },
    };
    for (stages) |stage| {
        ui.applyEvent(&state, .{ .stage = stage.event });
        try std.testing.expectEqualStrings(stage.expected, ui.summary(state));
    }

    const failures = [_]struct {
        event: transaction.FailureKind,
        expected: []const u8,
    }{
        .{ .event = .validation, .expected = "The update package is not valid" },
        .{ .event = .transaction, .expected = "The update could not be completed" },
        .{ .event = .recovery, .expected = "Argon could not recover the update" },
    };
    for (failures) |failure| {
        var failure_state = ui.FrameState{};
        ui.applyEvent(&failure_state, .{ .stage = .committing });
        ui.applyEvent(&failure_state, .{ .failed = failure.event });
        try std.testing.expectEqualStrings(failure.expected, ui.summary(failure_state));
    }
}

test "progress store snapshots published operation and stage events" {
    var store = ui.ProgressStore.init(std.testing.io);
    const sink = store.sink();

    sink.publish(.{ .operation = .update });
    sink.publish(.{ .stage = .installing_files });

    const state = store.snapshot();
    try std.testing.expectEqual(transaction.OperationKind.update, state.operation.?);
    try std.testing.expectEqual(transaction.ProgressStage.installing_files, state.stage.?);
}

test "presenter reports an unavailable framebuffer" {
    const missing_path: [:0]const u8 = "/definitely/missing/argon-framebuffer";
    try std.testing.expectError(error.OpenFailed, ui.Presenter.initAt(std.testing.allocator, std.testing.io, missing_path));
}

test "updater install frame fills the fixed palette and renders copy" {
    const pixels = try std.testing.allocator.alloc(z2d.pixel.ARGB, pixel_count);
    defer std.testing.allocator.free(pixels);

    var state = ui.FrameState{};
    ui.applyEvent(&state, .{ .operation = .install });
    ui.applyEvent(&state, .{ .stage = .installing_files });
    try renderInto(pixels, state, 0.0);

    try std.testing.expect(countPixels(pixels, argon_dark_background) > pixel_count / 2);
    try expectPixelPresent(pixels, argon_dark_background);
    try expectPixelPresent(pixels, argon_dark_foreground);
    try expectPixelPresent(pixels, argon_dark_accent);
    try std.testing.expect(countPixels(pixels, argon_dark_foreground) > 20);
    try std.testing.expect(countNonBackgroundInRows(pixels, 200, 270) > 0);
    try std.testing.expect(countNonBackgroundInRows(pixels, 270, 320) > 0);
}

test "updater frame uses the supplied theme palette" {
    const pixels = try std.testing.allocator.alloc(z2d.pixel.ARGB, pixel_count);
    defer std.testing.allocator.free(pixels);

    var state = ui.FrameState{};
    ui.applyEvent(&state, .{ .operation = .update });
    ui.applyEvent(&state, .{ .stage = .installing_files });
    const palette = ui.Palette{
        .background = 0xff102030,
        .foreground = 0xffe0f0ff,
        .accent = 0xffff8000,
    };
    try renderIntoWithPalette(pixels, state, 0.0, palette);

    const expected_background = z2d.pixel.ARGB{ .a = 0xff, .r = 0x10, .g = 0x20, .b = 0x30 };
    const expected_foreground = z2d.pixel.ARGB{ .a = 0xff, .r = 0xe0, .g = 0xf0, .b = 0xff };
    const expected_accent = z2d.pixel.ARGB{ .a = 0xff, .r = 0xff, .g = 0x80, .b = 0x00 };
    try std.testing.expect(countPixels(pixels, expected_background) > pixel_count / 2);
    try expectPixelPresent(pixels, expected_foreground);
    try expectPixelPresent(pixels, expected_accent);
}

test "updater palette falls back for missing theme colors" {
    const palette = ui.Palette.fromTheme(.{
        .background = 0,
        .foreground = 0xff102030,
        .accent = 0,
    });

    try std.testing.expectEqual(@as(u32, 0xff12101a), palette.background);
    try std.testing.expectEqual(@as(u32, 0xff102030), palette.foreground);
    try std.testing.expectEqual(@as(u32, 0xffe14b58), palette.accent);
}

test "updater loads the selected theme palette from settings files" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    try std.Io.Dir.writeFile(tmp.dir, std.testing.io, .{
        .sub_path = "settings.toml",
        .data = "theme = \"Test Theme\"\n",
    });
    try std.Io.Dir.writeFile(tmp.dir, std.testing.io, .{
        .sub_path = "themes.toml",
        .data = "[[theme]]\n" ++
            "name = \"Test Theme\"\n" ++
            "background = \"#102030\"\n" ++
            "foreground = \"#e0f0ff\"\n" ++
            "accent = \"#ff8000\"\n",
    });

    var root_buf: [std.fs.max_path_bytes]u8 = undefined;
    const root_len = try tmp.dir.realPath(std.testing.io, &root_buf);
    const settings_path = try std.fmt.allocPrint(std.testing.allocator, "{s}/settings.toml", .{root_buf[0..root_len]});
    defer std.testing.allocator.free(settings_path);
    const themes_path = try std.fmt.allocPrint(std.testing.allocator, "{s}/themes.toml", .{root_buf[0..root_len]});
    defer std.testing.allocator.free(themes_path);

    const palette = ui.loadPaletteAt(std.testing.io, std.testing.allocator, settings_path, themes_path);
    try std.testing.expectEqual(@as(u32, 0xff102030), palette.background);
    try std.testing.expectEqual(@as(u32, 0xffe0f0ff), palette.foreground);
    try std.testing.expectEqual(@as(u32, 0xffff8000), palette.accent);
}

test "updater palette falls back when theme files are unavailable" {
    const palette = ui.loadPaletteAt(
        std.testing.io,
        std.testing.allocator,
        "/definitely/missing/argon-settings.toml",
        "/definitely/missing/argon-themes.toml",
    );

    try std.testing.expectEqual(@as(u32, 0xff12101a), palette.background);
    try std.testing.expectEqual(@as(u32, 0xffc5a8ff), palette.foreground);
    try std.testing.expectEqual(@as(u32, 0xffe14b58), palette.accent);
}

test "updater reads the active release theme from the card without shell environment" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.createDirPath(std.testing.io, ".updates");
    try tmp.dir.createDirPath(std.testing.io, ".data");
    try tmp.dir.createDirPath(std.testing.io, ".argon/releases/1.2.3/common/system");
    try std.Io.Dir.writeFile(tmp.dir, std.testing.io, .{ .sub_path = ".updates/active-version", .data = "1.2.3\n" });
    try std.Io.Dir.writeFile(tmp.dir, std.testing.io, .{ .sub_path = ".data/settings.toml", .data = "theme = \"Test Theme\"\n" });
    try std.Io.Dir.writeFile(tmp.dir, std.testing.io, .{ .sub_path = ".argon/releases/1.2.3/common/system/themes.toml", .data = "[[theme]]\nname = \"Test Theme\"\nbackground = \"#102030\"\nforeground = \"#e0f0ff\"\naccent = \"#ff8000\"\n" });
    var root_buf: [std.fs.max_path_bytes]u8 = undefined;
    const root_len = try tmp.dir.realPath(std.testing.io, &root_buf);
    const palette = ui.loadPaletteAtCardRoot(std.testing.io, std.testing.allocator, root_buf[0..root_len]);
    try std.testing.expectEqual(@as(u32, 0xff102030), palette.background);
    try std.testing.expectEqual(@as(u32, 0xffe0f0ff), palette.foreground);
    try std.testing.expectEqual(@as(u32, 0xffff8000), palette.accent);
}

test "updater frame keeps elements in device screen order" {
    const pixels = try std.testing.allocator.alloc(z2d.pixel.ARGB, pixel_count);
    defer std.testing.allocator.free(pixels);

    var state = ui.FrameState{};
    ui.applyEvent(&state, .{ .operation = .install });
    ui.applyEvent(&state, .{ .stage = .installing_files });
    const saved_pixel_target = atlas.pixelTarget();
    defer atlas.setPixelTarget(saved_pixel_target);
    atlas.setPixelTarget(.hardware);
    try renderInto(pixels, state, 0.0);

    var accent_runs: [4]RowRun = undefined;
    const accent_run_count = try collectRowRuns(pixels, argon_dark_accent, &accent_runs);
    try std.testing.expectEqual(@as(usize, 1), accent_run_count);

    var foreground_runs: [6]RowRun = undefined;
    const foreground_run_count = try collectRowRuns(pixels, argon_dark_foreground, &foreground_runs);
    try std.testing.expectEqual(@as(usize, 3), foreground_run_count);
    const first_text_pixels = countPixels(pixels[foreground_runs[0].first * screen_width .. (foreground_runs[0].last + 1) * screen_width], argon_dark_foreground);
    const second_text_pixels = countPixels(pixels[foreground_runs[1].first * screen_width .. (foreground_runs[1].last + 1) * screen_width], argon_dark_foreground);
    const third_text_pixels = countPixels(pixels[foreground_runs[2].first * screen_width .. (foreground_runs[2].last + 1) * screen_width], argon_dark_foreground);

    try std.testing.expect(first_text_pixels < second_text_pixels);
    try std.testing.expect(second_text_pixels < third_text_pixels);
    try std.testing.expect(accent_runs[0].last < foreground_runs[0].first);
}

test "updater update frame changes with spinner phase and title" {
    const first = try std.testing.allocator.alloc(z2d.pixel.ARGB, pixel_count);
    defer std.testing.allocator.free(first);
    const second = try std.testing.allocator.alloc(z2d.pixel.ARGB, pixel_count);
    defer std.testing.allocator.free(second);
    const update = try std.testing.allocator.alloc(z2d.pixel.ARGB, pixel_count);
    defer std.testing.allocator.free(update);

    var install_state = ui.FrameState{};
    ui.applyEvent(&install_state, .{ .operation = .install });
    ui.applyEvent(&install_state, .{ .stage = .installing_files });
    try renderInto(first, install_state, 0.0);
    try renderInto(second, install_state, 0.25);

    var update_state = ui.FrameState{};
    ui.applyEvent(&update_state, .{ .operation = .update });
    ui.applyEvent(&update_state, .{ .stage = .installing_files });
    try renderInto(update, update_state, 0.0);

    try expectPixelPresent(update, argon_dark_accent);
    try std.testing.expect(!std.mem.eql(z2d.pixel.ARGB, first, second));
    try std.testing.expect(!std.mem.eql(z2d.pixel.ARGB, first, update));
    try std.testing.expect(countPixels(update, argon_dark_foreground) > 20);
}

test "updater renders full native frames at Flip and Brick scales" {
    for ([_]struct { width: u32, height: u32, scale: u8, spinner: Bounds, text: [3]Bounds }{
        .{ .width = 752, .height = 560, .scale = 2, .spinner = .{ .left = 351, .top = 134, .right = 401, .bottom = 184 }, .text = .{
            .{ .left = 304, .top = 213, .right = 446, .bottom = 231 },
            .{ .left = 238, .top = 253, .right = 512, .bottom = 276 },
            .{ .left = 217, .top = 300, .right = 534, .bottom = 324 },
        } },
        .{ .width = 1024, .height = 768, .scale = 3, .spinner = .{ .left = 474, .top = 165, .right = 550, .bottom = 242 }, .text = .{
            .{ .left = 404, .top = 283, .right = 618, .bottom = 311 },
            .{ .left = 305, .top = 342, .right = 717, .bottom = 378 },
            .{ .left = 275, .top = 413, .right = 750, .bottom = 450 },
        } },
    }) |panel| {
        const count = @as(usize, panel.width) * panel.height;
        const pixels = try std.testing.allocator.alloc(z2d.pixel.ARGB, count);
        defer std.testing.allocator.free(pixels);
        @memset(pixels, .{ .a = 0, .r = 0, .g = 0, .b = 0 });
        var surface = z2d.Surface{ .image_surface_argb = .{ .buf = pixels, .width = @intCast(panel.width), .height = @intCast(panel.height) } };
        var ctx = z2d.Context.init(std.testing.io, std.testing.allocator, &surface);
        defer ctx.deinit();
        const layout = Layout.init(panel.width, panel.height, null, panel.scale);
        try ui.renderFrameWithLayout(&ctx, &surface, .{}, 0, .{}, layout);
        try std.testing.expect(countPixels(pixels, argon_dark_background) > count / 2);
        try std.testing.expect(countPixels(pixels, argon_dark_foreground) > 20);
        try std.testing.expect(countPixels(pixels, argon_dark_accent) > 20);
        const spinner = colorBounds(pixels, panel.width, 0, panel.height - 1, argon_dark_accent).?;
        try std.testing.expectEqualDeep(panel.spinner, spinner);
        var text_run_start: ?usize = null;
        var run_count: usize = 0;
        for (0..panel.height) |row| {
            const has_text = colorBounds(pixels, panel.width, row, row, argon_dark_foreground) != null;
            if (has_text and text_run_start == null) text_run_start = row;
            if (!has_text and text_run_start != null) {
                try std.testing.expect(run_count < panel.text.len);
                const bounds = colorBounds(pixels, panel.width, text_run_start.?, row - 1, argon_dark_foreground).?;
                try std.testing.expectEqualDeep(panel.text[run_count], bounds);
                try std.testing.expect(bounds.left >= layout.origin_x and bounds.right < layout.origin_x + layout.viewport_width * layout.scale);
                try std.testing.expect(bounds.top >= layout.origin_y and bounds.bottom < layout.origin_y + layout.viewport_height * layout.scale);
                run_count += 1;
                text_run_start = null;
            }
        }
        try std.testing.expectEqual(@as(usize, 3), run_count);
        try std.testing.expect(spinner.left >= layout.origin_x and spinner.right < layout.origin_x + layout.viewport_width * layout.scale);
        try std.testing.expect(spinner.top >= layout.origin_y and spinner.bottom < layout.origin_y + layout.viewport_height * layout.scale);
    }
}

test "updater selects persisted scale and falls back for invalid settings" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var root_buf: [std.fs.max_path_bytes]u8 = undefined;
    const root_len = try tmp.dir.realPath(std.testing.io, &root_buf);
    const path = try std.fmt.allocPrint(std.testing.allocator, "{s}/settings.toml", .{root_buf[0..root_len]});
    defer std.testing.allocator.free(path);
    try std.testing.expectEqual(@as(u8, 3), ui.loadLayoutAt(std.testing.io, std.testing.allocator, path, 1024, 768, 3).scale);
    try std.Io.Dir.writeFile(tmp.dir, std.testing.io, .{ .sub_path = "settings.toml", .data = "ui_scale = 2\n" });
    try std.testing.expectEqual(@as(u8, 2), ui.loadLayoutAt(std.testing.io, std.testing.allocator, path, 1024, 768, 3).scale);
    try std.Io.Dir.writeFile(tmp.dir, std.testing.io, .{ .sub_path = "settings.toml", .data = "ui_scale = 4\n" });
    try std.testing.expectEqual(@as(u8, 3), ui.loadLayoutAt(std.testing.io, std.testing.allocator, path, 1024, 768, 3).scale);
    try std.Io.Dir.writeFile(tmp.dir, std.testing.io, .{ .sub_path = "settings.toml", .data = "ui_scale = nonsense\n" });
    try std.testing.expectEqual(@as(u8, 3), ui.loadLayoutAt(std.testing.io, std.testing.allocator, path, 1024, 768, 3).scale);
}
