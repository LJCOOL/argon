//! Composes and presents runner frames on the Flip through ordered MI_GFX operations.

const std = @import("std");
const builtin = @import("builtin");
const device = @import("device");
const fb = @import("fb");
const flip_gfx = @import("flip_gfx.zig");
const flip_gfx_backend = @import("flip_gfx_backend");
const display_effect = @import("display_effect");

const request_types = device.frame_request;

/// Describes one frame for a presenter without addresses or composition details.
pub const FrameRequest = request_types.FrameRequest;
/// Names a retained composition layer: overlay, osd, or badge.
pub const Layer = flip_gfx.Layer;
/// Holds one frame's staging and composition state until released.
pub const Frame = flip_gfx.FrameLease;
/// Describes the OSD layer stride, height, and allocation size.
pub const OsdLayerDimensions = flip_gfx.OsdLayerDimensions;
/// Computes ARGB OSD storage dimensions for a screen width and UI scale.
pub const osdLayerDimensions = flip_gfx.osdLayerDimensions;
/// Supplies the I/O instance used for staging synchronization.
pub const setIo = flip_gfx.setIo;
/// Returns the writable bytes of a layer, or null when unavailable.
pub const layerBytes = flip_gfx.layerBytes;
/// Returns a layer's ARGB8888 stride in bytes, or null when unavailable.
pub const layerStrideBytes = flip_gfx.layerStrideBytes;
/// Takes the staging allocation for a caller that reads it outside a frame.
pub const acquireStaging = flip_gfx.acquireStaging;
/// Releases staging taken by `acquireStaging`; callable from a completion callback.
pub const releaseStaging = flip_gfx.releaseStaging;
/// Releases a frame after its job completes; callable from the worker thread.
pub const releaseFrame = flip_gfx.releaseFrameLease;
/// Returns the padded ARGB8888 staging stride for a width, or null when too wide.
pub const stagingStrideBytes = flip_gfx.stagingArgb8888StrideBytes;

const screen_width: u32 = device.config.screen_width;
const screen_height: u32 = device.config.screen_height;

/// Reports how a presentation attempt ended.
pub const Status = enum {
    /// The frame reached the display.
    presented,
    /// The display cannot take the frame, so the caller should present in software.
    unavailable,
    /// The hardware rejected the frame after it was accepted.
    failed,
};

/// Describes the framebuffer the presenter will write pages into.
pub const DisplayLayout = struct {
    /// Gives the open framebuffer descriptor.
    fd: i32,
    /// Counts display pages available for page flipping.
    page_count: u32,
    /// Gives the framebuffer row stride in bytes.
    line_length_bytes: u32,
    /// Gives the visible row count of one page.
    rows: u32,
    /// Gives the total row count across all pages.
    virtual_rows: u32,
    /// Reports whether the framebuffer is memory-mapped.
    mapped: bool,
    /// Reports whether pages are flipped by an asynchronous worker.
    buffered: bool,
};

/// Reports which presenter resources exist so a request can be accepted before locking.
pub const Availability = struct {
    clear_source: bool = false,
    overlay_layer: bool = false,
    osd_layer: bool = false,
    badge_layer: bool = false,
    scanline_mask: bool = true,
    lcd_mask: bool = true,
};

/// Holds the source descriptors one plan composes from.
pub const Sources = struct {
    clear: ?flip_gfx.PlanSource = null,
    core: ?flip_gfx.PlanSource = null,
    effect: ?flip_gfx.PlanSource = null,
    overlay: ?flip_gfx.PlanSource = null,
    osd: ?flip_gfx.PlanSource = null,
    badge: ?flip_gfx.PlanSource = null,
};

/// Locates a display rectangle on the physical panel.
pub const PanelRect = struct { x: u32, y: u32 };

var display_base: u64 = 0;
var display_line_length: u32 = 0;
var display_rows: u32 = 0;
var log_fn: ?*const fn (msg: []const u8) void = null;

fn log(msg: []const u8) void {
    if (log_fn) |sink| sink(msg);
}

/// Installs the diagnostic log sink, or clears it with null.
pub fn setLogger(sink: ?*const fn (msg: []const u8) void) void {
    log_fn = sink;
    flip_gfx.setLogger(sink);
}

/// Reports whether a framebuffer stride and height allow tightly packed page addressing.
pub fn layoutCompatible(line_length_bytes: u32, rows: u32) bool {
    return line_length_bytes == screen_width * device.config.bytes_per_pixel and rows == screen_height;
}

