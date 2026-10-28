//! Provides runner limits and synchronization around the shared MI_GFX backend.

const std = @import("std");
const display_effect = @import("display_effect");
const flip_gfx_backend = @import("flip_gfx_backend");
const device = @import("device");

/// Describes the OSD layer stride, height, and allocation size.
pub const OsdLayerDimensions = struct { stride_bytes: u32, height: u32, bytes: u32 };

/// Computes ARGB OSD storage dimensions for the configured screen and scale.
pub fn osdLayerDimensions(screen_width: u32, ui_scale: u8) OsdLayerDimensions {
    const stride_bytes = screen_width * 4;
    const height = @max(@as(u32, 312), @as(u32, ui_scale) * 156);
    return .{ .stride_bytes = stride_bytes, .height = height, .bytes = stride_bytes * height };
}

const SCREEN_WIDTH: u32 = device.config.screen_width;
const SCREEN_HEIGHT: u32 = device.config.screen_height;
const SCREEN_STRIDE_BYTES: u32 = SCREEN_WIDTH * 4;
const MAX_STAGING_WIDTH: u32 = SCREEN_WIDTH;
const MAX_STAGING_HEIGHT: u32 = SCREEN_HEIGHT;
const STAGING_MAX_BYTES: u32 = SCREEN_HEIGHT * SCREEN_STRIDE_BYTES;
const STAGING_ALLOC_BYTES: u32 = flip_gfx_backend.allocationBytes(STAGING_MAX_BYTES).?;
const RGB565_BYTES_PER_PIXEL: u32 = 2;
const ARGB8888_BYTES_PER_PIXEL: u32 = 4;
const SCANLINE_MASK_STRIDE_BYTES: u32 = 16;
const SCANLINE_MASK_MAX_BYTES: u32 = MAX_STAGING_HEIGHT * SCANLINE_MASK_STRIDE_BYTES;
const LCD_MASK_STRIDE_BYTES: u32 = SCREEN_STRIDE_BYTES;
const LCD_MASK_MAX_BYTES: u32 = MAX_STAGING_HEIGHT * LCD_MASK_STRIDE_BYTES;
const CLEAR_SOURCE_STRIDE_BYTES: u32 = 16;
const OSD_LAYER_STRIDE_BYTES: u32 = osdLayerDimensions(device.config.screen_width, device.config.default_ui_scale).stride_bytes;
const OSD_LAYER_MAX_HEIGHT: u32 = osdLayerDimensions(device.config.screen_width, device.config.default_ui_scale).height;
const OSD_LAYER_MAX_BYTES: u32 = OSD_LAYER_STRIDE_BYTES * OSD_LAYER_MAX_HEIGHT;
const BADGE_LAYER_STRIDE_BYTES: u32 = 320;
const BADGE_LAYER_MAX_BYTES: u32 = BADGE_LAYER_STRIDE_BYTES * 32;
const OVERLAY_LAYER_MAX_BYTES: u32 = SCREEN_HEIGHT * SCREEN_STRIDE_BYTES;

/// Identifies a retained composition layer.
pub const Layer = enum { overlay, osd, badge };
/// Identifies the source storage used by a plan operation.
pub const SourceKind = enum { staging, overlay, osd, badge, clear, scanline, lcd };
/// Identifies a hardware plan pixel format.
pub const PlanFormat = enum { rgb565, argb8888 };
/// Describes source bytes, physical address, and row layout.
pub const PlanSource = struct {
    kind: SourceKind,
    padd: u64,
    width: u32,
    height: u32,
    stride_bytes: u32,
    used_bytes: u32,
};

/// Describes a primary copy with destination geometry and rotation.
pub const PrimaryOperation = struct {
    source: PlanSource,
    format: PlanFormat,
    dst_x: u32,
    dst_y: u32,
    dst_w: u32,
    dst_h: u32,
    rotation: flip_gfx_backend.Rotation,
};

/// Describes an ARGB blend with destination geometry and rotation.
pub const BlendOperation = struct {
    source: PlanSource,
    dst_x: u32,
    dst_y: u32,
    dst_w: u32,
    dst_h: u32,
    rotation: flip_gfx_backend.Rotation,
};

/// Carries one primary copy or ARGB blend operation.
pub const PlanOperation = union(enum) {
    primary: PrimaryOperation,
    blend: BlendOperation,
};

/// Stores bounded composition operations and the required clear policy.
pub const FramePlan = struct {
    clear_required: bool = true,
    op_count: u8 = 0,
    ops: [13]PlanOperation = undefined,

    /// Appends an operation, returning false when the plan is full.
    pub fn append(self: *FramePlan, operation: PlanOperation) bool {
        const capacity: u8 = @intCast(self.ops.len);
        if (self.op_count >= capacity) return false;

        self.ops[@as(usize, @intCast(self.op_count))] = operation;
        self.op_count += 1;
        return true;
    }

    fn coversScreen(self: *const FramePlan) bool {
        if (self.op_count == 0) return false;
        var covered: u64 = 0;
        var index: usize = 0;
        while (index < self.op_count and isBorderClear(self.ops[index])) : (index += 1) {
            const clear = self.ops[index].primary;
            covered += @as(u64, clear.dst_w) * clear.dst_h;
        }
        if (index == 0) return isCompleteFullFrame(self.ops[0]);
        if (index >= self.op_count) return false;
        const first = switch (self.ops[index]) {
            .primary => |primary| primary,
            .blend => return false,
        };
        if (first.format != .argb8888 or first.source.kind != .staging) return false;
        covered += @as(u64, first.dst_w) * first.dst_h;
        return covered == @as(u64, SCREEN_WIDTH) * SCREEN_HEIGHT;
    }

    /// Rejects invalid sources, destinations, rotations, and incomplete clear policies.
    pub fn validate(self: *const FramePlan) bool {
        const capacity: u8 = @intCast(self.ops.len);
        if (self.op_count > capacity) return false;

        if (self.clear_required) {
            if (self.op_count == 0 or !isFullPageClear(self.ops[0])) return false;
        } else if (!self.coversScreen()) {
            return false;
        }

        var index: u8 = 0;
        while (index < self.op_count) : (index += 1) {
            const operation = self.ops[@as(usize, @intCast(index))];
            switch (operation) {
                .primary => |primary| {
                    if (!isValidPlanDestination(primary.dst_x, primary.dst_y, primary.dst_w, primary.dst_h)) return false;
                    if (primary.format == .rgb565 and primary.rotation != .none) return false;
                    if (!isValidPlanSourceForFormat(primary.source, primary.format)) return false;
                },
                .blend => |blend| {
                    if (!isValidPlanDestination(blend.dst_x, blend.dst_y, blend.dst_w, blend.dst_h)) return false;
                    if (!isValidPlanSourceForFormat(blend.source, .argb8888)) return false;
                },
            }
        }
        return true;
    }
};

