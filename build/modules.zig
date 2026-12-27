//! Constructs application module graphs and shared build configuration.

const std = @import("std");
const device_profiles = @import("device_profiles.zig");

/// Selects the supported device configuration.
pub const Device = enum { flip, brick, xu_mini_m };

/// Supplies selected targets, options, and rendering dependencies.
pub const Config = struct {
    /// Selects the configured device.
    device: Device,
    /// Supplies the ARM application target.
    target: std.Build.ResolvedTarget,
    /// Selects compiler optimisation.
    optimize: std.builtin.OptimizeMode,
    /// Supplies the release version.
    version: []const u8,
    /// Supplies the application's generated device options.
    build_options: *std.Build.Step.Options,
    /// Supplies target rendering dependencies.
    z2d: *std.Build.Module,
    /// Supplies host rendering dependencies.
    host_z2d: *std.Build.Module,
};

/// Returns application artifacts without registering installation steps.
pub const Production = struct {
    /// Supplies the launcher executable.
    launcher: *std.Build.Step.Compile,
    /// Supplies the update helper executable.
    updater: *std.Build.Step.Compile,
    /// Supplies the ARM scaler comparison harness.
    scale_neon_harness: *std.Build.Step.Compile,
};

/// Creates an independent parser module with explicit compiler settings.
pub fn createToml(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode) *std.Build.Module {
    return appModule(b, target, optimize, .{ .root = "src/config/toml.zig" });
}

/// Creates independent UI geometry with explicit compiler settings.
pub fn createLayout(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode) *std.Build.Module {
    return appModule(b, target, optimize, .{ .root = "src/ui/ui_layout.zig" });
}

/// Attaches updater filesystem compatibility code with libc and its required C standard.
pub fn addUpdaterFsCompat(b: *std.Build, module: *std.Build.Module) void {
    module.link_libc = true;
    module.addCSourceFile(.{
        .file = b.path("src/updater/fs_compat.c"),
        .flags = &[_][]const u8{"-std=c99"},
    });
}

