//! Builds presenter frame requests and stages core pixels for hardware presentation.

const std = @import("std");
const device = @import("device");
const fb_mod = @import("fb");
const osd = @import("osd");
const display_effect = @import("display_effect");
const neon_ops = @import("video_neon.zig");
const frame_ops = @import("video_frame.zig");
const osd_plan = @import("video_osd_plan.zig");
const video_state = @import("video_state.zig");

const presenter = device.FramePresenter;
const request_types = device.frame_request;
const FrameRequest = request_types.FrameRequest;
const NeonCoreInput = neon_ops.NeonCoreInput;
const SoftwareFrame = frame_ops.SoftwareFrame;
const OsdTile = osd_plan.OsdTile;
const tileRect = osd_plan.tileRect;
const badgeRect = osd_plan.badgeRect;

/// Collects readiness conditions for beginning a hardware frame.
pub const FrameGate = struct {
    /// Reports whether hardware presentation is enabled.
    active: bool,
    /// Reports whether the display accepts page flips.
    present_ready: bool,
    /// Reports whether scaling geometry is computed.
    scale_ready: bool,
    /// Gives the drawn width in pixels.
    draw_w: u32,
    /// Gives the drawn height in pixels.
    draw_h: u32,
    /// Gives the on-screen drawn width.
    safe_w: u32,
    /// Gives the on-screen drawn height.
    safe_h: u32,
};

/// Returns true when presentation is active and all geometry is valid.
pub fn frameGateOpen(gate: FrameGate) bool {
    return gate.active and gate.present_ready and gate.scale_ready and
        gate.draw_w > 0 and gate.draw_h > 0 and
        gate.draw_w <= device.config.screen_width and gate.draw_h <= device.config.screen_height and
        gate.safe_w > 0 and gate.safe_h > 0 and gate.safe_w <= gate.draw_w and
        gate.safe_h <= gate.draw_h;
}

/// Describes one core frame with its viewport, lookup tables, and filter.
pub const FrameInput = struct {
    /// Borrows the validated core frame.
    frame: SoftwareFrame,
    /// Selects the destination page.
    back: u32,
    /// Gives the libretro pixel format.
    format: u32,
    /// Gives the left viewport offset.
    x_offset: u32,
    /// Gives the top viewport offset.
    y_offset: u32,
    /// Gives the drawn width in pixels.
    draw_w: u32,
    /// Gives the drawn height in pixels.
    draw_h: u32,
    /// Gives the on-screen drawn width.
    safe_w: u32,
    /// Gives the on-screen drawn height.
    safe_h: u32,
    /// Borrows reversed column lookup indices.
    col_lut_rev: []const u32 = &.{},
    /// Borrows row lookup indices.
    row_lut: []const u32 = &.{},
    /// Selects the scaling filter.
    filter: osd.ScalingFilter = .nearest,
    /// Requests narrow beam-attenuated staging for Nearest frames.
    crt: bool = false,
};

/// Returns the staged image size for the active filter, or null.
pub fn coreDimensions(input: FrameInput) ?@import("video_filter.zig").PrescaleGeometry {
    return switch (input.filter) {
        .nearest => if (input.crt)
            .{ .width = input.frame.width, .height = input.draw_h }
        else
            .{ .width = device.config.screen_width, .height = device.config.screen_height },
        .bilinear => .{ .width = input.frame.width, .height = input.frame.height },
        .sharp_bilinear => @import("video_filter.zig").prescaleGeometry(input.frame.width, input.frame.height, input.draw_w, input.draw_h),
    };
}

/// Stages a core frame into presenter staging pixels with the selected filter.
pub fn stageCoreFrame(
    staging_pixels: []u32,
    input: FrameInput,
    crt: bool,
    staged: request_types.StagedImage,
    stage_core: *const fn ([]u32, NeonCoreInput) bool,
) bool {
    const scale_state = &video_state.current().scale;
    if (input.filter != .nearest) {
        return neon_ops.stageIntegerCoreFrame(staging_pixels, input.frame, staged.stride_bytes / @sizeOf(u32), staged.width, staged.height);
    }
    const col_lut_rev = if (input.col_lut_rev.len != 0) input.col_lut_rev else scale_state.col_lut_rev[0..];
    const row_lut = if (input.row_lut.len != 0) input.row_lut else scale_state.row_lut[0..];
    if (input.crt) {
        return neon_ops.stageCrtNarrowFrame(staging_pixels, input.frame, staged.stride_bytes / @sizeOf(u32), input.draw_h, row_lut);
    }
    return stage_core(staging_pixels, .{
        .frame = input.frame,
        .format = input.format,
        .destination_stride = staged.stride_bytes / @sizeOf(u32),
        .draw_w = input.draw_w,
        .draw_h = input.draw_h,
        .x_offset = input.x_offset,
        .y_offset = input.y_offset,
        .col_lut_rev = col_lut_rev,
        .row_lut = row_lut,
        .filter = input.filter,
        .crt = crt,
        .beam = crt,
    });
}