/// Retains the composition plan for a submitted frame.
pub const FrameLease = struct {
    /// Retains the submitted composition operations.
    plan: FramePlan = .{},
    /// Retains physical-row CRT coverage for software recovery after a failed submission.
    crt_coverage: ?[SCREEN_HEIGHT]u8 = null,
    /// Marks a core plan whose primary scales native pixels, for software recovery.
    native_core: bool = false,
    /// Names the display page the frame presents into.
    page: u32 = 0,
};

/// Identifies the geometry that fully determines LCD mask contents.
pub const LcdMaskKey = struct {
    /// Stores the core source width.
    source_w: u32,
    /// Stores the core source height.
    source_h: u32,
    /// Stores the scaled draw width.
    draw_w: u32,
    /// Stores the scaled draw height.
    draw_h: u32,
    /// Stores the mask destination x.
    dst_x: u32,
    /// Stores the mask destination y.
    dst_y: u32,
    /// Stores the mask destination width.
    dst_w: u32,
    /// Stores the mask destination height.
    dst_h: u32,
    /// Stores the mask rotation.
    rotation: flip_gfx_backend.Rotation,
};

/// Identifies the frame geometry that fully determines scanline mask contents.
pub const ScanlineMaskKey = struct {
    /// Stores the core source height.
    source_h: u32,
    /// Stores the scaled draw height.
    draw_h: u32,
    /// Stores the visible safe height.
    safe_h: u32,
    /// Stores the viewport vertical offset.
    y_offset: u32,
    /// Stores the effect pixel format, which selects mask layout.
    format: PlanFormat,
};

const ScanlineMaskCache = struct {
    key: ?ScanlineMaskKey = null,

    /// Reports whether resident mask bytes were built for this geometry.
    pub fn matches(self: *const @This(), key: ScanlineMaskKey) bool {
        const cached = self.key orelse return false;
        return std.meta.eql(cached, key);
    }

    /// Rewrites mask bytes unless the key matches; assume bounded nonempty coverage and sufficient destination storage.
    pub fn prepare(self: *@This(), destination: []u8, key: ScanlineMaskKey, coverage: []const u8) bool {
        if (self.matches(key)) return false;
        const used_bytes = coverage.len * SCANLINE_MASK_STRIDE_BYTES;
        @memset(destination[0..used_bytes], 0);
        for (coverage, 0..) |value, row| {
            const offset = row * SCANLINE_MASK_STRIDE_BYTES;
            std.mem.writeInt(u32, destination[offset..][0..4], display_effect.scanlineMaskPixelCoverage(value), .little);
        }
        self.key = key;
        return true;
    }
};

var scanline_mask_cache: ScanlineMaskCache = .{};

var staging: ?flip_gfx_backend.MmaBuffer = null;
var scanline_mask: ?flip_gfx_backend.MmaBuffer = null;
var lcd_mask: ?flip_gfx_backend.MmaBuffer = null;
var clear_source: ?flip_gfx_backend.MmaBuffer = null;
var overlay_layer: ?flip_gfx_backend.MmaBuffer = null;
var osd_layer: ?flip_gfx_backend.MmaBuffer = null;
var badge_layer: ?flip_gfx_backend.MmaBuffer = null;
var lcd_mask_key: ?LcdMaskKey = null;
var lcd_mask_dirty = false;
var source_pool_lease: @import("source_lease").Lease = .{};
var source_pool_io: std.Io = if (@import("builtin").is_test) std.testing.io else undefined;

/// Configures synchronization before framebuffer workers start.
pub fn setIo(io: std.Io) void {
    source_pool_io = io;
}
var frame_lease: FrameLease = .{};

/// Supplies optional device diagnostics to the shared MI_GFX backend.
pub fn setLogger(log_fn: ?*const fn (msg: []const u8) void) void {
    flip_gfx_backend.setLogger(log_fn);
}

/// Loads the vendor MI_SYS and MI_GFX libraries.
pub fn loadLibs() bool {
    return flip_gfx_backend.loadLibs();
}

/// Opens MI_GFX and allocates the runner's reusable source pool.
pub fn initMma() bool {
    if (isInitialized()) return true;
    if (!flip_gfx_backend.open()) return false;

    staging = flip_gfx_backend.allocMma(STAGING_MAX_BYTES);
    if (staging == null) {
        deinitMma();
        flip_gfx_backend.close();
        return false;
    }
    scanline_mask = flip_gfx_backend.allocMma(SCANLINE_MASK_MAX_BYTES);
    lcd_mask = flip_gfx_backend.allocMma(LCD_MASK_MAX_BYTES);
    clear_source = flip_gfx_backend.allocMma(CLEAR_SOURCE_STRIDE_BYTES);
    if (clear_source) |*buffer| {
        for (0..CLEAR_SOURCE_STRIDE_BYTES / @sizeOf(u32)) |pixel| {
            const offset = pixel * @sizeOf(u32);
            std.mem.writeInt(u32, buffer.vadd[offset..][0..4], 0xff000000, .little);
        }
    }
    overlay_layer = flip_gfx_backend.allocMma(OVERLAY_LAYER_MAX_BYTES);
    osd_layer = flip_gfx_backend.allocMma(OSD_LAYER_MAX_BYTES);
    badge_layer = flip_gfx_backend.allocMma(BADGE_LAYER_MAX_BYTES);
    return true;
}

/// Reports whether MI_GFX and the runner staging buffer are ready.
pub fn isInitialized() bool {
    return flip_gfx_backend.isOpen() and staging != null;
}

/// Returns the mapped runner staging allocation.
pub fn stagingPtr() ?[*]u8 {
    if (staging) |buffer| return buffer.vadd;
    return null;
}

/// Returns the full ARGB8888 staging allocation, including cache-page padding.
pub fn stagingAllocationBytes() u32 {
    return STAGING_ALLOC_BYTES;
}

/// Returns the requested OSD-layer storage capacity.
pub fn osdLayerStorageBytes() u32 {
    return OSD_LAYER_MAX_BYTES;
}

/// Returns the full-page ARGB8888 overlay capacity.
pub fn overlayLayerUsedBytes() u32 {
    return OVERLAY_LAYER_MAX_BYTES;
}

/// Returns writable bytes for an available composition layer.
pub fn layerBytes(layer: Layer) ?[]u8 {
    const buffer = layerBuffer(layer) orelse return null;
    return buffer.vadd[0..layerCapacityFor(layer)];
}

/// Returns the configured ARGB8888 stride for an available composition layer.
pub fn layerStrideBytes(layer: Layer) ?u32 {
    _ = layerBuffer(layer) orelse return null;
    return layerStrideFor(layer);
}

/// Returns the writable capacity for an available composition layer.
pub fn layerCapacityBytes(layer: Layer) ?u32 {
    _ = layerBuffer(layer) orelse return null;
    return layerCapacityFor(layer);
}

