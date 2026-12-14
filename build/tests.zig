//! Registers host regression tests and simulated dependencies.

const std = @import("std");
const modules = @import("modules.zig");
const test_module = @import("test_module.zig");
const device_profiles = @import("device_profiles.zig");

/// Returns host artifacts needed by aggregate and package checks.
pub const HostTests = struct {
    /// Supplies the existing aggregate test command.
    aggregate: *std.Build.Step,
    /// Supplies the host device configuration.
    device: *std.Build.Module,
    /// Supplies installation of the host update helper.
    install_updater: *std.Build.Step.InstallArtifact,
};

/// Registers host tests while preserving independent simulated module graphs.
pub fn register(b: *std.Build, config: modules.Config) HostTests {
    const optimize = config.optimize;
    const build_options = config.build_options;
    const host_z2d_mod = config.host_z2d;
    const platform_mod = b.createModule(.{ .root_source_file = b.path("src/config/toml.zig") });

    const host_clock_mod = hostModule(b, optimize, .{ .root = "src/shared/clock.zig" });
    const host_easing_mod = hostModule(b, optimize, .{ .root = "src/shared/easing.zig" });
    const host_log_mod = hostModule(b, optimize, .{ .root = "src/shared/log.zig", .libc = true });
    const test_log_mod = hostModule(b, optimize, .{ .root = "src/devices/test_log.zig" });
    const test_fs_util_mod = hostModule(b, optimize, .{
        .root = "src/shared/fs_util.zig",
        .imports = &.{.{ .name = "log", .module = test_log_mod }},
    });

    const host_ui_mod = hostModule(b, optimize, .{ .root = "src/ui/ui.zig", .imports = &.{.{ .name = "z2d", .module = host_z2d_mod }} });

    const host_presenter_types_mod = hostModule(b, optimize, .{ .root = "src/devices/presenter_types.zig", .imports = &.{.{ .name = "z2d", .module = host_z2d_mod }} });
    const test_dev_mod = hostModule(b, optimize, .{ .root = "src/devices/test_device.zig" });
    test_dev_mod.addImport("presenter_types", host_presenter_types_mod);
    test_dev_mod.addImport("release_paths", hostModule(b, optimize, .{ .root = "src/shared/release_paths.zig", .libc = true }));

    const host_core_frame_mod = hostModule(b, optimize, .{ .root = "src/shared/core_frame.zig" });

    const host_dev_screenshot_mod = hostModule(b, optimize, .{
        .root = "src/shared/dev_screenshot.zig",
        .imports = &.{
            .{ .name = "device", .module = test_dev_mod },
            .{ .name = "z2d", .module = host_z2d_mod },
        },
    });

    const host_dev_recording_mod = hostModule(b, optimize, .{
        .root = "src/shared/dev_recording.zig",
        .imports = &.{.{ .name = "device", .module = test_dev_mod }},
    });

    const host_updater_exe = b.addExecutable(.{
        .name = "argon-update-host",
        .root_module = hostModule(b, optimize, .{ .root = "src/updater/main.zig", .libc = true, .imports = &.{.{ .name = "device", .module = test_dev_mod }} }),
    });
    const install_host_updater = b.addInstallArtifact(host_updater_exe, .{});

    const test_step = b.step("test", "Run all host-side tests");
    addDeviceRegistryTest(b, test_step, optimize);
    _ = addTest(b, test_step, optimize, .{
        .root = "src/shared/release_paths_test.zig",
        .libc = true,
        .step = .{ "release-paths-tests", "Run active release path tests" },
    });

    const host_archive_file_mod = hostModule(b, optimize, .{ .root = "src/shared/archive_file.zig", .libc = true });
    _ = addTest(b, test_step, optimize, .{
        .root = "src/runner/rom/rom_zip_test.zig",
        .libc = true,
        .imports = &.{.{ .name = "archive_file", .module = host_archive_file_mod }},
        .step = .{ "rom-zip-tests", "Run cartridge ZIP loading tests" },
    });

    _ = addTest(b, test_step, optimize, .{ .root = "src/runner/video/ds_native_video.zig", .debug = true });

    _ = addTest(b, test_step, optimize, .{ .root = "src/devices/flip_cpu_clock_test.zig", .debug = true });

    _ = addTest(b, test_step, optimize, .{ .root = "src/devices/panel_order_test.zig", .debug = true, .step = .{ "run-panel_order_tests", "Run the panel orientation mapping tests" } });

    const backend_imports = [_]std.Build.Module.Import{
        .{ .name = "device", .module = test_dev_mod },
        .{ .name = "level_store", .module = hostModule(b, optimize, .{ .root = "src/devices/common/level_store.zig", .debug = true }) },
        .{ .name = "no_lights", .module = hostModule(b, optimize, .{ .root = "src/devices/common/no_lights.zig", .debug = true }) },
        .{ .name = "alsa_ctl", .module = hostModule(b, optimize, .{ .root = "src/devices/alsa/ctl.zig", .debug = true }) },
    };
    _ = addTest(b, test_step, optimize, .{ .root = "src/devices/brick_test.zig", .debug = true, .imports = &.{.{ .name = "log", .module = test_log_mod }} });

    _ = addTest(b, test_step, optimize, .{ .root = "src/devices/brick_input_test.zig", .debug = true });
    _ = addTest(b, test_step, optimize, .{ .root = "src/devices/xu_mini_m_rotate_test.zig", .debug = true, .step = .{ "run-xu_mini_m_rotate_tests", "Run XU Mini M rotated blit host tests" } });
    _ = addTest(b, test_step, optimize, .{ .root = "src/devices/xu_mini_m_test.zig", .debug = true, .imports = &.{.{ .name = "log", .module = test_log_mod }}, .step = .{ "run-xu_mini_m_tests", "Run XU Mini M device config host tests" } });
    _ = addTest(b, test_step, optimize, .{ .root = "src/devices/xu_mini_m_backend_test.zig", .debug = true, .imports = &backend_imports, .step = .{ "run-xu_mini_m_backend_tests", "Run XU Mini M backend host tests" } });
    _ = addTest(b, test_step, optimize, .{ .root = "src/devices/xu_mini_m_input_test.zig", .debug = true, .imports = &.{.{ .name = "log", .module = test_log_mod }}, .step = .{ "run-xu_mini_m_input_tests", "Run XU Mini M input host tests" } });

    _ = addTest(b, test_step, optimize, .{ .root = "src/devices/common/level_store_test.zig", .debug = true, .step = .{ "run-level_store_tests", "Run the saved volume and brightness file tests" } });
    _ = addTest(b, test_step, optimize, .{ .root = "src/devices/linux_input_test.zig", .debug = true, .step = .{ "run-linux_input_tests", "Run the shared headphone jack and stick reader tests" } });
    _ = addTest(b, test_step, optimize, .{ .root = "src/devices/brick_audio_test.zig", .debug = true });

    const host_brick_disp_mod = hostModule(b, optimize, .{ .root = "src/devices/brick/disp.zig", .debug = true });
    _ = addTest(b, test_step, optimize, .{ .root = "src/devices/brick_backend_test.zig", .debug = true, .imports = &(backend_imports ++ [_]std.Build.Module.Import{.{ .name = "brick_disp", .module = host_brick_disp_mod }}), .step = .{ "run-brick_backend_tests", "Run the Brick backend host tests" } });

    _ = addTest(b, test_step, optimize, .{ .root = "src/devices/brick_disp_test.zig", .debug = true });

    _ = addTest(b, test_step, optimize, .{ .root = "src/devices/brick_frame_slots_test.zig", .debug = true });

    _ = addTest(b, test_step, optimize, .{ .root = "src/devices/brick_layer_plan_test.zig", .debug = true });

    _ = addTest(b, test_step, optimize, .{ .root = "src/devices/brick_compose_test.zig", .debug = true });
    _ = addTest(b, test_step, optimize, .{ .root = "src/devices/brick_gles_test.zig", .debug = true, .step = .{ "run-brick_gles_tests", "Run the Brick EGL/GLES loader tests" } });
    _ = addTest(b, test_step, optimize, .{ .root = "src/devices/brick_gles_outputs_test.zig", .debug = true, .step = .{ "run-brick_gles_outputs_tests", "Run the Brick GPU output rotation tests" } });
    _ = addTest(b, test_step, optimize, .{ .root = "src/devices/brick_display_memory_test.zig", .debug = true, .imports = &.{ .{ .name = "brick_disp", .module = host_brick_disp_mod }, .{ .name = "log", .module = test_log_mod } }, .step = .{ "run-brick_display_memory_tests", "Run the Brick ION display-memory tests" } });

    _ = addTest(b, test_step, optimize, .{ .root = "src/runner/audio/audio_periods_test.zig", .debug = true });

    _ = addTest(b, test_step, optimize, .{ .root = "src/runner/audio/audio_ring_test.zig", .debug = true });

    _ = addTest(b, test_step, optimize, .{ .root = "src/runner/audio/audio_backoff_test.zig", .debug = true });

    const test_device_tests = b.addTest(.{ .root_module = test_dev_mod });
    test_step.dependOn(&b.addRunArtifact(test_device_tests).step);

    _ = addTest(b, test_step, optimize, .{
        .root = "src/shared/core_frame_test.zig",
        .from = host_core_frame_mod,
        .step = .{ "core-frame-tests", "Run native core-frame record tests" },
        .run_name = "run core_frame_tests",
    });

    _ = addTest(b, test_step, optimize, .{
        .root = "src/shared/dev_screenshot_test.zig",
        .from = host_dev_screenshot_mod,
        .step = .{ "dev-screenshot-tests", "Run development screenshot service tests" },
        .run_name = "run dev_screenshot_tests",
    });

    _ = addTest(b, test_step, optimize, .{
        .root = "src/shared/dev_recording_test.zig",
        .from = host_dev_recording_mod,
        .step = .{ "dev-recording-tests", "Run development recording take tests" },
        .run_name = "run dev_recording_tests",
    });

    _ = addTest(b, test_step, optimize, .{
        .root = "src/runner/menu/settings_snapshot_test.zig",
        .step = .{ "settings-snapshot-tests", "Run settings snapshot transition tests" },
    });

    _ = addTest(b, test_step, optimize, .{
        .root = "src/runner/frame_benchmark_test.zig",
        .step = .{ "frame-benchmark-tests", "Run frame benchmark accounting tests" },
    });

    _ = addTest(b, test_step, optimize, .{
        .root = "src/runner/audio/audio_perf_test.zig",
        .step = .{ "audio-perf-tests", "Run atomic audio performance counter tests" },
    });

    const updater_cli_tests = addTest(b, test_step, optimize, .{
        .root = "src/updater/main_test.zig",
        .imports = &.{.{ .name = "device", .module = test_dev_mod }},
        .step = .{ "updater-cli-tests", "Run native updater CLI mapping tests" },
    });

    _ = addTest(b, test_step, optimize, .{
        .root = "src/launcher/power/lifecycle_test.zig",
        .step = .{ "lifecycle-tests", "Run launcher lifecycle policy tests" },
    });

    const host_launcher_transition_mod = hostModule(b, optimize, .{
        .root = "src/launcher/runtime/transition.zig",
        .imports = &.{.{ .name = "easing", .module = host_easing_mod }},
    });

    _ = addTest(b, test_step, optimize, .{
        .root = "src/launcher/runtime/transition_test.zig",
        .from = host_launcher_transition_mod,
        .step = .{ "transition-tests", "Run launcher transition timing tests" },
    });

    const updater_tests = b.addSystemCommand(&.{ "sh", "bootstrap/updater_test.sh" });
    const updater_tests_step = b.step("updater-tests", "Run bootstrap supervisor shell tests");
    updater_tests_step.dependOn(&updater_tests.step);

    const version_tests = addTest(b, test_step, optimize, .{
        .root = "src/updater/version_tests.zig",
        .step = .{ "version-tests", "Run updater version and path contract tests" },
    });
    version_tests.compile.root_module.addImport("device", test_dev_mod);

    const zip_tests = addTest(b, test_step, optimize, .{
        .root = "src/updater/zip_test.zig",
        .step = .{ "zip-tests", "Run streaming updater ZIP tests" },
    });
    modules.addUpdaterFsCompat(b, zip_tests.compile.root_module);
    zip_tests.compile.root_module.addImport("device", test_dev_mod);

    const manifest_tests = addTest(b, test_step, optimize, .{
        .root = "src/updater/manifest_test.zig",
        .step = .{ "manifest-tests", "Run updater manifest validation tests" },
    });
    modules.addUpdaterFsCompat(b, manifest_tests.compile.root_module);
    manifest_tests.compile.root_module.addImport("device", test_dev_mod);

    const updater_fs_tests = addTest(b, test_step, optimize, .{
        .root = "src/updater/fs_compat_test.zig",
        .step = .{ "updater-fs-tests", "Run updater filesystem compatibility tests" },
    });
    modules.addUpdaterFsCompat(b, updater_fs_tests.compile.root_module);

    const host_display_effect_mod = hostModule(b, optimize, .{ .root = "src/ui/display_effect.zig" });
    _ = addTest(b, test_step, optimize, .{ .root = "src/devices/brick_lcd_mask_test.zig", .debug = true, .imports = &.{.{ .name = "display_effect", .module = host_display_effect_mod }} });

    _ = addTest(b, test_step, optimize, .{
        .root = "src/ui/display_effect_test.zig",
        .step = .{ "display-effect-tests", "Run display effect tests" },
    });

    const ui_tests = addTest(b, test_step, optimize, .{
        .root = "src/ui/ui_test.zig",
        .imports = &.{
            .{ .name = "ui", .module = host_ui_mod },
            .{ .name = "z2d", .module = host_z2d_mod },
        },
        .step = .{ "ui-tests", "Run shared UI tests" },
    });

    _ = addTest(b, test_step, optimize, .{ .root = "src/launcher/rendering/marquee_test.zig" });

    _ = addTest(b, test_step, optimize, .{
        .root = "src/launcher/runtime/dar_test.zig",
        .step = .{ "run-dar_tests", "Run the dar.zig host tests (DAR ramp state machine)" },
        .run_name = "run dar_tests",
    });

    _ = addTest(b, test_step, optimize, .{
        .root = "src/launcher/runtime/fast_scroll_test.zig",
        .step = .{ "fast-scroll-tests", "Run launcher fast-scroll host tests" },
        .run_name = "run fast_scroll_tests",
    });

    _ = addTest(b, test_step, optimize, .{
        .root = "src/config/toml_test.zig",
        .from = modules.createToml(b, b.graph.host, optimize),
    });

    _ = addTest(b, test_step, optimize, .{ .root = "src/launcher/library/display_test.zig" });

    test_dev_mod.addImport("build_options", build_options.createModule());

    const test_backend_mod = hostModule(b, optimize, .{ .root = "src/devices/test_backend.zig" });

    const test_fb_mod = hostModule(b, optimize, .{ .root = "src/devices/test_fb.zig" });

    const host_vol_brt_mod = hostModule(b, optimize, .{
        .root = "src/shared/vol_brt.zig",
        .imports = &.{
            .{ .name = "clock", .module = host_clock_mod },
            .{ .name = "device", .module = test_dev_mod },

            .{ .name = "backend", .module = test_backend_mod },
        },
    });

    const host_power_mod = hostModule(b, optimize, .{
        .root = "src/launcher/power/power.zig",
        .imports = &.{
            .{ .name = "device", .module = test_dev_mod },
            .{ .name = "fb", .module = test_fb_mod },
            .{ .name = "vol_brt", .module = host_vol_brt_mod },
        },
    });

    const theme_tests = addTest(b, test_step, optimize, .{ .root = "src/ui/theme_test.zig" });
    theme_tests.compile.root_module.addImport("toml", platform_mod);
    theme_tests.compile.root_module.addImport("device", test_dev_mod);

    const host_atlas_mod = hostModule(b, optimize, .{ .root = "src/ui/atlas.zig" });
    host_atlas_mod.addImport("device", test_dev_mod);
    host_atlas_mod.addImport("z2d", host_z2d_mod);

    const host_fb_mod = hostModule(b, optimize, .{ .root = "src/platform/fb.zig" });
    _ = addTest(b, test_step, optimize, .{ .root = "src/devices/contract_test.zig", .debug = true, .imports = &.{.{ .name = "fb", .module = host_fb_mod }}, .step = .{ "run-device_contract_tests", "Run the device contract and shared no-op tests" } });
    _ = addTest(b, test_step, optimize, .{ .root = "src/devices/display_test.zig", .debug = true, .imports = &.{.{ .name = "fb", .module = host_fb_mod }}, .step = .{ "run-display_tests", "Run the framebuffer display owner tests" } });
    _ = addTest(b, test_step, optimize, .{ .root = "src/devices/flip_display_rotator_test.zig", .debug = true, .imports = &.{.{ .name = "fb", .module = host_fb_mod }}, .step = .{ "run-flip_display_rotator_tests", "Run the Flip MI GFX display rotator tests" } });
    _ = addTest(b, test_step, optimize, .{ .root = "src/devices/xu_mini_m_drm_screen_test.zig", .debug = true, .imports = &.{.{ .name = "fb", .module = host_fb_mod }}, .step = .{ "run-xu_mini_m_drm_screen_tests", "Run the XU Mini M DRM screen tests" } });
    _ = addTest(b, test_step, optimize, .{ .root = "src/devices/xu_mini_m_rga_rotator_test.zig", .debug = true, .imports = &.{.{ .name = "fb", .module = host_fb_mod }}, .step = .{ "run-xu_mini_m_rga_rotator_tests", "Run the XU Mini M RGA rotator tests" } });
    _ = addTest(b, test_step, optimize, .{ .root = "src/devices/brick_frame_presenter_test.zig", .debug = true, .libc = true, .imports = &.{
        .{ .name = "log", .module = test_log_mod },
        .{ .name = "display_effect", .module = host_display_effect_mod },
        .{ .name = "brick_disp", .module = host_brick_disp_mod },
        .{ .name = "fb", .module = host_fb_mod },
        .{ .name = "presenter_types", .module = host_presenter_types_mod },
    } });

    _ = addTest(b, test_step, optimize, .{
        .root = "src/platform/fb_test.zig",
        .step = .{ "fb-tests", "Run framebuffer worker host tests" },
        .run_name = "run fb_tests",
    });

    const host_updater_paths_mod = hostModule(b, optimize, .{ .root = "src/updater/paths.zig" });

    const host_updater_transaction_mod = hostModule(b, optimize, .{ .root = "src/updater/profile_transaction.zig", .imports = &.{.{ .name = "paths.zig", .module = host_updater_paths_mod }} });
    modules.addUpdaterFsCompat(b, host_updater_transaction_mod);

    const host_theme_mod = hostModule(b, optimize, .{
        .root = "src/ui/theme.zig",
        .imports = &.{
            .{ .name = "toml", .module = platform_mod },
            .{ .name = "device", .module = test_dev_mod },
        },
    });

    const host_updater_layout_mod = modules.createLayout(b, b.graph.host, optimize);
    const host_updater_ui_mod = hostModule(b, optimize, .{
        .root = "src/updater/ui.zig",
        .imports = &.{
            .{ .name = "device", .module = test_dev_mod },
            .{ .name = "transaction", .module = host_updater_transaction_mod },
            .{ .name = "ui", .module = host_ui_mod },
            .{ .name = "atlas", .module = host_atlas_mod },
            .{ .name = "z2d", .module = host_z2d_mod },
            .{ .name = "fb", .module = host_fb_mod },
            .{ .name = "ui_layout", .module = host_updater_layout_mod },
            .{ .name = "settings", .module = hostModule(b, optimize, .{ .root = "src/config/settings.zig", .imports = &.{ .{ .name = "device", .module = test_dev_mod }, .{ .name = "toml", .module = platform_mod }, .{ .name = "fs_util", .module = test_fs_util_mod } } }) },
        },
    });

    _ = addTest(b, test_step, optimize, .{
        .root = "src/updater/ui_test.zig",
        .imports = &.{
            .{ .name = "updater_ui", .module = host_updater_ui_mod },
            .{ .name = "updater_transaction", .module = host_updater_transaction_mod },
            .{ .name = "atlas", .module = host_atlas_mod },
            .{ .name = "z2d", .module = host_z2d_mod },
            .{ .name = "ui_layout", .module = host_updater_layout_mod },
        },
        .step = .{ "updater-ui-tests", "Run updater progress UI tests" },
    });

    host_updater_exe.root_module.addImport("transaction", host_updater_transaction_mod);
    host_updater_exe.root_module.addImport("paths.zig", host_updater_paths_mod);
    host_updater_exe.root_module.addImport("updater_ui", host_updater_ui_mod);
    updater_cli_tests.compile.root_module.addImport("transaction", host_updater_transaction_mod);
    updater_cli_tests.compile.root_module.addImport("paths.zig", host_updater_paths_mod);
    updater_cli_tests.compile.root_module.addImport("updater_ui", host_updater_ui_mod);

    const host_blur_mod = hostModule(b, optimize, .{ .root = "src/ui/blur.zig", .imports = &.{.{ .name = "z2d", .module = host_z2d_mod }} });

    const host_widgets_mod = hostModule(b, optimize, .{
        .root = "src/ui/widgets.zig",
        .imports = &.{
            .{ .name = "z2d", .module = host_z2d_mod },
            .{ .name = "atlas", .module = host_atlas_mod },
            .{ .name = "ui", .module = host_ui_mod },
        },
    });
    ui_tests.compile.root_module.addImport("atlas", host_atlas_mod);
    ui_tests.compile.root_module.addImport("widgets", host_widgets_mod);

    const host_settings_mod = hostModule(b, optimize, .{
        .root = "src/config/settings.zig",
        .imports = &.{
            .{ .name = "device", .module = test_dev_mod },
            .{ .name = "toml", .module = platform_mod },
            .{ .name = "fs_util", .module = test_fs_util_mod },
            .{ .name = "log", .module = test_log_mod },
        },
    });

    const host_osd_mod = hostModule(b, optimize, .{
        .root = "src/ui/osd.zig",
        .imports = &.{
            .{ .name = "easing", .module = host_easing_mod },
            .{ .name = "clock", .module = host_clock_mod },
            .{ .name = "z2d", .module = host_z2d_mod },
            .{ .name = "atlas", .module = host_atlas_mod },
            .{ .name = "ui", .module = host_ui_mod },
            .{ .name = "widgets", .module = host_widgets_mod },
            .{ .name = "display_effect", .module = host_display_effect_mod },
            .{ .name = "device", .module = test_dev_mod },
        },
    });

    const host_flip_gfx_backend_mod = hostModule(b, optimize, .{ .root = "src/devices/flip/flip_gfx_backend.zig", .libc = true });
    host_flip_gfx_backend_mod.addImport("device", test_dev_mod);
    host_flip_gfx_backend_mod.addImport("log", test_log_mod);
    test_dev_mod.addImport("log", test_log_mod);
    const host_flip_gfx_presenter_mod = hostModule(b, optimize, .{
        .root = "src/devices/flip/flip_gfx_presenter.zig",
        .libc = true,
        .imports = &.{
            .{ .name = "device", .module = test_dev_mod },
            .{ .name = "fb", .module = host_fb_mod },
            .{ .name = "flip_gfx_backend", .module = host_flip_gfx_backend_mod },
            .{ .name = "z2d", .module = host_z2d_mod },
            .{ .name = "presenter_types", .module = host_presenter_types_mod },
        },
    });

    const host_flip_gfx_queue_mod = hostModule(b, optimize, .{ .root = "src/devices/flip/flip_gfx_queue.zig" });
    const host_source_lease_mod = hostModule(b, optimize, .{ .root = "src/runner/rom/source_lease.zig" });
    for ([_]*std.Build.Module{ host_flip_gfx_queue_mod, host_source_lease_mod }) |subject_mod| {
        const subject_tests = b.addTest(.{ .root_module = subject_mod });
        test_step.dependOn(&b.addRunArtifact(subject_tests).step);
    }
    const host_flip_gfx_mod = hostModule(b, optimize, .{
        .root = "src/devices/flip/flip_gfx.zig",
        .libc = true,
        .imports = &.{
            .{ .name = "flip_gfx_queue", .module = host_flip_gfx_queue_mod },
            .{ .name = "source_lease", .module = host_source_lease_mod },
            .{ .name = "display_effect", .module = host_display_effect_mod },
            .{ .name = "flip_gfx_backend", .module = host_flip_gfx_backend_mod },
            .{ .name = "device", .module = test_dev_mod },
            .{ .name = "fb", .module = host_fb_mod },
            .{ .name = "log", .module = test_log_mod },
            .{ .name = "presenter_types", .module = host_presenter_types_mod },
        },
    });
    const host_audio_periods_mod = hostModule(b, optimize, .{ .root = "src/runner/audio/audio_periods.zig" });

    const flip_gfx_presenter_tests = addTest(b, test_step, optimize, .{
        .root = "src/devices/flip/flip_gfx_presenter_test.zig",
        .from = host_flip_gfx_presenter_mod,
        .step = .{ "launcher-mi-gfx-presenter-tests", "Run launcher MI GFX presenter host tests" },
        .run_name = "run flip_gfx_presenter_tests",
    });

    const test_libretro_mod = hostModule(b, optimize, .{ .root = "src/runner/test_libretro.zig" });
    const host_runner_log_mod = hostModule(b, optimize, .{
        .root = "src/runner/log.zig",
        .libc = true,
        .imports = &.{.{ .name = "log", .module = test_log_mod }},
    });
    host_runner_log_mod.addCSourceFile(.{ .file = b.path("src/runner/log_callback.c") });
    const host_libretro_mod = hostModule(b, optimize, .{
        .root = "src/runner/libretro.zig",
        .libc = true,
        .imports = &.{.{ .name = "runner_log", .module = host_runner_log_mod }},
    });
    host_libretro_mod.addIncludePath(b.path("vendor/libretro-common/include"));
    host_flip_gfx_presenter_mod.addImport("log", test_log_mod);
    flip_gfx_presenter_tests.compile.root_module.addImport("log", test_log_mod);
    flip_gfx_presenter_tests.compile.root_module.addImport("flip_gfx_presenter", host_flip_gfx_presenter_mod);

    _ = addTest(b, test_step, optimize, .{
        .root = "src/runner/video/overlay_rects_test.zig",
        .libc = true,
        .imports = &.{
            .{ .name = "device", .module = test_dev_mod },
            .{ .name = "dev_screenshot", .module = host_dev_screenshot_mod },
            .{ .name = "dev_recording", .module = host_dev_recording_mod },
            .{ .name = "fb", .module = host_fb_mod },
            .{ .name = "z2d", .module = host_z2d_mod },
            .{ .name = "osd", .module = host_osd_mod },
            .{ .name = "display_effect", .module = host_display_effect_mod },
            .{ .name = "flip_gfx_backend", .module = host_flip_gfx_backend_mod },
            .{ .name = "core_frame", .module = host_core_frame_mod },
        },
        .step = .{ "overlay-rects-tests", "Run overlay blend region tests" },
        .run_name = "run overlay_rects_tests",
    });

    const video_tests = addTest(b, test_step, optimize, .{
        .root = "src/runner/video/video_test.zig",
        .libc = true,
        .imports = &.{
            .{ .name = "device", .module = test_dev_mod },
            .{ .name = "dev_screenshot", .module = host_dev_screenshot_mod },
            .{ .name = "dev_recording", .module = host_dev_recording_mod },
            .{ .name = "fb", .module = host_fb_mod },
            .{ .name = "z2d", .module = host_z2d_mod },
            .{ .name = "osd", .module = host_osd_mod },
            .{ .name = "display_effect", .module = host_display_effect_mod },
            .{ .name = "flip_gfx_backend", .module = host_flip_gfx_backend_mod },
            .{ .name = "core_frame", .module = host_core_frame_mod },
            .{ .name = "log", .module = test_log_mod },
            .{ .name = "clock", .module = host_clock_mod },
            .{ .name = "easing", .module = host_easing_mod },
        },
        .step = .{ "video-tests", "Run runner video host tests" },
        .run_name = "run video_tests",
        .aggregate = false,
    });
    video_tests.compile.root_module.addIncludePath(b.path("vendor/libretro-common/include"));
    video_tests.compile.root_module.addIncludePath(b.path("src/runner/video"));
    video_tests.compile.root_module.addIncludePath(b.path("vendor/stb"));
    video_tests.compile.root_module.addCSourceFile(.{
        .file = b.path("src/runner/video/scale_neon.c"),
        .flags = &.{ "-std=c11", "-O3" },
    });
    video_tests.compile.root_module.addCSourceFile(.{
        .file = b.path("src/launcher/artwork/stb_image_impl.c"),
        .flags = &.{"-std=c99"},
    });

    const save_state_menu_tests = addTest(b, test_step, optimize, .{
        .root = "src/runner/save_state_menu_test.zig",
        .libc = true,
        .imports = &.{
            .{ .name = "device", .module = test_dev_mod },
            .{ .name = "core_frame", .module = host_core_frame_mod },
            .{ .name = "libretro", .module = test_libretro_mod },
            .{ .name = "log", .module = test_log_mod },
            .{ .name = "dev_screenshot", .module = host_dev_screenshot_mod },
            .{ .name = "dev_recording", .module = host_dev_recording_mod },
            .{ .name = "fb", .module = host_fb_mod },
            .{ .name = "z2d", .module = host_z2d_mod },
            .{ .name = "osd", .module = host_osd_mod },
            .{ .name = "display_effect", .module = host_display_effect_mod },
            .{ .name = "flip_gfx_backend", .module = host_flip_gfx_backend_mod },
            .{ .name = "vol_brt", .module = host_vol_brt_mod },
            .{ .name = "atlas", .module = host_atlas_mod },
        },
        .step = .{ "save-state-menu-tests", "Run in-runner Save States menu tests" },
        .run_name = "run save_state_menu_tests",
    });
    save_state_menu_tests.compile.root_module.addIncludePath(b.path("vendor/libretro-common/include"));
    save_state_menu_tests.compile.root_module.addIncludePath(b.path("src/runner/video"));
    save_state_menu_tests.compile.root_module.addIncludePath(b.path("vendor/stb"));
    save_state_menu_tests.compile.root_module.addCSourceFile(.{
        .file = b.path("src/launcher/artwork/stb_image_impl.c"),
        .flags = &.{"-std=c99"},
    });

    _ = addTest(b, test_step, optimize, .{
        .root = "src/devices/flip/flip_gfx_backend_test.zig",
        .libc = true,
        .imports = &.{.{ .name = "flip_gfx_backend", .module = host_flip_gfx_backend_mod }},
        .step = .{ "mi-gfx-backend-tests", "Run shared MI GFX backend contract tests" },
        .run_name = "run flip_gfx_backend_tests",
    });

    _ = addTest(b, test_step, optimize, .{
        .root = "src/devices/flip/flip_gfx_test.zig",
        .libc = true,
        .imports = &.{
            .{ .name = "flip_gfx", .module = host_flip_gfx_mod },
            .{ .name = "display_effect", .module = host_display_effect_mod },
            .{ .name = "flip_gfx_backend", .module = host_flip_gfx_backend_mod },
            .{ .name = "device", .module = test_dev_mod },
            .{ .name = "fb", .module = host_fb_mod },
        },
        .step = .{ "mi-gfx-tests", "Run MI_GFX ABI contract tests" },
        .run_name = "run flip_gfx_tests",
    });

    host_power_mod.addImport("settings", host_settings_mod);
    host_power_mod.addImport("easing", host_easing_mod);
    host_settings_mod.addImport("osd", host_osd_mod);
    host_settings_mod.addImport("display_effect", host_display_effect_mod);

    host_vol_brt_mod.addImport("log", test_log_mod);

    const osd_tests = addTest(b, test_step, optimize, .{
        .root = "src/ui/osd_test.zig",
        .imports = &.{
            .{ .name = "easing", .module = host_easing_mod },
            .{ .name = "z2d", .module = host_z2d_mod },
            .{ .name = "atlas", .module = host_atlas_mod },
            .{ .name = "ui", .module = host_ui_mod },
            .{ .name = "widgets", .module = host_widgets_mod },
            .{ .name = "display_effect", .module = host_display_effect_mod },
            .{ .name = "device", .module = test_dev_mod },
        },
        .step = .{ "osd-tests", "Run shared OSD tests" },
    });

    _ = addTest(b, test_step, optimize, .{
        .root = "src/launcher/library/console_settings_test.zig",
        .imports = &.{
            .{ .name = "device", .module = test_dev_mod },
            .{ .name = "toml", .module = platform_mod },
            .{ .name = "osd", .module = host_osd_mod },
            .{ .name = "settings", .module = host_settings_mod },
            .{ .name = "display_effect", .module = host_display_effect_mod },
        },
        .step = .{ "console-settings-tests", "Run console settings host tests" },
    });

    _ = addTest(b, test_step, optimize, .{
        .root = "src/launcher/library/systems_test.zig",
        .imports = &.{
            .{ .name = "toml", .module = platform_mod },
            .{ .name = "device", .module = test_dev_mod },
        },
        .step = .{ "systems-tests", "Run system package host tests" },
    });

    _ = addTest(b, test_step, optimize, .{
        .root = "src/launcher/library/overlays_test.zig",
        .step = .{ "overlays-tests", "Run overlay resolution host tests" },
    });

    _ = addTest(b, test_step, optimize, .{
        .root = "src/input/input_test.zig",
        .imports = &.{.{ .name = "device", .module = test_dev_mod }},
        .step = .{ "input-tests", "Run launcher input host tests" },
    });

    _ = addTest(b, test_step, optimize, .{
        .root = "src/input/stick_nav_test.zig",
        .imports = &.{.{ .name = "device", .module = test_dev_mod }},
        .step = .{ "stick-nav-tests", "Run stick navigation host tests" },
    });

    _ = addTest(b, test_step, optimize, .{ .root = "src/runner/signal_test.zig", .libc = true });

    _ = addTest(b, test_step, optimize, .{
        .root = "src/runner/sleep_session_test.zig",
        .step = .{ "sleep-session-tests", "Run runner sleep sequence host tests" },
    });

    _ = addTest(b, test_step, optimize, .{
        .root = "tools/savestate_roundtrip/options_test.zig",
        .step = .{ "run-savestate_options_tests", "Test the savestate harness core option parser" },
        .run_name = "run savestate_options_tests",
    });

    _ = addTest(b, test_step, optimize, .{
        .root = "tools/core_manifest_test.zig",
        .step = .{ "run-core_manifest_tests", "Test the per-profile core manifest comparison" },
        .run_name = "run core_manifest_tests",
    });

    _ = addTest(b, test_step, optimize, .{
        .root = "tools/savestate_roundtrip/compare_test.zig",
        .step = .{ "run-savestate_compare_tests", "Test the savestate round-trip verdict" },
        .run_name = "run savestate_compare_tests",
    });

    _ = addTest(b, test_step, optimize, .{
        .root = "src/runner/savestate/savestate_test.zig",
        .imports = &.{
            .{ .name = "libretro", .module = test_libretro_mod },
            .{ .name = "log", .module = test_log_mod },
            .{ .name = "device", .module = test_dev_mod },
            .{ .name = "core_frame", .module = host_core_frame_mod },
        },
        .step = .{ "savestate-tests", "Run runner savestate persistence tests" },
        .run_name = "run savestate_tests",
    });

    _ = addTest(b, test_step, optimize, .{
        .root = "src/runner/cheat_set_test_root.zig",
        .imports = &.{
            .{ .name = "libretro", .module = test_libretro_mod },
            .{ .name = "log", .module = test_log_mod },
            .{ .name = "device", .module = test_dev_mod },
            .{ .name = "core_frame", .module = host_core_frame_mod },
        },
        .step = .{ "run-cheats_set_tests", "Test the enabled cheat set and its persistence" },
        .run_name = "run cheats_set_tests",
    });

    _ = addTest(b, test_step, optimize, .{
        .root = "src/runner/cheat_session_test_root.zig",
        .imports = &.{
            .{ .name = "libretro", .module = test_libretro_mod },
            .{ .name = "log", .module = test_log_mod },
            .{ .name = "device", .module = test_dev_mod },
            .{ .name = "core_frame", .module = host_core_frame_mod },
        },
        .step = .{ "run-cheats_session_tests", "Test applying cheats through the core" },
        .run_name = "run cheats_session_tests",
    });

    _ = addTest(b, test_step, optimize, .{
        .root = "src/runner/cheats/cheat_menu_test.zig",
        .imports = &.{},
        .step = .{ "run-cheats_menu_tests", "Test the Cheats card navigation and reset" },
        .run_name = "run cheats_menu_tests",
    });

    _ = addTest(b, test_step, optimize, .{
        .root = "src/runner/cheats/cheat_backdrop_test.zig",
        .imports = &.{.{ .name = "core_frame", .module = host_core_frame_mod }},
        .step = .{ "run-cheats_backdrop_tests", "Test the Cheats card backdrop" },
        .run_name = "run cheats_backdrop_tests",
    });

    _ = addTest(b, test_step, optimize, .{
        .root = "src/runner/cheats/cht_test.zig",
        .imports = &.{
            .{ .name = "log", .module = test_log_mod },
        },
        .step = .{ "run-cheats_cht_tests", "Test the libretro cheat file parser" },
        .run_name = "run cheats_cht_tests",
    });

    _ = addTest(b, test_step, optimize, .{
        .root = "src/runner/audio/audio_ctl_test.zig",
        .imports = &.{
            .{ .name = "backend", .module = test_backend_mod },
            .{ .name = "log", .module = test_log_mod },
        },
    });

    _ = addTest(b, test_step, optimize, .{
        .root = "src/runner/audio/audio_unbound_test.zig",
        .libc = true,
        .imports = &.{
            .{ .name = "backend", .module = test_backend_mod },
            .{ .name = "device", .module = test_dev_mod },
            .{ .name = "log", .module = test_log_mod },
            .{ .name = "runner_log", .module = host_runner_log_mod },
            .{ .name = "audio_periods", .module = host_audio_periods_mod },
            .{ .name = "clock", .module = host_clock_mod },
        },
    });

    _ = addTest(b, test_step, optimize, .{ .root = "src/shared/idle_test.zig" });

    _ = addTest(b, test_step, optimize, .{
        .root = "src/runner/ff_test.zig",
        .imports = &.{.{ .name = "dev_recording", .module = host_dev_recording_mod }},
    });

    _ = addTest(b, test_step, optimize, .{
        .root = "src/launcher/power/daemon_test.zig",
        .imports = &.{
            .{ .name = "device", .module = test_dev_mod },
            .{ .name = "fb", .module = test_fb_mod },
            .{ .name = "vol_brt", .module = host_vol_brt_mod },
            .{ .name = "backend", .module = test_backend_mod },
            .{ .name = "power", .module = host_power_mod },
            .{ .name = "lifecycle", .module = hostModule(b, optimize, .{ .root = "src/launcher/power/lifecycle.zig" }) },
        },
        .step = .{ "daemon-tests", "Run power worker host tests" },
    });

    _ = addTest(b, test_step, optimize, .{
        .root = "src/launcher/power/power_test.zig",
        .imports = &.{
            .{ .name = "easing", .module = host_easing_mod },
            .{ .name = "device", .module = test_dev_mod },
            .{ .name = "fb", .module = test_fb_mod },
            .{ .name = "vol_brt", .module = host_vol_brt_mod },
        },
        .step = .{ "power-tests", "Run CRT shutdown host tests" },
    });

    const argonrun_input_tests = addTest(b, test_step, optimize, .{
        .root = "src/runner/input_test.zig",
        .imports = &.{
            .{ .name = "device", .module = test_dev_mod },
            .{ .name = "dev_screenshot", .module = host_dev_screenshot_mod },
            .{ .name = "dev_recording", .module = host_dev_recording_mod },
            .{ .name = "vol_brt", .module = host_vol_brt_mod },
            .{ .name = "libretro", .module = host_libretro_mod },
        },
        .step = .{ "runner-input-tests", "Run runner input host tests" },
    });
    argonrun_input_tests.compile.root_module.addIncludePath(b.path("vendor/libretro-common/include"));

    _ = addTest(b, test_step, optimize, .{ .root = "src/shared/vol_brt_test.zig", .from = host_vol_brt_mod });
    _ = addTest(b, test_step, optimize, .{ .root = "src/shared/lights_test.zig", .from = host_vol_brt_mod });

    _ = addTest(b, test_step, optimize, .{
        .root = "src/shared/easing_test.zig",
        .imports = &.{.{ .name = "easing", .module = host_easing_mod }},
    });

    _ = addTest(b, test_step, optimize, .{
        .root = "src/shared/clock_test.zig",
        .imports = &.{.{ .name = "clock", .module = host_clock_mod }},
    });

    _ = addTest(b, test_step, optimize, .{
        .root = "src/shared/fs_util_test.zig",
        .imports = &.{
            .{ .name = "log", .module = host_log_mod },
            .{ .name = "fs_util", .module = hostModule(b, optimize, .{
                .root = "src/shared/fs_util.zig",
                .imports = &.{.{ .name = "log", .module = host_log_mod }},
            }) },
        },
    });

    _ = addTest(b, test_step, optimize, .{
        .root = "src/shared/log_test.zig",
        .imports = &.{.{ .name = "log", .module = host_log_mod }},
    });

    const host_control_ops_contract_mod = hostModule(b, optimize, .{ .root = "src/shared/control_ops_contract.zig" });

    const runner_control_tests = addTest(b, test_step, optimize, .{
        .root = "src/runner/menu/control_iteration_test.zig",
        .imports = &.{
            .{ .name = "backend", .module = test_backend_mod },
            .{ .name = "audio_periods", .module = host_audio_periods_mod },
            .{ .name = "tmpfs", .module = hostModule(b, optimize, .{ .root = "src/shared/tmpfs.zig", .imports = &.{.{ .name = "device", .module = test_dev_mod }} }) },
            .{ .name = "vol_brt", .module = host_vol_brt_mod },
            .{ .name = "control_ops_contract", .module = host_control_ops_contract_mod },
        },
        .run_name = "run runner_control_tests",
    });

    _ = addTest(b, test_step, optimize, .{
        .root = "src/ui/ui_layout_test.zig",
        .from = modules.createLayout(b, b.graph.host, optimize),
        .step = .{ "ui-layout-tests", "Run shared UI layout tests" },
    });

    _ = addTest(b, test_step, optimize, .{
        .root = "src/config/settings_test.zig",
        .from = host_settings_mod,
        .step = .{ "settings-tests", "Run shared settings tests" },
    });

    const host_argon_mod = hostModule(b, optimize, .{
        .root = "src/launcher/library/systems.zig",
        .imports = &.{
            .{ .name = "toml", .module = platform_mod },
            .{ .name = "device", .module = test_dev_mod },
        },
    });

    const host_display_mod = hostModule(b, optimize, .{ .root = "src/launcher/library/display.zig" });

    const host_browse_mod = hostModule(b, optimize, .{
        .root = "src/launcher/library/browse.zig",
        .imports = &.{
            .{ .name = "systems", .module = host_argon_mod },
            .{ .name = "display", .module = host_display_mod },
            .{ .name = "log", .module = test_log_mod },
            .{ .name = "archive_file", .module = host_archive_file_mod },
        },
    });

    const browse_tests = addTest(b, test_step, optimize, .{
        .root = "src/launcher/library/browse_test.zig",
        .from = host_browse_mod,
        .step = .{ "browse-tests", "Run browse tests" },
        .run_name = "run browse_tests",
    });
    browse_tests.compile.root_module.addAnonymousImport("cartridge_zip_fixture", .{ .root_source_file = b.path("src/runner/rom/testing/zip/stored.zip") });
    browse_tests.compile.root_module.addAnonymousImport("ds_zip_fixture", .{ .root_source_file = b.path("src/runner/rom/testing/zip/ds.zip") });
    browse_tests.compile.root_module.addAnonymousImport("multiple_zip_fixture", .{ .root_source_file = b.path("src/runner/rom/testing/zip/multiple.zip") });

    const host_recents_mod = hostModule(b, optimize, .{
        .root = "src/launcher/library/recents.zig",
        .imports = &.{
            .{ .name = "systems", .module = host_argon_mod },
            .{ .name = "browse", .module = host_browse_mod },
            .{ .name = "display", .module = host_display_mod },
        },
    });

    _ = addTest(b, test_step, optimize, .{
        .root = "src/launcher/library/recents_test.zig",
        .imports = &.{
            .{ .name = "systems", .module = host_argon_mod },
            .{ .name = "browse", .module = host_browse_mod },
            .{ .name = "display", .module = host_display_mod },
        },
    });

    const host_screen_mod = hostModule(b, optimize, .{
        .root = "src/launcher/screen.zig",
        .libc = true,
        .imports = &.{
            .{ .name = "clock", .module = host_clock_mod },
            .{ .name = "browse", .module = host_browse_mod },
            .{ .name = "toml", .module = platform_mod },
            .{ .name = "dev_screenshot", .module = host_dev_screenshot_mod },
            .{ .name = "dev_recording", .module = host_dev_recording_mod },
        },
    });

    const host_input_mod = hostModule(b, optimize, .{ .root = "src/input/input.zig", .imports = &.{.{ .name = "device", .module = test_dev_mod }} });

    const host_runner_ff_mod = hostModule(b, optimize, .{
        .root = "src/runner/ff.zig",
        .imports = &.{.{ .name = "dev_recording", .module = host_dev_recording_mod }},
    });
    const host_runner_shutdown_lifecycle_mod = hostModule(b, optimize, .{ .root = "src/runner/shutdown_lifecycle.zig" });
    const host_runner_input_mod = hostModule(b, optimize, .{
        .root = "src/runner/input.zig",
        .libc = true,
        .imports = &.{
            .{ .name = "clock", .module = host_clock_mod },
            .{ .name = "device", .module = test_dev_mod },
            .{ .name = "input", .module = host_input_mod },
            .{ .name = "libretro", .module = host_libretro_mod },
            .{ .name = "vol_brt", .module = host_vol_brt_mod },
            .{ .name = "dev_screenshot", .module = host_dev_screenshot_mod },
            .{ .name = "dev_recording", .module = host_dev_recording_mod },
        },
    });
    const host_runner_input_stub_mod = hostModule(b, optimize, .{
        .root = "src/runner/input.zig",
        .libc = true,
        .imports = &.{
            .{ .name = "clock", .module = host_clock_mod },
            .{ .name = "device", .module = test_dev_mod },
            .{ .name = "input", .module = host_input_mod },
            .{ .name = "libretro", .module = test_libretro_mod },
            .{ .name = "vol_brt", .module = host_vol_brt_mod },
            .{ .name = "dev_screenshot", .module = host_dev_screenshot_mod },
            .{ .name = "dev_recording", .module = host_dev_recording_mod },
        },
    });
    host_runner_input_mod.addIncludePath(b.path("vendor/libretro-common/include"));
    for ([_]*std.Build.Step.Compile{ save_state_menu_tests.compile, runner_control_tests.compile }) |t| {
        t.root_module.addImport("runner_ff", host_runner_ff_mod);
        t.root_module.addImport("runner_shutdown_lifecycle", host_runner_shutdown_lifecycle_mod);
    }
    save_state_menu_tests.compile.root_module.addImport("runner_input", host_runner_input_stub_mod);
    runner_control_tests.compile.root_module.addImport("runner_input", host_runner_input_mod);
    argonrun_input_tests.compile.root_module.addImport("input", host_input_mod);
    argonrun_input_tests.compile.root_module.addImport("clock", host_clock_mod);
    video_tests.compile.root_module.addImport("runner_log", host_runner_log_mod);
    video_tests.compile.root_module.addImport("libretro", host_libretro_mod);
    video_tests.compile.root_module.addImport("runner_ff", host_runner_ff_mod);
    video_tests.compile.root_module.addImport("runner_shutdown_lifecycle", host_runner_shutdown_lifecycle_mod);
    video_tests.compile.root_module.addImport("runner_input", host_runner_input_mod);

    const host_device_notify_mod = hostModule(b, optimize, .{ .root = "src/shared/device_notify.zig" });
    _ = addTest(b, test_step, optimize, .{
        .root = "src/shared/device_notify_test.zig",
        .from = host_device_notify_mod,
        .run_name = "run device_notify_tests",
    });

    const host_crash_report_mod = hostModule(b, optimize, .{ .root = "src/shared/crash_report.zig" });
    _ = addTest(b, test_step, optimize, .{
        .root = "src/shared/crash_report_test.zig",
        .from = host_crash_report_mod,
        .step = .{ "crash-report-tests", "Run crash report tests" },
    });

    _ = addTest(b, test_step, optimize, .{
        .root = "src/input/buttons_test.zig",
        .from = host_input_mod,
        .step = .{ "buttons-tests", "Run logical button mapping tests" },
    });

    const host_input_map_mod = hostModule(b, optimize, .{
        .root = "src/input/input_map.zig",
        .imports = &.{
            .{ .name = "device", .module = test_dev_mod },
            .{ .name = "input", .module = host_input_mod },
            .{ .name = "toml", .module = platform_mod },
        },
    });

    const host_view_mode_mod = hostModule(b, optimize, .{ .root = "src/launcher/library/view_mode.zig" });

    _ = addTest(b, test_step, optimize, .{
        .root = "src/launcher/library/view_mode_test.zig",
        .from = host_view_mode_mod,
        .step = .{ "view-mode-tests", "Run launcher browse-view host tests" },
        .run_name = "run view_mode_tests",
    });
    _ = addTest(b, test_step, optimize, .{
        .root = "src/input/input_map_test.zig",
        .from = host_input_map_mod,
        .step = .{ "input-map-tests", "Run button layout mapping tests" },
    });

    host_osd_mod.addImport("input_map", host_input_map_mod);
    host_runner_input_mod.addImport("input_map", host_input_map_mod);
    host_runner_input_stub_mod.addImport("input_map", host_input_map_mod);
    argonrun_input_tests.compile.root_module.addImport("input_map", host_input_map_mod);
    osd_tests.compile.root_module.addImport("input_map", host_input_map_mod);

    const host_art_mod = hostModule(b, optimize, .{
        .root = "src/launcher/artwork/art.zig",
        .libc = true,
        .imports = &.{
            .{ .name = "clock", .module = host_clock_mod },
            .{ .name = "log", .module = test_log_mod },
            .{ .name = "device", .module = test_dev_mod },
        },
    });
    host_art_mod.addIncludePath(b.path("vendor/stb"));

    const host_background_cache_mod = hostModule(b, optimize, .{
        .root = "src/launcher/rendering/background_cache.zig",
        .imports = &.{
            .{ .name = "art", .module = host_art_mod },
            .{ .name = "z2d", .module = host_z2d_mod },
        },
    });
    _ = addTest(b, test_step, optimize, .{
        .root = "src/launcher/rendering/background_cache_test.zig",
        .from = host_background_cache_mod,
        .step = .{ "background-cache-tests", "Run launcher background cache host tests" },
    });

    const host_art_frame_plan_mod = hostModule(b, optimize, .{ .root = "src/launcher/rendering/art_frame_plan.zig", .imports = &.{.{ .name = "art", .module = host_art_mod }} });
    const host_cover_pool_mod = hostModule(b, optimize, .{ .root = "src/launcher/rendering/cover_pool.zig", .imports = &.{
        .{ .name = "art", .module = host_art_mod },
        .{ .name = "device", .module = test_dev_mod },
    } });
    _ = addTest(b, test_step, optimize, .{
        .root = "src/launcher/rendering/cover_pool_test.zig",
        .imports = &.{
            .{ .name = "art", .module = host_art_mod },
            .{ .name = "device", .module = test_dev_mod },
        },
        .step = .{ "cover-pool-tests", "Run launcher cover pool host tests" },
    });

    host_flip_gfx_presenter_mod.addImport("art_frame_plan", host_art_frame_plan_mod);
    _ = addTest(b, test_step, optimize, .{ .root = "src/devices/brick_gles_presenter_test.zig", .debug = true, .libc = true, .imports = &.{
        .{ .name = "art_frame_plan", .module = host_art_frame_plan_mod },
        .{ .name = "presenter_types", .module = host_presenter_types_mod },
        .{ .name = "fb", .module = host_fb_mod },
        .{ .name = "z2d", .module = host_z2d_mod },
        .{ .name = "brick_disp", .module = host_brick_disp_mod },
        .{ .name = "log", .module = test_log_mod },
    }, .step = .{ "run-brick_gles_presenter_tests", "Run the Brick GPU launcher presenter tests" } });
    // The real art_frame_plan pulls in the test device, which shares config.zig with these files.
    _ = addTest(b, test_step, optimize, .{ .root = "src/devices/xu_mini_m_presenter_test.zig", .debug = true, .libc = true, .imports = &.{
        .{ .name = "art_frame_plan", .module = hostModule(b, optimize, .{ .root = "src/devices/test_art_frame_plan.zig" }) },
        .{ .name = "presenter_types", .module = host_presenter_types_mod },
        .{ .name = "fb", .module = host_fb_mod },
        .{ .name = "z2d", .module = host_z2d_mod },
        .{ .name = "log", .module = test_log_mod },
        .{ .name = "display_effect", .module = host_display_effect_mod },
    }, .step = .{ "run-xu_mini_m_presenter_tests", "Run XU Mini M CPU framebuffer presenter host tests" } });
    _ = addTest(b, test_step, optimize, .{ .root = "src/devices/brick_gles_draw_test.zig", .debug = true, .imports = &.{.{ .name = "art_frame_plan", .module = host_art_frame_plan_mod }}, .step = .{ "run-brick_gles_draw_tests", "Run the Brick GPU draw-list tests" } });
    test_dev_mod.addImport("art_frame_plan", host_art_frame_plan_mod);
    test_dev_mod.addImport("fb", host_fb_mod);
    test_dev_mod.addImport("z2d", host_z2d_mod);
    flip_gfx_presenter_tests.compile.root_module.addImport("art_frame_plan", host_art_frame_plan_mod);

    const host_shared_tmpfs_mod = hostModule(b, optimize, .{
        .root = "src/shared/tmpfs.zig",
        .imports = &.{
            .{ .name = "device", .module = test_dev_mod },
        },
    });

    const host_tmpfs_mod = hostModule(b, optimize, .{
        .root = "src/launcher/tmpfs.zig",
        .imports = &.{
            .{ .name = "shared_tmpfs", .module = host_shared_tmpfs_mod },
        },
    });

    const host_screenshot_mod = hostModule(b, optimize, .{
        .root = "src/launcher/artwork/screenshot.zig",
        .imports = &.{
            .{ .name = "device", .module = test_dev_mod },
            .{ .name = "z2d", .module = host_z2d_mod },
            .{ .name = "log", .module = test_log_mod },
            .{ .name = "core_frame", .module = host_core_frame_mod },
        },
    });

    const host_autosave_mod = hostModule(b, optimize, .{
        .root = "src/launcher/library/autosave.zig",
        .imports = &.{
            .{ .name = "systems", .module = host_argon_mod },
            .{ .name = "device", .module = test_dev_mod },
            .{ .name = "screenshot", .module = host_screenshot_mod },
            .{ .name = "log", .module = test_log_mod },
        },
    });
    _ = addTest(b, test_step, optimize, .{
        .root = "src/launcher/library/autosave_test.zig",
        .from = host_autosave_mod,
        .step = .{ "autosave-tests", "Run latest autosave host tests" },
        .run_name = "run autosave_tests",
    });

    const host_console_settings_mod = hostModule(b, optimize, .{
        .root = "src/launcher/library/console_settings.zig",
        .imports = &.{
            .{ .name = "device", .module = test_dev_mod },
            .{ .name = "toml", .module = platform_mod },
            .{ .name = "osd", .module = host_osd_mod },
            .{ .name = "settings", .module = host_settings_mod },
            .{ .name = "display_effect", .module = host_display_effect_mod },
        },
    });

    const test_runner_mod = hostModule(b, optimize, .{
        .root = "src/launcher/testing/test_runner.zig",
        .imports = &.{
            .{ .name = "device", .module = test_dev_mod },
            .{ .name = "core_frame", .module = host_core_frame_mod },
            .{ .name = "osd", .module = host_osd_mod },
            .{ .name = "display_effect", .module = host_display_effect_mod },
        },
    });

    const ctx_tests = addTest(b, test_step, optimize, .{
        .root = "src/launcher/ctx_test.zig",
        .libc = true,
        .imports = &.{
            .{ .name = "screen", .module = host_screen_mod },
            .{ .name = "art", .module = host_art_mod },
            .{ .name = "z2d", .module = host_z2d_mod },
            .{ .name = "browse", .module = host_browse_mod },
            .{ .name = "systems", .module = host_argon_mod },
            .{ .name = "device", .module = test_dev_mod },
            .{ .name = "autosave", .module = host_autosave_mod },
            .{ .name = "theme", .module = host_theme_mod },
            .{ .name = "osd", .module = host_osd_mod },
            .{ .name = "display_effect", .module = host_display_effect_mod },
            .{ .name = "tmpfs", .module = host_tmpfs_mod },
            .{ .name = "log", .module = test_log_mod },
            .{ .name = "recents", .module = host_recents_mod },
            .{ .name = "toml", .module = platform_mod },
            .{ .name = "input_map", .module = host_input_map_mod },
            .{ .name = "view_mode", .module = host_view_mode_mod },
        },
        .step = .{ "ctx-tests", "Run launcher context ownership tests" },
        .run_name = "run ctx_tests",
    });

    ctx_tests.compile.root_module.addImport("atlas", host_atlas_mod);
    ctx_tests.compile.root_module.addCSourceFile(.{
        .file = b.path("src/launcher/artwork/stb_image_impl.c"),
        .flags = &[_][]const u8{"-std=c99"},
    });
    ctx_tests.compile.root_module.addIncludePath(b.path("vendor/stb"));

    const dispatch_tests = addTest(b, test_step, optimize, .{
        .root = "src/launcher/input_dispatch_test.zig",
        .libc = true,
        .imports = &.{
            .{ .name = "device", .module = test_dev_mod },
            .{ .name = "input", .module = host_input_mod },
            .{ .name = "screen", .module = host_screen_mod },
            .{ .name = "browse", .module = host_browse_mod },
            .{ .name = "systems", .module = host_argon_mod },
            .{ .name = "autosave", .module = host_autosave_mod },
            .{ .name = "art", .module = host_art_mod },
            .{ .name = "z2d", .module = host_z2d_mod },
            .{ .name = "osd", .module = host_osd_mod },
            .{ .name = "atlas", .module = host_atlas_mod },
            .{ .name = "display_effect", .module = host_display_effect_mod },
            .{ .name = "tmpfs", .module = host_tmpfs_mod },
            .{ .name = "theme", .module = host_theme_mod },
            .{ .name = "settings", .module = host_settings_mod },
            .{ .name = "console_settings", .module = host_console_settings_mod },
            .{ .name = "runner", .module = test_runner_mod },
            .{ .name = "toml", .module = platform_mod },
            .{ .name = "log", .module = test_log_mod },
            .{ .name = "recents", .module = host_recents_mod },
            .{ .name = "input_map", .module = host_input_map_mod },
            .{ .name = "view_mode", .module = host_view_mode_mod },
            .{ .name = "vol_brt", .module = host_vol_brt_mod },
            .{ .name = "backend", .module = test_backend_mod },
        },
        .step = .{ "dispatch-tests", "Run launcher input dispatch host tests" },
        .run_name = "run dispatch_tests",
    });

    dispatch_tests.compile.root_module.addCSourceFile(.{
        .file = b.path("src/launcher/artwork/stb_image_impl.c"),
        .flags = &[_][]const u8{"-std=c99"},
    });
    dispatch_tests.compile.root_module.addIncludePath(b.path("vendor/stb"));

    const art_worker_tests = addTest(b, test_step, optimize, .{
        .root = "src/launcher/artwork/art_worker_test.zig",
        .libc = true,
        .imports = &.{
            .{ .name = "art", .module = host_art_mod },
            .{ .name = "device", .module = test_dev_mod },
            .{ .name = "log", .module = test_log_mod },
        },
        .step = .{ "art-worker-tests", "Run launcher artwork worker host tests" },
        .run_name = "run art_worker_tests",
    });

    art_worker_tests.compile.root_module.addCSourceFile(.{
        .file = b.path("src/launcher/artwork/stb_image_impl.c"),
        .flags = &[_][]const u8{"-std=c99"},
    });
    art_worker_tests.compile.root_module.addIncludePath(b.path("vendor/stb"));

    _ = addTest(b, test_step, optimize, .{
        .root = "src/launcher/artwork/screenshot_test.zig",
        .libc = true,
        .imports = &.{
            .{ .name = "device", .module = test_dev_mod },
            .{ .name = "z2d", .module = host_z2d_mod },
            .{ .name = "log", .module = test_log_mod },
            .{ .name = "core_frame", .module = host_core_frame_mod },
        },
        .step = .{ "run-screenshot_tests", "Run the screenshot.zig host tests (SVB-06 decision surface)" },
        .run_name = "run screenshot_tests",
    });

    const host_art_worker_mod = hostModule(b, optimize, .{
        .root = "src/launcher/artwork/art_worker.zig",
        .libc = true,
        .imports = &.{
            .{ .name = "art", .module = host_art_mod },
            .{ .name = "device", .module = test_dev_mod },
            .{ .name = "log", .module = test_log_mod },
        },
    });

    _ = addTest(b, test_step, optimize, .{
        .root = "src/launcher/runtime/game_launch_test.zig",
        .libc = true,
        .imports = &.{
            .{ .name = "device", .module = test_dev_mod },
            .{ .name = "systems", .module = host_argon_mod },
            .{ .name = "autosave", .module = host_autosave_mod },
            .{ .name = "browse", .module = host_browse_mod },
            .{ .name = "runner", .module = test_runner_mod },
            .{ .name = "theme", .module = host_theme_mod },
            .{ .name = "input", .module = host_input_mod },
            .{ .name = "console_settings", .module = host_console_settings_mod },
            .{ .name = "tmpfs", .module = host_tmpfs_mod },
            .{ .name = "osd", .module = host_osd_mod },
            .{ .name = "atlas", .module = host_atlas_mod },
            .{ .name = "log", .module = test_log_mod },
            .{ .name = "recents", .module = host_recents_mod },
            .{ .name = "art_worker", .module = host_art_worker_mod },
            .{ .name = "input_map", .module = host_input_map_mod },
        },
        .step = .{ "game-launch-tests", "Run production game-launch host tests" },
        .run_name = "run game_launch_tests",
    });

    const host_game_launch_mod = hostModule(b, optimize, .{
        .root = "src/launcher/runtime/game_launch.zig",
        .libc = true,
        .imports = &.{
            .{ .name = "device", .module = test_dev_mod },
            .{ .name = "systems", .module = host_argon_mod },
            .{ .name = "autosave", .module = host_autosave_mod },
            .{ .name = "browse", .module = host_browse_mod },
            .{ .name = "runner", .module = test_runner_mod },
            .{ .name = "theme", .module = host_theme_mod },
            .{ .name = "input", .module = host_input_mod },
            .{ .name = "console_settings", .module = host_console_settings_mod },
            .{ .name = "tmpfs", .module = host_tmpfs_mod },
            .{ .name = "osd", .module = host_osd_mod },
            .{ .name = "atlas", .module = host_atlas_mod },
            .{ .name = "log", .module = test_log_mod },
            .{ .name = "fs_util", .module = test_fs_util_mod },
            .{ .name = "recents", .module = host_recents_mod },
            .{ .name = "art_worker", .module = host_art_worker_mod },
            .{ .name = "input_map", .module = host_input_map_mod },
        },
    });

    const host_input_dispatch_mod = hostModule(b, optimize, .{
        .root = "src/launcher/input_dispatch.zig",
        .libc = true,
        .imports = &.{
            .{ .name = "device", .module = test_dev_mod },
            .{ .name = "vol_brt", .module = host_vol_brt_mod },
            .{ .name = "input", .module = host_input_mod },
            .{ .name = "screen", .module = host_screen_mod },
            .{ .name = "browse", .module = host_browse_mod },
            .{ .name = "systems", .module = host_argon_mod },
            .{ .name = "autosave", .module = host_autosave_mod },
            .{ .name = "art", .module = host_art_mod },
            .{ .name = "z2d", .module = host_z2d_mod },
            .{ .name = "osd", .module = host_osd_mod },
            .{ .name = "atlas", .module = host_atlas_mod },
            .{ .name = "display_effect", .module = host_display_effect_mod },
            .{ .name = "tmpfs", .module = host_tmpfs_mod },
            .{ .name = "theme", .module = host_theme_mod },
            .{ .name = "settings", .module = host_settings_mod },
            .{ .name = "console_settings", .module = host_console_settings_mod },
            .{ .name = "runner", .module = test_runner_mod },
            .{ .name = "toml", .module = platform_mod },
            .{ .name = "log", .module = test_log_mod },
            .{ .name = "recents", .module = host_recents_mod },
            .{ .name = "input_map", .module = host_input_map_mod },
            .{ .name = "view_mode", .module = host_view_mode_mod },
        },
    });

    const host_pending_launch_mod = hostModule(b, optimize, .{
        .root = "src/launcher/runtime/pending_launch.zig",
        .libc = true,
        .imports = &.{
            .{ .name = "systems", .module = host_argon_mod },
            .{ .name = "autosave", .module = host_autosave_mod },
            .{ .name = "browse", .module = host_browse_mod },
            .{ .name = "device", .module = test_dev_mod },
            .{ .name = "game_launch", .module = host_game_launch_mod },
            .{ .name = "input_dispatch", .module = host_input_dispatch_mod },
            .{ .name = "screen", .module = host_screen_mod },
            .{ .name = "z2d", .module = host_z2d_mod },
            .{ .name = "toml", .module = platform_mod },
            .{ .name = "theme", .module = host_theme_mod },
            .{ .name = "osd", .module = host_osd_mod },
            .{ .name = "tmpfs", .module = host_tmpfs_mod },
            .{ .name = "log", .module = test_log_mod },
            .{ .name = "recents", .module = host_recents_mod },
        },
    });
    _ = addTest(b, test_step, optimize, .{
        .root = "src/launcher/runtime/pending_launch_test.zig",
        .from = host_pending_launch_mod,
        .step = .{ "pending-launch-tests", "Run pending launcher request tests" },
        .run_name = "run pending_launch_tests",
    });

    const host_coverflow_mod = hostModule(b, optimize, .{
        .root = "src/launcher/rendering/coverflow.zig",
        .imports = &.{
            .{ .name = "art", .module = host_art_mod },
            .{ .name = "art_frame_plan", .module = host_art_frame_plan_mod },
            .{ .name = "atlas", .module = host_atlas_mod },
            .{ .name = "z2d", .module = host_z2d_mod },
            .{ .name = "device", .module = test_dev_mod },
        },
    });
    const coverflow_tests = addTest(b, test_step, optimize, .{
        .root = "src/launcher/rendering/coverflow_test.zig",
        .from = host_coverflow_mod,
        .step = .{ "coverflow-tests", "Run launcher coverflow host tests" },
        .run_name = "run coverflow_tests",
    });
    const host_dar_mod = hostModule(b, optimize, .{ .root = "src/launcher/runtime/dar.zig" });
    const host_fast_scroll_mod = hostModule(b, optimize, .{ .root = "src/launcher/runtime/fast_scroll.zig" });
    _ = addTest(b, test_step, optimize, .{
        .root = "src/launcher/runtime/scheduler_test.zig",
        .imports = &.{
            .{ .name = "device", .module = test_dev_mod },
            .{ .name = "input", .module = host_input_mod },
            .{ .name = "screen", .module = host_screen_mod },
            .{ .name = "browse", .module = host_browse_mod },
            .{ .name = "systems", .module = host_argon_mod },
            .{ .name = "input_dispatch", .module = host_input_dispatch_mod },
            .{ .name = "dar", .module = host_dar_mod },
            .{ .name = "fast_scroll", .module = host_fast_scroll_mod },
        },
        .step = .{ "run-scheduler_tests", "Run launcher scheduler host tests" },
        .run_name = "run scheduler_tests",
    });
    const host_chrome_layout_mod = modules.createLayout(b, b.graph.host, optimize);
    host_osd_mod.addImport("ui_layout", host_chrome_layout_mod);
    osd_tests.compile.root_module.addImport("ui_layout", host_chrome_layout_mod);
    video_tests.compile.root_module.addImport("ui_layout", host_chrome_layout_mod);
    save_state_menu_tests.compile.root_module.addImport("clock", host_clock_mod);
    save_state_menu_tests.compile.root_module.addImport("easing", host_easing_mod);
    save_state_menu_tests.compile.root_module.addImport("ui_layout", host_chrome_layout_mod);
    const host_footer_mod = hostModule(b, optimize, .{
        .root = "src/ui/footer.zig",
        .imports = &.{
            .{ .name = "ui_layout", .module = host_chrome_layout_mod },
            .{ .name = "device", .module = test_dev_mod },
            .{ .name = "z2d", .module = host_z2d_mod },
            .{ .name = "theme", .module = host_theme_mod },
            .{ .name = "atlas", .module = host_atlas_mod },
            .{ .name = "widgets", .module = host_widgets_mod },
            .{ .name = "ui", .module = host_ui_mod },
            .{ .name = "input_map", .module = host_input_map_mod },
        },
    });
    _ = addTest(b, test_step, optimize, .{
        .root = "src/ui/footer_test.zig",
        .from = host_footer_mod,
        .step = .{ "footer-tests", "Run launcher footer tests" },
    });
    save_state_menu_tests.compile.root_module.addImport("footer", host_footer_mod);
    save_state_menu_tests.compile.root_module.addImport("widgets", host_widgets_mod);
    save_state_menu_tests.compile.root_module.addImport("theme", host_theme_mod);
    save_state_menu_tests.compile.root_module.addImport("ui", host_ui_mod);
    const host_render_frame_mod = hostModule(b, optimize, .{
        .root = "src/launcher/rendering/render_frame.zig",
        .imports = &.{
            .{ .name = "z2d", .module = host_z2d_mod },
            .{ .name = "ui", .module = host_ui_mod },
            .{ .name = "art", .module = host_art_mod },
            .{ .name = "art_frame_plan", .module = host_art_frame_plan_mod },
            .{ .name = "art_worker", .module = host_art_worker_mod },
            .{ .name = "launcher_transition", .module = host_launcher_transition_mod },
            .{ .name = "ui_layout", .module = host_chrome_layout_mod },
        },
    });
    _ = addTest(b, test_step, optimize, .{
        .root = "src/launcher/rendering/render_frame_test.zig",
        .from = host_render_frame_mod,
        .step = .{ "render-frame-tests", "Run launcher render frame tests" },
    });

    const host_boot_mod = hostModule(b, optimize, .{
        .root = "src/launcher/runtime/boot.zig",
        .libc = true,
        .imports = &.{
            .{ .name = "device", .module = test_dev_mod },
            .{ .name = "toml", .module = platform_mod },
            .{ .name = "settings", .module = host_settings_mod },
            .{ .name = "theme", .module = host_theme_mod },
            .{ .name = "console_settings", .module = host_console_settings_mod },
            .{ .name = "systems", .module = host_argon_mod },
            .{ .name = "browse", .module = host_browse_mod },
            .{ .name = "game_launch", .module = host_game_launch_mod },
            .{ .name = "autosave", .module = host_autosave_mod },
            .{ .name = "screenshot", .module = host_screenshot_mod },
            .{ .name = "runner", .module = test_runner_mod },
            .{ .name = "osd", .module = host_osd_mod },
            .{ .name = "input_dispatch", .module = host_input_dispatch_mod },
            .{ .name = "screen", .module = host_screen_mod },
            .{ .name = "input_map", .module = host_input_map_mod },
            .{ .name = "view_mode", .module = host_view_mode_mod },
            .{ .name = "z2d", .module = host_z2d_mod },
            .{ .name = "atlas", .module = host_atlas_mod },
            .{ .name = "render_frame", .module = host_render_frame_mod },
            .{ .name = "log", .module = test_log_mod },
        },
    });
    _ = addTest(b, test_step, optimize, .{
        .root = "src/launcher/runtime/boot_test.zig",
        .from = host_boot_mod,
        .step = .{ "boot-tests", "Run launcher boot host tests" },
        .run_name = "run boot_tests",
    });

    const host_test_game_launch_mod = hostModule(b, optimize, .{
        .root = "src/launcher/testing/test_game_launch.zig",
        .imports = &.{
            .{ .name = "systems", .module = host_argon_mod },
            .{ .name = "autosave", .module = host_autosave_mod },
            .{ .name = "input_map", .module = host_input_map_mod },
            .{ .name = "osd", .module = host_osd_mod },
        },
    });

    const host_launch_runtime_mod = hostModule(b, optimize, .{
        .root = "src/launcher/runtime/launch_runtime.zig",
        .libc = true,
        .imports = &.{
            .{ .name = "systems", .module = host_argon_mod },
            .{ .name = "autosave", .module = host_autosave_mod },
            .{ .name = "boot", .module = host_boot_mod },
            .{ .name = "browse", .module = host_browse_mod },
            .{ .name = "game_launch", .module = host_test_game_launch_mod },
            .{ .name = "input_dispatch", .module = host_input_dispatch_mod },
            .{ .name = "input_map", .module = host_input_map_mod },
            .{ .name = "launcher_transition", .module = host_launcher_transition_mod },
            .{ .name = "osd", .module = host_osd_mod },
            .{ .name = "atlas", .module = host_atlas_mod },
            .{ .name = "pending_launch", .module = host_pending_launch_mod },
            .{ .name = "runner", .module = test_runner_mod },
            .{ .name = "screen", .module = host_screen_mod },
            .{ .name = "theme", .module = host_theme_mod },
            .{ .name = "tmpfs", .module = host_tmpfs_mod },
            .{ .name = "z2d", .module = host_z2d_mod },
            .{ .name = "log", .module = test_log_mod },
        },
    });
    _ = addTest(b, test_step, optimize, .{
        .root = "src/launcher/runtime/launch_runtime_test.zig",
        .from = host_launch_runtime_mod,
        .step = .{ "launch-runtime-tests", "Run launcher launch runtime host tests" },
        .run_name = "run launch_runtime_tests",
    });

    const host_scheduler_mod = hostModule(b, optimize, .{
        .root = "src/launcher/runtime/scheduler.zig",
        .imports = &.{
            .{ .name = "device", .module = test_dev_mod },
            .{ .name = "input", .module = host_input_mod },
            .{ .name = "screen", .module = host_screen_mod },
            .{ .name = "browse", .module = host_browse_mod },
            .{ .name = "systems", .module = host_argon_mod },
            .{ .name = "input_dispatch", .module = host_input_dispatch_mod },
            .{ .name = "dar", .module = host_dar_mod },
            .{ .name = "fast_scroll", .module = host_fast_scroll_mod },
        },
    });

    const host_art_schedule_mod = hostModule(b, optimize, .{
        .root = "src/launcher/runtime/art_schedule.zig",
        .libc = true,
        .imports = &.{
            .{ .name = "art", .module = host_art_mod },
            .{ .name = "art_worker", .module = host_art_worker_mod },
            .{ .name = "systems", .module = host_argon_mod },
            .{ .name = "autosave", .module = host_autosave_mod },
            .{ .name = "browse", .module = host_browse_mod },
            .{ .name = "console_settings", .module = host_console_settings_mod },
            .{ .name = "device", .module = test_dev_mod },
            .{ .name = "dar", .module = host_dar_mod },
            .{ .name = "fast_scroll", .module = host_fast_scroll_mod },
            .{ .name = "game_launch", .module = host_game_launch_mod },
            .{ .name = "input_dispatch", .module = host_input_dispatch_mod },
            .{ .name = "input_map", .module = host_input_map_mod },
            .{ .name = "log", .module = test_log_mod },
            .{ .name = "osd", .module = host_osd_mod },
            .{ .name = "atlas", .module = host_atlas_mod },
            .{ .name = "toml", .module = platform_mod },
            .{ .name = "scheduler", .module = host_scheduler_mod },
            .{ .name = "screen", .module = host_screen_mod },
            .{ .name = "settings", .module = host_settings_mod },
            .{ .name = "theme", .module = host_theme_mod },
            .{ .name = "tmpfs", .module = host_tmpfs_mod },
            .{ .name = "z2d", .module = host_z2d_mod },
        },
    });
    _ = addTest(b, test_step, optimize, .{
        .root = "src/launcher/runtime/art_schedule_test.zig",
        .from = host_art_schedule_mod,
        .step = .{ "art-schedule-tests", "Run launcher artwork scheduling host tests" },
        .run_name = "run art_schedule_tests",
    });

    const host_input_runtime_mod = hostModule(b, optimize, .{
        .root = "src/launcher/runtime/input_runtime.zig",
        .libc = true,
        .imports = &.{
            .{ .name = "boot", .module = host_boot_mod },
            .{ .name = "launch_runtime", .module = host_launch_runtime_mod },
            .{ .name = "device", .module = test_dev_mod },
            .{ .name = "z2d", .module = host_z2d_mod },
            .{ .name = "dev_screenshot", .module = host_dev_screenshot_mod },
            .{ .name = "dev_recording", .module = host_dev_recording_mod },
            .{ .name = "dev_recording", .module = host_dev_recording_mod },
            .{ .name = "input", .module = host_input_mod },
            .{ .name = "screen", .module = host_screen_mod },
            .{ .name = "browse", .module = host_browse_mod },
            .{ .name = "systems", .module = host_argon_mod },
            .{ .name = "input_dispatch", .module = host_input_dispatch_mod },
            .{ .name = "game_launch", .module = host_game_launch_mod },
            .{ .name = "pending_launch", .module = host_pending_launch_mod },
            .{ .name = "autosave", .module = host_autosave_mod },
            .{ .name = "theme", .module = host_theme_mod },
            .{ .name = "settings", .module = host_settings_mod },
            .{ .name = "console_settings", .module = host_console_settings_mod },
            .{ .name = "tmpfs", .module = host_tmpfs_mod },
            .{ .name = "osd", .module = host_osd_mod },
            .{ .name = "atlas", .module = host_atlas_mod },
            .{ .name = "input_map", .module = host_input_map_mod },
            .{ .name = "art_worker", .module = host_art_worker_mod },
            .{ .name = "dar", .module = host_dar_mod },
            .{ .name = "fast_scroll", .module = host_fast_scroll_mod },
            .{ .name = "launcher_transition", .module = host_launcher_transition_mod },
            .{ .name = "runner", .module = test_runner_mod },
            .{ .name = "toml", .module = platform_mod },
            .{ .name = "vol_brt", .module = host_vol_brt_mod },
            .{ .name = "device_notify", .module = host_device_notify_mod },
            .{ .name = "log", .module = test_log_mod },
            .{ .name = "scheduler", .module = host_scheduler_mod },
        },
    });
    _ = addTest(b, test_step, optimize, .{
        .root = "src/launcher/runtime/input_runtime_test.zig",
        .from = host_input_runtime_mod,
        .step = .{ "input-runtime-tests", "Run launcher input runtime host tests" },
        .run_name = "run input_runtime_tests",
    });

    const host_marquee_mod = hostModule(b, optimize, .{ .root = "src/launcher/rendering/marquee.zig" });
    const host_idle_mod = hostModule(b, optimize, .{ .root = "src/shared/idle.zig" });
    const host_list_rows_mod = hostModule(b, optimize, .{
        .root = "src/launcher/rendering/list_rows.zig",
        .imports = &.{
            .{ .name = "z2d", .module = host_z2d_mod },
            .{ .name = "render_frame", .module = host_render_frame_mod },
            .{ .name = "widgets", .module = host_widgets_mod },
            .{ .name = "atlas", .module = host_atlas_mod },
            .{ .name = "ui", .module = host_ui_mod },
            .{ .name = "input_dispatch", .module = host_input_dispatch_mod },
        },
    });
    const host_render_mod = hostModule(b, optimize, .{
        .root = "src/launcher/render_dispatch.zig",
        .libc = true,
        .imports = &.{
            .{ .name = "device", .module = test_dev_mod },
            .{ .name = "z2d", .module = host_z2d_mod },
            .{ .name = "ui", .module = host_ui_mod },
            .{ .name = "atlas", .module = host_atlas_mod },
            .{ .name = "widgets", .module = host_widgets_mod },
            .{ .name = "screen", .module = host_screen_mod },
            .{ .name = "coverflow", .module = host_coverflow_mod },
            .{ .name = "art_frame_plan", .module = host_art_frame_plan_mod },
            .{ .name = "marquee", .module = host_marquee_mod },
            .{ .name = "footer", .module = host_footer_mod },
            .{ .name = "input_dispatch", .module = host_input_dispatch_mod },
            .{ .name = "browse", .module = host_browse_mod },
            .{ .name = "art", .module = host_art_mod },
            .{ .name = "render_frame", .module = host_render_frame_mod },
            .{ .name = "list_rows", .module = host_list_rows_mod },
            .{ .name = "launcher_transition", .module = host_launcher_transition_mod },
        },
    });
    const host_chrome_mod = hostModule(b, optimize, .{
        .root = "src/launcher/rendering/chrome.zig",
        .imports = &.{
            .{ .name = "ui_layout", .module = host_chrome_layout_mod },
            .{ .name = "z2d", .module = host_z2d_mod },
            .{ .name = "ui", .module = host_ui_mod },
            .{ .name = "device", .module = test_dev_mod },
            .{ .name = "atlas", .module = host_atlas_mod },
            .{ .name = "blur", .module = host_blur_mod },
            .{ .name = "footer", .module = host_footer_mod },
            .{ .name = "input_map", .module = host_input_map_mod },
            .{ .name = "osd", .module = host_osd_mod },
            .{ .name = "tmpfs", .module = host_tmpfs_mod },
            .{ .name = "theme", .module = host_theme_mod },
            .{ .name = "screen", .module = host_screen_mod },
            .{ .name = "input_dispatch", .module = host_input_dispatch_mod },
            .{ .name = "render_dispatch", .module = host_render_mod },
        },
    });
    const host_lifecycle_mod = hostModule(b, optimize, .{ .root = "src/launcher/power/lifecycle.zig" });
    const host_daemon_mod = hostModule(b, optimize, .{
        .root = "src/launcher/power/daemon.zig",
        .imports = &.{
            .{ .name = "device", .module = test_dev_mod },
            .{ .name = "fb", .module = test_fb_mod },
            .{ .name = "vol_brt", .module = host_vol_brt_mod },
            .{ .name = "power", .module = host_power_mod },
            .{ .name = "lifecycle", .module = host_lifecycle_mod },
            .{ .name = "log", .module = test_log_mod },
        },
    });

    const frame_loop_tests = addTest(b, test_step, optimize, .{
        .root = "src/launcher/runtime/frame_loop_test.zig",
        .libc = true,
        .imports = &.{
            .{ .name = "easing", .module = host_easing_mod },
            .{ .name = "device", .module = test_dev_mod },
            .{ .name = "dev_screenshot", .module = host_dev_screenshot_mod },
            .{ .name = "dev_recording", .module = host_dev_recording_mod },
            .{ .name = "dev_recording", .module = host_dev_recording_mod },
            .{ .name = "fb", .module = host_fb_mod },
            .{ .name = "z2d", .module = host_z2d_mod },
            .{ .name = "atlas", .module = host_atlas_mod },
            .{ .name = "input", .module = host_input_mod },
            .{ .name = "input_dispatch", .module = host_input_dispatch_mod },
            .{ .name = "screen", .module = host_screen_mod },
            .{ .name = "render_dispatch", .module = host_render_mod },
            .{ .name = "render_frame", .module = host_render_frame_mod },
            .{ .name = "chrome", .module = host_chrome_mod },
            .{ .name = "footer", .module = host_footer_mod },
            .{ .name = "osd", .module = host_osd_mod },
            .{ .name = "idle", .module = host_idle_mod },
            .{ .name = "runner", .module = test_runner_mod },
            .{ .name = "control_ops_contract", .module = host_control_ops_contract_mod },
            .{ .name = "scheduler", .module = host_scheduler_mod },
            .{ .name = "input_runtime", .module = host_input_runtime_mod },
            .{ .name = "launch_runtime", .module = host_launch_runtime_mod },
            .{ .name = "art_schedule", .module = host_art_schedule_mod },
            .{ .name = "art_frame_plan", .module = host_art_frame_plan_mod },
            .{ .name = "cover_pool", .module = host_cover_pool_mod },
            .{ .name = "art_worker", .module = host_art_worker_mod },
            .{ .name = "boot", .module = host_boot_mod },
            .{ .name = "daemon", .module = host_daemon_mod },
            .{ .name = "flip_gfx_presenter", .module = host_flip_gfx_presenter_mod },
            .{ .name = "background_cache", .module = host_background_cache_mod },
            .{ .name = "tmpfs", .module = host_tmpfs_mod },
            .{ .name = "vol_brt", .module = host_vol_brt_mod },
            .{ .name = "backend", .module = test_backend_mod },
            .{ .name = "log", .module = test_log_mod },
        },
        .step = .{ "frame-loop-tests", "Run launcher frame loop host tests" },
        .run_name = "run frame_loop_tests",
    });

    const renderer_test_imports = &[_]std.Build.Module.Import{
        .{ .name = "device", .module = test_dev_mod },
        .{ .name = "art", .module = host_art_mod },
        .{ .name = "art_frame_plan", .module = host_art_frame_plan_mod },
        .{ .name = "z2d", .module = host_z2d_mod },
        .{ .name = "screen", .module = host_screen_mod },
        .{ .name = "browse", .module = host_browse_mod },
        .{ .name = "atlas", .module = host_atlas_mod },
        .{ .name = "input_dispatch", .module = host_input_dispatch_mod },
        .{ .name = "widgets", .module = host_widgets_mod },
        .{ .name = "render_frame", .module = host_render_frame_mod },
        .{ .name = "list_rows", .module = host_list_rows_mod },
        .{ .name = "marquee", .module = hostModule(b, optimize, .{ .root = "src/launcher/rendering/marquee.zig" }) },
        .{ .name = "coverflow", .module = host_coverflow_mod },
        .{ .name = "footer", .module = host_footer_mod },
        .{ .name = "ui", .module = host_ui_mod },
    };
    _ = addTest(b, test_step, optimize, .{
        .root = "src/launcher/rendering/list_rows_test.zig",
        .libc = true,
        .imports = renderer_test_imports,
        .run_name = "run list_rows_tests",
    });
    const rom_renderer_tests = b.addTest(.{
        .root_module = hostModule(b, optimize, .{ .root = "src/launcher/screens/rom_browse/render_test.zig", .libc = true, .imports = renderer_test_imports }),
    });
    const button_layout_renderer_tests = addTest(b, test_step, optimize, .{
        .root = "src/launcher/screens/button_layout/render_test.zig",
        .libc = true,
        .imports = renderer_test_imports,
        .run_name = "run button_layout_renderer_tests",
        .aggregate = false,
    });
    rom_renderer_tests.root_module.addImport("osd", host_osd_mod);
    const run_rom_renderer_tests = b.addRunArtifact(rom_renderer_tests);
    run_rom_renderer_tests.step.name = "run rom_renderer_tests";
    test_step.dependOn(&run_rom_renderer_tests.step);
    test_step.dependOn(&button_layout_renderer_tests.run.step);
    const run_renderer_tests_tls = b.step("run-renderer_tests", "Run launcher renderer host tests");
    run_renderer_tests_tls.dependOn(&coverflow_tests.run.step);
    run_renderer_tests_tls.dependOn(&run_rom_renderer_tests.step);
    run_renderer_tests_tls.dependOn(&button_layout_renderer_tests.run.step);

    const charging_layout_tests = addTest(b, test_step, optimize, .{
        .root = "src/launcher/power/charging_layout_test.zig",
        .imports = &.{.{ .name = "ui_layout", .module = host_chrome_layout_mod }},
    });
    const charging_layout_tests_step = b.step("charging-layout-tests", "Run charging geometry tests");
    charging_layout_tests_step.dependOn(&charging_layout_tests.run.step);
    const charging_render_tests = addTest(b, test_step, optimize, .{
        .root = "src/launcher/power/charging_render_test.zig",
        .imports = &.{
            .{ .name = "ui_layout", .module = host_chrome_layout_mod },
            .{ .name = "z2d", .module = host_z2d_mod },
            .{ .name = "atlas", .module = host_atlas_mod },
            .{ .name = "widgets", .module = host_widgets_mod },
            .{ .name = "device", .module = test_dev_mod },
        },
    });
    charging_layout_tests_step.dependOn(&charging_render_tests.run.step);

    _ = addTest(b, test_step, optimize, .{ .root = "src/shared/tmpfs_test.zig", .from = host_shared_tmpfs_mod });

    const art_suite = addTest(b, test_step, optimize, .{
        .root = "src/launcher/artwork/art_test.zig",
        .from = host_art_mod,
    });
    art_suite.compile.root_module.addImport("art", host_art_mod);

    const art_frame_plan_suite = addTest(b, test_step, optimize, .{
        .root = "src/launcher/rendering/art_frame_plan_test.zig",
        .from = host_art_frame_plan_mod,
    });
    art_frame_plan_suite.compile.root_module.addImport("art_frame_plan", host_art_frame_plan_mod);
    art_frame_plan_suite.compile.root_module.addImport("cover_pool", host_cover_pool_mod);
    art_frame_plan_suite.compile.root_module.addImport("art", host_art_mod);
    art_frame_plan_suite.compile.root_module.addImport("device", test_dev_mod);

    _ = addTest(b, test_step, optimize, .{ .root = "src/launcher/render_dispatch_test.zig", .from = host_render_mod });

    _ = addTest(b, test_step, optimize, .{ .root = "src/launcher/rendering/chrome_test.zig", .from = host_chrome_mod });

    const screen_suites_module = test_module.create(b, rom_renderer_tests.root_module, b.path("src/launcher/screens_test.zig"));
    screen_suites_module.addImport("osd", host_osd_mod);
    const screen_suites = b.addTest(.{ .root_module = screen_suites_module });
    const run_screen_suites = b.addRunArtifact(screen_suites);
    test_step.dependOn(&run_screen_suites.step);

    _ = addTest(b, test_step, optimize, .{
        .root = "src/launcher/testing/test_game_launch_test.zig",
        .from = host_test_game_launch_mod,
    });

    const charging_screen_module = test_module.create(b, frame_loop_tests.compile.root_module, b.path("src/launcher/power/charging_screen_test.zig"));
    charging_screen_module.addImport("ui_layout", host_chrome_layout_mod);
    charging_screen_module.addImport("widgets", host_widgets_mod);
    const charging_screen_suite = b.addTest(.{ .root_module = charging_screen_module });
    const run_charging_screen_suite = b.addRunArtifact(charging_screen_suite);
    test_step.dependOn(&run_charging_screen_suite.step);

    _ = addTest(b, test_step, optimize, .{
        .root = "src/ui/retained_card_test.zig",
        .step = .{ "run-retained_card_tests", "Run the retained-piece card compositor tests" },
    });

    _ = addTest(b, test_step, optimize, .{ .root = "src/ui/atlas_test.zig", .from = host_atlas_mod });

    _ = addTest(b, test_step, optimize, .{ .root = "src/ui/widgets_test.zig", .from = host_widgets_mod });

    const runner_tests = addTest(b, test_step, optimize, .{
        .root = "src/runner/runner_test.zig",
        .from = runner_control_tests.compile.root_module,
    });
    runner_tests.compile.root_module.addImport("log", test_log_mod);
    runner_tests.compile.root_module.addImport("runner_log", host_runner_log_mod);
    runner_tests.compile.root_module.addImport("libretro", host_libretro_mod);

    const rom_loader_tests = addTest(b, test_step, optimize, .{
        .root = "src/runner/rom/rom_loader_test.zig",
        .libc = true,
        .imports = &.{.{ .name = "archive_file", .module = host_archive_file_mod }},
        .step = .{ "rom-loader-tests", "Run core-free ROM loading tests" },
    });
    rom_loader_tests.compile.root_module.addIncludePath(b.path("vendor/libretro-common/include"));
    rom_loader_tests.compile.root_module.addImport("log", test_log_mod);
    rom_loader_tests.compile.root_module.addImport("runner_log", host_runner_log_mod);
    rom_loader_tests.compile.root_module.addImport("libretro", host_libretro_mod);

    const launch_prefetch_tests = addTest(b, test_step, optimize, .{
        .root = "src/runner/launch_prefetch_test.zig",
        .libc = true,
        .imports = &.{.{ .name = "archive_file", .module = host_archive_file_mod }},
        .step = .{ "launch-prefetch-tests", "Run launch prefetch worker tests" },
    });
    launch_prefetch_tests.compile.root_module.addIncludePath(b.path("vendor/libretro-common/include"));
    launch_prefetch_tests.compile.root_module.addImport("log", test_log_mod);
    launch_prefetch_tests.compile.root_module.addImport("runner_log", host_runner_log_mod);
    launch_prefetch_tests.compile.root_module.addImport("libretro", host_libretro_mod);

    const libretro_tests = addTest(b, test_step, optimize, .{
        .root = "src/runner/libretro.zig",
        .libc = true,
        .imports = &.{.{ .name = "runner_log", .module = host_runner_log_mod }},
    });
    libretro_tests.compile.root_module.addIncludePath(b.path("vendor/libretro-common/include"));

    const settings_card_module = test_module.create(b, save_state_menu_tests.compile.root_module, b.path("src/runner/settings_card_test.zig"));
    settings_card_module.addImport("input_map", host_input_map_mod);
    settings_card_module.addImport("libretro", host_libretro_mod);
    settings_card_module.addImport("runner_log", host_runner_log_mod);
    settings_card_module.addImport("runner_input", host_runner_input_mod);
    settings_card_module.addImport("console_settings", host_console_settings_mod);
    const settings_card_suite = b.addTest(.{ .root_module = settings_card_module });
    const run_settings_card_suite = b.addRunArtifact(settings_card_suite);
    b.step("runner-settings-card-tests", "Run runner settings card host tests").dependOn(&run_settings_card_suite.step);

    return .{ .aggregate = test_step, .device = test_dev_mod, .install_updater = install_host_updater };
}

