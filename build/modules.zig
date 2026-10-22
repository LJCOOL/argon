//! Constructs application module graphs and shared build configuration.

const std = @import("std");
const device_profiles = @import("device_profiles.zig");

/// Selects the supported device configuration.
pub const Device = enum { flip };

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
    return b.createModule(.{
        .root_source_file = b.path("src/config/toml.zig"),
        .target = target,
        .optimize = optimize,
    });
}

/// Creates independent UI geometry with explicit compiler settings.
pub fn createLayout(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode) *std.Build.Module {
    return b.createModule(.{
        .root_source_file = b.path("src/ui/ui_layout.zig"),
        .target = target,
        .optimize = optimize,
    });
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
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/launcher/main.zig"),
            .target = target,
            .optimize = optimize,
            .link_libc = true,
        }),
    });

    exe.root_module.addImport("build_options", build_options.createModule());

    const platform_mod = b.createModule(.{ .root_source_file = b.path("src/config/toml.zig") });
    exe.root_module.addImport("toml", platform_mod);

    const flip_gfx_backend_mod = b.createModule(.{
        .root_source_file = b.path("src/platform/flip_gfx_backend.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });

    const font_mod = b.createModule(.{ .root_source_file = b.path("src/ui/font.zig") });
    exe.root_module.addImport("font", font_mod);

    const argon_named_mod = b.createModule(.{
        .root_source_file = b.path("src/launcher/library/systems.zig"),
        .imports = &.{
            .{ .name = "toml", .module = platform_mod },
        },
    });
    exe.root_module.addImport("systems", argon_named_mod);

    const display_mod = b.createModule(.{
        .root_source_file = b.path("src/launcher/library/display.zig"),
    });

    const art_mod = b.createModule(.{
        .root_source_file = b.path("src/launcher/artwork/art.zig"),
        .link_libc = true,
    });
    art_mod.addIncludePath(b.path("src/launcher/artwork"));
    exe.root_module.addImport("art", art_mod);

    const art_frame_plan_mod = b.createModule(.{
        .root_source_file = b.path("src/launcher/rendering/art_frame_plan.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "art", .module = art_mod }},
    });

    exe.root_module.addCSourceFile(.{
        .file = b.path("src/launcher/artwork/stb_image_impl.c"),
        .flags = &[_][]const u8{"-std=c99"},
    });
    exe.root_module.addIncludePath(b.path("src/launcher/artwork"));

    const device_mod = b.createModule(.{
        .root_source_file = b.path("src/devices/device.zig"),
        .target = target,
        .optimize = optimize,
    });
    device_mod.addImport("build_options", build_options.createModule());
    device_mod.addImport("release_paths", b.createModule(.{ .root_source_file = b.path("src/shared/release_paths.zig"), .target = target, .optimize = optimize, .link_libc = true }));
    flip_gfx_backend_mod.addImport("device", device_mod);
    art_mod.addImport("device", device_mod);
    device_mod.addImport("flip_gfx_backend", flip_gfx_backend_mod);
    argon_named_mod.addImport("device", device_mod);

    const flip_backend_mod = b.createModule(.{
        .root_source_file = b.path("src/devices/flip_backend.zig"),
        .target = target,
        .optimize = optimize,
    });

    const theme_mod = b.createModule(.{
        .root_source_file = b.path("src/ui/theme.zig"),
        .imports = &.{
            .{ .name = "toml", .module = platform_mod },
            .{ .name = "device", .module = device_mod },
        },
    });
    exe.root_module.addImport("theme", theme_mod);

    exe.root_module.addImport("z2d", z2d_mod);

    const background_cache_mod = b.createModule(.{
        .root_source_file = b.path("src/launcher/rendering/background_cache.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "art", .module = art_mod },
            .{ .name = "z2d", .module = z2d_mod },
        },
    });
    exe.root_module.addImport("background_cache", background_cache_mod);

    const dev_screenshot_mod = b.createModule(.{
        .root_source_file = b.path("src/shared/dev_screenshot.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "device", .module = device_mod },
            .{ .name = "z2d", .module = z2d_mod },
        },
    });
    exe.root_module.addImport("dev_screenshot", dev_screenshot_mod);

    const ui_mod = b.createModule(.{
        .root_source_file = b.path("src/ui/ui.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "z2d", .module = z2d_mod }},
    });
    exe.root_module.addImport("ui", ui_mod);

    const atlas_mod = b.createModule(.{
        .root_source_file = b.path("src/ui/atlas.zig"),
        .imports = &.{
            .{ .name = "z2d", .module = z2d_mod },
            .{ .name = "device", .module = device_mod },
        },
    });
    exe.root_module.addImport("atlas", atlas_mod);

    const widgets_mod = b.createModule(.{
        .root_source_file = b.path("src/ui/widgets.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "z2d", .module = z2d_mod },
            .{ .name = "atlas", .module = atlas_mod },
            .{ .name = "ui", .module = ui_mod },
        },
    });
    exe.root_module.addImport("widgets", widgets_mod);

    const display_effect_mod = b.createModule(.{
        .root_source_file = b.path("src/ui/display_effect.zig"),
        .target = target,
        .optimize = optimize,
    });

    const osd_mod = b.createModule(.{
        .root_source_file = b.path("src/ui/osd.zig"),
        .target = target,
        .optimize = optimize,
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

    const idle_mod = b.createModule(.{
        .root_source_file = b.path("src/shared/idle.zig"),
        .target = target,
        .optimize = optimize,
    });
    exe.root_module.addImport("idle", idle_mod);

    const vol_brt_mod = b.createModule(.{
        .root_source_file = b.path("src/shared/vol_brt.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "device", .module = device_mod },

            .{ .name = "backend", .module = flip_backend_mod },
        },
    });
    exe.root_module.addImport("vol_brt", vol_brt_mod);

    const settings_mod = b.createModule(.{
        .root_source_file = b.path("src/config/settings.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "device", .module = device_mod },
            .{ .name = "toml", .module = platform_mod },
        },
    });
    exe.root_module.addImport("settings", settings_mod);

    const archive_file_mod = b.createModule(.{
        .root_source_file = b.path("src/shared/archive_file.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    const browse_mod = b.createModule(.{
        .root_source_file = b.path("src/launcher/library/browse.zig"),
        .imports = &.{
            .{ .name = "systems", .module = argon_named_mod },
            .{ .name = "display", .module = display_mod },
            .{ .name = "archive_file", .module = archive_file_mod },
        },
    });
    exe.root_module.addImport("browse", browse_mod);

    const recents_mod = b.createModule(.{
        .root_source_file = b.path("src/launcher/library/recents.zig"),
        .imports = &.{
            .{ .name = "systems", .module = argon_named_mod },
            .{ .name = "browse", .module = browse_mod },
            .{ .name = "display", .module = display_mod },
        },
    });
    exe.root_module.addImport("recents", recents_mod);

    const screen_mod = b.createModule(.{
        .root_source_file = b.path("src/launcher/screen.zig"),
        .imports = &.{
            .{ .name = "browse", .module = browse_mod },
            .{ .name = "toml", .module = platform_mod },
        },
    });
    exe.root_module.addImport("screen", screen_mod);

    const shared_tmpfs_mod = b.createModule(.{
        .root_source_file = b.path("src/shared/tmpfs.zig"),
        .imports = &.{
            .{ .name = "device", .module = device_mod },
        },
    });

    const tmpfs_mod = b.createModule(.{
        .root_source_file = b.path("src/launcher/tmpfs.zig"),
        .imports = &.{
            .{ .name = "shared_tmpfs", .module = shared_tmpfs_mod },
        },
    });
    exe.root_module.addImport("tmpfs", tmpfs_mod);

    const input_mod = b.createModule(.{
        .root_source_file = b.path("src/input/input.zig"),
        .imports = &.{.{ .name = "device", .module = device_mod }},
    });
    exe.root_module.addImport("input", input_mod);

    const device_notify_mod = b.createModule(.{
        .root_source_file = b.path("src/shared/device_notify.zig"),
        .target = target,
        .optimize = optimize,
    });
    exe.root_module.addImport("device_notify", device_notify_mod);

    const view_mode_mod = b.createModule(.{
        .root_source_file = b.path("src/launcher/library/view_mode.zig"),
        .target = target,
        .optimize = optimize,
    });

    const input_map_mod = b.createModule(.{
        .root_source_file = b.path("src/input/input_map.zig"),
        .imports = &.{
            .{ .name = "device", .module = device_mod },
            .{ .name = "input", .module = input_mod },
            .{ .name = "toml", .module = platform_mod },
        },
    });
    exe.root_module.addImport("input_map", input_map_mod);
    osd_mod.addImport("input_map", input_map_mod);

    const launcher_transition_mod = b.createModule(.{
        .root_source_file = b.path("src/launcher/runtime/transition.zig"),
        .target = target,
        .optimize = optimize,
    });
    exe.root_module.addImport("launcher_transition", launcher_transition_mod);

    const marquee_mod = b.createModule(.{
        .root_source_file = b.path("src/launcher/rendering/marquee.zig"),
    });
    exe.root_module.addImport("marquee", marquee_mod);

    const dar_mod = b.createModule(.{
        .root_source_file = b.path("src/launcher/runtime/dar.zig"),
    });
    exe.root_module.addImport("dar", dar_mod);

    const fast_scroll_mod = b.createModule(.{
        .root_source_file = b.path("src/launcher/runtime/fast_scroll.zig"),
    });
    exe.root_module.addImport("fast_scroll", fast_scroll_mod);

    const coverflow_mod = b.createModule(.{
        .root_source_file = b.path("src/launcher/rendering/coverflow.zig"),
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

    const updater_device_mod = b.createModule(.{
        .root_source_file = b.path("src/devices/device.zig"),
        .target = target,
        .optimize = optimize,
    });
    updater_device_mod.addImport("build_options", build_options.createModule());
    updater_device_mod.addImport("release_paths", b.createModule(.{ .root_source_file = b.path("src/shared/release_paths.zig"), .target = target, .optimize = optimize, .link_libc = true }));

    const updater_paths_mod = b.createModule(.{
        .root_source_file = b.path("src/updater/paths.zig"),
        .target = target,
        .optimize = optimize,
    });

    const updater_transaction_mod = b.createModule(.{
        .root_source_file = b.path("src/updater/profile_transaction.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "paths.zig", .module = updater_paths_mod }},
    });
    addUpdaterFsCompat(b, updater_transaction_mod);

    const updater_shared_ui_mod = b.createModule(.{
        .root_source_file = b.path("src/ui/ui.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "z2d", .module = z2d_mod }},
    });

    const updater_atlas_mod = b.createModule(.{
        .root_source_file = b.path("src/ui/atlas.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{ .{ .name = "z2d", .module = z2d_mod }, .{ .name = "device", .module = updater_device_mod } },
    });

    const updater_fb_mod = b.createModule(.{
        .root_source_file = b.path("src/platform/fb.zig"),
        .target = target,
        .optimize = optimize,
    });

    const updater_ui_mod = b.createModule(.{
        .root_source_file = b.path("src/updater/ui.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "device", .module = updater_device_mod },
            .{ .name = "transaction", .module = updater_transaction_mod },
            .{ .name = "ui", .module = updater_shared_ui_mod },
            .{ .name = "atlas", .module = updater_atlas_mod },
            .{ .name = "z2d", .module = z2d_mod },
            .{ .name = "fb", .module = updater_fb_mod },
            .{ .name = "ui_layout", .module = createLayout(b, target, optimize) },
            .{ .name = "settings", .module = b.createModule(.{ .root_source_file = b.path("src/config/settings.zig"), .target = target, .optimize = optimize, .imports = &.{ .{ .name = "device", .module = updater_device_mod }, .{ .name = "toml", .module = platform_mod } } }) },
        },
    });

    updater_exe.root_module.addImport("device", updater_device_mod);
    updater_exe.root_module.addImport("paths.zig", updater_paths_mod);
    updater_exe.root_module.addImport("transaction", updater_transaction_mod);
    updater_exe.root_module.addImport("updater_ui", updater_ui_mod);

    const fb_mod = b.createModule(.{
        .root_source_file = b.path("src/platform/fb.zig"),
        .target = target,
        .optimize = optimize,
    });
    exe.root_module.addImport("fb", fb_mod);

    const power_mod = b.createModule(.{
        .root_source_file = b.path("src/launcher/power/power.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "device", .module = device_mod },
            .{ .name = "fb", .module = fb_mod },
            .{ .name = "vol_brt", .module = vol_brt_mod },
            .{ .name = "backend", .module = test_backend_mod },
        },
    });

    const flip_gfx_presenter_mod = b.createModule(.{
        .root_source_file = b.path("src/launcher/rendering/flip_gfx_presenter.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .imports = &.{
            .{ .name = "device", .module = device_mod },
            .{ .name = "fb", .module = fb_mod },
            .{ .name = "flip_gfx_backend", .module = flip_gfx_backend_mod },
            .{ .name = "art_frame_plan", .module = art_frame_plan_mod },
            .{ .name = "z2d", .module = z2d_mod },
        },
    });
    device_mod.addImport("flip_gfx_presenter", flip_gfx_presenter_mod);

    const core_frame_mod = b.createModule(.{
        .root_source_file = b.path("src/shared/core_frame.zig"),
        .target = target,
        .optimize = optimize,
    });

    const runner_mod = b.createModule(.{
        .root_source_file = b.path("src/runner/runner.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    runner_mod.addImport("device", device_mod);
    runner_mod.addImport("input", input_mod);
    runner_mod.addImport("dev_screenshot", dev_screenshot_mod);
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
    runner_mod.addImport("tmpfs", shared_tmpfs_mod);
    runner_mod.addImport("device_notify", device_notify_mod);
    runner_mod.addImport("settings", settings_mod);
    runner_mod.addImport("input_map", input_map_mod);
    runner_mod.addImport("core_frame", core_frame_mod);
    runner_mod.addImport("archive_file", archive_file_mod);

    runner_mod.addImport("backend", flip_backend_mod);
    const flip_gfx_mod = b.createModule(.{
        .root_source_file = b.path("src/runner/flip_gfx.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .imports = &.{
            .{ .name = "flip_gfx_queue", .module = b.createModule(.{ .root_source_file = b.path("src/runner/flip_gfx_queue.zig"), .target = target, .optimize = optimize }) },
            .{ .name = "source_lease", .module = b.createModule(.{ .root_source_file = b.path("src/runner/source_lease.zig"), .target = target, .optimize = optimize }) },
            .{ .name = "display_effect", .module = display_effect_mod },
            .{ .name = "flip_gfx_backend", .module = flip_gfx_backend_mod },
            .{ .name = "device", .module = device_mod },
            .{ .name = "fb", .module = fb_mod },
        },
    });
    device_mod.addImport("flip_gfx", flip_gfx_mod);
    const audio_periods_mod = b.createModule(.{
        .root_source_file = b.path("src/runner/audio_periods.zig"),
        .target = target,
        .optimize = optimize,
    });
    const flip_ao_mod = b.createModule(.{
        .root_source_file = b.path("src/runner/flip_ao.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    flip_ao_mod.addImport("audio_periods", audio_periods_mod);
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
        .file = b.path("src/runner/scale_neon.c"),
        .flags = scale_flags,
    });
    runner_mod.addIncludePath(b.path("src/runner"));

    const scale_neon_harness = b.addExecutable(.{
        .name = "scale_neon_harness",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/runner/scale_neon_harness.zig"),
            .target = target,
            .optimize = optimize,
            .link_libc = true,
        }),
    });
    scale_neon_harness.root_module.addCSourceFile(.{
        .file = b.path("src/runner/scale_neon.c"),
        .flags = scale_flags,
    });
    scale_neon_harness.root_module.addIncludePath(b.path("src/runner"));
    runner_mod.addIncludePath(b.path("src/launcher/artwork"));

    exe.root_module.addImport("runner", runner_mod);

    exe.root_module.addImport("device", device_mod);

    const log_mod = b.createModule(.{
        .root_source_file = b.path("src/launcher/log.zig"),
        .target = target,
        .optimize = optimize,
    });
    log_mod.addImport("device", device_mod);
    flip_gfx_presenter_mod.addImport("log", log_mod);
    exe.root_module.addImport("log", log_mod);
    browse_mod.addImport("log", log_mod);

    vol_brt_mod.addImport("log", log_mod);

    art_mod.addImport("log", log_mod);

    runner_mod.addImport("log", log_mod);
    power_mod.addImport("log", log_mod);
    power_mod.addImport("settings", settings_mod);

    const art_worker_mod = b.createModule(.{
        .root_source_file = b.path("src/launcher/artwork/art_worker.zig"),
        .link_libc = true,
        .imports = &.{
            .{ .name = "art", .module = art_mod },
            .{ .name = "device", .module = device_mod },
            .{ .name = "log", .module = log_mod },
        },
    });
    art_worker_mod.addIncludePath(b.path("src/launcher/artwork"));
    exe.root_module.addImport("art_worker", art_worker_mod);

    const device_chrome_layout_mod = createLayout(b, target, optimize);
    osd_mod.addImport("ui_layout", device_chrome_layout_mod);
    runner_mod.addImport("ui_layout", device_chrome_layout_mod);
    exe.root_module.addImport("ui_layout", device_chrome_layout_mod);
    const render_frame_mod = b.createModule(.{
        .root_source_file = b.path("src/launcher/rendering/render_frame.zig"),
        .target = target,
        .optimize = optimize,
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

    const screenshot_mod = b.createModule(.{
        .root_source_file = b.path("src/launcher/artwork/screenshot.zig"),
        .imports = &.{
            .{ .name = "device", .module = device_mod },
            .{ .name = "z2d", .module = z2d_mod },
            .{ .name = "log", .module = log_mod },
            .{ .name = "core_frame", .module = core_frame_mod },
        },
    });
    exe.root_module.addImport("screenshot", screenshot_mod);

    const autosave_mod = b.createModule(.{
        .root_source_file = b.path("src/launcher/library/autosave.zig"),
        .imports = &.{
            .{ .name = "systems", .module = argon_named_mod },
            .{ .name = "device", .module = device_mod },
            .{ .name = "screenshot", .module = screenshot_mod },
        },
    });
    exe.root_module.addImport("autosave", autosave_mod);
    autosave_mod.addImport("log", log_mod);

    const console_settings_mod = b.createModule(.{
        .root_source_file = b.path("src/launcher/library/console_settings.zig"),
        .imports = &.{
            .{ .name = "device", .module = device_mod },
            .{ .name = "toml", .module = platform_mod },
            .{ .name = "osd", .module = osd_mod },
            .{ .name = "settings", .module = settings_mod },
            .{ .name = "display_effect", .module = display_effect_mod },
        },
    });
    exe.root_module.addImport("console_settings", console_settings_mod);

    const game_launch_mod = b.createModule(.{
        .root_source_file = b.path("src/launcher/runtime/game_launch.zig"),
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
            .{ .name = "osd", .module = osd_mod },
            .{ .name = "log", .module = log_mod },
            .{ .name = "recents", .module = recents_mod },
            .{ .name = "art_worker", .module = art_worker_mod },
            .{ .name = "input_map", .module = input_map_mod },
        },
    });
    exe.root_module.addImport("game_launch", game_launch_mod);

    const dispatch_mod = b.createModule(.{
        .root_source_file = b.path("src/launcher/input_dispatch.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "device", .module = device_mod },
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

    const boot_mod = b.createModule(.{
        .root_source_file = b.path("src/launcher/runtime/boot.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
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

    const pending_launch_mod = b.createModule(.{
        .root_source_file = b.path("src/launcher/runtime/pending_launch.zig"),
        .target = target,
        .optimize = optimize,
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

    const launch_runtime_mod = b.createModule(.{
        .root_source_file = b.path("src/launcher/runtime/launch_runtime.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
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

    const scheduler_mod = b.createModule(.{
        .root_source_file = b.path("src/launcher/runtime/scheduler.zig"),
        .target = target,
        .optimize = optimize,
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

    const art_schedule_mod = b.createModule(.{
        .root_source_file = b.path("src/launcher/runtime/art_schedule.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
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

    const input_runtime_mod = b.createModule(.{
        .root_source_file = b.path("src/launcher/runtime/input_runtime.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .imports = &.{
            .{ .name = "device", .module = device_mod },
            .{ .name = "z2d", .module = z2d_mod },
            .{ .name = "dev_screenshot", .module = dev_screenshot_mod },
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

    const daemon_mod = b.createModule(.{
        .root_source_file = b.path("src/launcher/power/daemon.zig"),
        .target = target,
        .optimize = optimize,
    });
    daemon_mod.addImport("device", device_mod);
    daemon_mod.addImport("input", input_mod);
    daemon_mod.addImport("vol_brt", vol_brt_mod);
    daemon_mod.addImport("power", power_mod);
    daemon_mod.addImport("lifecycle", b.createModule(.{
        .root_source_file = b.path("src/launcher/power/lifecycle.zig"),
        .target = target,
        .optimize = optimize,
    }));

    daemon_mod.addImport("log", log_mod);
    exe.root_module.addImport("daemon", daemon_mod);

    const charging_screen_mod = b.createModule(.{
        .root_source_file = b.path("src/launcher/power/charging_screen.zig"),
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

    const footer_mod = b.createModule(.{
        .root_source_file = b.path("src/ui/footer.zig"),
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

    const blur_mod = b.createModule(.{
        .root_source_file = b.path("src/ui/blur.zig"),
        .imports = &.{
            .{ .name = "z2d", .module = z2d_mod },
        },
    });
    exe.root_module.addImport("blur", blur_mod);
    runner_mod.addImport("blur", blur_mod);

    const render_mod = b.createModule(.{
        .root_source_file = b.path("src/launcher/render_dispatch.zig"),
        .target = target,
        .optimize = optimize,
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
            .{ .name = "launcher_transition", .module = launcher_transition_mod },
        },
    });
    exe.root_module.addImport("render_dispatch", render_mod);

    const chrome_mod = b.createModule(.{
        .root_source_file = b.path("src/launcher/rendering/chrome.zig"),
        .target = target,
        .optimize = optimize,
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

    const frame_loop_mod = b.createModule(.{
        .root_source_file = b.path("src/launcher/runtime/frame_loop.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .imports = &.{
            .{ .name = "device", .module = device_mod },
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
            .{ .name = "scheduler", .module = scheduler_mod },
            .{ .name = "input_runtime", .module = input_runtime_mod },
            .{ .name = "launch_runtime", .module = launch_runtime_mod },
            .{ .name = "art_schedule", .module = art_schedule_mod },
            .{ .name = "art_frame_plan", .module = art_frame_plan_mod },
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

    exe.root_module.addIncludePath(b.path("vendor/libretro-common/include"));

    return .{ .launcher = exe, .updater = updater_exe, .scale_neon_harness = scale_neon_harness };
}