/// Describes an available composition layer with its physical source address.
pub fn layerSource(layer: Layer, width: u32, height: u32, used_bytes: u32) ?PlanSource {
    const buffer = layerBuffer(layer) orelse return null;
    if (@as(u64, width) * ARGB8888_BYTES_PER_PIXEL > layerStrideFor(layer)) return null;
    const source = PlanSource{
        .kind = switch (layer) {
            .overlay => .overlay,
            .osd => .osd,
            .badge => .badge,
        },
        .padd = buffer.padd,
        .width = width,
        .height = height,
        .stride_bytes = layerStrideFor(layer),
        .used_bytes = used_bytes,
    };
    return if (isValidPlanSource(source)) source else null;
}

/// Describes the available staging allocation with its physical source address.
pub fn stagingSource(
    format: PlanFormat,
    width: u32,
    height: u32,
    stride_bytes: u32,
    used_bytes: u32,
) ?PlanSource {
    const buffer = staging orelse return null;
    const bytes_per_pixel = switch (format) {
        .rgb565 => RGB565_BYTES_PER_PIXEL,
        .argb8888 => ARGB8888_BYTES_PER_PIXEL,
    };
    if (@as(u64, stride_bytes) < @as(u64, width) * bytes_per_pixel) return null;

    const source = PlanSource{
        .kind = .staging,
        .padd = buffer.padd,
        .width = width,
        .height = height,
        .stride_bytes = stride_bytes,
        .used_bytes = used_bytes,
    };
    return if (isValidPlanSource(source)) source else null;
}

/// Describes the opaque black clear source when it is available.
pub fn clearSource() ?PlanSource {
    const buffer = clear_source orelse return null;
    return .{
        .kind = .clear,
        .padd = buffer.padd,
        .width = 1,
        .height = 1,
        .stride_bytes = CLEAR_SOURCE_STRIDE_BYTES,
        .used_bytes = CLEAR_SOURCE_STRIDE_BYTES,
    };
}

/// Describes the prepared scanline mask with its physical source address.
pub fn scanlineMaskSource(height: u32, used_bytes: u32) ?PlanSource {
    const buffer = scanline_mask orelse return null;
    const source = PlanSource{
        .kind = .scanline,
        .padd = buffer.padd,
        .width = 1,
        .height = height,
        .stride_bytes = SCANLINE_MASK_STRIDE_BYTES,
        .used_bytes = used_bytes,
    };
    return if (isValidPlanSource(source)) source else null;
}

/// Describes the prepared LCD mask with its physical source address.
pub fn lcdMaskSource(width: u32, height: u32, used_bytes: u32) ?PlanSource {
    const buffer = lcd_mask orelse return null;
    const source = PlanSource{
        .kind = .lcd,
        .padd = buffer.padd,
        .width = width,
        .height = height,
        .stride_bytes = LCD_MASK_STRIDE_BYTES,
        .used_bytes = used_bytes,
    };
    return if (isValidPlanSource(source)) source else null;
}

/// Copies a full ARGB8888 panel frame into the staging allocation.
pub fn stageFullArgb8888Frame(source: []const u8) bool {
    if (!isFullArgb8888FrameSize(source.len)) return false;
    const destination = stagingPtr() orelse return false;
    @memcpy(destination[0 .. SCREEN_HEIGHT * SCREEN_STRIDE_BYTES], source[0 .. SCREEN_HEIGHT * SCREEN_STRIDE_BYTES]);
    return true;
}

/// Reports whether a source contains at least one complete full-screen ARGB8888 frame.
pub fn isFullArgb8888FrameSize(source_len: usize) bool {
    return source_len >= @as(usize, STAGING_MAX_BYTES);
}

fn layerBuffer(layer: Layer) ?flip_gfx_backend.MmaBuffer {
    return switch (layer) {
        .overlay => overlay_layer,
        .osd => osd_layer,
        .badge => badge_layer,
    };
}

fn layerStrideFor(layer: Layer) u32 {
    return switch (layer) {
        .overlay => SCREEN_STRIDE_BYTES,
        .osd => OSD_LAYER_STRIDE_BYTES,
        .badge => BADGE_LAYER_STRIDE_BYTES,
    };
}

fn layerCapacityFor(layer: Layer) u32 {
    return switch (layer) {
        .overlay => OVERLAY_LAYER_MAX_BYTES,
        .osd => OSD_LAYER_MAX_BYTES,
        .badge => BADGE_LAYER_MAX_BYTES,
    };
}

fn sourceCapacityBytes(kind: SourceKind) u32 {
    return switch (kind) {
        .staging => STAGING_ALLOC_BYTES,
        .overlay => OVERLAY_LAYER_MAX_BYTES,
        .osd => OSD_LAYER_MAX_BYTES,
        .badge => BADGE_LAYER_MAX_BYTES,
        .clear => CLEAR_SOURCE_STRIDE_BYTES,
        .scanline => SCANLINE_MASK_MAX_BYTES,
        .lcd => LCD_MASK_MAX_BYTES,
    };
}

/// Holds the runner staging buffer until the worker finishes its hardware job.
pub fn acquireStaging() void {
    source_pool_lease.acquire(source_pool_io);
}

/// Releases the staging buffer after hardware submission completes.
pub fn releaseStaging() callconv(.c) void {
    source_pool_lease.release(source_pool_io);
}

/// Holds the complete reusable MI_GFX source pool for one frame plan.
pub fn acquireFrameLease() ?*FrameLease {
    source_pool_lease.acquire(source_pool_io);
    if (!isInitialized()) {
        source_pool_lease.release(source_pool_io);
        return null;
    }

    frame_lease = .{};
    return &frame_lease;
}

/// Releases the complete reusable MI_GFX source pool after plan completion.
pub fn releaseFrameLease(context: *anyopaque) callconv(.c) void {
    _ = context;
    source_pool_lease.release(source_pool_io);
}

/// Flushes CPU writes from the runner staging allocation before MI_GFX reads them.
pub fn flushStaging(bytes: u32) void {
    if (staging) |*buffer| flip_gfx_backend.flushMma(buffer, bytes);
}

/// Executes a validated frame plan in append order without owning the destination page.
pub fn submitFramePlan(context: *anyopaque, dst_padd: u64) callconv(.c) i32 {
    if (!isInitialized() or dst_padd == 0) {
        logPlanFailure("video: plan rejected: backend not ready or no destination", .{});
        return -1;
    }

    const lease: *FrameLease = @ptrCast(@alignCast(context));
    if (!lease.plan.validate()) {
        logPlanFailure("video: plan rejected: validation failed ops={d}", .{lease.plan.op_count});
        return -2;
    }
    if (!hasPhysicalPlanSources(&lease.plan)) {
        logPlanFailure("video: plan rejected: source without physical address ops={d}", .{lease.plan.op_count});
        return -1;
    }

    if (staging) |*buffer| {
        const flush_bytes = planStagingFlushBytes(&lease.plan, buffer.padd, buffer.alloc_bytes) orelse {
            logPlanFailure("video: plan rejected: staging source outside allocation", .{});
            return -1;
        };
        if (flush_bytes != 0) flip_gfx_backend.flushMma(buffer, flush_bytes);
    } else {
        if ((planStagingFlushBytes(&lease.plan, 0, 0) orelse {
            logPlanFailure("video: plan rejected: staging source without staging allocation", .{});
            return -1;
        }) != 0) {
            logPlanFailure("video: plan rejected: staging source without staging allocation", .{});
            return -1;
        }
    }
    var submission = PlanSubmission{ .plan = &lease.plan, .destination = dst_padd };
    const rc = @import("flip_gfx_queue").execute(&submission, lease.plan.op_count, .{
        .flush = PlanSubmission.flush,
        .submit = PlanSubmission.submit,
        .wait = PlanSubmission.wait,
    });
    if (rc != 0) {
        if (submission.failure) |failure| {
            var buffer: [256]u8 = undefined;
            const text = describePlanFailure(&buffer, failure.stage, failure.index, lease.plan.ops[failure.index], rc);
            logPlanFailure("{s}", .{text});
        }
    }
    return rc;
}