/// Describes a module compiled for the host.
const ModuleSpec = struct {
    /// Module root path relative to the repository.
    root: []const u8,
    /// Names the module's imports.
    imports: []const std.Build.Module.Import = &.{},
    /// Links libc into the module.
    libc: bool = false,
    /// Compiles in Debug instead of the configured mode.
    debug: bool = false,
};

/// Creates a host module from a spec.
fn hostModule(b: *std.Build, optimize: std.builtin.OptimizeMode, spec: ModuleSpec) *std.Build.Module {
    return b.createModule(.{
        .root_source_file = b.path(spec.root),
        .target = b.graph.host,
        .optimize = if (spec.debug) .Debug else optimize,
        .link_libc = if (spec.libc) true else null,
        .imports = spec.imports,
    });
}

/// Describes one host test executable and the steps that run it.
const TestSpec = struct {
    /// Test root path relative to the repository.
    root: []const u8,
    /// Copies this module's settings and imports instead of building a fresh module.
    from: ?*std.Build.Module = null,
    /// Names the imports of a fresh module.
    imports: []const std.Build.Module.Import = &.{},
    /// Links libc into a fresh module.
    libc: bool = false,
    /// Compiles a fresh module in Debug instead of the configured mode.
    debug: bool = false,
    /// Names the optional standalone step and its description.
    step: ?[2][]const u8 = null,
    /// Overrides the run step's display name.
    run_name: ?[]const u8 = null,
    /// Adds the run step to the aggregate test step.
    aggregate: bool = true,
};