/// Constructs complete launcher, updater, and scaler graphs with target-specific dependencies.
pub fn createProduction(b: *std.Build, config: Config) Production {
    const target = config.target;
    const optimize = config.optimize;
    const build_options = config.build_options;
    const z2d_mod = config.z2d;
    const test_backend_mod = b.createModule(.{
        .root_source_file = b.path("src/devices/test_backend.zig"),
        .target = b.graph.host,
        .optimize = optimize,
    });

    const exe = b.addExecutable(.{
        .name = "argon",
        .root_module = appModule(b, target, optimize, .{ .root = "src/launcher/main.zig", .libc = true }),
    });

    exe.root_module.addImport("build_options", build_options.createModule());

    const log_mod = appModule(b, target, optimize, .{ .root = "src/shared/log.zig", .libc = true });
    const platform_mod = appModule(b, target, optimize, .{ .root = "src/config/toml.zig", .inherit = true });
    exe.root_module.addImport("toml", platform_mod);

    const clock_mod = appModule(b, target, optimize, .{ .root = "src/shared/clock.zig" });
    exe.root_module.addImport("clock", clock_mod);

    const easing_mod = appModule(b, target, optimize, .{ .root = "src/shared/easing.zig" });

    const flip_gfx_backend_mod = appModule(b, target, optimize, .{ .root = "src/devices/flip/flip_gfx_backend.zig", .libc = true });

    const font_mod = appModule(b, target, optimize, .{ .root = "src/ui/font.zig", .inherit = true });
    exe.root_module.addImport("font", font_mod);

    const argon_named_mod = appModule(b, target, optimize, .{
        .root = "src/launcher/library/systems.zig",
        .inherit = true,
        .imports = &.{
            .{ .name = "toml", .module = platform_mod },
        },
    });
    exe.root_module.addImport("systems", argon_named_mod);

    const display_mod = appModule(b, target, optimize, .{ .root = "src/launcher/library/display.zig", .inherit = true });

    const art_mod = appModule(b, target, optimize, .{ .root = "src/launcher/artwork/art.zig", .inherit = true, .libc = true });
    art_mod.addIncludePath(b.path("vendor/stb"));
    exe.root_module.addImport("art", art_mod);
    art_mod.addImport("clock", clock_mod);

    const art_frame_plan_mod = appModule(b, target, optimize, .{ .root = "src/launcher/rendering/art_frame_plan.zig", .imports = &.{.{ .name = "art", .module = art_mod }} });
    const cover_pool_mod = appModule(b, target, optimize, .{ .root = "src/launcher/rendering/cover_pool.zig", .imports = &.{.{ .name = "art", .module = art_mod }} });

    exe.root_module.addCSourceFile(.{
        .file = b.path("src/launcher/artwork/stb_image_impl.c"),
        .flags = &[_][]const u8{"-std=c99"},
    });
    exe.root_module.addIncludePath(b.path("vendor/stb"));

    const presenter_types_mod = appModule(b, target, optimize, .{ .root = "src/devices/presenter_types.zig", .imports = &.{.{ .name = "z2d", .module = z2d_mod }} });
    const device_mod = appModule(b, target, optimize, .{ .root = "src/devices/device.zig" });
    device_mod.addImport("build_options", build_options.createModule());
    device_mod.addImport("release_paths", appModule(b, target, optimize, .{ .root = "src/shared/release_paths.zig", .libc = true }));
    flip_gfx_backend_mod.addImport("device", device_mod);
    flip_gfx_backend_mod.addImport("log", log_mod);
    device_mod.addImport("log", log_mod);
    art_mod.addImport("device", device_mod);
    cover_pool_mod.addImport("device", device_mod);
    device_mod.addImport("flip_gfx_backend", flip_gfx_backend_mod);
    argon_named_mod.addImport("device", device_mod);

    const backend_mod = appModule(b, target, optimize, .{ .root = switch (config.device) {
        .flip => "src/devices/flip/backend.zig",
        .brick => "src/devices/brick/backend.zig",
        .xu_mini_m => "src/devices/xu_mini_m/backend.zig",
    }, .imports = &.{
        .{ .name = "device", .module = device_mod },
        .{ .name = "level_store", .module = appModule(b, target, optimize, .{ .root = "src/devices/common/level_store.zig" }) },
        .{ .name = "no_lights", .module = appModule(b, target, optimize, .{ .root = "src/devices/common/no_lights.zig" }) },
        .{ .name = "alsa_ctl", .module = appModule(b, target, optimize, .{ .root = "src/devices/alsa/ctl.zig" }) },
    } });
    // One module for disp.zig, shared by the backend and the Brick presenter.
    const brick_disp_mod = appModule(b, target, optimize, .{ .root = "src/devices/brick/disp.zig" });
    if (config.device == .brick) backend_mod.addImport("brick_disp", brick_disp_mod);

    const theme_mod = appModule(b, target, optimize, .{
        .root = "src/ui/theme.zig",
        .inherit = true,
        .imports = &.{
            .{ .name = "toml", .module = platform_mod },
            .{ .name = "device", .module = device_mod },
        },
    });
    exe.root_module.addImport("theme", theme_mod);

    exe.root_module.addImport("z2d", z2d_mod);

    const background_cache_mod = appModule(b, target, optimize, .{
        .root = "src/launcher/rendering/background_cache.zig",
        .imports = &.{
            .{ .name = "art", .module = art_mod },
            .{ .name = "z2d", .module = z2d_mod },
        },
    });
    exe.root_module.addImport("background_cache", background_cache_mod);

    const dev_screenshot_mod = appModule(b, target, optimize, .{
        .root = "src/shared/dev_screenshot.zig",
        .imports = &.{
            .{ .name = "device", .module = device_mod },
            .{ .name = "z2d", .module = z2d_mod },
        },
    });
    exe.root_module.addImport("dev_screenshot", dev_screenshot_mod);

    const dev_recording_mod = appModule(b, target, optimize, .{
        .root = "src/shared/dev_recording.zig",
        .imports = &.{.{ .name = "device", .module = device_mod }},
    });
    exe.root_module.addImport("dev_recording", dev_recording_mod);

    const ui_mod = appModule(b, target, optimize, .{ .root = "src/ui/ui.zig", .imports = &.{.{ .name = "z2d", .module = z2d_mod }} });
    exe.root_module.addImport("ui", ui_mod);

    const atlas_mod = appModule(b, target, optimize, .{
        .root = "src/ui/atlas.zig",
        .inherit = true,
        .imports = &.{
            .{ .name = "z2d", .module = z2d_mod },
            .{ .name = "device", .module = device_mod },
        },
    });
    exe.root_module.addImport("atlas", atlas_mod);

    const widgets_mod = appModule(b, target, optimize, .{
        .root = "src/ui/widgets.zig",
        .imports = &.{
            .{ .name = "z2d", .module = z2d_mod },
            .{ .name = "atlas", .module = atlas_mod },
            .{ .name = "ui", .module = ui_mod },
        },
    });
    exe.root_module.addImport("widgets", widgets_mod);

    const display_effect_mod = appModule(b, target, optimize, .{ .root = "src/ui/display_effect.zig" });

    const osd_mod = appModule(b, target, optimize, .{
        .root = "src/ui/osd.zig",
        .imports = &.{
            .{ .name = "z2d", .module = z2d_mod },
            .{ .name = "atlas", .module = atlas_mod },
            .{ .name = "ui", .module = ui_mod },
            .{ .name = "widgets", .module = widgets_mod },
            .{ .name = "display_effect", .module = display_effect_mod },
            .{ .name = "device", .module = device_mod },
        },
    });
    exe.root_module.addImport("osd", osd_mod);
    osd_mod.addImport("clock", clock_mod);
    osd_mod.addImport("easing", easing_mod);

    const idle_mod = appModule(b, target, optimize, .{ .root = "src/shared/idle.zig" });
    exe.root_module.addImport("idle", idle_mod);

    const vol_brt_mod = appModule(b, target, optimize, .{
        .root = "src/shared/vol_brt.zig",
        .imports = &.{
            .{ .name = "device", .module = device_mod },

            .{ .name = "backend", .module = backend_mod },
        },
    });
    exe.root_module.addImport("vol_brt", vol_brt_mod);
    vol_brt_mod.addImport("clock", clock_mod);

    const fs_util_mod = appModule(b, target, optimize, .{
        .root = "src/shared/fs_util.zig",
        .imports = &.{.{ .name = "log", .module = log_mod }},
    });

    const control_ops_contract_mod = appModule(b, target, optimize, .{ .root = "src/shared/control_ops_contract.zig" });

    const settings_mod = appModule(b, target, optimize, .{
        .root = "src/config/settings.zig",
        .imports = &.{
            .{ .name = "device", .module = device_mod },
            .{ .name = "toml", .module = platform_mod },
            .{ .name = "fs_util", .module = fs_util_mod },
            .{ .name = "log", .module = log_mod },
        },
    });
    exe.root_module.addImport("settings", settings_mod);

    const archive_file_mod = appModule(b, target, optimize, .{ .root = "src/shared/archive_file.zig", .libc = true });
    const browse_mod = appModule(b, target, optimize, .{
        .root = "src/launcher/library/browse.zig",
        .inherit = true,
        .imports = &.{
            .{ .name = "systems", .module = argon_named_mod },
            .{ .name = "display", .module = display_mod },
            .{ .name = "archive_file", .module = archive_file_mod },
        },
    });
    exe.root_module.addImport("browse", browse_mod);

    const recents_mod = appModule(b, target, optimize, .{
        .root = "src/launcher/library/recents.zig",
        .inherit = true,
        .imports = &.{
            .{ .name = "systems", .module = argon_named_mod },
            .{ .name = "browse", .module = browse_mod },
            .{ .name = "display", .module = display_mod },
        },
    });
    exe.root_module.addImport("recents", recents_mod);

    const screen_mod = appModule(b, target, optimize, .{
        .root = "src/launcher/screen.zig",
        .inherit = true,
        .imports = &.{
            .{ .name = "browse", .module = browse_mod },
            .{ .name = "toml", .module = platform_mod },
            .{ .name = "dev_screenshot", .module = dev_screenshot_mod },
        },
    });
    exe.root_module.addImport("screen", screen_mod);
    screen_mod.addImport("clock", clock_mod);

    const shared_tmpfs_mod = appModule(b, target, optimize, .{
        .root = "src/shared/tmpfs.zig",
        .inherit = true,
        .imports = &.{
            .{ .name = "device", .module = device_mod },
        },
    });

    const tmpfs_mod = appModule(b, target, optimize, .{
        .root = "src/launcher/tmpfs.zig",
        .inherit = true,
        .imports = &.{
            .{ .name = "shared_tmpfs", .module = shared_tmpfs_mod },
        },
    });
    exe.root_module.addImport("tmpfs", tmpfs_mod);

    const input_mod = appModule(b, target, optimize, .{ .root = "src/input/input.zig", .inherit = true, .imports = &.{.{ .name = "device", .module = device_mod }} });
    exe.root_module.addImport("input", input_mod);

    const device_notify_mod = appModule(b, target, optimize, .{ .root = "src/shared/device_notify.zig" });
    exe.root_module.addImport("device_notify", device_notify_mod);
    exe.root_module.addImport("crash_report", appModule(b, target, optimize, .{ .root = "src/shared/crash_report.zig" }));

    const view_mode_mod = appModule(b, target, optimize, .{ .root = "src/launcher/library/view_mode.zig" });

    const input_map_mod = appModule(b, target, optimize, .{
        .root = "src/input/input_map.zig",
        .inherit = true,
        .imports = &.{
            .{ .name = "device", .module = device_mod },
            .{ .name = "input", .module = input_mod },
            .{ .name = "toml", .module = platform_mod },
        },
    });
    exe.root_module.addImport("input_map", input_map_mod);
    osd_mod.addImport("input_map", input_map_mod);

    const launcher_transition_mod = appModule(b, target, optimize, .{ .root = "src/launcher/runtime/transition.zig" });
    exe.root_module.addImport("launcher_transition", launcher_transition_mod);
    launcher_transition_mod.addImport("easing", easing_mod);

    const marquee_mod = appModule(b, target, optimize, .{ .root = "src/launcher/rendering/marquee.zig", .inherit = true });
    exe.root_module.addImport("marquee", marquee_mod);

    const dar_mod = appModule(b, target, optimize, .{ .root = "src/launcher/runtime/dar.zig", .inherit = true });
    exe.root_module.addImport("dar", dar_mod);

    const fast_scroll_mod = appModule(b, target, optimize, .{ .root = "src/launcher/runtime/fast_scroll.zig", .inherit = true });
    exe.root_module.addImport("fast_scroll", fast_scroll_mod);

    const coverflow_mod = appModule(b, target, optimize, .{
        .root = "src/launcher/rendering/coverflow.zig",
        .inherit = true,
        .imports = &.{
            .{ .name = "art", .module = art_mod },
            .{ .name = "art_frame_plan", .module = art_frame_plan_mod },
            .{ .name = "atlas", .module = atlas_mod },
            .{ .name = "z2d", .module = z2d_mod },
            .{ .name = "device", .module = device_mod },
        },
    });
    exe.root_module.addImport("coverflow", coverflow_mod);

    const updater_exe = b.addExecutable(.{
        .name = "argon-update",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/updater/main.zig"),
            .target = target,
            .optimize = optimize,
            .link_libc = true,
            .strip = true,
        }),
    });

    const updater_device_mod = appModule(b, target, optimize, .{ .root = "src/devices/device.zig" });
    updater_device_mod.addImport("log", log_mod);
    const updater_flip_gfx_backend_mod = appModule(b, target, optimize, .{ .root = "src/devices/flip/flip_gfx_backend.zig", .libc = true });
    updater_flip_gfx_backend_mod.addImport("device", updater_device_mod);
    updater_flip_gfx_backend_mod.addImport("log", log_mod);
    updater_device_mod.addImport("flip_gfx_backend", updater_flip_gfx_backend_mod);
    updater_device_mod.addImport("build_options", build_options.createModule());
    updater_device_mod.addImport("release_paths", appModule(b, target, optimize, .{ .root = "src/shared/release_paths.zig", .libc = true }));

    const updater_paths_mod = appModule(b, target, optimize, .{ .root = "src/updater/paths.zig" });

    const updater_transaction_mod = appModule(b, target, optimize, .{ .root = "src/updater/profile_transaction.zig", .imports = &.{.{ .name = "paths.zig", .module = updater_paths_mod }} });
    addUpdaterFsCompat(b, updater_transaction_mod);

    const updater_shared_ui_mod = appModule(b, target, optimize, .{ .root = "src/ui/ui.zig", .imports = &.{.{ .name = "z2d", .module = z2d_mod }} });

    const updater_atlas_mod = appModule(b, target, optimize, .{ .root = "src/ui/atlas.zig", .imports = &.{ .{ .name = "z2d", .module = z2d_mod }, .{ .name = "device", .module = updater_device_mod } } });

    const updater_fb_mod = appModule(b, target, optimize, .{ .root = "src/platform/fb.zig" });
    updater_device_mod.addImport("fb", updater_fb_mod);

    const updater_ui_mod = appModule(b, target, optimize, .{
        .root = "src/updater/ui.zig",
        .imports = &.{
            .{ .name = "device", .module = updater_device_mod },
            .{ .name = "transaction", .module = updater_transaction_mod },
            .{ .name = "ui", .module = updater_shared_ui_mod },
            .{ .name = "atlas", .module = updater_atlas_mod },
            .{ .name = "z2d", .module = z2d_mod },
            .{ .name = "fb", .module = updater_fb_mod },
            .{ .name = "ui_layout", .module = createLayout(b, target, optimize) },
            .{ .name = "settings", .module = appModule(b, target, optimize, .{ .root = "src/config/settings.zig", .imports = &.{ .{ .name = "device", .module = updater_device_mod }, .{ .name = "toml", .module = platform_mod }, .{ .name = "fs_util", .module = fs_util_mod } } }) },
        },
    });

    updater_exe.root_module.addImport("device", updater_device_mod);
    updater_exe.root_module.addImport("paths.zig", updater_paths_mod);
    updater_exe.root_module.addImport("transaction", updater_transaction_mod);
    updater_exe.root_module.addImport("updater_ui", updater_ui_mod);

    const fb_mod = appModule(b, target, optimize, .{ .root = "src/platform/fb.zig" });
    if (config.device == .brick) {
        // The Brick frame presenter lives in the device module and reads ARGON_DE_LAYERS.
        device_mod.link_libc = true;
        device_mod.addImport("brick_disp", brick_disp_mod);
        device_mod.addImport("display_effect", display_effect_mod);
        device_mod.addImport("fb", fb_mod);
    }
    // The XU frame presenter blends the LCD mask itself.
    if (config.device == .xu_mini_m) device_mod.addImport("display_effect", display_effect_mod);
    exe.root_module.addImport("fb", fb_mod);
    // A device without its own outputs selects the inert host outputs, which draw through these.
    device_mod.addImport("fb", fb_mod);
    device_mod.addImport("z2d", z2d_mod);
    device_mod.addImport("presenter_types", presenter_types_mod);
    device_mod.addImport("art_frame_plan", art_frame_plan_mod);

    const power_mod = appModule(b, target, optimize, .{
        .root = "src/launcher/power/power.zig",
        .imports = &.{
            .{ .name = "device", .module = device_mod },
            .{ .name = "fb", .module = fb_mod },
            .{ .name = "vol_brt", .module = vol_brt_mod },
            .{ .name = "backend", .module = test_backend_mod },
        },
    });

    const flip_gfx_presenter_mod = appModule(b, target, optimize, .{
        .root = "src/devices/flip/flip_gfx_presenter.zig",
        .libc = true,
        .imports = &.{
            .{ .name = "device", .module = device_mod },
            .{ .name = "fb", .module = fb_mod },
            .{ .name = "flip_gfx_backend", .module = flip_gfx_backend_mod },
            .{ .name = "art_frame_plan", .module = art_frame_plan_mod },
            .{ .name = "z2d", .module = z2d_mod },
            .{ .name = "presenter_types", .module = presenter_types_mod },
        },
    });
    device_mod.addImport("flip_gfx_presenter", flip_gfx_presenter_mod);

    const core_frame_mod = appModule(b, target, optimize, .{ .root = "src/shared/core_frame.zig" });

    const runner_mod = appModule(b, target, optimize, .{ .root = "src/runner/runner.zig", .libc = true });
    runner_mod.addImport("device", device_mod);
    runner_mod.addImport("input", input_mod);
    runner_mod.addImport("dev_screenshot", dev_screenshot_mod);
    runner_mod.addImport("dev_recording", dev_recording_mod);
    runner_mod.addImport("fb", fb_mod);
    runner_mod.addImport("z2d", z2d_mod);
    runner_mod.addImport("ui", ui_mod);
    runner_mod.addImport("toml", platform_mod);
    runner_mod.addImport("font", font_mod);
    runner_mod.addImport("atlas", atlas_mod);
    runner_mod.addImport("osd", osd_mod);
    runner_mod.addImport("display_effect", display_effect_mod);
    runner_mod.addImport("widgets", widgets_mod);
    runner_mod.addImport("idle", idle_mod);
    runner_mod.addImport("vol_brt", vol_brt_mod);
    runner_mod.addImport("control_ops_contract", control_ops_contract_mod);
    runner_mod.addImport("clock", clock_mod);
    runner_mod.addImport("easing", easing_mod);
    runner_mod.addImport("tmpfs", shared_tmpfs_mod);
    runner_mod.addImport("device_notify", device_notify_mod);
    runner_mod.addImport("settings", settings_mod);
    runner_mod.addImport("input_map", input_map_mod);
    runner_mod.addImport("core_frame", core_frame_mod);
    runner_mod.addImport("archive_file", archive_file_mod);

    runner_mod.addImport("backend", backend_mod);
    const flip_gfx_mod = appModule(b, target, optimize, .{
        .root = "src/devices/flip/flip_gfx.zig",
        .libc = true,
        .imports = &.{
            .{ .name = "flip_gfx_queue", .module = appModule(b, target, optimize, .{ .root = "src/devices/flip/flip_gfx_queue.zig" }) },
            .{ .name = "source_lease", .module = appModule(b, target, optimize, .{ .root = "src/runner/rom/source_lease.zig" }) },
            .{ .name = "display_effect", .module = display_effect_mod },
            .{ .name = "flip_gfx_backend", .module = flip_gfx_backend_mod },
            .{ .name = "device", .module = device_mod },
            .{ .name = "fb", .module = fb_mod },
        },
    });
    flip_gfx_mod.addImport("log", log_mod);
    flip_gfx_mod.addImport("presenter_types", presenter_types_mod);
    device_mod.addImport("flip_gfx", flip_gfx_mod);
    const audio_periods_mod = appModule(b, target, optimize, .{ .root = "src/runner/audio/audio_periods.zig" });
    const flip_ao_mod = appModule(b, target, optimize, .{ .root = "src/devices/flip/flip_ao.zig", .libc = true });
    flip_ao_mod.addImport("audio_periods", audio_periods_mod);
    flip_ao_mod.addImport("log", log_mod);
    device_mod.addImport("flip_ao", flip_ao_mod);
    runner_mod.addImport("audio_periods", audio_periods_mod);

    runner_mod.addImport("build_options", build_options.createModule());
    runner_mod.addIncludePath(b.path("vendor/libretro-common/include"));

    const scale_flags = std.mem.concat(b.allocator, []const u8, &.{
        &.{"-std=c11"},
        device_profiles.profileFor(config.device).simd_cflags,
        &.{"-O3"},
    }) catch @panic("OOM");

    runner_mod.addCSourceFile(.{
        .file = b.path("src/runner/video/scale_neon.c"),
        .flags = scale_flags,
    });
    runner_mod.addIncludePath(b.path("src/runner/video"));

    const scale_neon_harness = b.addExecutable(.{
        .name = "scale_neon_harness",
        .root_module = appModule(b, target, optimize, .{ .root = "src/runner/video/scale_neon_harness.zig", .libc = true }),
    });
    scale_neon_harness.root_module.addCSourceFile(.{
        .file = b.path("src/runner/video/scale_neon.c"),
        .flags = scale_flags,
    });
    scale_neon_harness.root_module.addIncludePath(b.path("src/runner/video"));
    runner_mod.addIncludePath(b.path("vendor/stb"));

    exe.root_module.addImport("runner", runner_mod);

    exe.root_module.addImport("device", device_mod);

    flip_gfx_presenter_mod.addImport("log", log_mod);
    exe.root_module.addImport("log", log_mod);
    browse_mod.addImport("log", log_mod);

    vol_brt_mod.addImport("log", log_mod);

    art_mod.addImport("log", log_mod);

    runner_mod.addImport("log", log_mod);
    const runner_log_mod = appModule(b, target, optimize, .{ .root = "src/runner/log.zig", .libc = true });
    runner_log_mod.addImport("log", log_mod);
    runner_log_mod.addCSourceFile(.{ .file = b.path("src/runner/log_callback.c") });
    const libretro_mod = appModule(b, target, optimize, .{ .root = "src/runner/libretro.zig", .libc = true });
    libretro_mod.addImport("runner_log", runner_log_mod);
    libretro_mod.addIncludePath(b.path("vendor/libretro-common/include"));
    runner_mod.addImport("runner_log", runner_log_mod);
    runner_mod.addImport("libretro", libretro_mod);
    const runner_ff_mod = appModule(b, target, optimize, .{ .root = "src/runner/ff.zig" });
    runner_ff_mod.addImport("dev_recording", dev_recording_mod);
    const runner_shutdown_lifecycle_mod = appModule(b, target, optimize, .{ .root = "src/runner/shutdown_lifecycle.zig" });
    const runner_input_mod = appModule(b, target, optimize, .{ .root = "src/runner/input.zig", .libc = true });
    runner_input_mod.addImport("clock", clock_mod);
    runner_input_mod.addImport("device", device_mod);
    runner_input_mod.addImport("input", input_mod);
    runner_input_mod.addImport("libretro", libretro_mod);
    runner_input_mod.addImport("vol_brt", vol_brt_mod);
    runner_input_mod.addImport("dev_screenshot", dev_screenshot_mod);
    runner_input_mod.addImport("input_map", input_map_mod);
    runner_mod.addImport("runner_ff", runner_ff_mod);
    runner_mod.addImport("runner_input", runner_input_mod);
    runner_mod.addImport("runner_shutdown_lifecycle", runner_shutdown_lifecycle_mod);
    power_mod.addImport("log", log_mod);
    power_mod.addImport("easing", easing_mod);
    power_mod.addImport("settings", settings_mod);

    const art_worker_mod = appModule(b, target, optimize, .{
        .root = "src/launcher/artwork/art_worker.zig",
        .inherit = true,
        .libc = true,
        .imports = &.{
            .{ .name = "art", .module = art_mod },
            .{ .name = "device", .module = device_mod },
            .{ .name = "log", .module = log_mod },
        },
    });
    art_worker_mod.addIncludePath(b.path("vendor/stb"));
    exe.root_module.addImport("art_worker", art_worker_mod);

    const device_chrome_layout_mod = createLayout(b, target, optimize);
    osd_mod.addImport("ui_layout", device_chrome_layout_mod);
    runner_mod.addImport("ui_layout", device_chrome_layout_mod);
    exe.root_module.addImport("ui_layout", device_chrome_layout_mod);
    const render_frame_mod = appModule(b, target, optimize, .{
        .root = "src/launcher/rendering/render_frame.zig",
        .imports = &.{
            .{ .name = "z2d", .module = z2d_mod },
            .{ .name = "ui", .module = ui_mod },
            .{ .name = "art", .module = art_mod },
            .{ .name = "art_frame_plan", .module = art_frame_plan_mod },
            .{ .name = "art_worker", .module = art_worker_mod },
            .{ .name = "launcher_transition", .module = launcher_transition_mod },
            .{ .name = "ui_layout", .module = device_chrome_layout_mod },
        },
    });
    exe.root_module.addImport("render_frame", render_frame_mod);

    const screenshot_mod = appModule(b, target, optimize, .{
        .root = "src/launcher/artwork/screenshot.zig",
        .inherit = true,
        .imports = &.{
            .{ .name = "device", .module = device_mod },
            .{ .name = "z2d", .module = z2d_mod },
            .{ .name = "log", .module = log_mod },
            .{ .name = "core_frame", .module = core_frame_mod },
        },
    });
    exe.root_module.addImport("screenshot", screenshot_mod);

    const autosave_mod = appModule(b, target, optimize, .{
        .root = "src/launcher/library/autosave.zig",
        .inherit = true,
        .imports = &.{
            .{ .name = "systems", .module = argon_named_mod },
            .{ .name = "device", .module = device_mod },
            .{ .name = "screenshot", .module = screenshot_mod },
        },
    });
    exe.root_module.addImport("autosave", autosave_mod);
    autosave_mod.addImport("log", log_mod);

    const console_settings_mod = appModule(b, target, optimize, .{
        .root = "src/launcher/library/console_settings.zig",
        .inherit = true,
        .imports = &.{
            .{ .name = "device", .module = device_mod },
            .{ .name = "toml", .module = platform_mod },
            .{ .name = "osd", .module = osd_mod },
            .{ .name = "settings", .module = settings_mod },
            .{ .name = "display_effect", .module = display_effect_mod },
        },
    });
    exe.root_module.addImport("console_settings", console_settings_mod);
    runner_mod.addImport("console_settings", console_settings_mod);

    const game_launch_mod = appModule(b, target, optimize, .{
        .root = "src/launcher/runtime/game_launch.zig",
        .inherit = true,
        .imports = &.{
            .{ .name = "device", .module = device_mod },
            .{ .name = "systems", .module = argon_named_mod },
            .{ .name = "browse", .module = browse_mod },
            .{ .name = "autosave", .module = autosave_mod },
            .{ .name = "runner", .module = runner_mod },
            .{ .name = "theme", .module = theme_mod },
            .{ .name = "tmpfs", .module = tmpfs_mod },
            .{ .name = "input", .module = input_mod },
            .{ .name = "console_settings", .module = console_settings_mod },
            .{ .name = "settings", .module = settings_mod },
            .{ .name = "osd", .module = osd_mod },
            .{ .name = "log", .module = log_mod },
            .{ .name = "fs_util", .module = fs_util_mod },
            .{ .name = "recents", .module = recents_mod },
            .{ .name = "art_worker", .module = art_worker_mod },
            .{ .name = "input_map", .module = input_map_mod },
        },
    });
    exe.root_module.addImport("game_launch", game_launch_mod);

    const dispatch_mod = appModule(b, target, optimize, .{
        .root = "src/launcher/input_dispatch.zig",
        .imports = &.{
            .{ .name = "device", .module = device_mod },
            .{ .name = "vol_brt", .module = vol_brt_mod },
            .{ .name = "input", .module = input_mod },
            .{ .name = "screen", .module = screen_mod },
            .{ .name = "browse", .module = browse_mod },
            .{ .name = "systems", .module = argon_named_mod },
            .{ .name = "autosave", .module = autosave_mod },
            .{ .name = "art", .module = art_mod },
            .{ .name = "z2d", .module = z2d_mod },
            .{ .name = "osd", .module = osd_mod },
            .{ .name = "atlas", .module = atlas_mod },
            .{ .name = "tmpfs", .module = tmpfs_mod },
            .{ .name = "theme", .module = theme_mod },
            .{ .name = "settings", .module = settings_mod },
            .{ .name = "console_settings", .module = console_settings_mod },
            .{ .name = "game_launch", .module = game_launch_mod },
            .{ .name = "runner", .module = runner_mod },
            .{ .name = "toml", .module = platform_mod },
            .{ .name = "log", .module = log_mod },
            .{ .name = "recents", .module = recents_mod },
            .{ .name = "art_worker", .module = art_worker_mod },
            .{ .name = "input_map", .module = input_map_mod },
            .{ .name = "view_mode", .module = view_mode_mod },
        },
    });
    exe.root_module.addImport("input_dispatch", dispatch_mod);

    const boot_mod = appModule(b, target, optimize, .{
        .root = "src/launcher/runtime/boot.zig",
        .libc = true,
        .imports = &.{
            .{ .name = "device", .module = device_mod },
            .{ .name = "toml", .module = platform_mod },
            .{ .name = "settings", .module = settings_mod },
            .{ .name = "theme", .module = theme_mod },
            .{ .name = "systems", .module = argon_named_mod },
            .{ .name = "browse", .module = browse_mod },
            .{ .name = "game_launch", .module = game_launch_mod },
            .{ .name = "autosave", .module = autosave_mod },
            .{ .name = "screenshot", .module = screenshot_mod },
            .{ .name = "runner", .module = runner_mod },
            .{ .name = "console_settings", .module = console_settings_mod },
            .{ .name = "osd", .module = osd_mod },
            .{ .name = "input_dispatch", .module = dispatch_mod },
            .{ .name = "screen", .module = screen_mod },
            .{ .name = "input_map", .module = input_map_mod },
            .{ .name = "view_mode", .module = view_mode_mod },
            .{ .name = "z2d", .module = z2d_mod },
            .{ .name = "atlas", .module = atlas_mod },
            .{ .name = "render_frame", .module = render_frame_mod },
            .{ .name = "log", .module = log_mod },
        },
    });
    exe.root_module.addImport("boot", boot_mod);

    const pending_launch_mod = appModule(b, target, optimize, .{
        .root = "src/launcher/runtime/pending_launch.zig",
        .imports = &.{
            .{ .name = "systems", .module = argon_named_mod },
            .{ .name = "autosave", .module = autosave_mod },
            .{ .name = "browse", .module = browse_mod },
            .{ .name = "device", .module = device_mod },
            .{ .name = "game_launch", .module = game_launch_mod },
            .{ .name = "input_dispatch", .module = dispatch_mod },
            .{ .name = "screen", .module = screen_mod },
            .{ .name = "z2d", .module = z2d_mod },
            .{ .name = "toml", .module = platform_mod },
            .{ .name = "theme", .module = theme_mod },
            .{ .name = "osd", .module = osd_mod },
            .{ .name = "tmpfs", .module = tmpfs_mod },
            .{ .name = "log", .module = log_mod },
            .{ .name = "recents", .module = recents_mod },
        },
    });
    exe.root_module.addImport("pending_launch", pending_launch_mod);

    const launch_runtime_mod = appModule(b, target, optimize, .{
        .root = "src/launcher/runtime/launch_runtime.zig",
        .libc = true,
        .imports = &.{
            .{ .name = "systems", .module = argon_named_mod },
            .{ .name = "autosave", .module = autosave_mod },
            .{ .name = "boot", .module = boot_mod },
            .{ .name = "browse", .module = browse_mod },
            .{ .name = "game_launch", .module = game_launch_mod },
            .{ .name = "input_dispatch", .module = dispatch_mod },
            .{ .name = "launcher_transition", .module = launcher_transition_mod },
            .{ .name = "pending_launch", .module = pending_launch_mod },
            .{ .name = "runner", .module = runner_mod },
            .{ .name = "screen", .module = screen_mod },
            .{ .name = "z2d", .module = z2d_mod },
        },
    });
    exe.root_module.addImport("launch_runtime", launch_runtime_mod);

    const scheduler_mod = appModule(b, target, optimize, .{
        .root = "src/launcher/runtime/scheduler.zig",
        .imports = &.{
            .{ .name = "device", .module = device_mod },
            .{ .name = "z2d", .module = z2d_mod },
            .{ .name = "input", .module = input_mod },
            .{ .name = "screen", .module = screen_mod },
            .{ .name = "browse", .module = browse_mod },
            .{ .name = "systems", .module = argon_named_mod },
            .{ .name = "input_dispatch", .module = dispatch_mod },
            .{ .name = "dar", .module = dar_mod },
            .{ .name = "fast_scroll", .module = fast_scroll_mod },
        },
    });
    exe.root_module.addImport("scheduler", scheduler_mod);

    const art_schedule_mod = appModule(b, target, optimize, .{
        .root = "src/launcher/runtime/art_schedule.zig",
        .libc = true,
        .imports = &.{
            .{ .name = "art", .module = art_mod },
            .{ .name = "art_worker", .module = art_worker_mod },
            .{ .name = "systems", .module = argon_named_mod },
            .{ .name = "browse", .module = browse_mod },
            .{ .name = "fast_scroll", .module = fast_scroll_mod },
            .{ .name = "input_dispatch", .module = dispatch_mod },
            .{ .name = "scheduler", .module = scheduler_mod },
            .{ .name = "screen", .module = screen_mod },
        },
    });
    exe.root_module.addImport("art_schedule", art_schedule_mod);

    const input_runtime_mod = appModule(b, target, optimize, .{
        .root = "src/launcher/runtime/input_runtime.zig",
        .libc = true,
        .imports = &.{
            .{ .name = "device", .module = device_mod },
            .{ .name = "z2d", .module = z2d_mod },
            .{ .name = "dev_screenshot", .module = dev_screenshot_mod },
            .{ .name = "dev_recording", .module = dev_recording_mod },
            .{ .name = "input", .module = input_mod },
            .{ .name = "screen", .module = screen_mod },
            .{ .name = "browse", .module = browse_mod },
            .{ .name = "systems", .module = argon_named_mod },
            .{ .name = "input_dispatch", .module = dispatch_mod },
            .{ .name = "dar", .module = dar_mod },
            .{ .name = "fast_scroll", .module = fast_scroll_mod },
            .{ .name = "art_worker", .module = art_worker_mod },
            .{ .name = "launch_runtime", .module = launch_runtime_mod },
            .{ .name = "scheduler", .module = scheduler_mod },
            .{ .name = "vol_brt", .module = vol_brt_mod },
            .{ .name = "osd", .module = osd_mod },
            .{ .name = "atlas", .module = atlas_mod },
            .{ .name = "device_notify", .module = device_notify_mod },
        },
    });
    exe.root_module.addImport("input_runtime", input_runtime_mod);

    const daemon_mod = appModule(b, target, optimize, .{ .root = "src/launcher/power/daemon.zig" });
    daemon_mod.addImport("device", device_mod);
    daemon_mod.addImport("input", input_mod);
    daemon_mod.addImport("vol_brt", vol_brt_mod);
    daemon_mod.addImport("power", power_mod);
    daemon_mod.addImport("lifecycle", appModule(b, target, optimize, .{ .root = "src/launcher/power/lifecycle.zig" }));

    daemon_mod.addImport("log", log_mod);
    exe.root_module.addImport("daemon", daemon_mod);

    const charging_screen_mod = appModule(b, target, optimize, .{
        .root = "src/launcher/power/charging_screen.zig",
        .inherit = true,
        .imports = &.{
            .{ .name = "ui_layout", .module = device_chrome_layout_mod },
            .{ .name = "device", .module = device_mod },
            .{ .name = "z2d", .module = z2d_mod },
            .{ .name = "ui", .module = ui_mod },
            .{ .name = "atlas", .module = atlas_mod },
            .{ .name = "widgets", .module = widgets_mod },
            .{ .name = "input", .module = input_mod },
            .{ .name = "tmpfs", .module = tmpfs_mod },
            .{ .name = "daemon", .module = daemon_mod },
            .{ .name = "fb", .module = fb_mod },
            .{ .name = "idle", .module = idle_mod },
        },
    });
    exe.root_module.addImport("charging_screen", charging_screen_mod);
    charging_screen_mod.addImport("clock", clock_mod);

    const footer_mod = appModule(b, target, optimize, .{
        .root = "src/ui/footer.zig",
        .inherit = true,
        .imports = &.{
            .{ .name = "ui_layout", .module = device_chrome_layout_mod },
            .{ .name = "z2d", .module = z2d_mod },
            .{ .name = "device", .module = device_mod },
            .{ .name = "theme", .module = theme_mod },
            .{ .name = "atlas", .module = atlas_mod },
            .{ .name = "widgets", .module = widgets_mod },
            .{ .name = "ui", .module = ui_mod },
            .{ .name = "input_map", .module = input_map_mod },
        },
    });
    exe.root_module.addImport("footer", footer_mod);
    runner_mod.addImport("footer", footer_mod);
    runner_mod.addImport("theme", theme_mod);

    const blur_mod = appModule(b, target, optimize, .{
        .root = "src/ui/blur.zig",
        .inherit = true,
        .imports = &.{
            .{ .name = "z2d", .module = z2d_mod },
        },
    });
    exe.root_module.addImport("blur", blur_mod);
    runner_mod.addImport("blur", blur_mod);

    const list_rows_mod = appModule(b, target, optimize, .{
        .root = "src/launcher/rendering/list_rows.zig",
        .imports = &.{
            .{ .name = "z2d", .module = z2d_mod },
            .{ .name = "render_frame", .module = render_frame_mod },
            .{ .name = "widgets", .module = widgets_mod },
            .{ .name = "atlas", .module = atlas_mod },
            .{ .name = "ui", .module = ui_mod },
            .{ .name = "input_dispatch", .module = dispatch_mod },
        },
    });

    const render_mod = appModule(b, target, optimize, .{
        .root = "src/launcher/render_dispatch.zig",
        .imports = &.{
            .{ .name = "device", .module = device_mod },
            .{ .name = "z2d", .module = z2d_mod },
            .{ .name = "ui", .module = ui_mod },
            .{ .name = "atlas", .module = atlas_mod },
            .{ .name = "widgets", .module = widgets_mod },
            .{ .name = "screen", .module = screen_mod },
            .{ .name = "coverflow", .module = coverflow_mod },
            .{ .name = "art_frame_plan", .module = art_frame_plan_mod },
            .{ .name = "marquee", .module = marquee_mod },
            .{ .name = "footer", .module = footer_mod },
            .{ .name = "input_dispatch", .module = dispatch_mod },
            .{ .name = "browse", .module = browse_mod },

            .{ .name = "art", .module = art_mod },

            .{ .name = "render_frame", .module = render_frame_mod },
            .{ .name = "list_rows", .module = list_rows_mod },
            .{ .name = "launcher_transition", .module = launcher_transition_mod },
        },
    });
    exe.root_module.addImport("render_dispatch", render_mod);

    const chrome_mod = appModule(b, target, optimize, .{
        .root = "src/launcher/rendering/chrome.zig",
        .imports = &.{
            .{ .name = "ui_layout", .module = device_chrome_layout_mod },
            .{ .name = "z2d", .module = z2d_mod },
            .{ .name = "ui", .module = ui_mod },
            .{ .name = "device", .module = device_mod },
            .{ .name = "atlas", .module = atlas_mod },
            .{ .name = "blur", .module = blur_mod },
            .{ .name = "footer", .module = footer_mod },
            .{ .name = "input_map", .module = input_map_mod },
            .{ .name = "osd", .module = osd_mod },
            .{ .name = "tmpfs", .module = tmpfs_mod },
            .{ .name = "theme", .module = theme_mod },
            .{ .name = "screen", .module = screen_mod },
            .{ .name = "input_dispatch", .module = dispatch_mod },
            .{ .name = "render_dispatch", .module = render_mod },
        },
    });
    exe.root_module.addImport("chrome", chrome_mod);

    const frame_loop_mod = appModule(b, target, optimize, .{
        .root = "src/launcher/runtime/frame_loop.zig",
        .libc = true,
        .imports = &.{
            .{ .name = "easing", .module = easing_mod },
            .{ .name = "device", .module = device_mod },
            .{ .name = "dev_recording", .module = dev_recording_mod },
            .{ .name = "dev_screenshot", .module = dev_screenshot_mod },
            .{ .name = "fb", .module = fb_mod },
            .{ .name = "z2d", .module = z2d_mod },
            .{ .name = "atlas", .module = atlas_mod },
            .{ .name = "input", .module = input_mod },
            .{ .name = "input_dispatch", .module = dispatch_mod },
            .{ .name = "screen", .module = screen_mod },
            .{ .name = "render_dispatch", .module = render_mod },
            .{ .name = "render_frame", .module = render_frame_mod },
            .{ .name = "chrome", .module = chrome_mod },
            .{ .name = "footer", .module = footer_mod },
            .{ .name = "osd", .module = osd_mod },
            .{ .name = "idle", .module = idle_mod },
            .{ .name = "runner", .module = runner_mod },
            .{ .name = "control_ops_contract", .module = control_ops_contract_mod },
            .{ .name = "scheduler", .module = scheduler_mod },
            .{ .name = "input_runtime", .module = input_runtime_mod },
            .{ .name = "launch_runtime", .module = launch_runtime_mod },
            .{ .name = "art_schedule", .module = art_schedule_mod },
            .{ .name = "art_frame_plan", .module = art_frame_plan_mod },
            .{ .name = "cover_pool", .module = cover_pool_mod },
            .{ .name = "art_worker", .module = art_worker_mod },
            .{ .name = "boot", .module = boot_mod },
            .{ .name = "daemon", .module = daemon_mod },
            .{ .name = "background_cache", .module = background_cache_mod },
            .{ .name = "tmpfs", .module = tmpfs_mod },
            .{ .name = "vol_brt", .module = vol_brt_mod },
            .{ .name = "log", .module = log_mod },
        },
    });
    exe.root_module.addImport("frame_loop", frame_loop_mod);
    exe.root_module.addImport("cover_pool", cover_pool_mod);

    exe.root_module.addIncludePath(b.path("vendor/libretro-common/include"));

    return .{ .launcher = exe, .updater = updater_exe, .scale_neon_harness = scale_neon_harness };
}

/// Describes one application module and its direct imports.
const ModuleSpec = struct {
    /// Module root path relative to the repository.
    root: []const u8,
    /// Names the imports available when the module is created.
    imports: []const std.Build.Module.Import = &.{},
    /// Links libc into the module.
    libc: bool = false,
    /// Takes target and optimisation from the importing module.
    inherit: bool = false,
};

/// Creates a module with the shared target and optimisation unless the spec inherits them.
fn appModule(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode, spec: ModuleSpec) *std.Build.Module {
    return b.createModule(.{
        .root_source_file = b.path(spec.root),
        .target = if (spec.inherit) null else target,
        .optimize = if (spec.inherit) null else optimize,
        .link_libc = if (spec.libc) true else null,
        .imports = spec.imports,
    });
}