var plan_failure_logs = std.atomic.Value(u32).init(0);
const MAX_PLAN_FAILURE_LOGS: u32 = 5;

fn logPlanFailure(comptime fmt: []const u8, args: anytype) void {
    if (plan_failure_logs.fetchAdd(1, .monotonic) >= MAX_PLAN_FAILURE_LOGS) return;
    flip_gfx_backend.logFmt(fmt, args);
}

/// Names the plan stage whose callback failed.
pub const PlanStage = enum { flush, submit, wait };

/// Formats a one-line description of a failed plan operation into buffer.
pub fn describePlanFailure(buffer: []u8, stage: PlanStage, index: u8, operation: PlanOperation, rc: i32) []const u8 {
    const kind: []const u8 = switch (operation) {
        .primary => "primary",
        .blend => "blend",
    };
    const source = planOperationSource(operation);
    const dst = switch (operation) {
        .primary => |primary| [4]u32{ primary.dst_x, primary.dst_y, primary.dst_w, primary.dst_h },
        .blend => |blend| [4]u32{ blend.dst_x, blend.dst_y, blend.dst_w, blend.dst_h },
    };
    return std.fmt.bufPrint(
        buffer,
        "video: plan {s} failed op={d} {s} src={s} {d}x{d} dst=({d},{d} {d}x{d}) rc={d}",
        .{ @tagName(stage), index, kind, @tagName(source.kind), source.width, source.height, dst[0], dst[1], dst[2], dst[3], rc },
    ) catch "video: plan failure";
}

const PlanSubmission = struct {
    plan: *const FramePlan,
    destination: u64,
    failure: ?struct { stage: PlanStage, index: u8 } = null,
    fn get(context: *anyopaque) *PlanSubmission {
        return @ptrCast(@alignCast(context));
    }
    fn flush(context: *anyopaque, index: u8) bool {
        const state = get(context);
        const source = planOperationSource(state.plan.ops[index]);
        const ok = source.kind == .staging or flushPlanSource(source);
        if (!ok and state.failure == null) state.failure = .{ .stage = .flush, .index = index };
        return ok;
    }
    fn submit(context: *anyopaque, index: u8, fence: *u16) i32 {
        const state = get(context);
        const rc = submitPlanOperation(state.plan.ops[index], state.destination, fence);
        if (rc != 0 and state.failure == null) state.failure = .{ .stage = .submit, .index = index };
        return rc;
    }
    fn wait(context: *anyopaque, fence: u16) i32 {
        const state = get(context);
        const rc = flip_gfx_backend.waitFence(fence);
        if (rc != 0 and state.failure == null) state.failure = .{ .stage = .wait, .index = state.plan.op_count - 1 };
        return rc;
    }
};

/// Reports whether the scanline mask allocation is ready.
pub fn scanlineMaskAvailable() bool {
    return scanline_mask != null;
}

/// Returns the cache-aligned stride for a one-pixel ARGB8888 mask.
pub fn scanlineMaskStrideBytes() ?u32 {
    return SCANLINE_MASK_STRIDE_BYTES;
}

/// Reports whether the cached LCD mask allocation is ready.
pub fn lcdMaskAvailable() bool {
    return lcd_mask != null;
}

/// Returns the full-panel stride for the ARGB8888 LCD mask.
pub fn lcdMaskStrideBytes() ?u32 {
    return LCD_MASK_STRIDE_BYTES;
}

/// Reports whether the scanline mask buffer exists and already holds this geometry.
pub fn scanlineMaskCurrent(key: ScanlineMaskKey) bool {
    if (scanline_mask == null) return false;
    return scanline_mask_cache.matches(key);
}

/// Fills the scanline mask from destination-row coverage unless the key already matches.
pub fn prepareScanlineMask(key: ScanlineMaskKey, coverage: []const u8) bool {
    const buffer = scanline_mask orelse return false;
    if (coverage.len == 0 or coverage.len > MAX_STAGING_HEIGHT) return false;

    _ = scanline_mask_cache.prepare(buffer.vadd[0..SCANLINE_MASK_MAX_BYTES], key, coverage);
    return true;
}

/// Reports whether the LCD mask buffer is ready and already holds this geometry.
pub fn lcdMaskCurrent(key: LcdMaskKey) bool {
    if (lcd_mask == null or !isInitialized()) return false;
    const cached = lcd_mask_key orelse return false;
    return sameLcdMaskKey(cached, key);
}

fn sameLcdMaskKey(left: LcdMaskKey, right: LcdMaskKey) bool {
    return left.source_w == right.source_w and
        left.source_h == right.source_h and
        left.draw_w == right.draw_w and
        left.draw_h == right.draw_h and
        left.dst_x == right.dst_x and
        left.dst_y == right.dst_y and
        left.dst_w == right.dst_w and
        left.dst_h == right.dst_h and
        left.rotation == right.rotation;
}

fn lcdBoundaryAt(mapped_source: []const u32, index: usize, cells_per_period: u32, reverse: bool) bool {
    if (mapped_source.len == 0 or index >= mapped_source.len or cells_per_period == 0) return false;
    if (index == 0) return true;
    if (!reverse) return display_effect.lcdGridBoundary(mapped_source, index, cells_per_period);

    const mapped_index = mapped_source.len - 1 - index;
    return mapped_source[mapped_index] / cells_per_period !=
        mapped_source[mapped_index + 1] / cells_per_period;
}

fn isExpectedLcdLookup(mapped_source: []const u32, source_pixels: u32, draw_pixels: u32, reverse: bool) bool {
    if (source_pixels == 0 or draw_pixels == 0 or mapped_source.len > draw_pixels) return false;

    for (mapped_source, 0..) |mapped_pixel, index| {
        const destination_index: u64 = if (reverse)
            @as(u64, draw_pixels - 1) - index
        else
            index;
        const expected = @min(
            destination_index * @as(u64, source_pixels) / draw_pixels,
            @as(u64, source_pixels - 1),
        );
        if (mapped_pixel != expected) return false;
    }
    return true;
}