/// Holds the compile and run steps created for one test.
const AddedTest = struct {
    compile: *std.Build.Step.Compile,
    run: *std.Build.Step.Run,
};

/// Creates a host test and registers its run step as the spec directs.
fn addTest(b: *std.Build, test_step: *std.Build.Step, optimize: std.builtin.OptimizeMode, spec: TestSpec) AddedTest {
    const root = b.path(spec.root);
    const root_module = if (spec.from) |source|
        test_module.create(b, source, root)
    else
        hostModule(b, optimize, .{
            .root = spec.root,
            .imports = spec.imports,
            .libc = spec.libc,
            .debug = spec.debug,
        });
    const compile = b.addTest(.{ .root_module = root_module });
    const run = b.addRunArtifact(compile);
    if (spec.run_name) |name| run.step.name = name;
    if (spec.aggregate) test_step.dependOn(&run.step);
    if (spec.step) |decl| b.step(decl[0], decl[1]).dependOn(&run.step);
    return .{ .compile = compile, .run = run };
}

/// Checks every copy of the profile names outside Zig against the device list.
fn addDeviceRegistryTest(b: *std.Build, test_step: *std.Build.Step, optimize: std.builtin.OptimizeMode) void {
    const devices = comptime std.enums.values(modules.Device);
    var device_ids: [devices.len][]const u8 = undefined;
    var profile_ids: [devices.len][]const u8 = undefined;
    var start_scripts: [devices.len][]const u8 = undefined;
    for (devices, 0..) |device, index| {
        const profile = device_profiles.profileFor(device);
        device_ids[index] = profile.device_id;
        profile_ids[index] = profile.id;
        start_scripts[index] = profile.start_script orelse "";
    }
    const registry = b.addOptions();
    registry.addOption([]const []const u8, "device_ids", &device_ids);
    registry.addOption([]const []const u8, "profile_ids", &profile_ids);
    registry.addOption([]const []const u8, "start_scripts", &start_scripts);
    const added = addTest(b, test_step, optimize, .{
        .root = "tools/device_registry_test.zig",
        .debug = true,
        .imports = &.{.{ .name = "release_layout", .module = hostModule(b, optimize, .{ .root = "tools/release_layout.zig" }) }},
        .step = .{ "run-device_registry_tests", "Check every copy of the profile names lists every device" },
    });
    const root = added.compile.root_module;
    root.addOptions("device_registry", registry);
    // Anonymous imports make an edit to a checked file rerun the test.
    for ([_][2][]const u8{
        .{ "devices_toml", "bootstrap/devices.toml" },
        .{ "supervisor", "bootstrap/argon-supervisor" },
        .{ "verify_bundle", "tools/ci/verify_bundle.py" },
        .{ "dist_layout_test", "tools/ci/dist_layout_test.sh" },
    }) |file| root.addAnonymousImport(file[0], .{ .root_source_file = b.path(file[1]) });
    for (start_scripts) |script| {
        if (script.len != 0) root.addAnonymousImport(script, .{ .root_source_file = b.path(script) });
    }
}