fn readDisplayBase(fd: i32) u64 {
    if (comptime builtin.os.tag != .linux) return 0;
    var info: fb.FbFixScreenInfo = undefined;
    const result = std.os.linux.ioctl(fd, fb.FBIOGET_FSCREENINFO, @intFromPtr(&info));
    if (@as(isize, @bitCast(result)) < 0) return 0;
    return @intCast(info.smem_start);
}

/// Opens hardware composition for a framebuffer layout and returns whether frames can be presented.
pub fn init(layout: DisplayLayout) bool {
    display_base = 0;
    display_line_length = layout.line_length_bytes;
    display_rows = layout.rows;
    const base = readDisplayBase(layout.fd);
    if (std.c.getenv("ARGON_MI_GFX")) |value| {
        if (std.mem.eql(u8, std.mem.span(value), "0")) {
            log("video: MI_GFX disabled by ARGON_MI_GFX=0");
            return false;
        }
    }
    if (!layout.buffered or !layout.mapped) return false;
    if (layout.page_count < 2 or base == 0) return false;
    if (layout.rows != screen_height) return false;
    if (layout.line_length_bytes != screen_width * device.config.bytes_per_pixel) {
        log("video: framebuffer stride mismatch; MI_GFX disabled");
        return false;
    }
    if (layout.virtual_rows < layout.rows * layout.page_count) return false;
    if (!flip_gfx.loadLibs() or !flip_gfx.initMma()) return false;
    display_base = base;
    log("video: MI_GFX present active");
    return true;
}

/// Releases hardware composition resources and forgets the bound framebuffer.
pub fn deinit() void {
    flip_gfx.deinitMma();
    flip_gfx.closeDev();
    display_base = 0;
}

/// Reports whether composition resources are allocated.
pub fn isInitialized() bool {
    return flip_gfx.isInitialized();
}

/// Reports whether the bound framebuffer can receive tightly packed pages.
pub fn displayReady() bool {
    return display_base != 0 and layoutCompatible(display_line_length, display_rows);
}

fn pageAddress(page: u32) u64 {
    return flip_gfx.pagePhysicalAddress(display_base, page, display_rows, display_line_length);
}

/// Converts a logical rectangle origin into its physical panel corner.
pub fn panelRect(x_offset: u32, y_offset: u32, width: u32, height: u32) PanelRect {
    return .{
        .x = screen_width -| x_offset -| width,
        .y = screen_height -| y_offset -| height,
    };
}

/// Returns the LCD mask destination for a fitted viewport.
pub fn lcdMaskRect(x_offset: u32, y_offset: u32, safe_w: u32, safe_h: u32) struct { dst_x: u32, dst_y: u32, dst_w: u32, dst_h: u32 } {
    const destination = panelRect(x_offset, y_offset, safe_w, safe_h);
    return .{ .dst_x = destination.x, .dst_y = destination.y, .dst_w = safe_w, .dst_h = safe_h };
}

fn sourceFitsStaging(width: u32, height: u32) bool {
    return width > 0 and height > 0 and width <= screen_width and height <= screen_height;
}

/// Decides whether a request can compose from the available resources.
pub fn accepts(request: *const FrameRequest, available: Availability) bool {
    switch (request.content) {
        .core => |core| {
            if (!sourceFitsStaging(core.source_width, core.source_height)) return false;
            if (!available.clear_source) return false;
            const effect_ready = switch (core.effect) {
                .none => true,
                .crt => available.scanline_mask,
                .lcd => available.lcd_mask,
            };
            if (!effect_ready) return false;
        },
        .display_image => {},
        .dual_screen => |dual| if (!dual.full_display and !available.clear_source) return false,
    }
    return (request.overlay == null or available.overlay_layer) and
        (request.osd == null or available.osd_layer) and
        (request.badge == null or available.badge_layer);
}

fn currentAvailability() Availability {
    const clear = flip_gfx.clearSource();
    return .{
        .clear_source = if (clear) |source| flip_gfx.isValidPlanSource(source) else false,
        .overlay_layer = flip_gfx.layerBytes(.overlay) != null,
        .osd_layer = flip_gfx.layerBytes(.osd) != null,
        .badge_layer = flip_gfx.layerBytes(.badge) != null,
        .scanline_mask = flip_gfx.scanlineMaskAvailable(),
        .lcd_mask = flip_gfx.lcdMaskAvailable(),
    };
}

fn layerSourceFor(layer: Layer, rect: request_types.Rect) ?flip_gfx.PlanSource {
    const stride_bytes = flip_gfx.layerStrideBytes(layer) orelse return null;
    const used_bytes = std.math.mul(u32, rect.height, stride_bytes) catch return null;
    return flip_gfx.layerSource(layer, rect.width, rect.height, used_bytes);
}