fn buildLcdMask(
    destination: []u8,
    dst_x: u32,
    dst_y: u32,
    dst_w: u32,
    dst_h: u32,
    source_cols: []const u32,
    source_rows: []const u32,
    source_w: u32,
    source_h: u32,
    draw_w: u32,
    draw_h: u32,
    rotation: flip_gfx_backend.Rotation,
) bool {
    if (source_w == 0 or source_h == 0 or draw_w == 0 or draw_h == 0) return false;
    if (dst_w == 0 or dst_h == 0) return false;
    if (dst_x > SCREEN_WIDTH or dst_y > SCREEN_HEIGHT) return false;
    if (dst_w > SCREEN_WIDTH - dst_x or dst_h > SCREEN_HEIGHT - dst_y) return false;
    if (source_cols.len < @as(usize, @intCast(dst_w)) or
        source_rows.len < @as(usize, @intCast(dst_h))) return false;
    const rotated = rotation == .rotate_180;
    const mask_height = if (rotated) dst_h else SCREEN_HEIGHT;
    const used_bytes = @as(usize, mask_height) * LCD_MASK_STRIDE_BYTES;
    if (destination.len < used_bytes) return false;
    @memset(destination[0..used_bytes], 0);

    const cells_x = display_effect.lcdGridCellsPerPeriod(source_w, draw_w);
    const cells_y = display_effect.lcdGridCellsPerPeriod(source_h, draw_h);
    const regular_columns = isExpectedLcdLookup(source_cols[0..dst_w], source_w, draw_w, true);
    const regular_rows = isExpectedLcdLookup(source_rows[0..dst_h], source_h, draw_h, false);

    var local_y: u32 = 0;
    while (local_y < dst_h) : (local_y += 1) {
        var local_x: u32 = 0;
        while (local_x < dst_w) : (local_x += 1) {
            const mask_x = if (rotated) dst_w - 1 - local_x else dst_x + local_x;
            const mask_y = if (rotated) dst_h - 1 - local_y else dst_y + local_y;
            const vertical_grid: u8 = if (regular_columns)
                if (local_x == 0) 255 else display_effect.lcdGridCoverageReversed(source_w, draw_w, local_x, cells_x)
            else if (lcdBoundaryAt(source_cols, local_x, cells_x, false))
                @as(u8, 255)
            else
                @as(u8, 0);
            const horizontal_grid: u8 = if (regular_rows)
                if (local_y == 0)
                    255
                else if (rotated)
                    display_effect.lcdGridCoverageReversed(source_h, draw_h, local_y, cells_y)
                else
                    display_effect.lcdGridCoverage(source_h, draw_h, local_y, cells_y)
            else if (lcdBoundaryAt(source_rows, local_y, cells_y, rotated))
                @as(u8, 255)
            else
                @as(u8, 0);
            const offset = @as(usize, mask_y) * LCD_MASK_STRIDE_BYTES + @as(usize, mask_x) * 4;
            std.mem.writeInt(
                u32,
                destination[offset..][0..4],
                display_effect.lcdOverlayPixelCoverage(dst_x + local_x, vertical_grid, horizontal_grid),
                .little,
            );
        }
    }
    return true;
}

/// Builds an LCD mask with antialiased grid boundaries; lookup spans must cover the destination region.
pub fn prepareLcdMask(
    dst_x: u32,
    dst_y: u32,
    dst_w: u32,
    dst_h: u32,
    source_cols: []const u32,
    source_rows: []const u32,
    source_w: u32,
    source_h: u32,
    draw_w: u32,
    draw_h: u32,
    rotation: flip_gfx_backend.Rotation,
) bool {
    const buffer = lcd_mask orelse return false;
    if (!isInitialized()) return false;

    const key = LcdMaskKey{
        .source_w = source_w,
        .source_h = source_h,
        .draw_w = draw_w,
        .draw_h = draw_h,
        .dst_x = dst_x,
        .dst_y = dst_y,
        .dst_w = dst_w,
        .dst_h = dst_h,
        .rotation = rotation,
    };
    if (lcd_mask_key) |cached| {
        if (sameLcdMaskKey(cached, key)) return true;
    }

    if (!buildLcdMask(
        buffer.vadd[0..buffer.alloc_bytes],
        dst_x,
        dst_y,
        dst_w,
        dst_h,
        source_cols,
        source_rows,
        source_w,
        source_h,
        draw_w,
        draw_h,
        rotation,
    )) return false;

    lcd_mask_key = key;
    lcd_mask_dirty = true;
    return true;
}

/// Submits the runner's RGB565 staging buffer to an ARGB8888 framebuffer address.
pub fn submitBlitToAddr(
    dst_padd: u64,
    src_w: u32,
    src_h: u32,
    src_stride_bytes: u32,
    dst_x: u32,
    dst_y: u32,
    dst_w: u32,
    dst_h: u32,
) callconv(.c) i32 {
    if (!isInitialized() or dst_padd == 0) return -1;
    if (!isValidBlit(src_w, src_h, src_stride_bytes, dst_x, dst_y, dst_w, dst_h)) return -2;

    flushStaging(src_h * src_stride_bytes);
    var fence: u16 = 0;
    const rc_blit = flip_gfx_backend.submitRgb565FromAddr(
        staging.?.padd,
        dst_padd,
        src_w,
        src_h,
        src_stride_bytes,
        dst_x,
        dst_y,
        dst_w,
        dst_h,
        &fence,
    );
    if (rc_blit != 0) return rc_blit;
    return flip_gfx_backend.waitFence(fence);
}

/// Submits the runner's pre-scaled ARGB8888 staging buffer through MI_GFX.
pub fn submitArgb8888BlitToAddr(
    dst_padd: u64,
    src_w: u32,
    src_h: u32,
    src_stride_bytes: u32,
    dst_x: u32,
    dst_y: u32,
    dst_w: u32,
    dst_h: u32,
) callconv(.c) i32 {
    if (!isInitialized() or dst_padd == 0) return -1;
    if (!isValidArgb8888Blit(src_w, src_h, src_stride_bytes, dst_x, dst_y, dst_w, dst_h)) return -2;

    flushStaging(src_h * src_stride_bytes);
    var fence: u16 = 0;
    const rc_blit = flip_gfx_backend.submitArgb8888FromAddr(
        staging.?.padd,
        dst_padd,
        src_w,
        src_h,
        src_stride_bytes,
        dst_x,
        dst_y,
        dst_w,
        dst_h,
        &fence,
    );
    if (rc_blit != 0) return rc_blit;
    return flip_gfx_backend.waitFence(fence);
}

/// Submits an RGB565 frame and blends coverage-weighted scanlines into its framebuffer output.
pub fn submitScanlineBlitToAddr(
    dst_padd: u64,
    src_w: u32,
    src_h: u32,
    src_stride_bytes: u32,
    dst_x: u32,
    dst_y: u32,
    dst_w: u32,
    dst_h: u32,
) callconv(.c) i32 {
    const rc_primary = submitBlitToAddr(
        dst_padd,
        src_w,
        src_h,
        src_stride_bytes,
        dst_x,
        dst_y,
        dst_w,
        dst_h,
    );
    if (rc_primary != 0) return rc_primary;
    return submitScanlineOverlay(dst_padd, src_h, dst_x, dst_y, dst_w, dst_h, .none);
}

