//! Renders the standalone updater's semantic progress screen.

const std = @import("std");
const atlas = @import("atlas");
const builtin = @import("builtin");
const device = @import("device");
const fb = @import("fb");
const shared_ui = @import("ui");
const theme_mod = @import("theme");
const transaction = @import("transaction");
const Layout = @import("ui_layout");
const settings = @import("settings");
const z2d = @import("z2d");
const linux = std.os.linux;

/// Stores the ARGB colors used to draw updater frames.
pub const Palette = struct {
    /// Gives the background ARGB color.
    background: u32 = 0xff12101a,
    /// Gives the foreground ARGB color.
    foreground: u32 = 0xffc5a8ff,
    /// Gives the accent ARGB color.
    accent: u32 = 0xffe14b58,

    /// Converts a resolved theme into updater colors, replacing missing values with defaults.
    pub fn fromTheme(resolved: theme_mod.Theme) Palette {
        const fallback = Palette{};
        return .{
            .background = if (resolved.background == 0) fallback.background else resolved.background,
            .foreground = if (resolved.foreground == 0) fallback.foreground else resolved.foreground,
            .accent = if (resolved.accent == 0) fallback.accent else resolved.accent,
        };
    }
};

/// Loads the selected launcher theme, or returns the built-in updater palette.
pub fn loadPalette(io: std.Io, allocator: std.mem.Allocator) Palette {
    const root = if (std.c.getenv("ARGON_ROOT")) |value| std.mem.span(value) else device.sdcard_path;
    return loadPaletteAtCardRoot(io, allocator, root);
}

/// Resolves the selected theme from the card's active release record.
pub fn loadPaletteAtCardRoot(io: std.Io, allocator: std.mem.Allocator, card_root: []const u8) Palette {
    var version_path_buf: [512]u8 = undefined;
    const version_path = std.fmt.bufPrint(&version_path_buf, "{s}/.updates/active-version", .{card_root}) catch return Palette{};
    const version_file = std.Io.Dir.openFileAbsolute(io, version_path, .{}) catch return Palette{};
    defer version_file.close(io);
    var version_buf: [64]u8 = undefined;
    const amount = version_file.readPositionalAll(io, &version_buf, 0) catch return Palette{};
    if (amount == 0 or amount == version_buf.len) return Palette{};
    const version_text = std.mem.trim(u8, version_buf[0..amount], " \t\r\n");
    _ = transaction.Version.parse(version_text) catch return Palette{};
    var settings_path_buf: [512]u8 = undefined;
    const settings_path = std.fmt.bufPrint(&settings_path_buf, "{s}/.data/settings.toml", .{card_root}) catch return Palette{};
    var themes_path_buf: [512]u8 = undefined;
    const themes_path = std.fmt.bufPrint(&themes_path_buf, "{s}/.argon/releases/{s}/common/system/themes.toml", .{ card_root, version_text }) catch return Palette{};
    return loadPaletteAt(io, allocator, settings_path, themes_path);
}

/// Loads a theme palette from explicit settings and theme files.
pub fn loadPaletteAt(io: std.Io, allocator: std.mem.Allocator, settings_path: []const u8, themes_path: []const u8) Palette {
    return Palette.fromTheme(theme_mod.resolveThemeAt(io, allocator, settings_path, themes_path));
}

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