fn layerSources(request: *const FrameRequest) Sources {
    return .{
        .overlay = if (request.overlay != null) flip_gfx.layerSource(.overlay, screen_width, screen_height, flip_gfx.overlayLayerUsedBytes()) else null,
        .osd = if (request.osd) |rect| layerSourceFor(.osd, rect) else null,
        .badge = if (request.badge) |rect| layerSourceFor(.badge, rect) else null,
    };
}

fn appendBlend(
    frame: *Frame,
    source: ?flip_gfx.PlanSource,
    dst_x: u32,
    dst_y: u32,
    dst_w: u32,
    dst_h: u32,
    rotation: flip_gfx_backend.Rotation,
) bool {
    const source_value = source orelse return false;
    return frame.plan.append(.{ .blend = .{
        .source = source_value,
        .dst_x = dst_x,
        .dst_y = dst_y,
        .dst_w = dst_w,
        .dst_h = dst_h,
        .rotation = rotation,
    } });
}

fn appendTile(frame: *Frame, source: ?flip_gfx.PlanSource, rect: request_types.Rect) bool {
    if (rect.width == 0 or rect.height == 0 or rect.x > screen_width or
        rect.width > screen_width - rect.x or rect.y > screen_height or
        rect.height > screen_height - rect.y)
    {
        return false;
    }
    return appendBlend(
        frame,
        source,
        screen_width - rect.x - rect.width,
        screen_height - rect.y - rect.height,
        rect.width,
        rect.height,
        .rotate_180,
    );
}

fn appendOverlayRect(frame: *Frame, source: ?flip_gfx.PlanSource, rect: request_types.Rect) bool {
    var offset = source orelse return false;
    if (rect.width == 0 or rect.height == 0 or rect.x > screen_width or rect.width > screen_width - rect.x or
        rect.y > screen_height or rect.height > screen_height - rect.y) return false;
    offset.padd += @as(u64, rect.y) * offset.stride_bytes + @as(u64, rect.x) * device.config.bytes_per_pixel;
    offset.width = rect.width;
    offset.height = rect.height;
    offset.used_bytes = (rect.height - 1) * offset.stride_bytes + rect.width * device.config.bytes_per_pixel;
    return appendBlend(frame, offset, rect.x, rect.y, rect.width, rect.height, .none);
}

fn appendLayers(frame: *Frame, request: *const FrameRequest, sources: Sources) bool {
    if (request.overlay) |overlay| {
        for (overlay.rects[0..overlay.len]) |rect| {
            if (!appendOverlayRect(frame, sources.overlay, rect)) return false;
        }
    }
    if (request.osd) |rect| {
        if (rect.y < screen_height and !appendTile(frame, sources.osd, rect)) return false;
    }
    if (request.badge) |rect| {
        if (!appendTile(frame, sources.badge, rect)) return false;
    }
    return true;
}

fn appendClear(frame: *Frame, source: flip_gfx.PlanSource, rect: request_types.Rect) bool {
    return frame.plan.append(.{ .primary = .{
        .source = source,
        .format = .argb8888,
        .dst_x = rect.x,
        .dst_y = rect.y,
        .dst_w = rect.width,
        .dst_h = rect.height,
        .rotation = .none,
    } });
}

/// Holds up to four physical-space border strips; only the first len entries are valid.
pub const BorderRects = struct {
    /// Stores strips in top, bottom, left, right order.
    rects: [4]request_types.Rect,
    /// Counts the leading valid entries of rects.
    len: u8,
};

/// Returns strips outside a destination: top, bottom, left, right; empty strips are omitted.
pub fn borderRects(destination: PanelRect, width: u32, height: u32) BorderRects {
    var result = BorderRects{ .rects = undefined, .len = 0 };
    const right_x = destination.x + width;
    const bottom_y = destination.y + height;
    const candidates = [4]request_types.Rect{
        .{ .x = 0, .y = 0, .width = screen_width, .height = destination.y },
        .{ .x = 0, .y = bottom_y, .width = screen_width, .height = screen_height -| bottom_y },
        .{ .x = 0, .y = destination.y, .width = destination.x, .height = height },
        .{ .x = right_x, .y = destination.y, .width = screen_width -| right_x, .height = height },
    };
    for (candidates) |rect| {
        if (rect.width == 0 or rect.height == 0) continue;
        result.rects[result.len] = rect;
        result.len += 1;
    }
    return result;
}