/// Submits an ARGB8888 frame and blends coverage-weighted scanlines into its rotated output.
pub fn submitArgb8888ScanlinesBlitToAddr(
    dst_padd: u64,
    src_w: u32,
    src_h: u32,
    src_stride_bytes: u32,
    dst_x: u32,
    dst_y: u32,
    dst_w: u32,
    dst_h: u32,
) callconv(.c) i32 {
    const rc_primary = submitArgb8888BlitToAddr(
        dst_padd,
        src_w,
        src_h,
        src_stride_bytes,
        dst_x,
        dst_y,
        dst_w,
        dst_h,
    );
    if (rc_primary != 0) return rc_primary;
    return submitScanlineOverlay(dst_padd, src_h, dst_x, dst_y, dst_w, dst_h, .rotate_180);
}

/// Submits an RGB565 frame and blends the cached LCD mesh into its output.
pub fn submitLcdBlitToAddr(
    dst_padd: u64,
    src_w: u32,
    src_h: u32,
    src_stride_bytes: u32,
    dst_x: u32,
    dst_y: u32,
    dst_w: u32,
    dst_h: u32,
) callconv(.c) i32 {
    const rc_primary = submitBlitToAddr(
        dst_padd,
        src_w,
        src_h,
        src_stride_bytes,
        dst_x,
        dst_y,
        dst_w,
        dst_h,
    );
    if (rc_primary != 0) return rc_primary;
    return submitLcdOverlay(dst_padd, .none);
}

/// Submits an ARGB8888 frame and blends the cached LCD mesh into its rotated output.
pub fn submitArgb8888LcdBlitToAddr(
    dst_padd: u64,
    src_w: u32,
    src_h: u32,
    src_stride_bytes: u32,
    dst_x: u32,
    dst_y: u32,
    dst_w: u32,
    dst_h: u32,
) callconv(.c) i32 {
    const rc_primary = submitArgb8888BlitToAddr(
        dst_padd,
        src_w,
        src_h,
        src_stride_bytes,
        dst_x,
        dst_y,
        dst_w,
        dst_h,
    );
    if (rc_primary != 0) return rc_primary;
    return submitLcdOverlay(dst_padd, .rotate_180);
}

fn submitScanlineOverlay(
    dst_padd: u64,
    src_h: u32,
    dst_x: u32,
    dst_y: u32,
    dst_w: u32,
    dst_h: u32,
    rotation: flip_gfx_backend.Rotation,
) i32 {
    if (!isInitialized() or !scanlineMaskAvailable() or dst_padd == 0) return -1;
    if (!isValidArgb8888Blit(1, src_h, SCANLINE_MASK_STRIDE_BYTES, dst_x, dst_y, dst_w, dst_h)) return -2;

    if (scanline_mask) |*buffer| flip_gfx_backend.flushMma(buffer, src_h * SCANLINE_MASK_STRIDE_BYTES);
    var fence: u16 = 0;
    const rc_blend = flip_gfx_backend.submitArgb8888BlendFromAddr(
        scanline_mask.?.padd,
        dst_padd,
        1,
        src_h,
        SCANLINE_MASK_STRIDE_BYTES,
        dst_x,
        dst_y,
        dst_w,
        dst_h,
        rotation,
        &fence,
    );
    if (rc_blend != 0) return rc_blend;
    return flip_gfx_backend.waitFence(fence);
}

fn isValidLcdMaskBlit(
    src_w: u32,
    src_h: u32,
    dst_x: u32,
    dst_y: u32,
    dst_w: u32,
    dst_h: u32,
) bool {
    if (src_w == 0 or src_h == 0 or src_w > MAX_STAGING_WIDTH or src_h > MAX_STAGING_HEIGHT) return false;
    if (@as(u64, src_w) * ARGB8888_BYTES_PER_PIXEL > LCD_MASK_STRIDE_BYTES) return false;
    if (@as(u64, src_h) * LCD_MASK_STRIDE_BYTES > LCD_MASK_MAX_BYTES) return false;
    if (dst_w == 0 or dst_h == 0) return false;
    if (dst_x > SCREEN_WIDTH or dst_y > SCREEN_HEIGHT) return false;
    if (dst_w > SCREEN_WIDTH - dst_x or dst_h > SCREEN_HEIGHT - dst_y) return false;
    return true;
}

fn submitLcdOverlay(dst_padd: u64, rotation: flip_gfx_backend.Rotation) i32 {
    if (!isInitialized() or !lcdMaskAvailable() or dst_padd == 0) return -1;
    const key = lcd_mask_key orelse return -1;
    if (key.rotation != rotation) return -2;

    const source_w = if (rotation == .none) SCREEN_WIDTH else key.dst_w;
    const source_h = if (rotation == .none) SCREEN_HEIGHT else key.dst_h;
    const destination_x = if (rotation == .none) 0 else key.dst_x;
    const destination_y = if (rotation == .none) 0 else key.dst_y;
    const destination_w = if (rotation == .none) SCREEN_WIDTH else key.dst_w;
    const destination_h = if (rotation == .none) SCREEN_HEIGHT else key.dst_h;
    if (!isValidLcdMaskBlit(
        source_w,
        source_h,
        destination_x,
        destination_y,
        destination_w,
        destination_h,
    )) return -2;

    if (lcd_mask_dirty) {
        if (lcd_mask) |*buffer| flip_gfx_backend.flushMma(buffer, source_h * LCD_MASK_STRIDE_BYTES);
        lcd_mask_dirty = false;
    }
    var fence: u16 = 0;
    const rc_blend = flip_gfx_backend.submitArgb8888BlendFromAddr(
        lcd_mask.?.padd,
        dst_padd,
        source_w,
        source_h,
        LCD_MASK_STRIDE_BYTES,
        destination_x,
        destination_y,
        destination_w,
        destination_h,
        rotation,
        &fence,
    );
    if (rc_blend != 0) return rc_blend;
    return flip_gfx_backend.waitFence(fence);
}

/// Releases the runner staging allocation while keeping MI_GFX open.
pub fn deinitMma() void {
    source_pool_lease.acquire(source_pool_io);
    defer source_pool_lease.release(source_pool_io);

    if (badge_layer) |*buffer| flip_gfx_backend.freeMma(buffer);
    badge_layer = null;
    if (osd_layer) |*buffer| flip_gfx_backend.freeMma(buffer);
    osd_layer = null;
    if (overlay_layer) |*buffer| flip_gfx_backend.freeMma(buffer);
    overlay_layer = null;
    if (clear_source) |*buffer| flip_gfx_backend.freeMma(buffer);
    clear_source = null;
    if (lcd_mask) |*buffer| flip_gfx_backend.freeMma(buffer);
    lcd_mask = null;
    lcd_mask_key = null;
    lcd_mask_dirty = false;
    if (scanline_mask) |*buffer| flip_gfx_backend.freeMma(buffer);
    scanline_mask = null;
    scanline_mask_cache = .{};
    if (staging) |*buffer| flip_gfx_backend.freeMma(buffer);
    staging = null;
}