/// Presents updater frames to a Linux framebuffer.
pub const Presenter = struct {
    /// Owns the allocator used by the rendering surface.
    allocator: std.mem.Allocator,
    /// Provides the scheduler used to create rendering contexts.
    io: std.Io,
    /// Owns the surface drawn before each framebuffer write.
    surface: z2d.Surface,
    /// Stores the opened framebuffer descriptor.
    fd: i32,
    /// Reports whether framebuffer setup enabled two pages.
    db_enabled: bool,
    /// Stores the framebuffer byte stride for one row.
    line_length: usize,
    /// Stores the contiguous bytes occupied by one rendered row.
    row_bytes: usize,
    /// Stores the framebuffer page geometry returned by setup.
    var_info: fb.FbVarScreenInfo = undefined,
    /// Stores the palette used for each rendered frame.
    palette: Palette,
    layout: Layout,
    /// Identifies the page currently displayed when double buffering is active.
    db_page: u1 = 0,

    /// Opens the configured framebuffer and allocates the updater surface.
    pub fn init(allocator: std.mem.Allocator, io: std.Io) !Presenter {
        return initAtWithPalette(allocator, io, device.config.fb_device, loadPalette(io, allocator));
    }

    /// Opens an explicit framebuffer path for production or deterministic tests.
    pub fn initAt(allocator: std.mem.Allocator, io: std.Io, fb_path: [:0]const u8) !Presenter {
        return initAtWithPalette(allocator, io, fb_path, .{});
    }

    fn initAtWithPalette(allocator: std.mem.Allocator, io: std.Io, fb_path: [:0]const u8, palette: Palette) !Presenter {
        var surface = try z2d.Surface.init(
            .image_surface_argb,
            allocator,
            @intCast(device.config.screen_width),
            @intCast(device.config.screen_height),
        );
        errdefer surface.deinit(allocator);

        if (comptime builtin.os.tag != .linux) return error.OpenFailed;

        const fd_raw = linux.open(fb_path.ptr, .{ .ACCMODE = .WRONLY, .CLOEXEC = true }, 0);
        const fd_i: isize = @bitCast(fd_raw);
        if (fd_i < 0) return error.OpenFailed;
        const fd: i32 = @intCast(fd_i);
        errdefer _ = linux.close(fd);

        var var_info: fb.FbVarScreenInfo = undefined;
        const variable_result = linux.ioctl(fd, fb.FBIOGET_VSCREENINFO, @intFromPtr(&var_info));
        if (@as(isize, @bitCast(variable_result)) < 0) return error.FramebufferInfoFailed;

        var fixed_info: fb.FbFixScreenInfo = undefined;
        const fixed_result = linux.ioctl(fd, fb.FBIOGET_FSCREENINFO, @intFromPtr(&fixed_info));
        if (@as(isize, @bitCast(fixed_result)) < 0) return error.FramebufferInfoFailed;

        const row_bytes: usize = @as(usize, device.config.screen_width) * @sizeOf(z2d.pixel.ARGB);
        if (!fb.validateSurfaceLayout(
            &var_info,
            &fixed_info,
            device.config.screen_width,
            device.config.screen_height,
            device.config.bytes_per_pixel,
            1,
        )) return error.UnsupportedFramebufferLayout;

        var presenter = Presenter{
            .allocator = allocator,
            .io = io,
            .surface = surface,
            .fd = fd,
            .db_enabled = false,
            .line_length = fixed_info.line_length,
            .row_bytes = row_bytes,
            .var_info = var_info,
            .palette = palette,
            .layout = loadLayout(io, allocator),
        };
        var setup_info = var_info;
        if (fb.setupDoubleBuffer(fd, &setup_info)) {
            var setup_fixed_info: fb.FbFixScreenInfo = undefined;
            const setup_fixed_result = linux.ioctl(fd, fb.FBIOGET_FSCREENINFO, @intFromPtr(&setup_fixed_info));
            if (@as(isize, @bitCast(setup_fixed_result)) < 0) return error.FramebufferInfoFailed;
            if (!fb.validateSurfaceLayout(
                &setup_info,
                &setup_fixed_info,
                device.config.screen_width,
                device.config.screen_height,
                device.config.bytes_per_pixel,
                2,
            )) return error.UnsupportedFramebufferLayout;
            presenter.db_enabled = true;
            presenter.var_info = setup_info;
            presenter.line_length = setup_fixed_info.line_length;
        }
        return presenter;
    }

    /// Draws one pure updater frame and presents every surface byte.
    pub fn draw(self: *Presenter, state: FrameState, spinner_phase: f64) !void {
        var ctx = z2d.Context.init(self.io, self.allocator, &self.surface);
        defer ctx.deinit();
        try renderFrameWithLayout(&ctx, &self.surface, state, spinner_phase, self.palette, self.layout);

        if (self.surface != .image_surface_argb) return error.UnsupportedSurface;
        const raw_bytes = std.mem.sliceAsBytes(self.surface.image_surface_argb.buf);
        const page_offset: u64 = if (self.db_enabled)
            @as(u64, self.db_page ^ 1) * @as(u64, self.var_info.yres) * @as(u64, self.line_length)
        else
            0;
        const height: usize = @intCast(self.surface.image_surface_argb.height);
        for (0..height) |row| {
            const row_start = row * self.row_bytes;
            try writeAll(
                self.fd,
                raw_bytes[row_start .. row_start + self.row_bytes],
                page_offset + @as(u64, @intCast(row)) * @as(u64, self.line_length),
            );
        }

        if (self.db_enabled) {
            const back: u1 = self.db_page ^ 1;
            if (!fb.panToPageChecked(self.fd, &self.var_info, back)) return error.FramebufferPanFailed;
            self.db_page = back;
        }
    }

    /// Closes the framebuffer and releases the owned rendering surface.
    pub fn deinit(self: *Presenter) void {
        if (comptime builtin.os.tag == .linux) {
            if (self.fd >= 0) {
                _ = linux.close(self.fd);
                self.fd = -1;
            }
        }
        self.surface.deinit(self.allocator);
    }
};