/// Stages a core frame into a begun presenter frame; returns false without staging memory.
pub fn stageBegunCore(
    begun: ?*presenter.Frame,
    input: FrameInput,
    staged: request_types.StagedImage,
    stage_core: *const fn ([]u32, NeonCoreInput) bool,
) bool {
    const frame = begun orelse return false;
    const staging_pixels = presenter.stagingPixels(frame) orelse return false;
    return stageCoreFrame(staging_pixels, input, false, staged, stage_core);
}

/// Maps a software frame format to the presenter pixel format.
pub fn sourceFormat(frame: SoftwareFrame) request_types.PixelFormat {
    return switch (frame.format) {
        .rgb565 => .rgb565,
        .xrgb8888 => .xrgb8888,
    };
}

/// Returns the filter hardware staging uses: Nearest becomes native-size staging when the presenter scales sharply, except under CRT, which needs Nearest's row lookups.
pub fn hardwareFilter(filter: osd.ScalingFilter, crt: bool, scales_sharp: bool) osd.ScalingFilter {
    return if (filter == .nearest and !crt and scales_sharp) .bilinear else filter;
}

/// Reports whether hardware staging shows a cropped viewport; device-scaled axes would stretch the full source instead.
pub fn hardwareHonorsCrop(crop_x: u32, crop_y: u32, filter: osd.ScalingFilter, crt: bool) bool {
    if (crop_x == 0 and crop_y == 0) return true;
    if (filter != .nearest) return false;
    // CRT staging takes rows from lookups but leaves columns to the device.
    return !crt or crop_x == 0;
}

/// Builds the presenter effect for the active display effect, or null when unavailable.
pub fn effectRequest(active: display_effect.DisplayEffect, input: FrameInput) ?request_types.Effect {
    const scale_state = &video_state.current().scale;
    return switch (active) {
        .off => .none,
        .crt => .none,
        .lcd => .{ .lcd = .{
            .source_columns = if (input.col_lut_rev.len != 0) input.col_lut_rev else scale_state.col_lut_rev[0..],
            .source_rows = if (input.row_lut.len != 0) input.row_lut else scale_state.row_lut[0..],
        } },
    };
}

/// Builds a core-content presenter request.
pub fn coreFrameRequest(
    input: FrameInput,
    staged: request_types.StagedImage,
    effect: request_types.Effect,
    overlay: ?request_types.OverlayRects,
    osd_tile: ?osd_plan.OsdTile,
    badge: bool,
) FrameRequest {
    return .{
        .content = .{ .core = .{
            .source_width = input.frame.width,
            .source_height = input.frame.height,
            .source_format = sourceFormat(input.frame),
            .staged = staged,
            .staging = if (input.filter == .nearest and !input.crt) .cpu_scaled else .device_scaled,
            .viewport = .{
                .x_offset = input.x_offset,
                .y_offset = input.y_offset,
                .draw_width = input.draw_w,
                .draw_height = input.draw_h,
                .safe_width = input.safe_w,
                .safe_height = input.safe_h,
            },
            .effect = effect,
        } },
        .page = input.back,
        .overlay = overlay,
        .osd = osd_plan.tileRect(osd_tile),
        .badge = if (badge) osd_plan.badgeRect() else null,
    };
}

/// Builds a settings-image presenter request.
pub fn settingsFrameRequest(back: u32, tile: ?osd_plan.OsdTile) FrameRequest {
    return .{ .content = .display_image, .page = back, .osd = osd_plan.tileRect(tile) };
}

/// Builds a full-image transition presenter request.
pub fn transitionFrameRequest() FrameRequest {
    return .{ .content = .display_image, .page = 0 };
}

/// Builds a dual-screen presenter request for native DS frames.
pub fn dualScreenRequest(
    rect: request_types.Rect,
    swapped: bool,
    inset: bool,
    full_display: bool,
    back: u32,
    overlay: ?request_types.OverlayRects,
    tile: ?osd_plan.OsdTile,
) FrameRequest {
    return .{
        .content = .{ .dual_screen = .{
            .placement = rect,
            .screen = .{ .width = 256, .height = 192, .stride_bytes = 256 * 4 },
            .swapped = swapped,
            .inset = inset,
            .full_display = full_display,
        } },
        .page = back,
        .overlay = overlay,
        .osd = osd_plan.tileRect(tile),
    };
}

/// Copies presenter submission fields into a blit job.
pub fn applySubmission(job: *fb_mod.BlitJob, submission: request_types.Submission) void {
    job.hw_submit_plan = submission.run;
    job.hw_dst_padd = submission.token;
    job.hw_context = submission.context;
    job.hw_on_complete_ctx = submission.complete;
    job.hw_presents = submission.presents;
}