/// Closes MI_GFX after the runner has released its staging allocation.
pub fn closeDev() void {
    flip_gfx_backend.close();
}

/// Reports whether the vendor libraries loaded successfully.
pub fn isLoaded() bool {
    return flip_gfx_backend.isLoaded();
}

/// Computes the padded RGB565 runner staging stride in bytes.
pub fn stagingStrideBytes(width: u32) ?u32 {
    return stagingStrideBytesFor(RGB565_BYTES_PER_PIXEL, width);
}

/// Computes the padded ARGB8888 runner staging stride in bytes.
pub fn stagingArgb8888StrideBytes(width: u32) ?u32 {
    return stagingStrideBytesFor(ARGB8888_BYTES_PER_PIXEL, width);
}

fn stagingStrideBytesFor(bytes_per_pixel: u32, width: u32) ?u32 {
    if (width == 0 or width > MAX_STAGING_WIDTH) return null;
    const stride_pixels = std.math.add(u32, width, 7) catch return null;
    return flip_gfx_backend.strideBytes(bytes_per_pixel, stride_pixels & ~@as(u32, 7));
}

/// Validates a bounded physical source used by a frame plan.
pub fn isValidPlanSource(source: PlanSource) bool {
    if (source.padd == 0 or source.padd % 16 != 0) return false;
    return isValidPlanSourceGeometry(source);
}

fn isValidPlanSourceGeometry(source: PlanSource) bool {
    if (source.width == 0 or source.height == 0) return false;
    if (source.width > SCREEN_WIDTH or source.height > SCREEN_HEIGHT) return false;
    if (source.stride_bytes == 0 or source.stride_bytes % 16 != 0) return false;
    if (source.used_bytes > sourceCapacityBytes(source.kind)) return false;
    const footprint_bytes = std.math.mul(
        u64,
        @as(u64, source.height),
        @as(u64, source.stride_bytes),
    ) catch return false;
    if (footprint_bytes > @as(u64, sourceCapacityBytes(source.kind))) return false;
    return @as(u64, source.used_bytes) <= footprint_bytes;
}

fn isValidPlanSourceForFormat(source: PlanSource, format: PlanFormat) bool {
    if (!isValidPlanSourceGeometry(source)) return false;
    if (source.padd != 0 and !isValidPlanSource(source)) return false;

    const bytes_per_pixel: u64 = switch (format) {
        .rgb565 => RGB565_BYTES_PER_PIXEL,
        .argb8888 => ARGB8888_BYTES_PER_PIXEL,
    };
    return @as(u64, source.stride_bytes) >= @as(u64, source.width) * bytes_per_pixel;
}

fn isValidPlanDestination(dst_x: u32, dst_y: u32, dst_w: u32, dst_h: u32) bool {
    if (dst_w == 0 or dst_h == 0) return false;
    if (dst_x > SCREEN_WIDTH or dst_y > SCREEN_HEIGHT) return false;
    if (dst_w > SCREEN_WIDTH - dst_x or dst_h > SCREEN_HEIGHT - dst_y) return false;
    return true;
}

fn isFullPageClear(operation: PlanOperation) bool {
    return switch (operation) {
        .primary => |primary| primary.format == .argb8888 and
            primary.rotation == .none and
            primary.source.kind == .clear and
            primary.source.width == 1 and
            primary.source.height == 1 and
            primary.source.stride_bytes == CLEAR_SOURCE_STRIDE_BYTES and
            primary.source.used_bytes == CLEAR_SOURCE_STRIDE_BYTES and
            primary.dst_x == 0 and
            primary.dst_y == 0 and
            primary.dst_w == SCREEN_WIDTH and
            primary.dst_h == SCREEN_HEIGHT,
        .blend => false,
    };
}

fn isBorderClear(operation: PlanOperation) bool {
    return switch (operation) {
        .primary => |primary| primary.format == .argb8888 and
            primary.rotation == .none and
            primary.source.kind == .clear and
            primary.source.width == 1 and
            primary.source.height == 1 and
            primary.source.stride_bytes == CLEAR_SOURCE_STRIDE_BYTES and
            primary.source.used_bytes == CLEAR_SOURCE_STRIDE_BYTES,
        .blend => false,
    };
}

fn isCompleteFullFrame(operation: PlanOperation) bool {
    return switch (operation) {
        .primary => |primary| primary.format == .argb8888 and
            primary.source.kind == .staging and
            primary.dst_x == 0 and primary.dst_y == 0 and
            primary.dst_w == SCREEN_WIDTH and primary.dst_h == SCREEN_HEIGHT,
        .blend => false,
    };
}

fn planOperationSource(operation: PlanOperation) PlanSource {
    return switch (operation) {
        .primary => |primary| primary.source,
        .blend => |blend| blend.source,
    };
}

fn hasPhysicalPlanSources(plan: *const FramePlan) bool {
    var index: u8 = 0;
    while (index < plan.op_count) : (index += 1) {
        if (planOperationSource(plan.ops[@as(usize, @intCast(index))]).padd == 0) return false;
    }
    return true;
}

/// Flush from the allocation base through an offset staging surface.
pub fn stagingFlushBytes(base: u64, allocation_bytes: u32, source: PlanSource) ?u32 {
    if (source.kind != .staging or !isValidPlanSource(source) or source.padd < base) return null;
    const offset = source.padd - base;
    const footprint = @as(u64, source.height) * source.stride_bytes;
    if (offset > allocation_bytes or footprint > @as(u64, allocation_bytes) - offset) return null;
    return @intCast(offset + source.used_bytes);
}

/// Validate every staging source and flush the combined prefix only once.
pub fn planStagingFlushBytes(plan: *const FramePlan, base: u64, allocation_bytes: u32) ?u32 {
    if (plan.op_count > plan.ops.len) return null;
    var bytes: u32 = 0;
    for (plan.ops[0..plan.op_count]) |op| {
        const source = planOperationSource(op);
        if (source.kind == .staging) bytes = @max(bytes, stagingFlushBytes(base, allocation_bytes, source) orelse return null);
    }
    return bytes;
}

/// Describes a cache-page-aligned byte range within an MMA allocation.
pub const FlushRange = struct {
    /// Stores the page-aligned start offset from the allocation base.
    offset: u32,
    /// Stores the range length, clipped to the allocation.
    bytes: u32,
};

