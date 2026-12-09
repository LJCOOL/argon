//! Renders the standalone updater's semantic progress screen.

const std = @import("std");
const atlas = @import("atlas");
const builtin = @import("builtin");
const device = @import("device");
const fb = @import("fb");
const shared_ui = @import("ui");
const transaction = @import("transaction");
const Layout = @import("ui_layout");
const settings = @import("settings");
const z2d = @import("z2d");
const linux = std.os.linux;

/// Stores the ARGB colors used to draw updater frames.
pub const Palette = struct {
    /// Gives the background ARGB color.
    background: u32 = 0xff000000,
    /// Gives the foreground ARGB color.
    foreground: u32 = 0xffffffff,
    /// Gives the accent ARGB color.
    accent: u32 = 0xffffffff,
};

/// Holds the semantic progress values needed to draw one updater frame.
pub const FrameState = struct {
    /// Identifies whether the frame describes a first install or an update.
    operation: ?transaction.OperationKind = null,
    /// Identifies the current high-level transaction stage.
    stage: ?transaction.ProgressStage = null,
    /// Identifies a terminal failure, when the transaction cannot continue.
    failure: ?transaction.FailureKind = null,
};

/// Owns the fixed-value progress state shared by the transaction and presenter.
pub const ProgressStore = struct {
    /// Provides the scheduler used while locking the store.
    io: std.Io,
    /// Protects state updates and snapshots from concurrent access.
    mutex: std.Io.Mutex = .init,
    /// Holds only semantic progress values owned by the store.
    state: FrameState = .{},

    /// Creates an empty store whose callbacks use the supplied I/O scheduler.
    pub fn init(io: std.Io) ProgressStore {
        return .{ .io = io };
    }

    /// Returns a synchronous sink that applies events to this store.
    pub fn sink(self: *ProgressStore) transaction.ProgressSink {
        return .{ .context = self, .callback = receiveEvent };
    }

    /// Copies the current state while excluding borrowed transaction data.
    pub fn snapshot(self: *ProgressStore) FrameState {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        return self.state;
    }

    fn receiveEvent(context: ?*anyopaque, event: transaction.ProgressEvent) void {
        const self: *ProgressStore = @ptrCast(@alignCast(context.?));
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        applyEvent(&self.state, event);
    }
};

/// Re-exports the display module so tests can build a display over memory.
pub const display = device.display;

/// Presents updater frames through this device's display, which applies the panel's turn.
pub const Presenter = PresenterFor(device.device_display);

/// Returns an updater presenter over a display type; tests pass one with another panel orientation.
pub fn PresenterFor(comptime DisplayT: type) type {
    return struct {
        const Self = @This();

        /// Owns the allocator used by the rendering surface.
        allocator: std.mem.Allocator,
        /// Provides the scheduler used to create rendering contexts.
        io: std.Io,
        /// Owns the upright logical surface drawn before each present.
        surface: z2d.Surface,
        /// Owns the framebuffer and turns each frame onto the panel.
        display: DisplayT,
        /// Stores the dimensions and scale used to render frames.
        layout: Layout,
        /// Stores the fixed black and white palette for every frame.
        palette: Palette,

        /// Opens the configured framebuffer and allocates the updater surface.
        pub fn init(allocator: std.mem.Allocator, io: std.Io) !Self {
            return initAt(allocator, io, device.config.fb_device);
        }

        /// Opens an explicit framebuffer path for production or deterministic tests.
        pub fn initAt(allocator: std.mem.Allocator, io: std.Io, fb_path: [:0]const u8) !Self {
            if (comptime builtin.os.tag != .linux) return error.OpenFailed;
            // Ask for two pages so the display can pan; a driver that refuses keeps one.
            const fd_raw = linux.open(fb_path.ptr, .{ .ACCMODE = .RDWR, .CLOEXEC = true }, 0);
            const fd_i: isize = @bitCast(fd_raw);
            if (fd_i < 0) return error.OpenFailed;
            {
                const fd: i32 = @intCast(fd_i);
                defer _ = linux.close(fd);
                var var_info: fb.FbVarScreenInfo = undefined;
                _ = fb.setupDoubleBuffer(fd, &var_info);
            }
            var opened = DisplayT.open(fb_path.ptr, device.displayRotator()) catch return error.OpenFailed;
            errdefer opened.close();
            return initWithDisplay(allocator, io, opened, loadLayout(io, allocator));
        }

        /// Takes ownership of an open display; it must show the device's logical screen size.
        pub fn initWithDisplay(allocator: std.mem.Allocator, io: std.Io, opened: DisplayT, layout: Layout) !Self {
            if (opened.width != device.config.screen_width or opened.height != device.config.screen_height) {
                return error.UnsupportedFramebufferLayout;
            }
            const surface = try z2d.Surface.init(
                .image_surface_argb,
                allocator,
                @intCast(device.config.screen_width),
                @intCast(device.config.screen_height),
            );
            return .{ .allocator = allocator, .io = io, .surface = surface, .display = opened, .layout = layout, .palette = .{} };
        }

        /// Draws one pure updater frame and presents it.
        pub fn draw(self: *Self, state: FrameState, spinner_phase: f64) !void {
            var ctx = z2d.Context.init(self.io, self.allocator, &self.surface);
            defer ctx.deinit();
            try renderFrameWithLayout(&ctx, &self.surface, state, spinner_phase, self.palette, self.layout);

            if (self.surface != .image_surface_argb) return error.UnsupportedSurface;
            const pixels = std.mem.bytesAsSlice(u32, std.mem.sliceAsBytes(self.surface.image_surface_argb.buf));
            self.display.present(@alignCast(pixels)) catch return error.FramebufferWriteFailed;
        }

        /// Closes the framebuffer and releases the owned rendering surface.
        pub fn deinit(self: *Self) void {
            self.display.close();
            self.surface.deinit(self.allocator);
        }
    };
}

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
    return switch (state.operation orelse return "PREPARING ARGON") {
        .install => "INSTALLING ARGON",
        .update => "UPDATING ARGON",
    };
}