fn viewportValid(viewport: request_types.Viewport) bool {
    return viewport.draw_width != 0 and viewport.draw_height != 0 and
        viewport.safe_width != 0 and viewport.safe_height != 0 and
        viewport.safe_width <= viewport.draw_width and viewport.safe_height <= viewport.draw_height and
        viewport.x_offset <= screen_width and viewport.y_offset <= screen_height and
        viewport.safe_width <= screen_width - viewport.x_offset and
        viewport.safe_height <= screen_height - viewport.y_offset;
}

/// Builds and validates the ordered operations for a core frame from prepared sources.
pub fn buildCorePlan(frame: *Frame, request: *const FrameRequest, core: request_types.CoreFrame, sources: Sources) bool {
    frame.plan = .{};
    frame.crt_coverage = null;
    frame.native_core = core.staging == .device_scaled;
    const viewport = core.viewport;
    if (core.source_width == 0 or core.source_height == 0 or !viewportValid(viewport)) return false;

    switch (core.effect) {
        .crt => |crt| {
            if (crt.beam_coverage.len < viewport.safe_height) return false;
            var coverage: [screen_height]u8 = @splat(0);
            for (0..viewport.safe_height) |row| {
                const physical_y = screen_height - 1 - viewport.y_offset - row;
                coverage[physical_y] = crt.beam_coverage[row];
            }
            frame.crt_coverage = coverage;
        },
        .none, .lcd => {},
    }

    const clear_source = sources.clear orelse return false;
    const core_source = sources.core orelse return false;

    const destination = panelRect(viewport.x_offset, viewport.y_offset, viewport.safe_width, viewport.safe_height);
    const native = core.staging == .device_scaled;
    const primary_dst_x = if (native) destination.x else 0;
    const primary_dst_y = if (native) destination.y else 0;
    const primary_dst_w = if (native) viewport.safe_width else screen_width;
    const primary_dst_h = if (native) viewport.safe_height else screen_height;
    if (native and (viewport.safe_width != viewport.draw_width or viewport.safe_height != viewport.draw_height)) return false;
    if (!flip_gfx.isValidArgb8888Blit(core_source.width, core_source.height, core_source.stride_bytes, primary_dst_x, primary_dst_y, primary_dst_w, primary_dst_h)) return false;
    frame.plan.clear_required = false;
    const borders = borderRects(.{ .x = primary_dst_x, .y = primary_dst_y }, primary_dst_w, primary_dst_h);
    for (borders.rects[0..borders.len]) |rect| {
        if (!appendClear(frame, clear_source, rect)) return false;
    }
    if (!frame.plan.append(.{ .primary = .{
        .source = core_source,
        .format = .argb8888,
        .dst_x = primary_dst_x,
        .dst_y = primary_dst_y,
        .dst_w = primary_dst_w,
        .dst_h = primary_dst_h,
        .rotation = if (native) .rotate_180 else .none,
    } })) return false;

    const upright_effect = core.source_format == .xrgb8888 or native;
    switch (core.effect) {
        .none => {},
        .crt, .lcd => {
            const source = sources.effect orelse return false;
            const dst_x = if (upright_effect) destination.x else 0;
            const dst_y = if (upright_effect) destination.y else 0;
            const dst_w = if (upright_effect) viewport.safe_width else screen_width;
            const dst_h = if (upright_effect) viewport.safe_height else screen_height;
            const rotation: flip_gfx_backend.Rotation = if (upright_effect) .rotate_180 else .none;
            if (!appendBlend(frame, source, dst_x, dst_y, dst_w, dst_h, rotation)) return false;
        },
    }

    if (!appendLayers(frame, request, sources)) return false;
    return frame.plan.validate();
}

/// Builds and validates the operations for a complete display-native image.
pub fn buildDisplayImagePlan(frame: *Frame, request: *const FrameRequest, sources: Sources) bool {
    frame.plan = .{ .clear_required = false };
    frame.crt_coverage = null;
    frame.native_core = false;
    const source = sources.core orelse return false;
    if (!frame.plan.append(.{ .primary = .{
        .source = source,
        .format = .argb8888,
        .dst_x = 0,
        .dst_y = 0,
        .dst_w = screen_width,
        .dst_h = screen_height,
        .rotation = .none,
    } })) return false;
    if (!appendLayers(frame, request, sources)) return false;
    return frame.plan.validate();
}