fn writeAll(fd: i32, bytes: []const u8, offset: u64) !void {
    var written: usize = 0;
    while (written < bytes.len) {
        const result = linux.pwrite(fd, bytes.ptr + written, bytes.len - written, @intCast(offset + written));
        const result_i: isize = @bitCast(result);
        if (result_i < 0) {
            const err: linux.E = @enumFromInt(-result_i);
            if (err == .INTR) continue;
            return error.FramebufferWriteFailed;
        }
        const count: usize = @intCast(result_i);
        if (count == 0) return error.FramebufferWriteFailed;
        written += count;
    }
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

/// Renders one updater frame with the supplied theme palette.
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
    const height: u32 = @intCast(height_i);
    surface.paintPixel(.{ .argb = shared_ui.argbFromU32(palette.background) });

    if (surface.* != .image_surface_argb) return;
    const pixels = std.mem.bytesAsSlice(u32, std.mem.sliceAsBytes(surface.image_surface_argb.buf));
    const width_f: f64 = @floatFromInt(width);
    const height_f: f64 = @floatFromInt(height);
    const scale: f64 = @floatFromInt(layout.scale);
    const center_x = @as(f64, @floatFromInt(layout.origin_x)) + @as(f64, @floatFromInt(layout.viewport_width)) * scale / 2.0;
    const center_y = @as(f64, @floatFromInt(layout.origin_y)) + @as(f64, @floatFromInt(layout.viewport_height)) * scale / 2.0;

    const saved_transform = ctx.getTransformation();
    defer ctx.setTransformation(saved_transform);
    ctx.translate(width_f, height_f);
    ctx.rotate(std.math.pi);

    const spinner_screen_y = center_y + 60.0 * scale;
    const title_screen_y = center_y - 27.5 * scale;
    const summary_screen_y = center_y - 2.5 * scale;
    const note_screen_y = center_y + 20.0 * scale;

    const spinner_transform = ctx.getTransformation();
    const spinner_factor = scale / 2.0;
    ctx.scale(spinner_factor, spinner_factor);
    try shared_ui.spinner(ctx, center_x / spinner_factor, spinner_screen_y / spinner_factor, 12.0 * scale / spinner_factor, spinner_phase, shared_ui.argbFromU32(palette.accent));
    ctx.setTransformation(spinner_transform);

    const title_atlas = atlas.getAtlas(.bold, 18.0 * scale);
    const supporting_atlas = atlas.getAtlas(.regular, 14.0 * scale);
    const title_text = title(state);
    const summary_text = summary(state);
    const note_text = "Please wait";

    const title_x = center_x - @as(f64, @floatCast(atlas.measureText(title_atlas, title_text))) / 2.0;
    const summary_x = center_x - @as(f64, @floatCast(atlas.measureText(supporting_atlas, summary_text))) / 2.0;
    const note_x = center_x - @as(f64, @floatCast(atlas.measureText(supporting_atlas, note_text))) / 2.0;

    const saved_pixel_target = atlas.pixelTarget();
    defer atlas.setPixelTarget(saved_pixel_target);
    atlas.setPixelTarget(.software);

    atlas.drawText(title_atlas, pixels, width, title_text, @floatCast(title_x), @floatCast(title_screen_y), palette.foreground);
    atlas.drawText(supporting_atlas, pixels, width, summary_text, @floatCast(summary_x), @floatCast(summary_screen_y), palette.foreground);
    atlas.drawText(supporting_atlas, pixels, width, note_text, @floatCast(note_x), @floatCast(note_screen_y), palette.foreground);
}