/// Returns the friendly stage or failure summary for the current state.
pub fn summary(state: FrameState) []const u8 {
    return summaryText(state.stage, state.failure);
}

/// Renders one updater frame with the built-in palette into the caller-owned surface.
pub fn renderFrame(ctx: *z2d.Context, surface: *z2d.Surface, state: FrameState, spinner_phase: f64) !void {
    return renderFrameWithPalette(ctx, surface, state, spinner_phase, .{});
}

/// Renders one updater frame with the supplied palette.
pub fn renderFrameWithPalette(ctx: *z2d.Context, surface: *z2d.Surface, state: FrameState, spinner_phase: f64, palette: Palette) !void {
    return renderFrameWithLayout(ctx, surface, state, spinner_phase, palette, Layout.init(@intCast(surface.getWidth()), @intCast(surface.getHeight()), null, device.config.default_ui_scale));
}

/// Resolves the persisted preference against the device's supported viewport.
pub fn loadLayout(io: std.Io, allocator: std.mem.Allocator) Layout {
    return loadLayoutAt(io, allocator, device.data_path ++ "/settings.toml", device.config.screen_width, device.config.screen_height, device.config.default_ui_scale);
}

/// Resolves a scale from an explicit settings path for deterministic tests.
pub fn loadLayoutAt(io: std.Io, allocator: std.mem.Allocator, path: []const u8, width: u32, height: u32, default_scale: u8) Layout {
    const content = settings.readFileAlloc(io, allocator, path);
    defer if (content) |bytes| allocator.free(bytes);
    const requested = if (content) |bytes| settings.parseUiScale(bytes) else null;
    return Layout.init(width, height, requested, default_scale);
}

/// Renders the updater in the selected native-resolution viewport.
pub fn renderFrameWithLayout(ctx: *z2d.Context, surface: *z2d.Surface, state: FrameState, spinner_phase: f64, palette: Palette, layout: Layout) !void {
    const width_i = surface.getWidth();
    const height_i = surface.getHeight();
    if (width_i <= 0 or height_i <= 0) return;

    const width: u32 = @intCast(width_i);
    surface.paintPixel(.{ .argb = shared_ui.argbFromU32(palette.background) });

    if (surface.* != .image_surface_argb) return;
    const pixels = std.mem.bytesAsSlice(u32, std.mem.sliceAsBytes(surface.image_surface_argb.buf));
    const scale: f64 = @floatFromInt(layout.scale);
    const center_x = @as(f64, @floatFromInt(layout.origin_x)) + @as(f64, @floatFromInt(layout.viewport_width)) * scale / 2.0;
    const center_y = @as(f64, @floatFromInt(layout.origin_y)) + @as(f64, @floatFromInt(layout.viewport_height)) * scale / 2.0;

    const spinner_screen_y = center_y + 60.0 * scale;
    const title_screen_y = center_y - 27.5 * scale;
    const summary_screen_y = center_y - 2.5 * scale;

    const spinner_transform = ctx.getTransformation();
    const spinner_factor = scale / 2.0;
    ctx.scale(spinner_factor, spinner_factor);
    try shared_ui.spinner(ctx, center_x / spinner_factor, spinner_screen_y / spinner_factor, 12.0 * scale / spinner_factor, spinner_phase, shared_ui.argbFromU32(palette.accent));
    ctx.setTransformation(spinner_transform);

    const title_atlas = atlas.getAtlas(.bold, 18.0 * scale);
    const supporting_atlas = atlas.getAtlas(.regular, 14.0 * scale);
    const title_text = title(state);
    const summary_text = summary(state);

    const title_x = center_x - @as(f64, @floatCast(atlas.measureText(title_atlas, title_text))) / 2.0;
    const summary_x = center_x - @as(f64, @floatCast(atlas.measureText(supporting_atlas, summary_text))) / 2.0;

    const saved_pixel_target = atlas.pixelTarget();
    defer atlas.setPixelTarget(saved_pixel_target);
    // Frames are upright and logical; the display applies the panel's turn.
    atlas.setPixelTarget(.hardware);

    atlas.drawText(title_atlas, pixels, width, title_text, @floatCast(title_x), @floatCast(title_screen_y), palette.foreground);
    atlas.drawText(supporting_atlas, pixels, width, summary_text, @floatCast(summary_x), @floatCast(summary_screen_y), palette.foreground);
}