/// Builds and validates the operations for two stacked screens.
pub fn buildDualScreenPlan(frame: *Frame, request: *const FrameRequest, dual: request_types.DualScreen, sources: Sources) bool {
    frame.plan = .{ .clear_required = !dual.full_display };
    frame.crt_coverage = null;
    frame.native_core = false;
    if (dual.placement.width == 0 or dual.placement.height == 0) return false;
    const top = sources.core orelse return false;
    var bottom = top;
    bottom.padd += @as(u64, dual.screen.stride_bytes) * dual.screen.height;
    const main_source = if (dual.swapped) bottom else top;
    const inset_source = if (dual.swapped) top else bottom;
    const place = dual.placement;
    const main_dst = panelRect(place.x, place.y, place.width, place.height);
    const inset_x = (place.width + 1) / 2;
    const inset_y = (place.height + 1) / 2;
    const inset_dst = panelRect(place.x + inset_x, place.y + inset_y, place.width - inset_x, place.height - inset_y);
    if (!dual.full_display) {
        const clear_source = sources.clear orelse return false;
        if (!appendClear(frame, clear_source, .{ .x = 0, .y = 0, .width = screen_width, .height = screen_height })) return false;
    }
    if (!frame.plan.append(.{ .primary = .{
        .source = main_source,
        .format = .argb8888,
        .dst_x = main_dst.x,
        .dst_y = main_dst.y,
        .dst_w = place.width,
        .dst_h = place.height,
        .rotation = .rotate_180,
    } })) return false;
    if (dual.inset) {
        if (!appendBlend(frame, inset_source, inset_dst.x, inset_dst.y, place.width - inset_x, place.height - inset_y, .rotate_180)) return false;
    }
    if (!appendLayers(frame, request, sources)) return false;
    return frame.plan.validate();
}

fn effectFormat(core: request_types.CoreFrame) request_types.PixelFormat {
    return if (core.staging == .device_scaled) .xrgb8888 else core.source_format;
}

/// Derives the geometry key that fully determines a core frame's scanline mask.
pub fn scanlineMaskKey(core: request_types.CoreFrame) flip_gfx.ScanlineMaskKey {
    return .{
        .source_h = core.source_height,
        .draw_h = core.viewport.draw_height,
        .safe_h = core.viewport.safe_height,
        .y_offset = core.viewport.y_offset,
        .format = switch (effectFormat(core)) {
            .xrgb8888 => .argb8888,
            .rgb565 => .rgb565,
        },
    };
}

fn lcdMaskUpright(core: request_types.CoreFrame) bool {
    return core.source_format == .rgb565 and core.staging == .cpu_scaled;
}

/// Derives the geometry key that fully determines a core frame's LCD mask.
pub fn lcdMaskKey(core: request_types.CoreFrame) flip_gfx.LcdMaskKey {
    const viewport = core.viewport;
    const destination = lcdMaskRect(viewport.x_offset, viewport.y_offset, viewport.safe_width, viewport.safe_height);
    return .{
        .source_w = core.source_width,
        .source_h = core.source_height,
        .draw_w = viewport.draw_width,
        .draw_h = viewport.draw_height,
        .dst_x = destination.dst_x,
        .dst_y = destination.dst_y,
        .dst_w = destination.dst_w,
        .dst_h = destination.dst_h,
        .rotation = if (lcdMaskUpright(core)) .none else .rotate_180,
    };
}

