//! Renders the standalone updater's fixed, semantic progress screen.

const std = @import("std");
const atlas = @import("atlas");
const shared_ui = @import("ui");
const transaction = @import("transaction");
const z2d = @import("z2d");

const background_color: u32 = 0xff11151d;
const foreground_color: u32 = 0xfff4f7fb;
const accent_color: u32 = 0xff72d6ad;
const muted_color: u32 = 0xff78879a;

/// Holds the semantic progress values needed to draw one updater frame.
pub const FrameState = struct {
    /// Identifies whether the frame describes a first install or an update.
    operation: ?transaction.OperationKind = null,
    /// Identifies the current high-level transaction stage.
    stage: ?transaction.ProgressStage = null,
    /// Identifies a terminal failure, when the transaction cannot continue.
    failure: ?transaction.FailureKind = null,
};

fn summaryText(stage: ?transaction.ProgressStage, failure: ?transaction.FailureKind) []const u8 {
    if (failure) |kind| {
        return switch (kind) {
            .validation => "The update package is not valid",
            .transaction => "The update could not be completed",
            .recovery => "Argon could not recover the update",
        };
    }

    return switch (stage orelse return "Preparing the updater") {
        .checking_package => "Checking the update package",
        .verifying_release => "Verifying the release",
        .preparing_files => "Preparing the new files",
        .installing_files => "Installing system files",
        .activating_release => "Activating the new release",
        .recovering_transaction => "Recovering the previous update",
        .committing => "Finishing the update",
        .ready_to_launch => "Starting Argon",
    };
}

/// Applies one progress event without retaining paths or transaction data.
pub fn applyEvent(state: *FrameState, event: transaction.ProgressEvent) void {
    switch (event) {
        .operation => |operation| state.operation = operation,
        .stage => |stage| state.stage = stage,
        .failed => |failure| state.failure = failure,
    }
}

/// Returns the operation title, defaulting to the pre-classification copy.
pub fn title(state: FrameState) []const u8 {
    return switch (state.operation orelse return "Preparing Argon") {
        .install => "Installing Argon",
        .update => "Updating Argon",
    };
}

/// Returns the friendly stage or failure summary for the current state.
pub fn summary(state: FrameState) []const u8 {
    return summaryText(state.stage, state.failure);
}

/// Renders one fixed-palette updater frame into the caller-owned surface.
pub fn renderFrame(ctx: *z2d.Context, surface: *z2d.Surface, state: FrameState, spinner_phase: f64) !void {
    const width_i = surface.getWidth();
    const height_i = surface.getHeight();
    if (width_i <= 0 or height_i <= 0) return;

    const width: u32 = @intCast(width_i);
    const height: u32 = @intCast(height_i);
    surface.paintPixel(.{ .argb = shared_ui.argbFromU32(background_color) });

    if (surface.* != .image_surface_argb) return;
    const pixels = std.mem.bytesAsSlice(u32, std.mem.sliceAsBytes(surface.image_surface_argb.buf));
    const width_f: f64 = @floatFromInt(width);
    const height_f: f64 = @floatFromInt(height);
    const center_x = width_f / 2.0;

    const saved_transform = ctx.getTransformation();
    defer ctx.setTransformation(saved_transform);
    ctx.translate(width_f, height_f);
    ctx.rotate(std.math.pi);

    try shared_ui.spinner(ctx, center_x, height_f / 2.0 + 120.0, 24.0, spinner_phase, shared_ui.argbFromU32(accent_color));

    const title_atlas = atlas.getAtlas(.bold, 36.0);
    const supporting_atlas = atlas.getAtlas(.regular, 28.0);
    const title_text = title(state);
    const summary_text = summary(state);
    const note_text = "Please wait";

    const title_x = center_x - @as(f64, @floatCast(atlas.measureText(title_atlas, title_text))) / 2.0;
    const summary_x = center_x - @as(f64, @floatCast(atlas.measureText(supporting_atlas, summary_text))) / 2.0;
    const note_x = center_x - @as(f64, @floatCast(atlas.measureText(supporting_atlas, note_text))) / 2.0;

    atlas.drawText(title_atlas, pixels, width, title_text, @floatCast(title_x), @floatCast(height_f / 2.0 + 55.0), foreground_color);
    atlas.drawText(supporting_atlas, pixels, width, summary_text, @floatCast(summary_x), @floatCast(height_f / 2.0 + 5.0), foreground_color);
    atlas.drawText(supporting_atlas, pixels, width, note_text, @floatCast(note_x), @floatCast(height_f / 2.0 - 40.0), muted_color);
}
