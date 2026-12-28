//! Presents runner frames by handing a full logical image to the display, which turns it into a
//! framebuffer page (one CPU pass without a working rotator). The runner's blit worker pans.
//! Takes whole-display images (a display image, or a CPU-scaled core frame) and device-scaled core
//! frames, which the rotator scales and turns in one pass (nearest-neighbour on the CPU if it cannot).
//! The LCD effect (CPU-scaled frames) and retained layers (overlay, OSD tile, fast-forward badge) are blended onto the page after it is filled,
//! through the rotator with a CPU fallback. Dual-screen frames return null so the runner composes them.

const std = @import("std");
const presenter_types = @import("presenter_types");
const log = @import("log");
const request_types = @import("../frame_request.zig");
const display = @import("../display/display.zig");
const lcd_mask = @import("../lcd_mask.zig");

/// Returns the runner frame presenter for `Screen`, with the members listed in `launcher_presenter.Presenter`.
/// Its state is per `Screen`: a process has one.
pub fn FramePresenter(comptime Screen: type) type {
    return struct {
        const WIDTH: u32 = Screen.width;
        const HEIGHT: u32 = Screen.height;
        const PIXELS: usize = @as(usize, WIDTH) * HEIGHT;
        const log_prefix = Screen.log_name ++ " presenter: ";
        const ROW_BYTES: u32 = WIDTH * 4;

        /// Describes one frame for the presenter.
        pub const FrameRequest = request_types.FrameRequest;
        /// Names a retained composition layer.
        pub const Layer = presenter_types.Layer;
        /// Holds the page a prepared frame targets.
        pub const Frame = struct {
            /// Names the display page the frame targets.
            page: u32 = 0,
            /// Describes a staged image to scale into a viewport; null when staging is the whole display.
            scaled: ?Scaled = null,
            /// Reports whether the LCD mask is blended onto the page under the other layers.
            lcd: bool = false,
            /// Lists the overlay rects blended from the overlay layer, or null without an overlay.
            overlay: ?request_types.OverlayRects = null,
            /// Places the OSD tile, or null when none is shown.
            osd: ?request_types.Rect = null,
            /// Places the fast-forward badge, or null when none is shown.
            badge: ?request_types.Rect = null,
        };

        /// Gives each layer's alpha. All three are straight: Flip blends every layer with the non-premultiplied
        /// src-alpha factor (`submitArgb8888BlendFromAddr`) and the software `blendSettingsCard` multiplies the
        /// tile colour by its alpha. Layers stack overlay, then OSD, then badge, as Flip's `appendLayers` does.
        const layer_alpha = std.EnumArray(Layer, display.Alpha).init(.{ .overlay = .straight, .osd = .straight, .badge = .straight });
        /// Gives the OSD layer's geometry at the runner's default UI scale, the largest `copyTileLayer` accepts.
        const osd_layer = osdLayerDimensions(WIDTH, Screen.ui_scale);
        /// Gives the badge layer's rows; the badge tile is 32 rows, with room to spare.
        const BADGE_ROWS: u32 = 64;
        /// Places a staged core image, `width` by `height` pixels at the start of staging, on screen.
        pub const Scaled = struct {
            width: u32,
            height: u32,
            rect: request_types.Rect,
        };

        const max_pages = 4;
        /// Reports how a presentation attempt ended.
        pub const Status = presenter_types.Status;
        /// Reports that presented frames land in framebuffer pages the runner pans to.
        pub const composes_pages = true;
        /// Reports whether frames are presented synchronously onto the one shown page when the framebuffer cannot hold more.
        pub const presents_single_page = Screen.presents_single_page;
        /// Describes the framebuffer the presenter writes pages into.
        pub const DisplayLayout = presenter_types.DisplayLayout;

        var injected: ?display.Fb = null;
        var screen: ?Screen.Display = null;
        var page_count: u32 = 0;
        var staging: ?[]u32 = null;
        var staging_busy: std.atomic.Value(bool) = .init(false);
        var frame: Frame = .{};
        /// Holds the logical ARGB LCD mask, zero outside the viewport; allocated on first use.
        var mask: ?[]u32 = null;
        /// Names the geometry `mask` holds, or null when it holds none.
        var mask_key: ?lcd_mask.Key = null;
        /// Remembers the viewport each page last received, so borders are cleared only when it moves.
        var page_rects: [max_pages]?request_types.Rect = @splat(null);
        /// Lists the layer rects last blended onto each page, so a device-scaled fill (which rewrites only its
        /// viewport) can clear them before layers from an earlier frame build up or outlive their frame.
        const PageLayers = struct { rects: [8]request_types.Rect = undefined, len: u8 = 0 };
        var page_layers: [max_pages]PageLayers = @splat(.{});
        /// Supplies black to clear stale layer rects through the scaler; 32x32 keeps small rects within 16x.
        const black_tile: [32 * 32]u32 = @splat(0xff000000);

        /// Holds the retained layers, upright ARGB8888 with `ROW_BYTES` rows; allocated in `init`.
        var layers: std.EnumArray(Layer, ?[]u32) = .initFill(null);

        fn layerRows(layer: Layer) u32 {
            return switch (layer) {
                .overlay => HEIGHT,
                .osd => osd_layer.height,
                .badge => BADGE_ROWS,
            };
        }

        /// Supplies a framebuffer for the next `init` instead of mapping the descriptor; for tests.
        pub fn withFb(supplied: ?display.Fb) void {
            injected = supplied;
        }

        /// Opens the display, checks the panel geometry, and allocates staging; returns whether frames can be presented.
        pub fn init(layout: DisplayLayout) bool {
            deinit();
            var opened = (if (injected) |fb| Screen.Display.openFb(fb, null) else Screen.open()) catch return false;
            if (opened.width != WIDTH or opened.height != HEIGHT) {
                log.info("video: framebuffer geometry does not match the panel; " ++ Screen.log_name ++ " presenter disabled");
                opened.close();
                return false;
            }
            const buffer = std.heap.page_allocator.alloc(u32, PIXELS) catch {
                opened.close();
                return false;
            };
            @memset(buffer, 0xff000000);
            for (std.enums.values(Layer)) |layer| {
                const pixels = std.heap.page_allocator.alloc(u32, @as(usize, WIDTH) * layerRows(layer)) catch {
                    freeLayers();
                    std.heap.page_allocator.free(buffer);
                    opened.close();
                    return false;
                };
                @memset(pixels, 0);
                layers.set(layer, pixels);
            }
            page_count = @min(opened.pageCount(), @max(layout.page_count, 1), max_pages);
            page_rects = @splat(null);
            page_layers = @splat(.{});
            screen = opened;
            staging = buffer;
            if (injected == null) selfCheckBlendOnce();
            log.info("video: " ++ Screen.log_name ++ " display present active");
            return true;
        }

        var blend_checked: bool = false;

        /// Checks hardware blending against the CPU once per process, in the LCD mask buffer before any mask is built.
        fn selfCheckBlendOnce() void {
            if (blend_checked) return;
            blend_checked = true;
            if (mask == null) mask = std.heap.page_allocator.alloc(u32, PIXELS) catch return;
            Screen.selfCheckBlend(mask.?);
            mask_key = null;
        }

        fn freeLayers() void {
            for (std.enums.values(Layer)) |layer| {
                if (layers.get(layer)) |pixels| std.heap.page_allocator.free(pixels);
                layers.set(layer, null);
            }
        }

        /// Releases staging, the layers and the display.
        pub fn deinit() void {
            forgetContent();
            freeLayers();
            if (staging) |buffer| std.heap.page_allocator.free(buffer);
            staging = null;
            if (mask) |buffer| std.heap.page_allocator.free(buffer);
            mask = null;
            mask_key = null;
            if (screen) |*d| d.close();
            screen = null;
            page_count = 0;
        }

        /// Reports whether staging is allocated.
        pub fn isInitialized() bool {
            return staging != null;
        }

        /// Reports whether a framebuffer is bound.
        pub fn displayReady() bool {
            return screen != null;
        }

        /// Ignores the I/O instance; the CPU presenter does not wait on anything.
        pub fn setIo(io: std.Io) void {
            _ = io;
        }

        /// Computes OSD layer geometry from screen width and scale without allocating; the cheats card (444 rows
        /// at scale 2) is the tallest.
        pub fn osdLayerDimensions(screen_width: u32, ui_scale: u8) struct { stride_bytes: u32, height: u32, bytes: u32 } {
            const stride_bytes = screen_width * 4;
            const height = @max(@as(u32, 444), @as(u32, ui_scale) * 222);
            return .{ .stride_bytes = stride_bytes, .height = height, .bytes = stride_bytes * height };
        }

        // Content keys let the runner skip rewriting staging or a layer that still holds what it wrote last.
        // Zero means unknown; handing out writable bytes drops the key.
        var staging_key: u32 = 0;
        var layer_keys: std.EnumArray(Layer, u32) = .initFill(0);

        fn forgetContent() void {
            staging_key = 0;
            layer_keys = .initFill(0);
        }

        /// Reports whether staging still holds the content marked with nonzero `key`.
        pub fn stagingHolds(key: u32) bool {
            return key != 0 and staging_key == key;
        }

        /// Records the key of the content just written to staging.
        pub fn markStaging(key: u32) void {
            staging_key = key;
        }

        /// Reports whether a layer still holds the content marked with nonzero `key`.
        pub fn layerHolds(layer: Layer, key: u32) bool {
            return key != 0 and layer_keys.get(layer) == key;
        }

        /// Records the key of the content just written to a layer.
        pub fn markLayer(layer: Layer, key: u32) void {
            layer_keys.set(layer, key);
        }

        /// Returns the layer's memory for the runner to fill while it holds a frame, or null before `init`.
        pub fn layerBytes(layer: Layer) ?[]u8 {
            markLayer(layer, 0);
            return std.mem.sliceAsBytes(layers.get(layer) orelse return null);
        }

        /// Returns the layer's row stride in bytes, or null before `init`.
        pub fn layerStrideBytes(layer: Layer) ?u32 {
            return if (layers.get(layer) != null) ROW_BYTES else null;
        }

        /// Returns the tight ARGB8888 stride for `width`, or null when it exceeds the screen.
        pub fn stagingStrideBytes(width: u32) ?u32 {
            if (width == 0 or width > WIDTH) return null;
            return width * 4;
        }

        /// Returns the staging pixels, or null when unallocated.
        pub fn stagingPixels(held: *Frame) ?[]u32 {
            _ = held;
            markStaging(0);
            return staging;
        }

        /// Copies one complete logical ARGB8888 image into staging and returns success.
        pub fn stageFullFrame(held: *Frame, pixels: []const u8) bool {
            _ = held;
            markStaging(0);
            const buffer = staging orelse return false;
            if (pixels.len < PIXELS * 4) return false;
            @memcpy(std.mem.sliceAsBytes(buffer), pixels[0 .. PIXELS * 4]);
            return true;
        }

        /// Takes staging for a caller that reads it outside a frame.
        pub fn acquireStaging() void {
            while (staging_busy.cmpxchgWeak(false, true, .acquire, .monotonic) != null) std.atomic.spinLoopHint();
        }

        /// Releases staging; callable from the blit worker.
        pub fn releaseStaging() callconv(.c) void {
            staging_busy.store(false, .release);
        }

        var last_note: ?[]const u8 = null;

        /// Logs a presenter path note when it changes; notes are string literals, compared by address.
        fn note(text: []const u8) void {
            if (last_note) |last| if (last.ptr == text.ptr) return;
            last_note = text;
            log.info(text);
        }

        fn refuse(text: []const u8) ?Frame {
            note(text);
            return null;
        }

        /// Returns how the frame is placed, or null when the request needs software composition.
        fn placement(request: *const FrameRequest) ?Frame {
            if (request.page >= page_count) return refuse(log_prefix ++ "refused page out of range");
            var placed: Frame = switch (request.content) {
                .display_image => Frame{ .page = request.page },
                .core => |core| switch (core.staging) {
                    .cpu_scaled => if (core.staged.width == WIDTH and core.staged.height == HEIGHT and
                        core.staged.stride_bytes == ROW_BYTES) Frame{ .page = request.page, .lcd = core.effect == .lcd } else return refuse(log_prefix ++ "refused cpu-scaled frame not full screen"),
                    .device_scaled => Frame{ .page = request.page, .scaled = deviceScaled(core) orelse return refuse(log_prefix ++ "refused device-scaled frame (effect, clip or size)") },
                },
                .dual_screen => return refuse(log_prefix ++ "refused dual-screen frame"),
            };
            if (request.overlay) |overlay| {
                if (overlay.len > overlay.rects.len) return refuse(log_prefix ++ "refused overlay rect count");
                for (overlay.rects[0..overlay.len]) |rect| if (!display.rectFits(rect, WIDTH, HEIGHT)) return refuse(log_prefix ++ "refused overlay rect off screen");
                placed.overlay = overlay;
            }
            // An OSD tile placed below the screen is hidden, as on Flip.
            if (request.osd) |rect| if (rect.y < HEIGHT) {
                placed.osd = visibleTile(.osd, rect) orelse return refuse(log_prefix ++ "refused OSD tile rect");
            };
            if (request.badge) |rect| {
                placed.badge = visibleTile(.badge, rect) orelse return refuse(log_prefix ++ "refused badge rect");
            }
            return placed;
        }

        /// Clips a tile to the screen's bottom edge (a card sliding in from below shows its top rows), or
        /// returns null when it does not fit the screen's width or its layer.
        fn visibleTile(layer: Layer, rect: request_types.Rect) ?request_types.Rect {
            if (rect.height > layerRows(layer) or rect.y >= HEIGHT) return null;
            var visible = rect;
            visible.height = @min(rect.height, HEIGHT - rect.y);
            return if (display.rectFits(visible, WIDTH, HEIGHT)) visible else null;
        }

        /// Returns the placement of an unclipped device-scaled core image, or null when it cannot be scaled here.
        pub fn deviceScaled(core: request_types.CoreFrame) ?Scaled {
            if (core.effect != .none) return null;
            const staged = core.staged;
            if (staged.width == 0 or staged.height == 0 or staged.width > WIDTH or staged.height > HEIGHT) return null;
            if (staged.stride_bytes != staged.width * 4) return null;
            const v = core.viewport;
            if (v.safe_width != v.draw_width or v.safe_height != v.draw_height) return null;
            const rect: request_types.Rect = .{ .x = v.x_offset, .y = v.y_offset, .width = v.draw_width, .height = v.draw_height };
            if (!display.rectFits(rect, WIDTH, HEIGHT)) return null;
            return .{ .width = staged.width, .height = staged.height, .rect = rect };
        }

        /// Prepares a frame holding staging, or returns null when the request needs software composition.
        pub fn beginFrame(request: *const FrameRequest) ?*Frame {
            if (!displayReady()) return null;
            const placed = placement(request) orelse return null;
            acquireStaging();
            // Holding staging means the worker has finished blending the previous frame's mask.
            if (placed.lcd and !prepareMask(request.content.core)) {
                releaseStaging();
                return null;
            }
            frame = placed;
            return &frame;
        }

        /// Builds the LCD mask for a core frame's viewport, unless the mask already holds its geometry.
        fn prepareMask(core: request_types.CoreFrame) bool {
            const lcd = switch (core.effect) {
                .none => return false,
                .lcd => |lcd| lcd,
            };
            const v = core.viewport;
            if (core.source_width == 0 or core.source_height == 0) return false;
            if (lcd.source_columns.len < v.safe_width or lcd.source_rows.len < v.safe_height) return false;
            if (v.safe_width > WIDTH or v.safe_height > HEIGHT) return false;
            const key: lcd_mask.Key = .{
                .source_w = core.source_width,
                .source_h = core.source_height,
                .draw_w = v.draw_width,
                .draw_h = v.draw_height,
                .rect = .{ .x = v.x_offset, .y = v.y_offset, .width = v.safe_width, .height = v.safe_height },
            };
            if (mask_key) |cached| if (std.meta.eql(cached, key)) return true;
            const buffer = mask orelse blk: {
                const allocated = std.heap.page_allocator.alloc(u32, PIXELS) catch return false;
                mask = allocated;
                break :blk allocated;
            };
            var cols: [WIDTH]u32 = undefined;
            var rows: [HEIGHT]u32 = undefined;
            for (cols[0..v.safe_width], lcd.source_columns[0..v.safe_width]) |*c, s| c.* = @min(s, core.source_width - 1);
            for (rows[0..v.safe_height], lcd.source_rows[0..v.safe_height]) |*r, s| r.* = @min(s, core.source_height - 1);
            mask_key = null;
            if (!lcd_mask.build(std.mem.sliceAsBytes(buffer), ROW_BYTES, HEIGHT, key, cols[0..v.safe_width], rows[0..v.safe_height])) return false;
            mask_key = key;
            return true;
        }

        /// Releases a frame that will not be presented.
        pub fn cancelFrame(held: *Frame) void {
            _ = held;
            releaseStaging();
        }

        fn releaseFrame(context: *anyopaque) callconv(.c) void {
            _ = context;
            releaseStaging();
        }

        /// Blends the frame's layers onto its filled page: the LCD mask (straight ARGB, as `lcd_mask.build`
        /// writes it), then overlay rects, then the OSD tile, then the badge.
        fn blendLayers(d: *Screen.Display, held: *const Frame) bool {
            const blended = &page_layers[held.page];
            blended.len = 0;
            if (held.overlay) |overlay| for (overlay.rects[0..overlay.len]) |rect| remember(blended, rect);
            if (held.osd) |rect| remember(blended, rect);
            if (held.badge) |rect| remember(blended, rect);
            if (held.lcd) {
                const pixels = mask orelse return false;
                const rect = (mask_key orelse return false).rect;
                d.blendPage(held.page, pixels[@as(usize, rect.y) * WIDTH + rect.x ..], WIDTH, .straight, rect) catch return false;
            }
            if (held.overlay) |overlay| {
                const pixels = layers.get(.overlay) orelse return false;
                for (overlay.rects[0..overlay.len]) |rect| {
                    const start = @as(usize, rect.y) * WIDTH + rect.x;
                    d.blendPage(held.page, pixels[start..], WIDTH, layer_alpha.get(.overlay), rect) catch return false;
                }
            }
            inline for (.{ Layer.osd, Layer.badge }) |layer| {
                if (@field(held, @tagName(layer))) |rect| {
                    const pixels = layers.get(layer) orelse return false;
                    d.blendPage(held.page, pixels, WIDTH, layer_alpha.get(layer), rect) catch return false;
                }
            }
            return true;
        }

        fn remember(blended: *PageLayers, rect: request_types.Rect) void {
            blended.rects[blended.len] = rect;
            blended.len += 1;
        }

        /// Turns staging into the frame's page through the display (one rotator pass, rotating the logical
        /// image or scaling the staged core image into its viewport), then blends the frame's layers.
        fn write(held: *const Frame) bool {
            if (!fill(held)) return false;
            return blendLayers(&screen.?, held);
        }

        fn fill(held: *const Frame) bool {
            const buffer = staging orelse return false;
            const page = held.page;
            if (screen == null or page >= page_count) return false;
            const d = &screen.?;
            const scaled = held.scaled orelse {
                d.fillPage(page, buffer) catch return false;
                page_rects[page] = null;
                return true;
            };
            const last = page_rects[page];
            if (last == null or !std.meta.eql(last.?, scaled.rect)) {
                d.clearPage(page) catch return false;
                page_rects[page] = scaled.rect;
            } else {
                // Only the viewport is rewritten below: clear the layers the page last showed.
                const stale = page_layers[page];
                for (stale.rects[0..stale.len]) |rect| {
                    _ = d.fillPageScaled(page, &black_tile, 32, 32, 32, rect) catch {
                        page_rects[page] = null;
                        return false;
                    };
                }
            }
            page_layers[page].len = 0;
            const hardware = d.fillPageScaled(page, buffer, scaled.width, scaled.height, scaled.width, scaled.rect) catch {
                page_rects[page] = null;
                return false;
            };
            note(if (hardware) log_prefix ++ "scaling on the rotator" else log_prefix ++ "scaling on the CPU (rotator refused)");
            return true;
        }

        fn run(context: *anyopaque, token: u64) callconv(.c) i32 {
            _ = token;
            const held: *const Frame = @ptrCast(@alignCast(context));
            return if (write(held)) 0 else -1;
        }

        /// Describes a worker submission that turns staging into the frame's page and releases it.
        pub fn submission(held: *Frame) request_types.Submission {
            return .{ .run = run, .token = held.page, .context = @ptrCast(held), .complete = releaseFrame };
        }

        /// Turns staging into the frame's page synchronously, releases the frame, and reports the outcome.
        pub fn present(held: *Frame) Status {
            defer releaseStaging();
            if (!displayReady()) return .unavailable;
            return if (write(held)) .presented else .failed;
        }

        /// Rebuilds the frame's logical image from staging into a software page (without its layers or LCD
        /// grid, which the runner's next frame restores): a copy for a whole-display
        /// image, or a nearest-neighbour scale into the viewport on black for a device-scaled one.
        pub fn recoverFrame(held: ?*const Frame, page: []u8) bool {
            const buffer = staging orelse return false;
            if (page.len < PIXELS * 4) return false;
            const scaled = (if (held) |h| h.scaled else null) orelse {
                @memcpy(page[0 .. PIXELS * 4], std.mem.sliceAsBytes(buffer));
                return true;
            };
            const out: []align(1) u32 = std.mem.bytesAsSlice(u32, page[0 .. PIXELS * 4]);
            @memset(out, 0xff000000);
            const r = scaled.rect;
            for (0..r.height) |y| {
                const sy = y * scaled.height / r.height;
                const row = (@as(usize, r.y) + y) * WIDTH + r.x;
                for (0..r.width) |x| out[row + x] = buffer[sy * scaled.width + x * scaled.width / r.width];
            }
            return true;
        }
    };
}