/// Loads the effect mask a core frame needs and describes it, or returns null when unavailable.
pub fn prepareEffectSource(core: request_types.CoreFrame) ?flip_gfx.PlanSource {
    const viewport = core.viewport;
    switch (core.effect) {
        .none => return null,
        .crt => |crt| {
            if (crt.beam_coverage.len < viewport.safe_height) return null;
            const key = scanlineMaskKey(core);
            const stride_bytes = flip_gfx.scanlineMaskStrideBytes() orelse return null;
            switch (effectFormat(core)) {
                .xrgb8888 => {
                    if (!flip_gfx.scanlineMaskCurrent(key) and
                        !flip_gfx.prepareScanlineMask(key, crt.beam_coverage[0..viewport.safe_height])) return null;
                    const mask_bytes = std.math.mul(u32, viewport.safe_height, stride_bytes) catch return null;
                    return flip_gfx.scanlineMaskSource(viewport.safe_height, mask_bytes);
                },
                .rgb565 => {
                    if (viewport.y_offset > screen_height or viewport.safe_height > screen_height - viewport.y_offset) return null;
                    if (!flip_gfx.scanlineMaskCurrent(key)) {
                        var coverage: [screen_height]u8 = @splat(0);
                        const destination_y = screen_height - viewport.y_offset - viewport.safe_height;
                        var row: u32 = 0;
                        while (row < viewport.safe_height) : (row += 1) {
                            const draw_row = viewport.safe_height - 1 - row;
                            coverage[destination_y + row] = crt.beam_coverage[draw_row];
                        }
                        if (!flip_gfx.prepareScanlineMask(key, coverage[0..])) return null;
                    }
                    const mask_bytes = std.math.mul(u32, screen_height, stride_bytes) catch return null;
                    return flip_gfx.scanlineMaskSource(screen_height, mask_bytes);
                },
            }
        },
        .lcd => |lcd| {
            if (lcd.source_columns.len < viewport.safe_width or lcd.source_rows.len < viewport.safe_height) return null;
            if (core.source_width == 0 or core.source_height == 0) return null;
            const key = lcdMaskKey(core);
            const upright = lcdMaskUpright(core);
            if (!flip_gfx.lcdMaskCurrent(key)) {
                var bounded_cols: [screen_width]u32 = undefined;
                var bounded_rows: [screen_height]u32 = undefined;
                for (0..viewport.safe_width) |col| bounded_cols[col] = @min(lcd.source_columns[col], core.source_width - 1);
                for (0..viewport.safe_height) |row| bounded_rows[row] = @min(lcd.source_rows[row], core.source_height - 1);
                if (!flip_gfx.prepareLcdMask(
                    key.dst_x,
                    key.dst_y,
                    key.dst_w,
                    key.dst_h,
                    bounded_cols[0..key.dst_w],
                    bounded_rows[0..key.dst_h],
                    key.source_w,
                    key.source_h,
                    key.draw_w,
                    key.draw_h,
                    key.rotation,
                )) return null;
            }
            const mask_stride_bytes = flip_gfx.lcdMaskStrideBytes() orelse return null;
            const source_width = if (upright) screen_width else key.dst_w;
            const source_height = if (upright) screen_height else viewport.safe_height;
            const mask_bytes = std.math.mul(u32, source_height, mask_stride_bytes) catch return null;
            return flip_gfx.lcdMaskSource(source_width, source_height, mask_bytes);
        },
    }
}

fn stagedSource(image: request_types.StagedImage) ?flip_gfx.PlanSource {
    const used_bytes = std.math.mul(u32, image.height, image.stride_bytes) catch return null;
    return flip_gfx.stagingSource(.argb8888, image.width, image.height, image.stride_bytes, used_bytes);
}

fn beginCore(frame: *Frame, request: *const FrameRequest, core: request_types.CoreFrame) bool {
    const stride_bytes = flip_gfx.stagingArgb8888StrideBytes(core.staged.width) orelse return false;
    if (stride_bytes != core.staged.stride_bytes) return false;
    var sources = layerSources(request);
    sources.clear = flip_gfx.clearSource();
    sources.core = stagedSource(core.staged) orelse return false;
    sources.effect = prepareEffectSource(core);
    if (core.effect != .none and sources.effect == null) return false;
    return buildCorePlan(frame, request, core, sources);
}

fn beginDisplayImage(frame: *Frame, request: *const FrameRequest) bool {
    const stride_bytes = flip_gfx.stagingArgb8888StrideBytes(screen_width) orelse return false;
    var sources = layerSources(request);
    sources.core = stagedSource(.{ .width = screen_width, .height = screen_height, .stride_bytes = stride_bytes }) orelse return false;
    return buildDisplayImagePlan(frame, request, sources);
}

fn beginDualScreen(frame: *Frame, request: *const FrameRequest, dual: request_types.DualScreen) bool {
    const screen_bytes = std.math.mul(u32, dual.screen.height, dual.screen.stride_bytes) catch return false;
    const both_bytes = std.math.mul(u32, screen_bytes, 2) catch return false;
    if (flip_gfx.stagingAllocationBytes() < both_bytes) return false;
    var sources = layerSources(request);
    sources.clear = flip_gfx.clearSource();
    sources.core = stagedSource(dual.screen) orelse return false;
    return buildDualScreenPlan(frame, request, dual, sources);
}

/// Prepares a frame for a request and returns it holding the staging pool, or null when unavailable.
pub fn beginFrame(request: *const FrameRequest) ?*Frame {
    if (!accepts(request, currentAvailability())) return null;
    const frame = flip_gfx.acquireFrameLease() orelse return null;
    frame.page = request.page;
    const planned = switch (request.content) {
        .core => |core| beginCore(frame, request, core),
        .display_image => beginDisplayImage(frame, request),
        .dual_screen => |dual| beginDualScreen(frame, request, dual),
    };
    if (!planned) {
        flip_gfx.releaseFrameLease(@ptrCast(frame));
        return null;
    }
    return frame;
}

