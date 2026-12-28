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
const black = z2d.pixel.ARGB{ .a = 0xff, .r = 0, .g = 0, .b = 0 };
const white = z2d.pixel.ARGB{ .a = 0xff, .r = 0xff, .g = 0xff, .b = 0xff };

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
        if (!std.meta.eql(pixel, black)) count += 1;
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

    try std.testing.expect(countPixels(pixels, black) > pixel_count / 2);
    try expectPixelPresent(pixels, black);
    try expectPixelPresent(pixels, white);
    try std.testing.expect(countPixels(pixels, white) > 20);
    try std.testing.expect(countNonBackgroundInRows(pixels, 200, 270) > 0);
    try std.testing.expect(countNonBackgroundInRows(pixels, 270, 320) > 0);
}

test "updater frame uses the supplied palette" {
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

    var runs: [4]RowRun = undefined;
    const run_count = try collectRowRuns(pixels, white, &runs);
    try std.testing.expectEqual(@as(usize, 3), run_count);
    try std.testing.expect(runs[0].last < runs[1].first);
    try std.testing.expect(runs[1].last < runs[2].first);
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

    try expectPixelPresent(update, white);
    try std.testing.expect(!std.mem.eql(z2d.pixel.ARGB, first, second));
    try std.testing.expect(!std.mem.eql(z2d.pixel.ARGB, first, update));
    try std.testing.expect(countPixels(update, white) > 20);
}

fn halfTurn(b: Bounds, width: usize, height: usize) Bounds {
    return .{ .left = width - 1 - b.right, .top = height - 1 - b.bottom, .right = width - 1 - b.left, .bottom = height - 1 - b.top };
}

fn expectNear(expected: Bounds, actual: Bounds) !void {
    inline for (.{ "left", "top", "right", "bottom" }) |field| {
        const e: isize = @intCast(@field(expected, field));
        const a: isize = @intCast(@field(actual, field));
        if (@abs(e - a) > 1) {
            std.debug.print("{s}: expected {d} got {d}\n", .{ field, e, a });
            return error.TestUnexpectedResult;
        }
    }
}

test "updater renders full native frames at Flip and 1024x768 layout scales" {
    for ([_]struct { width: u32, height: u32, scale: u8, spinner: Bounds, text: [2]Bounds }{
        .{ .width = 752, .height = 560, .scale = 2, .spinner = .{ .left = 351, .top = 134, .right = 401, .bottom = 184 }, .text = .{
            .{ .left = 238, .top = 253, .right = 512, .bottom = 276 },
            .{ .left = 217, .top = 300, .right = 534, .bottom = 324 },
        } },
        .{ .width = 1024, .height = 768, .scale = 3, .spinner = .{ .left = 474, .top = 165, .right = 550, .bottom = 242 }, .text = .{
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
        try std.testing.expect(countPixels(pixels, black) > count / 2);
        try std.testing.expect(countPixels(pixels, white) > 20);
        // The frame is upright and logical: the panel-order bounds above, turned by half, with
        // text within one pixel (glyphs now snap upright before the display turns the page).
        const spinner_bounds = halfTurn(panel.spinner, panel.width, panel.height);
        const spinner = colorBounds(pixels, panel.width, spinner_bounds.top, panel.height - 1, white).?;
        try std.testing.expectEqualDeep(spinner_bounds, spinner);
        var text_run_start: ?usize = null;
        var run_count: usize = 0;
        for (0..spinner_bounds.top) |row| {
            const has_text = colorBounds(pixels, panel.width, row, row, white) != null;
            if (has_text and text_run_start == null) text_run_start = row;
            if (!has_text and text_run_start != null) {
                try std.testing.expect(run_count < panel.text.len);
                const bounds = colorBounds(pixels, panel.width, text_run_start.?, row - 1, white).?;
                try expectNear(halfTurn(panel.text[panel.text.len - 1 - run_count], panel.width, panel.height), bounds);
                try std.testing.expect(bounds.left >= layout.origin_x and bounds.right < layout.origin_x + layout.viewport_width * layout.scale);
                try std.testing.expect(bounds.top >= layout.origin_y and bounds.bottom < layout.origin_y + layout.viewport_height * layout.scale);
                run_count += 1;
                text_run_start = null;
            }
        }
        try std.testing.expectEqual(@as(usize, 2), run_count);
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

/// Holds a quarter-turned panel's two pages in memory.
const QuarterFb = struct {
    const display = ui.display;

    info: display.VarScreenInfo,
    mapped: []u8,

    fn create(allocator: std.mem.Allocator) !QuarterFb {
        var info = std.mem.zeroes(display.VarScreenInfo);
        info.xres = screen_height;
        info.yres = screen_width;
        info.xres_virtual = screen_height;
        info.yres_virtual = screen_width * 2;
        info.bits_per_pixel = 32;
        const mapped = try allocator.alloc(u8, pixel_count * 4 * 2);
        @memset(mapped, 0);
        return .{ .info = info, .mapped = mapped };
    }

    fn getVar(context: *anyopaque, out: *display.VarScreenInfo) bool {
        const self: *QuarterFb = @ptrCast(@alignCast(context));
        out.* = self.info;
        return true;
    }

    fn pan(context: *anyopaque, info: *const display.VarScreenInfo) bool {
        const self: *QuarterFb = @ptrCast(@alignCast(context));
        self.info.yoffset = info.yoffset;
        return true;
    }

    fn fb(self: *QuarterFb) display.Fb {
        return .{ .context = self, .getVarFn = getVar, .panFn = pan, .mapped = self.mapped, .line_length = screen_height * 4 };
    }
};

test "updater screen upright on rotated_90" {
    const allocator = std.testing.allocator;
    var fake = try QuarterFb.create(allocator);
    defer allocator.free(fake.mapped);
    const QuarterDisplay = ui.display.Display(.rotated_90);
    const opened = try QuarterDisplay.openFb(fake.fb(), null);
    var presenter = try ui.PresenterFor(QuarterDisplay).initWithDisplay(allocator, std.testing.io, opened, Layout.init(screen_width, screen_height, null, 2));
    defer presenter.deinit();

    var state = ui.FrameState{};
    ui.applyEvent(&state, .{ .operation = .install });
    ui.applyEvent(&state, .{ .stage = .installing_files });
    try presenter.draw(state, 0.0);

    // Reading the shown page back gives the upright logical frame that was drawn.
    const shown = try allocator.alloc(u32, pixel_count);
    defer allocator.free(shown);
    try presenter.display.readShown(shown);
    const logical = std.mem.bytesAsSlice(u32, std.mem.sliceAsBytes(presenter.surface.image_surface_argb.buf));
    try std.testing.expectEqualSlices(u32, @alignCast(logical), shown);

    // Upright: title, summary and spinner run top to bottom in that order.
    const pixels: []const z2d.pixel.ARGB = @ptrCast(shown);
    var runs: [4]RowRun = undefined;
    const run_count = try collectRowRuns(pixels, white, &runs);
    try std.testing.expectEqual(@as(usize, 3), run_count);
    try std.testing.expect(runs[0].last < runs[1].first);
    try std.testing.expect(runs[1].last < runs[2].first);
    // The panel page is the quarter turn of that frame, not a copy of it.
    try std.testing.expect(!std.mem.eql(u8, std.mem.sliceAsBytes(shown), fake.mapped[0 .. pixel_count * 4]) or
        !std.mem.eql(u8, std.mem.sliceAsBytes(shown), fake.mapped[pixel_count * 4 ..]));
}
