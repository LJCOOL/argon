//! Verifies updater progress state mapping and frame rendering.

const std = @import("std");
const ui = @import("updater_ui");
const z2d = @import("z2d");
const transaction = @import("updater_transaction");

const screen_width = 752;
const screen_height = 560;
const pixel_count = screen_width * screen_height;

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
    const expected = z2d.pixel.ARGB{ .a = 0xff, .r = 0x11, .g = 0x15, .b = 0x1d };
    var count: usize = 0;
    for (pixels[first_row * screen_width .. last_row * screen_width]) |pixel| {
        if (!std.meta.eql(pixel, expected)) count += 1;
    }
    return count;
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

test "updater maps semantic progress events to approved copy" {
    var state = ui.FrameState{};
    try std.testing.expectEqualStrings("Preparing Argon", ui.title(state));
    try std.testing.expectEqualStrings("Preparing the updater", ui.summary(state));

    ui.applyEvent(&state, .{ .operation = .install });
    ui.applyEvent(&state, .{ .stage = .installing_files });
    try std.testing.expectEqualStrings("Installing Argon", ui.title(state));
    try std.testing.expectEqualStrings("Installing system files", ui.summary(state));

    ui.applyEvent(&state, .{ .operation = .update });
    try std.testing.expectEqualStrings("Updating Argon", ui.title(state));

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

    try std.testing.expect(countPixels(pixels, .{ .a = 0xff, .r = 0x11, .g = 0x15, .b = 0x1d }) > pixel_count / 2);
    try expectPixelPresent(pixels, .{ .a = 0xff, .r = 0x11, .g = 0x15, .b = 0x1d });
    try expectPixelPresent(pixels, .{ .a = 0xff, .r = 0xf4, .g = 0xf7, .b = 0xfb });
    try expectPixelPresent(pixels, .{ .a = 0xff, .r = 0x72, .g = 0xd6, .b = 0xad });
    try std.testing.expect(countPixels(pixels, .{ .a = 0xff, .r = 0xf4, .g = 0xf7, .b = 0xfb }) > 20);
    try std.testing.expect(countPixels(pixels, .{ .a = 0xff, .r = 0x78, .g = 0x87, .b = 0x9a }) > 0);
    try std.testing.expect(countNonBackgroundInRows(pixels, 200, 270) > 0);
    try std.testing.expect(countNonBackgroundInRows(pixels, 270, 320) > 0);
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

    try expectPixelPresent(update, .{ .a = 0xff, .r = 0x72, .g = 0xd6, .b = 0xad });
    try std.testing.expect(!std.mem.eql(z2d.pixel.ARGB, first, second));
    try std.testing.expect(!std.mem.eql(z2d.pixel.ARGB, first, update));
    try std.testing.expect(countPixels(update, .{ .a = 0xff, .r = 0xf4, .g = 0xf7, .b = 0xfb }) > 20);
}