/// Releases a frame that will not be presented.
pub fn cancelFrame(frame: *Frame) void {
    flip_gfx.releaseFrameLease(@ptrCast(frame));
}

/// Returns the staging memory as ARGB8888 pixels, or null when unallocated.
pub fn stagingPixels(frame: *Frame) ?[]u32 {
    _ = frame;
    const pointer = flip_gfx.stagingPtr() orelse return null;
    return @as([*]u32, @ptrCast(@alignCast(pointer)))[0 .. flip_gfx.stagingAllocationBytes() / @sizeOf(u32)];
}

/// Copies one complete display-native image into staging and returns success.
pub fn stageFullFrame(frame: *Frame, pixels: []const u8) bool {
    _ = frame;
    return flip_gfx.stageFullArgb8888Frame(pixels);
}

/// Describes how a worker presents the frame asynchronously and releases it on completion.
pub fn submission(frame: *Frame) request_types.Submission {
    return .{
        .run = flip_gfx.submitFramePlan,
        .token = pageAddress(frame.page),
        .context = @ptrCast(frame),
        .complete = flip_gfx.releaseFrameLease,
    };
}

/// Presents the frame synchronously, releases it, and reports the outcome.
pub fn present(frame: *Frame) Status {
    const destination = pageAddress(frame.page);
    if (destination == 0) {
        flip_gfx.releaseFrameLease(@ptrCast(frame));
        return .unavailable;
    }
    const result = flip_gfx.submitFramePlan(@ptrCast(frame), destination);
    flip_gfx.releaseFrameLease(@ptrCast(frame));
    return if (result == 0) .presented else .failed;
}

fn copyStagedToPage(page: []u8, source: []const u8, source_stride_bytes: usize) bool {
    if (device.config.bytes_per_pixel != @sizeOf(u32)) return false;
    const row_bytes = std.math.mul(usize, screen_width, @sizeOf(u32)) catch return false;
    const source_bytes = std.math.mul(usize, source_stride_bytes, screen_height) catch return false;
    const page_bytes = std.math.mul(usize, row_bytes, screen_height) catch return false;
    if (source_stride_bytes < row_bytes or source.len < source_bytes or page.len < page_bytes) return false;
    for (0..screen_height) |row| {
        @memcpy(page[row * row_bytes ..][0..row_bytes], source[row * source_stride_bytes ..][0..row_bytes]);
    }
    return true;
}

const bilinear_levels: u32 = 256;

const BilinearTap = struct {
    first: u32,
    last: u32,
    weight: u32,
};

fn bilinearTap(source: u32, output: u32, index: u32) BilinearTap {
    const coordinate = (@as(f64, @floatFromInt(index)) + 0.5) * @as(f64, @floatFromInt(source)) / @as(f64, @floatFromInt(output)) - 0.5;
    const bounded = std.math.clamp(coordinate, 0, @as(f64, @floatFromInt(source - 1)));
    const first: u32 = @intFromFloat(@floor(bounded));
    const weight: u32 = @intFromFloat(@round((bounded - @floor(bounded)) * bilinear_levels));
    return .{ .first = first, .last = @min(first + 1, source - 1), .weight = weight };
}

fn mixOpaque(a: u32, b: u32, weight: u32) u32 {
    const inverse = bilinear_levels - weight;
    const rb = (((a & 0x00ff00ff) * inverse + (b & 0x00ff00ff) * weight + 0x00800080) >> 8) & 0x00ff00ff;
    const g = (((a & 0x0000ff00) * inverse + (b & 0x0000ff00) * weight + 0x00008000) >> 8) & 0x0000ff00;
    return 0xff000000 | rb | g;
}

fn stagedPixel(source: []const u8, stride_bytes: usize, x: u32, y: u32) u32 {
    const offset = @as(usize, y) * stride_bytes + @as(usize, x) * @sizeOf(u32);
    return std.mem.readInt(u32, source[offset..][0..4], .little) | 0xff000000;
}

fn sampleBilinear(source: []const u8, stride_bytes: usize, column: BilinearTap, row: BilinearTap) u32 {
    const a = stagedPixel(source, stride_bytes, column.first, row.first);
    const top = if (column.weight == 0 or column.first == column.last) a else mixOpaque(a, stagedPixel(source, stride_bytes, column.last, row.first), column.weight);
    if (row.weight == 0 or row.first == row.last) return top;
    const b = stagedPixel(source, stride_bytes, column.first, row.last);
    const bottom = if (column.weight == 0 or column.first == column.last) b else mixOpaque(b, stagedPixel(source, stride_bytes, column.last, row.last), column.weight);
    return mixOpaque(top, bottom, row.weight);
}