/// Returns the page-aligned range covering a layer source, or null outside the allocation.
pub fn layerFlushRange(base: u64, allocation_bytes: u32, source: PlanSource) ?FlushRange {
    if (!isValidPlanSource(source) or source.padd < base) return null;
    const offset = source.padd - base;
    if (offset >= allocation_bytes or source.used_bytes > @as(u64, allocation_bytes) - offset) return null;
    const start: u32 = @intCast(offset & ~@as(u64, 4095));
    const end: u32 = @intCast(offset + source.used_bytes);
    return .{ .offset = start, .bytes = flip_gfx_backend.alignedFlushBytes(allocation_bytes - start, end - start) };
}

/// Returns the overlay layer allocation size in bytes.
pub fn overlayAllocationBytes() u32 {
    return flip_gfx_backend.allocationBytes(OVERLAY_LAYER_MAX_BYTES).?;
}

fn flushPlanSource(source: PlanSource) bool {
    switch (source.kind) {
        .staging => if (staging) |*buffer| {
            const flush_bytes = stagingFlushBytes(buffer.padd, buffer.alloc_bytes, source) orelse return false;
            flip_gfx_backend.flushMma(buffer, flush_bytes);
            return true;
        } else return false,
        .overlay => if (overlay_layer) |*buffer| {
            const range = layerFlushRange(buffer.padd, buffer.alloc_bytes, source) orelse return false;
            flip_gfx_backend.flushMmaRange(buffer, range.offset, range.bytes);
            return true;
        } else return false,
        .osd => if (osd_layer) |*buffer| {
            if (buffer.padd != source.padd) return false;
            flip_gfx_backend.flushMma(buffer, source.used_bytes);
            return true;
        } else return false,
        .badge => if (badge_layer) |*buffer| {
            if (buffer.padd != source.padd) return false;
            flip_gfx_backend.flushMma(buffer, source.used_bytes);
            return true;
        } else return false,
        .clear => if (clear_source) |*buffer| {
            if (buffer.padd != source.padd) return false;
            flip_gfx_backend.flushMma(buffer, source.used_bytes);
            return true;
        } else return false,
        .scanline => if (scanline_mask) |*buffer| {
            if (buffer.padd != source.padd) return false;
            flip_gfx_backend.flushMma(buffer, source.used_bytes);
            return true;
        } else return false,
        .lcd => if (lcd_mask) |*buffer| {
            if (buffer.padd != source.padd) return false;
            flip_gfx_backend.flushMma(buffer, source.used_bytes);
            return true;
        } else return false,
    }
}

fn submitPlanOperation(operation: PlanOperation, dst_padd: u64, fence: *u16) i32 {
    return switch (operation) {
        .primary => |primary| switch (primary.format) {
            .rgb565 => flip_gfx_backend.submitRgb565FromAddr(
                primary.source.padd,
                dst_padd,
                primary.source.width,
                primary.source.height,
                primary.source.stride_bytes,
                primary.dst_x,
                primary.dst_y,
                primary.dst_w,
                primary.dst_h,
                fence,
            ),
            .argb8888 => flip_gfx_backend.submitArgb8888PrimaryFromAddr(
                primary.source.padd,
                dst_padd,
                primary.source.width,
                primary.source.height,
                primary.source.stride_bytes,
                primary.dst_x,
                primary.dst_y,
                primary.dst_w,
                primary.dst_h,
                primary.rotation,
                fence,
            ),
        },
        .blend => |blend| flip_gfx_backend.submitArgb8888BlendFromAddr(
            blend.source.padd,
            dst_padd,
            blend.source.width,
            blend.source.height,
            blend.source.stride_bytes,
            blend.dst_x,
            blend.dst_y,
            blend.dst_w,
            blend.dst_h,
            blend.rotation,
            fence,
        ),
    };
}

/// Validates RGB565 source and destination bounds before a vendor blit.
pub fn isValidBlit(
    src_w: u32,
    src_h: u32,
    src_stride_bytes: u32,
    dst_x: u32,
    dst_y: u32,
    dst_w: u32,
    dst_h: u32,
) bool {
    return isValidBlitFor(RGB565_BYTES_PER_PIXEL, src_w, src_h, src_stride_bytes, dst_x, dst_y, dst_w, dst_h);
}

/// Validates ARGB8888 source and destination bounds before a vendor blit.
pub fn isValidArgb8888Blit(
    src_w: u32,
    src_h: u32,
    src_stride_bytes: u32,
    dst_x: u32,
    dst_y: u32,
    dst_w: u32,
    dst_h: u32,
) bool {
    return isValidBlitFor(ARGB8888_BYTES_PER_PIXEL, src_w, src_h, src_stride_bytes, dst_x, dst_y, dst_w, dst_h);
}

fn isValidBlitFor(
    bytes_per_pixel: u32,
    src_w: u32,
    src_h: u32,
    src_stride_bytes: u32,
    dst_x: u32,
    dst_y: u32,
    dst_w: u32,
    dst_h: u32,
) bool {
    if (src_w == 0 or src_h == 0) return false;
    if (src_w > MAX_STAGING_WIDTH or src_h > MAX_STAGING_HEIGHT) return false;
    if (@as(u64, src_stride_bytes) < @as(u64, src_w) * bytes_per_pixel) return false;
    if (src_stride_bytes % 16 != 0) return false;
    if (@as(u64, src_h) * @as(u64, src_stride_bytes) > STAGING_MAX_BYTES) return false;
    if (dst_w == 0 or dst_h == 0) return false;
    if (dst_x > SCREEN_WIDTH or dst_y > SCREEN_HEIGHT) return false;
    if (dst_w > SCREEN_WIDTH - dst_x or dst_h > SCREEN_HEIGHT - dst_y) return false;
    return true;
}

/// Computes a framebuffer page's physical address without narrowing arithmetic.
pub fn pagePhysicalAddress(base: u64, page: u32, yres: u32, line_length: u32) u64 {
    return flip_gfx_backend.pagePhysicalAddress(base, page, yres, line_length);
}

/// Composes and presents runner frames for the device presenter contract.
pub const frame_presenter = @import("flip_frame_presenter.zig");

const ModuleTestOwner = @This();

/// Exposes required internals only to regression test builds.
pub const TestAccess = if (@import("builtin").is_test) struct {
    /// Provides the original declaration for regression tests.
    pub const ScanlineMaskCache = ModuleTestOwner.ScanlineMaskCache;
    /// Provides the original declaration for regression tests.
    pub const LCD_MASK_STRIDE_BYTES = ModuleTestOwner.LCD_MASK_STRIDE_BYTES;
    /// Provides the original declaration for regression tests.
    pub const SCREEN_HEIGHT = ModuleTestOwner.SCREEN_HEIGHT;
    /// Provides the original declaration for regression tests.
    pub const STAGING_ALLOC_BYTES = ModuleTestOwner.STAGING_ALLOC_BYTES;
    /// Provides the original declaration for regression tests.
    pub const STAGING_MAX_BYTES = ModuleTestOwner.STAGING_MAX_BYTES;
    /// Provides the original declaration for regression tests.
    pub const buildLcdMask = ModuleTestOwner.buildLcdMask;
} else struct {};