fn renderNativeBilinear(page: []u8, primary: flip_gfx.PrimaryOperation, source: []const u8) bool {
    const stride_bytes: usize = primary.source.stride_bytes;
    const width = primary.source.width;
    const height = primary.source.height;
    const row_bytes = std.math.mul(usize, width, @sizeOf(u32)) catch return false;
    const span = std.math.mul(usize, stride_bytes, height) catch return false;
    if (width == 0 or height == 0 or stride_bytes < row_bytes or stride_bytes % @sizeOf(u32) != 0 or span > source.len) return false;
    if (primary.dst_w == 0 or primary.dst_h == 0 or primary.dst_x > screen_width or primary.dst_w > screen_width - primary.dst_x or
        primary.dst_y > screen_height or primary.dst_h > screen_height - primary.dst_y) return false;
    if (page.len < @as(usize, screen_width) * screen_height * @sizeOf(u32)) return false;
    const destination = std.mem.bytesAsSlice(u32, page[0 .. @as(usize, screen_width) * screen_height * @sizeOf(u32)]);
    @memset(destination, 0xff000000);
    var rows: [screen_height]BilinearTap = undefined;
    var columns: [screen_width]BilinearTap = undefined;
    for (0..primary.dst_h) |y| rows[y] = bilinearTap(height, primary.dst_h, @intCast(y));
    for (0..primary.dst_w) |x| columns[x] = bilinearTap(width, primary.dst_w, @intCast(x));
    for (0..primary.dst_h) |y| {
        const physical_y = primary.dst_y + primary.dst_h - 1 - y;
        for (0..primary.dst_w) |x| {
            const physical_x = primary.dst_x + primary.dst_w - 1 - x;
            destination[physical_y * screen_width + physical_x] = sampleBilinear(source, stride_bytes, columns[x], rows[y]);
        }
    }
    return true;
}

fn nativePrimary(frame: *const Frame) ?flip_gfx.PrimaryOperation {
    const ops = frame.plan.ops[0..frame.plan.op_count];
    var index: usize = 0;
    if (frame.native_core) {
        while (index < ops.len and ops[index] == .primary and ops[index].primary.source.kind == .clear) index += 1;
    } else if (ops.len >= 2 and ops[0] == .primary and ops[0].primary.source.kind == .clear) {
        index = 1;
    } else return null;
    if (index >= ops.len or ops[index] != .primary) return null;
    const primary = ops[index].primary;
    return if (primary.rotation == .rotate_180) primary else null;
}

/// Rebuilds a failed frame's final pixels from explicit staged bytes into a display page.
pub fn recoverFrom(frame: ?*const Frame, page: []u8, source: []const u8, source_stride_bytes: usize) bool {
    const copied = blk: {
        if (frame) |held| {
            if (nativePrimary(held)) |primary| break :blk renderNativeBilinear(page, primary, source);
        }
        break :blk copyStagedToPage(page, source, source_stride_bytes);
    };
    if (!copied) {
        log("video: could not copy the staged MI_GFX frame for software fallback");
        return false;
    }
    if (frame) |held| {
        if (held.crt_coverage) |coverage| {
            const pixels = std.mem.bytesAsSlice(u32, page[0 .. @as(usize, screen_width) * screen_height * @sizeOf(u32)]);
            for (coverage, 0..) |row_coverage, row| {
                if (row_coverage == 0) continue;
                for (pixels[row * screen_width ..][0..screen_width]) |*pixel| {
                    pixel.* = display_effect.attenuatePixelCoverage(pixel.*, row_coverage);
                }
            }
        }
    }
    return true;
}

/// Rebuilds a failed frame's final pixels from staging into a display page.
pub fn recoverFrame(frame: ?*const Frame, page: []u8) bool {
    const stride_bytes = flip_gfx.stagingArgb8888StrideBytes(screen_width) orelse {
        log("video: MI_GFX staging stride unavailable for software fallback");
        return false;
    };
    const staging = flip_gfx.stagingPtr() orelse {
        log("video: MI_GFX staging buffer unavailable for software fallback");
        return false;
    };
    const source = @as([*]const u8, @ptrCast(staging))[0..flip_gfx.stagingAllocationBytes()];
    return recoverFrom(frame, page, source, stride_bytes);
}
