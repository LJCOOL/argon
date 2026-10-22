//! Registers host regression tests and simulated dependencies.

const std = @import("std");
const modules = @import("modules.zig");
const test_module = @import("test_module.zig");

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

    const host_ui_mod = b.createModule(.{
        .root_source_file = b.path("src/ui/ui.zig"),
        .target = b.graph.host,
        .optimize = optimize,
        .imports = &.{.{ .name = "z2d", .module = host_z2d_mod }},
    });

    const test_dev_mod = b.createModule(.{
        .root_source_file = b.path("src/devices/test_device.zig"),
        .target = b.graph.host,
        .optimize = optimize,
    });
    test_dev_mod.addImport("release_paths", b.createModule(.{ .root_source_file = b.path("src/shared/release_paths.zig"), .target = b.graph.host, .optimize = optimize, .link_libc = true }));

    const host_core_frame_mod = b.createModule(.{
        .root_source_file = b.path("src/shared/core_frame.zig"),
        .target = b.graph.host,
        .optimize = optimize,
    });

    const host_dev_screenshot_mod = b.createModule(.{
        .root_source_file = b.path("src/shared/dev_screenshot.zig"),
        .target = b.graph.host,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "device", .module = test_dev_mod },
            .{ .name = "z2d", .module = host_z2d_mod },
        },
    });

    const host_updater_exe = b.addExecutable(.{
        .name = "argon-update-host",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/updater/main.zig"),
            .target = b.graph.host,
            .optimize = optimize,
            .link_libc = true,
            .imports = &.{.{ .name = "device", .module = test_dev_mod }},
        }),
    });
    const install_host_updater = b.addInstallArtifact(host_updater_exe, .{});

    const test_step = b.step("test", "Run all host-side tests");
    const release_paths_tests = b.addTest(.{
        .root_module = b.createModule(.{ .root_source_file = b.path("src/shared/release_paths_test.zig"), .target = b.graph.host, .optimize = optimize, .link_libc = true }),
    });
    const run_release_paths_tests = b.addRunArtifact(release_paths_tests);
    test_step.dependOn(&run_release_paths_tests.step);
    const release_paths_tests_step = b.step("release-paths-tests", "Run active release path tests");
    release_paths_tests_step.dependOn(&run_release_paths_tests.step);

    const host_archive_file_mod = b.createModule(.{
        .root_source_file = b.path("src/shared/archive_file.zig"),
        .target = b.graph.host,
        .optimize = optimize,
        .link_libc = true,
    });
    const rom_zip_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/runner/rom_zip_test.zig"),
            .target = b.graph.host,
            .optimize = optimize,
            .link_libc = true,
            .imports = &.{.{ .name = "archive_file", .module = host_archive_file_mod }},
        }),
    });
    const run_rom_zip_tests = b.addRunArtifact(rom_zip_tests);
    test_step.dependOn(&run_rom_zip_tests.step);
    const rom_zip_tests_step = b.step("rom-zip-tests", "Run cartridge ZIP loading tests");
    rom_zip_tests_step.dependOn(&run_rom_zip_tests.step);

    const ds_native_tests = b.addTest(.{ .root_module = b.createModule(.{
        .root_source_file = b.path("src/runner/ds_native_video.zig"),
        .target = b.graph.host,
        .optimize = .Debug,
    }) });
    test_step.dependOn(&b.addRunArtifact(ds_native_tests).step);

    const ds_clock_tests = b.addTest(.{ .root_module = b.createModule(.{
        .root_source_file = b.path("src/devices/flip_cpu_clock_test.zig"),
        .target = b.graph.host,
        .optimize = .Debug,
    }) });
    test_step.dependOn(&b.addRunArtifact(ds_clock_tests).step);

    const panel_order_tests = b.addTest(.{ .root_module = b.createModule(.{
        .root_source_file = b.path("src/devices/panel_order_test.zig"),
        .target = b.graph.host,
        .optimize = .Debug,
    }) });
    test_step.dependOn(&b.addRunArtifact(panel_order_tests).step);

    const audio_periods_tests = b.addTest(.{ .root_module = b.createModule(.{
        .root_source_file = b.path("src/runner/audio_periods_test.zig"),
        .target = b.graph.host,
        .optimize = .Debug,
    }) });
    test_step.dependOn(&b.addRunArtifact(audio_periods_tests).step);

    const test_device_tests = b.addTest(.{ .root_module = test_dev_mod });
    test_step.dependOn(&b.addRunArtifact(test_device_tests).step);

    const core_frame_tests = b.addTest(.{ .root_module = test_module.create(b, host_core_frame_mod, b.path("src/shared/core_frame_test.zig")) });
    const run_core_frame_tests = b.addRunArtifact(core_frame_tests);
    run_core_frame_tests.step.name = "run core_frame_tests";
    test_step.dependOn(&run_core_frame_tests.step);
    const core_frame_tests_step = b.step("core-frame-tests", "Run native core-frame record tests");
    core_frame_tests_step.dependOn(&run_core_frame_tests.step);

    const dev_screenshot_tests = b.addTest(.{ .root_module = test_module.create(b, host_dev_screenshot_mod, b.path("src/shared/dev_screenshot_test.zig")) });
    const run_dev_screenshot_tests = b.addRunArtifact(dev_screenshot_tests);
    run_dev_screenshot_tests.step.name = "run dev_screenshot_tests";
    test_step.dependOn(&run_dev_screenshot_tests.step);
    const dev_screenshot_tests_step = b.step("dev-screenshot-tests", "Run development screenshot service tests");
    dev_screenshot_tests_step.dependOn(&run_dev_screenshot_tests.step);

    const settings_snapshot_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/runner/settings_snapshot_test.zig"),
            .target = b.graph.host,
            .optimize = optimize,
        }),
    });
    const run_settings_snapshot_tests = b.addRunArtifact(settings_snapshot_tests);
    test_step.dependOn(&run_settings_snapshot_tests.step);
    const settings_snapshot_tests_step = b.step("settings-snapshot-tests", "Run settings snapshot transition tests");
    settings_snapshot_tests_step.dependOn(&run_settings_snapshot_tests.step);

    const frame_benchmark_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/runner/frame_benchmark_test.zig"),
            .target = b.graph.host,
            .optimize = optimize,
        }),
    });
    const run_frame_benchmark_tests = b.addRunArtifact(frame_benchmark_tests);
    test_step.dependOn(&run_frame_benchmark_tests.step);
    const frame_benchmark_tests_step = b.step("frame-benchmark-tests", "Run frame benchmark accounting tests");
    frame_benchmark_tests_step.dependOn(&run_frame_benchmark_tests.step);

    const audio_perf_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/runner/audio_perf_test.zig"),
            .target = b.graph.host,
            .optimize = optimize,
        }),
    });
    const run_audio_perf_tests = b.addRunArtifact(audio_perf_tests);
    test_step.dependOn(&run_audio_perf_tests.step);
    const audio_perf_tests_step = b.step("audio-perf-tests", "Run atomic audio performance counter tests");
    audio_perf_tests_step.dependOn(&run_audio_perf_tests.step);

    const updater_cli_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/updater/main_test.zig"),
            .target = b.graph.host,
            .optimize = optimize,
            .imports = &.{.{ .name = "device", .module = test_dev_mod }},
        }),
    });
    const run_updater_cli_tests = b.addRunArtifact(updater_cli_tests);
    test_step.dependOn(&run_updater_cli_tests.step);
    const updater_cli_tests_step = b.step("updater-cli-tests", "Run native updater CLI mapping tests");
    updater_cli_tests_step.dependOn(&run_updater_cli_tests.step);

    const lifecycle_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/launcher/power/lifecycle_test.zig"),
            .target = b.graph.host,
            .optimize = optimize,
        }),
    });
    const run_lifecycle_tests = b.addRunArtifact(lifecycle_tests);
    test_step.dependOn(&run_lifecycle_tests.step);
    const lifecycle_tests_step = b.step("lifecycle-tests", "Run launcher lifecycle policy tests");
    lifecycle_tests_step.dependOn(&run_lifecycle_tests.step);

    const host_launcher_transition_mod = b.createModule(.{
        .root_source_file = b.path("src/launcher/runtime/transition.zig"),
        .target = b.graph.host,
        .optimize = optimize,
    });

    const transition_tests = b.addTest(.{
        .root_module = test_module.create(b, host_launcher_transition_mod, b.path("src/launcher/runtime/transition_test.zig")),
    });
    const run_transition_tests = b.addRunArtifact(transition_tests);
    test_step.dependOn(&run_transition_tests.step);
    const transition_tests_step = b.step("transition-tests", "Run launcher transition timing tests");
    transition_tests_step.dependOn(&run_transition_tests.step);

    const updater_tests = b.addSystemCommand(&.{ "sh", "bootstrap/updater_test.sh" });
    const updater_tests_step = b.step("updater-tests", "Run bootstrap supervisor shell tests");
    updater_tests_step.dependOn(&updater_tests.step);

    const version_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/updater/version_tests.zig"),
            .target = b.graph.host,
            .optimize = optimize,
        }),
    });
    version_tests.root_module.addImport("device", test_dev_mod);
    const run_version_tests = b.addRunArtifact(version_tests);
    test_step.dependOn(&run_version_tests.step);
    const version_tests_step = b.step("version-tests", "Run updater version and path contract tests");
    version_tests_step.dependOn(&run_version_tests.step);

    const zip_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/updater/zip_test.zig"),
            .target = b.graph.host,
            .optimize = optimize,
        }),
    });
    modules.addUpdaterFsCompat(b, zip_tests.root_module);
    zip_tests.root_module.addImport("device", test_dev_mod);
    const run_zip_tests = b.addRunArtifact(zip_tests);
    test_step.dependOn(&run_zip_tests.step);
    const zip_tests_step = b.step("zip-tests", "Run streaming updater ZIP tests");
    zip_tests_step.dependOn(&run_zip_tests.step);

    const manifest_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/updater/manifest_test.zig"),
            .target = b.graph.host,
            .optimize = optimize,
        }),
    });
    modules.addUpdaterFsCompat(b, manifest_tests.root_module);
    manifest_tests.root_module.addImport("device", test_dev_mod);
    const run_manifest_tests = b.addRunArtifact(manifest_tests);
    test_step.dependOn(&run_manifest_tests.step);
    const manifest_tests_step = b.step("manifest-tests", "Run updater manifest validation tests");
    manifest_tests_step.dependOn(&run_manifest_tests.step);

    const updater_fs_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/updater/fs_compat_test.zig"),
            .target = b.graph.host,
            .optimize = optimize,
        }),
    });
    modules.addUpdaterFsCompat(b, updater_fs_tests.root_module);
    const run_updater_fs_tests = b.addRunArtifact(updater_fs_tests);
    test_step.dependOn(&run_updater_fs_tests.step);
    const updater_fs_tests_step = b.step("updater-fs-tests", "Run updater filesystem compatibility tests");
    updater_fs_tests_step.dependOn(&run_updater_fs_tests.step);

    const host_display_effect_mod = b.createModule(.{
        .root_source_file = b.path("src/ui/display_effect.zig"),
        .target = b.graph.host,
        .optimize = optimize,
    });

    const display_effect_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/ui/display_effect_test.zig"),
            .target = b.graph.host,
            .optimize = optimize,
        }),
    });
    const run_display_effect_tests = b.addRunArtifact(display_effect_tests);
    test_step.dependOn(&run_display_effect_tests.step);
    const display_effect_tests_step = b.step("display-effect-tests", "Run display effect tests");
    display_effect_tests_step.dependOn(&run_display_effect_tests.step);

    const ui_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/ui/ui_test.zig"),
            .target = b.graph.host,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "ui", .module = host_ui_mod },
                .{ .name = "z2d", .module = host_z2d_mod },
            },
        }),
    });
    const run_ui_tests = b.addRunArtifact(ui_tests);
    test_step.dependOn(&run_ui_tests.step);
    const ui_tests_step = b.step("ui-tests", "Run shared UI tests");
    ui_tests_step.dependOn(&run_ui_tests.step);

    const marquee_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/launcher/rendering/marquee_test.zig"),
            .target = b.graph.host,
            .optimize = optimize,
        }),
    });
    const run_marquee_tests = b.addRunArtifact(marquee_tests);
    test_step.dependOn(&run_marquee_tests.step);

    const dar_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/launcher/runtime/dar_test.zig"),
            .target = b.graph.host,
            .optimize = optimize,
        }),
    });
    const run_dar_tests = b.addRunArtifact(dar_tests);
    run_dar_tests.step.name = "run dar_tests";
    test_step.dependOn(&run_dar_tests.step);

    const run_dar_tests_tls = b.step("run-dar_tests", "Run the dar.zig host tests (DAR ramp state machine)");
    run_dar_tests_tls.dependOn(&run_dar_tests.step);

    const fast_scroll_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/launcher/runtime/fast_scroll_test.zig"),
            .target = b.graph.host,
            .optimize = optimize,
        }),
    });
    const run_fast_scroll_tests = b.addRunArtifact(fast_scroll_tests);
    run_fast_scroll_tests.step.name = "run fast_scroll_tests";
    test_step.dependOn(&run_fast_scroll_tests.step);
    const fast_scroll_tests_step = b.step("fast-scroll-tests", "Run launcher fast-scroll host tests");
    fast_scroll_tests_step.dependOn(&run_fast_scroll_tests.step);

    const toml_tests = b.addTest(.{
        .root_module = test_module.create(b, modules.createToml(b, b.graph.host, optimize), b.path("src/config/toml_test.zig")),
    });
    const run_toml_tests = b.addRunArtifact(toml_tests);
    test_step.dependOn(&run_toml_tests.step);

    const display_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/launcher/library/display_test.zig"),
            .target = b.graph.host,
            .optimize = optimize,
        }),
    });
    const run_display_tests = b.addRunArtifact(display_tests);
    test_step.dependOn(&run_display_tests.step);

    test_dev_mod.addImport("build_options", build_options.createModule());

    const test_backend_mod = b.createModule(.{
        .root_source_file = b.path("src/devices/test_backend.zig"),
        .target = b.graph.host,
        .optimize = optimize,
    });

    const test_fb_mod = b.createModule(.{
        .root_source_file = b.path("src/devices/test_fb.zig"),
        .target = b.graph.host,
        .optimize = optimize,
    });

    const host_vol_brt_mod = b.createModule(.{
        .root_source_file = b.path("src/shared/vol_brt.zig"),
        .target = b.graph.host,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "device", .module = test_dev_mod },

            .{ .name = "backend", .module = test_backend_mod },
        },
    });

    const host_power_mod = b.createModule(.{
        .root_source_file = b.path("src/launcher/power/power.zig"),
        .target = b.graph.host,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "device", .module = test_dev_mod },
            .{ .name = "fb", .module = test_fb_mod },
            .{ .name = "vol_brt", .module = host_vol_brt_mod },
        },
    });

    const theme_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/ui/theme_test.zig"),
            .target = b.graph.host,
            .optimize = optimize,
        }),
    });
    theme_tests.root_module.addImport("toml", platform_mod);
    theme_tests.root_module.addImport("device", test_dev_mod);
    const run_theme_tests = b.addRunArtifact(theme_tests);
    test_step.dependOn(&run_theme_tests.step);

    const host_atlas_mod = b.createModule(.{
        .root_source_file = b.path("src/ui/atlas.zig"),
        .target = b.graph.host,
        .optimize = optimize,
    });
    host_atlas_mod.addImport("device", test_dev_mod);
    host_atlas_mod.addImport("z2d", host_z2d_mod);

    const host_fb_mod = b.createModule(.{
        .root_source_file = b.path("src/platform/fb.zig"),
        .target = b.graph.host,
        .optimize = optimize,
    });

    const fb_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/platform/fb_test.zig"),
            .target = b.graph.host,
            .optimize = optimize,
        }),
    });
    const run_fb_tests = b.addRunArtifact(fb_tests);
    run_fb_tests.step.name = "run fb_tests";
    test_step.dependOn(&run_fb_tests.step);
    const fb_tests_step = b.step("fb-tests", "Run framebuffer worker host tests");
    fb_tests_step.dependOn(&run_fb_tests.step);

    const host_updater_paths_mod = b.createModule(.{
        .root_source_file = b.path("src/updater/paths.zig"),
        .target = b.graph.host,
        .optimize = optimize,
    });

    const host_updater_transaction_mod = b.createModule(.{
        .root_source_file = b.path("src/updater/profile_transaction.zig"),
        .target = b.graph.host,
        .optimize = optimize,
        .imports = &.{.{ .name = "paths.zig", .module = host_updater_paths_mod }},
    });
    modules.addUpdaterFsCompat(b, host_updater_transaction_mod);

    const host_theme_mod = b.createModule(.{
        .root_source_file = b.path("src/ui/theme.zig"),
        .target = b.graph.host,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "toml", .module = platform_mod },
            .{ .name = "device", .module = test_dev_mod },
        },
    });

    const host_updater_layout_mod = modules.createLayout(b, b.graph.host, optimize);
    const host_updater_ui_mod = b.createModule(.{
        .root_source_file = b.path("src/updater/ui.zig"),
        .target = b.graph.host,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "device", .module = test_dev_mod },
            .{ .name = "transaction", .module = host_updater_transaction_mod },
            .{ .name = "ui", .module = host_ui_mod },
            .{ .name = "atlas", .module = host_atlas_mod },
            .{ .name = "z2d", .module = host_z2d_mod },
            .{ .name = "fb", .module = host_fb_mod },
            .{ .name = "ui_layout", .module = host_updater_layout_mod },
            .{ .name = "settings", .module = b.createModule(.{ .root_source_file = b.path("src/config/settings.zig"), .target = b.graph.host, .optimize = optimize, .imports = &.{ .{ .name = "device", .module = test_dev_mod }, .{ .name = "toml", .module = platform_mod } } }) },
        },
    });

    const updater_ui_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/updater/ui_test.zig"),
            .target = b.graph.host,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "updater_ui", .module = host_updater_ui_mod },
                .{ .name = "updater_transaction", .module = host_updater_transaction_mod },
                .{ .name = "atlas", .module = host_atlas_mod },
                .{ .name = "z2d", .module = host_z2d_mod },
                .{ .name = "ui_layout", .module = host_updater_layout_mod },
            },
        }),
    });
    const run_updater_ui_tests = b.addRunArtifact(updater_ui_tests);
    test_step.dependOn(&run_updater_ui_tests.step);
    const updater_ui_tests_step = b.step("updater-ui-tests", "Run updater progress UI tests");
    updater_ui_tests_step.dependOn(&run_updater_ui_tests.step);

    host_updater_exe.root_module.addImport("transaction", host_updater_transaction_mod);
    host_updater_exe.root_module.addImport("paths.zig", host_updater_paths_mod);
    host_updater_exe.root_module.addImport("updater_ui", host_updater_ui_mod);
    updater_cli_tests.root_module.addImport("transaction", host_updater_transaction_mod);
    updater_cli_tests.root_module.addImport("paths.zig", host_updater_paths_mod);
    updater_cli_tests.root_module.addImport("updater_ui", host_updater_ui_mod);

    const host_blur_mod = b.createModule(.{
        .root_source_file = b.path("src/ui/blur.zig"),
        .target = b.graph.host,
        .optimize = optimize,
        .imports = &.{.{ .name = "z2d", .module = host_z2d_mod }},
    });

    const host_widgets_mod = b.createModule(.{
        .root_source_file = b.path("src/ui/widgets.zig"),
        .target = b.graph.host,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "z2d", .module = host_z2d_mod },
            .{ .name = "atlas", .module = host_atlas_mod },
            .{ .name = "ui", .module = host_ui_mod },
        },
    });
    ui_tests.root_module.addImport("atlas", host_atlas_mod);
    ui_tests.root_module.addImport("widgets", host_widgets_mod);

    const host_settings_mod = b.createModule(.{
        .root_source_file = b.path("src/config/settings.zig"),
        .target = b.graph.host,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "device", .module = test_dev_mod },
            .{ .name = "toml", .module = platform_mod },
        },
    });

    const host_osd_mod = b.createModule(.{
        .root_source_file = b.path("src/ui/osd.zig"),
        .target = b.graph.host,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "z2d", .module = host_z2d_mod },
            .{ .name = "atlas", .module = host_atlas_mod },
            .{ .name = "ui", .module = host_ui_mod },
            .{ .name = "widgets", .module = host_widgets_mod },
            .{ .name = "display_effect", .module = host_display_effect_mod },
            .{ .name = "device", .module = test_dev_mod },
        },
    });

    const host_flip_gfx_backend_mod = b.createModule(.{
        .root_source_file = b.path("src/platform/flip_gfx_backend.zig"),
        .target = b.graph.host,
        .optimize = optimize,
        .link_libc = true,
    });
    host_flip_gfx_backend_mod.addImport("device", test_dev_mod);
    const host_flip_gfx_presenter_mod = b.createModule(.{
        .root_source_file = b.path("src/launcher/rendering/flip_gfx_presenter.zig"),
        .target = b.graph.host,
        .optimize = optimize,
        .link_libc = true,
        .imports = &.{
            .{ .name = "device", .module = test_dev_mod },
            .{ .name = "fb", .module = host_fb_mod },
            .{ .name = "flip_gfx_backend", .module = host_flip_gfx_backend_mod },
            .{ .name = "z2d", .module = host_z2d_mod },
        },
    });

    test_dev_mod.addImport("flip_gfx_backend", host_flip_gfx_backend_mod);
    test_dev_mod.addImport("flip_gfx_presenter", host_flip_gfx_presenter_mod);
    const host_flip_gfx_queue_mod = b.createModule(.{
        .root_source_file = b.path("src/runner/flip_gfx_queue.zig"),
        .target = b.graph.host,
        .optimize = optimize,
    });
    const host_source_lease_mod = b.createModule(.{
        .root_source_file = b.path("src/runner/source_lease.zig"),
        .target = b.graph.host,
        .optimize = optimize,
    });
    for ([_]*std.Build.Module{ host_flip_gfx_queue_mod, host_source_lease_mod }) |subject_mod| {
        const subject_tests = b.addTest(.{ .root_module = subject_mod });
        test_step.dependOn(&b.addRunArtifact(subject_tests).step);
    }
    const host_flip_gfx_mod = b.createModule(.{
        .root_source_file = b.path("src/runner/flip_gfx.zig"),
        .target = b.graph.host,
        .optimize = optimize,
        .link_libc = true,
        .imports = &.{
            .{ .name = "flip_gfx_queue", .module = host_flip_gfx_queue_mod },
            .{ .name = "source_lease", .module = host_source_lease_mod },
            .{ .name = "display_effect", .module = host_display_effect_mod },
            .{ .name = "flip_gfx_backend", .module = host_flip_gfx_backend_mod },
            .{ .name = "device", .module = test_dev_mod },
            .{ .name = "fb", .module = host_fb_mod },
        },
    });
    test_dev_mod.addImport("flip_gfx", host_flip_gfx_mod);
    const host_audio_periods_mod = b.createModule(.{
        .root_source_file = b.path("src/runner/audio_periods.zig"),
        .target = b.graph.host,
        .optimize = optimize,
    });
    const host_flip_ao_mod = b.createModule(.{
        .root_source_file = b.path("src/runner/flip_ao.zig"),
        .target = b.graph.host,
        .optimize = optimize,
        .link_libc = true,
    });
    host_flip_ao_mod.addImport("audio_periods", host_audio_periods_mod);
    test_dev_mod.addImport("flip_ao", host_flip_ao_mod);

    const flip_gfx_presenter_tests = b.addTest(.{ .root_module = test_module.create(b, host_flip_gfx_presenter_mod, b.path("src/launcher/rendering/flip_gfx_presenter_test.zig")) });
    const run_flip_gfx_presenter_tests = b.addRunArtifact(flip_gfx_presenter_tests);
    run_flip_gfx_presenter_tests.step.name = "run flip_gfx_presenter_tests";
    const flip_gfx_presenter_tests_step = b.step("launcher-mi-gfx-presenter-tests", "Run launcher MI GFX presenter host tests");
    flip_gfx_presenter_tests_step.dependOn(&run_flip_gfx_presenter_tests.step);
    test_step.dependOn(&run_flip_gfx_presenter_tests.step);

    const test_libretro_mod = b.createModule(.{
        .root_source_file = b.path("src/runner/test_libretro.zig"),
        .target = b.graph.host,
        .optimize = optimize,
    });
    const test_log_mod = b.createModule(.{
        .root_source_file = b.path("src/devices/test_log.zig"),
        .target = b.graph.host,
        .optimize = optimize,
    });
    host_flip_gfx_presenter_mod.addImport("log", test_log_mod);
    flip_gfx_presenter_tests.root_module.addImport("log", test_log_mod);
    flip_gfx_presenter_tests.root_module.addImport("flip_gfx_presenter", host_flip_gfx_presenter_mod);

    const video_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/runner/video_test.zig"),
            .target = b.graph.host,
            .optimize = optimize,
            .link_libc = true,
            .imports = &.{
                .{ .name = "device", .module = test_dev_mod },
                .{ .name = "dev_screenshot", .module = host_dev_screenshot_mod },
                .{ .name = "fb", .module = host_fb_mod },
                .{ .name = "z2d", .module = host_z2d_mod },
                .{ .name = "osd", .module = host_osd_mod },
                .{ .name = "display_effect", .module = host_display_effect_mod },
                .{ .name = "flip_gfx_backend", .module = host_flip_gfx_backend_mod },
                .{ .name = "core_frame", .module = host_core_frame_mod },
            },
        }),
    });
    video_tests.root_module.addIncludePath(b.path("vendor/libretro-common/include"));
    video_tests.root_module.addIncludePath(b.path("src/runner"));
    video_tests.root_module.addIncludePath(b.path("src/launcher/artwork"));
    video_tests.root_module.addCSourceFile(.{
        .file = b.path("src/runner/scale_neon.c"),
        .flags = &.{ "-std=c11", "-O3" },
    });
    video_tests.root_module.addCSourceFile(.{
        .file = b.path("src/launcher/artwork/stb_image_impl.c"),
        .flags = &.{"-std=c99"},
    });
    const run_video_tests = b.addRunArtifact(video_tests);
    run_video_tests.step.name = "run video_tests";
    const video_tests_step = b.step("video-tests", "Run runner video host tests");
    video_tests_step.dependOn(&run_video_tests.step);

    const save_state_menu_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/runner/save_state_menu_test.zig"),
            .target = b.graph.host,
            .optimize = optimize,
            .link_libc = true,
            .imports = &.{
                .{ .name = "device", .module = test_dev_mod },
                .{ .name = "core_frame", .module = host_core_frame_mod },
                .{ .name = "libretro", .module = test_libretro_mod },
                .{ .name = "log", .module = test_log_mod },
                .{ .name = "dev_screenshot", .module = host_dev_screenshot_mod },
                .{ .name = "fb", .module = host_fb_mod },
                .{ .name = "z2d", .module = host_z2d_mod },
                .{ .name = "osd", .module = host_osd_mod },
                .{ .name = "display_effect", .module = host_display_effect_mod },
                .{ .name = "flip_gfx_backend", .module = host_flip_gfx_backend_mod },
                .{ .name = "vol_brt", .module = host_vol_brt_mod },
                .{ .name = "atlas", .module = host_atlas_mod },
            },
        }),
    });
    save_state_menu_tests.root_module.addIncludePath(b.path("vendor/libretro-common/include"));
    save_state_menu_tests.root_module.addIncludePath(b.path("src/runner"));
    save_state_menu_tests.root_module.addIncludePath(b.path("src/launcher/artwork"));
    save_state_menu_tests.root_module.addCSourceFile(.{
        .file = b.path("src/runner/scale_neon.c"),
        .flags = &.{ "-std=c11", "-O3" },
    });
    save_state_menu_tests.root_module.addCSourceFile(.{
        .file = b.path("src/launcher/artwork/stb_image_impl.c"),
        .flags = &.{"-std=c99"},
    });
    const run_save_state_menu_tests = b.addRunArtifact(save_state_menu_tests);
    run_save_state_menu_tests.step.name = "run save_state_menu_tests";
    test_step.dependOn(&run_save_state_menu_tests.step);
    const save_state_menu_tests_step = b.step("save-state-menu-tests", "Run in-runner Save States menu tests");
    save_state_menu_tests_step.dependOn(&run_save_state_menu_tests.step);

    const flip_gfx_backend_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/platform/flip_gfx_backend_test.zig"),
            .target = b.graph.host,
            .optimize = optimize,
            .link_libc = true,
            .imports = &.{.{ .name = "flip_gfx_backend", .module = host_flip_gfx_backend_mod }},
        }),
    });
    const run_flip_gfx_backend_tests = b.addRunArtifact(flip_gfx_backend_tests);
    run_flip_gfx_backend_tests.step.name = "run flip_gfx_backend_tests";
    test_step.dependOn(&run_flip_gfx_backend_tests.step);

    const flip_gfx_backend_tests_step = b.step("mi-gfx-backend-tests", "Run shared MI GFX backend contract tests");
    flip_gfx_backend_tests_step.dependOn(&run_flip_gfx_backend_tests.step);

    const flip_gfx_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/runner/flip_gfx_test.zig"),
            .target = b.graph.host,
            .optimize = optimize,
            .link_libc = true,
            .imports = &.{
                .{ .name = "flip_gfx", .module = host_flip_gfx_mod },
                .{ .name = "display_effect", .module = host_display_effect_mod },
                .{ .name = "flip_gfx_backend", .module = host_flip_gfx_backend_mod },
                .{ .name = "device", .module = test_dev_mod },
                .{ .name = "fb", .module = host_fb_mod },
            },
        }),
    });
    const run_flip_gfx_tests = b.addRunArtifact(flip_gfx_tests);
    run_flip_gfx_tests.step.name = "run flip_gfx_tests";
    test_step.dependOn(&run_flip_gfx_tests.step);
    const flip_gfx_tests_step = b.step("mi-gfx-tests", "Run MI_GFX ABI contract tests");
    flip_gfx_tests_step.dependOn(&run_flip_gfx_tests.step);

    host_power_mod.addImport("settings", host_settings_mod);
    host_settings_mod.addImport("osd", host_osd_mod);
    host_settings_mod.addImport("display_effect", host_display_effect_mod);

    host_vol_brt_mod.addImport("log", test_log_mod);

    const osd_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/ui/osd_test.zig"),
            .target = b.graph.host,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "z2d", .module = host_z2d_mod },
                .{ .name = "atlas", .module = host_atlas_mod },
                .{ .name = "ui", .module = host_ui_mod },
                .{ .name = "widgets", .module = host_widgets_mod },
                .{ .name = "display_effect", .module = host_display_effect_mod },
                .{ .name = "device", .module = test_dev_mod },
            },
        }),
    });
    const run_osd_tests = b.addRunArtifact(osd_tests);
    test_step.dependOn(&run_osd_tests.step);
    const osd_tests_step = b.step("osd-tests", "Run shared OSD tests");
    osd_tests_step.dependOn(&run_osd_tests.step);

    const console_settings_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/launcher/library/console_settings_test.zig"),
            .target = b.graph.host,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "device", .module = test_dev_mod },
                .{ .name = "toml", .module = platform_mod },
                .{ .name = "osd", .module = host_osd_mod },
                .{ .name = "settings", .module = host_settings_mod },
                .{ .name = "display_effect", .module = host_display_effect_mod },
            },
        }),
    });
    const run_console_settings_tests = b.addRunArtifact(console_settings_tests);
    test_step.dependOn(&run_console_settings_tests.step);

    const argon_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/launcher/library/systems_test.zig"),
            .target = b.graph.host,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "toml", .module = platform_mod },
                .{ .name = "device", .module = test_dev_mod },
            },
        }),
    });
    const run_argon_tests = b.addRunArtifact(argon_tests);
    test_step.dependOn(&run_argon_tests.step);

    const input_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/input/input_test.zig"),
            .target = b.graph.host,
            .optimize = optimize,
            .imports = &.{.{ .name = "device", .module = test_dev_mod }},
        }),
    });
    const run_input_tests = b.addRunArtifact(input_tests);
    test_step.dependOn(&run_input_tests.step);
    const input_tests_step = b.step("input-tests", "Run launcher input host tests");
    input_tests_step.dependOn(&run_input_tests.step);

    const signal_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/runner/signal_test.zig"),
            .target = b.graph.host,
            .optimize = optimize,
            .link_libc = true,
        }),
    });
    const run_signal_tests = b.addRunArtifact(signal_tests);
    test_step.dependOn(&run_signal_tests.step);

    const savestate_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/runner/savestate_test.zig"),
            .target = b.graph.host,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "libretro", .module = test_libretro_mod },
                .{ .name = "log", .module = test_log_mod },
                .{ .name = "device", .module = test_dev_mod },
                .{ .name = "core_frame", .module = host_core_frame_mod },
            },
        }),
    });
    const run_savestate_tests = b.addRunArtifact(savestate_tests);
    run_savestate_tests.step.name = "run savestate_tests";
    test_step.dependOn(&run_savestate_tests.step);
    const savestate_tests_step = b.step("savestate-tests", "Run runner savestate persistence tests");
    savestate_tests_step.dependOn(&run_savestate_tests.step);

    const audio_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/runner/audio_ctl_test.zig"),
            .target = b.graph.host,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "backend", .module = test_backend_mod },
                .{ .name = "log", .module = test_log_mod },
            },
        }),
    });
    const run_audio_tests = b.addRunArtifact(audio_tests);
    test_step.dependOn(&run_audio_tests.step);

    const idle_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/shared/idle_test.zig"),
            .target = b.graph.host,
            .optimize = optimize,
        }),
    });
    const run_idle_tests = b.addRunArtifact(idle_tests);
    test_step.dependOn(&run_idle_tests.step);

    const ff_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/runner/ff_test.zig"),
            .target = b.graph.host,
            .optimize = optimize,
        }),
    });
    const run_ff_tests = b.addRunArtifact(ff_tests);
    test_step.dependOn(&run_ff_tests.step);

    const daemon_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/launcher/power/daemon_test.zig"),
            .target = b.graph.host,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "device", .module = test_dev_mod },
                .{ .name = "fb", .module = test_fb_mod },
                .{ .name = "vol_brt", .module = host_vol_brt_mod },
                .{ .name = "backend", .module = test_backend_mod },
                .{ .name = "power", .module = host_power_mod },
                .{ .name = "lifecycle", .module = b.createModule(.{
                    .root_source_file = b.path("src/launcher/power/lifecycle.zig"),
                    .target = b.graph.host,
                    .optimize = optimize,
                }) },
            },
        }),
    });
    const run_daemon_tests = b.addRunArtifact(daemon_tests);
    test_step.dependOn(&run_daemon_tests.step);
    const daemon_tests_step = b.step("daemon-tests", "Run power worker host tests");
    daemon_tests_step.dependOn(&run_daemon_tests.step);

    const power_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/launcher/power/power_test.zig"),
            .target = b.graph.host,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "device", .module = test_dev_mod },
                .{ .name = "fb", .module = test_fb_mod },
                .{ .name = "vol_brt", .module = host_vol_brt_mod },
            },
        }),
    });
    const run_power_tests = b.addRunArtifact(power_tests);
    test_step.dependOn(&run_power_tests.step);
    const power_tests_step = b.step("power-tests", "Run CRT shutdown host tests");
    power_tests_step.dependOn(&run_power_tests.step);

    const argonrun_input_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/runner/input_test.zig"),
            .target = b.graph.host,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "device", .module = test_dev_mod },
                .{ .name = "dev_screenshot", .module = host_dev_screenshot_mod },

                .{ .name = "vol_brt", .module = host_vol_brt_mod },
            },
        }),
    });
    argonrun_input_tests.root_module.addIncludePath(b.path("vendor/libretro-common/include"));
    const run_argonrun_input_tests = b.addRunArtifact(argonrun_input_tests);
    const runner_input_tests_step = b.step("runner-input-tests", "Run runner input host tests");
    runner_input_tests_step.dependOn(&run_argonrun_input_tests.step);

    const vol_brt_tests = b.addTest(.{
        .root_module = test_module.create(b, host_vol_brt_mod, b.path("src/shared/vol_brt_test.zig")),
    });
    const run_vol_brt_tests = b.addRunArtifact(vol_brt_tests);
    test_step.dependOn(&run_vol_brt_tests.step);

    const runner_control_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/runner/control_iteration_test.zig"),
            .target = b.graph.host,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "backend", .module = test_backend_mod },
                .{ .name = "audio_periods", .module = host_audio_periods_mod },
                .{ .name = "tmpfs", .module = b.createModule(.{
                    .root_source_file = b.path("src/shared/tmpfs.zig"),
                    .target = b.graph.host,
                    .optimize = optimize,
                    .imports = &.{.{ .name = "device", .module = test_dev_mod }},
                }) },
                .{ .name = "vol_brt", .module = host_vol_brt_mod },
            },
        }),
    });
    const run_runner_control_tests = b.addRunArtifact(runner_control_tests);
    run_runner_control_tests.step.name = "run runner_control_tests";
    test_step.dependOn(&run_runner_control_tests.step);

    const ui_layout_tests = b.addTest(.{
        .root_module = test_module.create(b, modules.createLayout(b, b.graph.host, optimize), b.path("src/ui/ui_layout_test.zig")),
    });
    const run_ui_layout_tests = b.addRunArtifact(ui_layout_tests);
    test_step.dependOn(&run_ui_layout_tests.step);
    const ui_layout_tests_step = b.step("ui-layout-tests", "Run shared UI layout tests");
    ui_layout_tests_step.dependOn(&run_ui_layout_tests.step);

    const settings_tests = b.addTest(.{
        .root_module = test_module.create(b, host_settings_mod, b.path("src/config/settings_test.zig")),
    });
    const run_settings_tests = b.addRunArtifact(settings_tests);
    test_step.dependOn(&run_settings_tests.step);
    const settings_tests_step = b.step("settings-tests", "Run shared settings tests");
    settings_tests_step.dependOn(&run_settings_tests.step);

    const host_argon_mod = b.createModule(.{
        .root_source_file = b.path("src/launcher/library/systems.zig"),
        .target = b.graph.host,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "toml", .module = platform_mod },
            .{ .name = "device", .module = test_dev_mod },
        },
    });

    const host_display_mod = b.createModule(.{
        .root_source_file = b.path("src/launcher/library/display.zig"),
        .target = b.graph.host,
        .optimize = optimize,
    });

    const host_browse_mod = b.createModule(.{
        .root_source_file = b.path("src/launcher/library/browse.zig"),
        .target = b.graph.host,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "systems", .module = host_argon_mod },
            .{ .name = "display", .module = host_display_mod },
            .{ .name = "log", .module = test_log_mod },
            .{ .name = "archive_file", .module = host_archive_file_mod },
        },
    });

    const browse_tests = b.addTest(.{ .root_module = test_module.create(b, host_browse_mod, b.path("src/launcher/library/browse_test.zig")) });
    browse_tests.root_module.addAnonymousImport("cartridge_zip_fixture", .{ .root_source_file = b.path("src/runner/testing/zip/stored.zip") });
    browse_tests.root_module.addAnonymousImport("ds_zip_fixture", .{ .root_source_file = b.path("src/runner/testing/zip/ds.zip") });
    browse_tests.root_module.addAnonymousImport("multiple_zip_fixture", .{ .root_source_file = b.path("src/runner/testing/zip/multiple.zip") });
    const run_browse_tests = b.addRunArtifact(browse_tests);
    run_browse_tests.step.name = "run browse_tests";
    test_step.dependOn(&run_browse_tests.step);
    const browse_tests_step = b.step("browse-tests", "Run browse tests");
    browse_tests_step.dependOn(&run_browse_tests.step);

    const host_recents_mod = b.createModule(.{
        .root_source_file = b.path("src/launcher/library/recents.zig"),
        .target = b.graph.host,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "systems", .module = host_argon_mod },
            .{ .name = "browse", .module = host_browse_mod },
            .{ .name = "display", .module = host_display_mod },
        },
    });

    const recents_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/launcher/library/recents_test.zig"),
            .target = b.graph.host,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "systems", .module = host_argon_mod },
                .{ .name = "browse", .module = host_browse_mod },
                .{ .name = "display", .module = host_display_mod },
            },
        }),
    });
    const run_recents_tests = b.addRunArtifact(recents_tests);
    test_step.dependOn(&run_recents_tests.step);

    const host_screen_mod = b.createModule(.{
        .root_source_file = b.path("src/launcher/screen.zig"),
        .target = b.graph.host,
        .optimize = optimize,
        .link_libc = true,
        .imports = &.{
            .{ .name = "browse", .module = host_browse_mod },
            .{ .name = "toml", .module = platform_mod },
        },
    });

    const host_input_mod = b.createModule(.{
        .root_source_file = b.path("src/input/input.zig"),
        .target = b.graph.host,
        .optimize = optimize,
        .imports = &.{.{ .name = "device", .module = test_dev_mod }},
    });

    const host_device_notify_mod = b.createModule(.{
        .root_source_file = b.path("src/shared/device_notify.zig"),
        .target = b.graph.host,
        .optimize = optimize,
    });
    const device_notify_tests = b.addTest(.{ .root_module = test_module.create(b, host_device_notify_mod, b.path("src/shared/device_notify_test.zig")) });
    const run_device_notify_tests = b.addRunArtifact(device_notify_tests);
    run_device_notify_tests.step.name = "run device_notify_tests";
    test_step.dependOn(&run_device_notify_tests.step);

    const buttons_tests = b.addTest(.{ .root_module = test_module.create(b, host_input_mod, b.path("src/input/buttons_test.zig")) });
    const run_buttons_tests = b.addRunArtifact(buttons_tests);
    const buttons_tests_step = b.step("buttons-tests", "Run logical button mapping tests");
    buttons_tests_step.dependOn(&run_buttons_tests.step);
    test_step.dependOn(&run_buttons_tests.step);

    const host_input_map_mod = b.createModule(.{
        .root_source_file = b.path("src/input/input_map.zig"),
        .target = b.graph.host,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "device", .module = test_dev_mod },
            .{ .name = "input", .module = host_input_mod },
            .{ .name = "toml", .module = platform_mod },
        },
    });

    const host_view_mode_mod = b.createModule(.{
        .root_source_file = b.path("src/launcher/library/view_mode.zig"),
        .target = b.graph.host,
        .optimize = optimize,
    });

    const view_mode_tests = b.addTest(.{ .root_module = test_module.create(b, host_view_mode_mod, b.path("src/launcher/library/view_mode_test.zig")) });
    const run_view_mode_tests = b.addRunArtifact(view_mode_tests);
    run_view_mode_tests.step.name = "run view_mode_tests";
    const view_mode_tests_step = b.step("view-mode-tests", "Run launcher browse-view host tests");
    view_mode_tests_step.dependOn(&run_view_mode_tests.step);
    test_step.dependOn(&run_view_mode_tests.step);
    const input_map_tests = b.addTest(.{ .root_module = test_module.create(b, host_input_map_mod, b.path("src/input/input_map_test.zig")) });
    const run_input_map_tests = b.addRunArtifact(input_map_tests);
    const input_map_tests_step = b.step("input-map-tests", "Run button layout mapping tests");
    input_map_tests_step.dependOn(&run_input_map_tests.step);
    test_step.dependOn(&run_input_map_tests.step);

    host_osd_mod.addImport("input_map", host_input_map_mod);
    osd_tests.root_module.addImport("input_map", host_input_map_mod);

    const host_art_mod = b.createModule(.{
        .root_source_file = b.path("src/launcher/artwork/art.zig"),
        .target = b.graph.host,
        .optimize = optimize,
        .link_libc = true,
        .imports = &.{
            .{ .name = "log", .module = test_log_mod },
            .{ .name = "device", .module = test_dev_mod },
        },
    });
    host_art_mod.addIncludePath(b.path("src/launcher/artwork"));

    const host_background_cache_mod = b.createModule(.{
        .root_source_file = b.path("src/launcher/rendering/background_cache.zig"),
        .target = b.graph.host,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "art", .module = host_art_mod },
            .{ .name = "z2d", .module = host_z2d_mod },
        },
    });
    const background_cache_tests = b.addTest(.{ .root_module = test_module.create(b, host_background_cache_mod, b.path("src/launcher/rendering/background_cache_test.zig")) });
    const run_background_cache_tests = b.addRunArtifact(background_cache_tests);
    const background_cache_tests_step = b.step("background-cache-tests", "Run launcher background cache host tests");
    background_cache_tests_step.dependOn(&run_background_cache_tests.step);
    test_step.dependOn(&run_background_cache_tests.step);

    const host_art_frame_plan_mod = b.createModule(.{
        .root_source_file = b.path("src/launcher/rendering/art_frame_plan.zig"),
        .target = b.graph.host,
        .optimize = optimize,
        .imports = &.{.{ .name = "art", .module = host_art_mod }},
    });
    host_flip_gfx_presenter_mod.addImport("art_frame_plan", host_art_frame_plan_mod);
    flip_gfx_presenter_tests.root_module.addImport("art_frame_plan", host_art_frame_plan_mod);

    const host_shared_tmpfs_mod = b.createModule(.{
        .root_source_file = b.path("src/shared/tmpfs.zig"),
        .target = b.graph.host,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "device", .module = test_dev_mod },
        },
    });

    const host_tmpfs_mod = b.createModule(.{
        .root_source_file = b.path("src/launcher/tmpfs.zig"),
        .target = b.graph.host,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "shared_tmpfs", .module = host_shared_tmpfs_mod },
        },
    });

    const host_screenshot_mod = b.createModule(.{
        .root_source_file = b.path("src/launcher/artwork/screenshot.zig"),
        .target = b.graph.host,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "device", .module = test_dev_mod },
            .{ .name = "z2d", .module = host_z2d_mod },
            .{ .name = "log", .module = test_log_mod },
            .{ .name = "core_frame", .module = host_core_frame_mod },
        },
    });

    const host_autosave_mod = b.createModule(.{
        .root_source_file = b.path("src/launcher/library/autosave.zig"),
        .target = b.graph.host,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "systems", .module = host_argon_mod },
            .{ .name = "device", .module = test_dev_mod },
            .{ .name = "screenshot", .module = host_screenshot_mod },
            .{ .name = "log", .module = test_log_mod },
        },
    });
    const autosave_tests = b.addTest(.{ .root_module = test_module.create(b, host_autosave_mod, b.path("src/launcher/library/autosave_test.zig")) });
    const run_autosave_tests = b.addRunArtifact(autosave_tests);
    run_autosave_tests.step.name = "run autosave_tests";
    const autosave_tests_step = b.step("autosave-tests", "Run latest autosave host tests");
    autosave_tests_step.dependOn(&run_autosave_tests.step);
    test_step.dependOn(&run_autosave_tests.step);

    const host_console_settings_mod = b.createModule(.{
        .root_source_file = b.path("src/launcher/library/console_settings.zig"),
        .target = b.graph.host,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "device", .module = test_dev_mod },
            .{ .name = "toml", .module = platform_mod },
            .{ .name = "osd", .module = host_osd_mod },
            .{ .name = "settings", .module = host_settings_mod },
            .{ .name = "display_effect", .module = host_display_effect_mod },
        },
    });

    const test_runner_mod = b.createModule(.{
        .root_source_file = b.path("src/launcher/testing/test_runner.zig"),
        .target = b.graph.host,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "device", .module = test_dev_mod },
            .{ .name = "core_frame", .module = host_core_frame_mod },
            .{ .name = "osd", .module = host_osd_mod },
            .{ .name = "display_effect", .module = host_display_effect_mod },
        },
    });

    const ctx_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/launcher/ctx_test.zig"),
            .target = b.graph.host,
            .optimize = optimize,
            .link_libc = true,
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
        }),
    });

    ctx_tests.root_module.addImport("atlas", host_atlas_mod);
    ctx_tests.root_module.addCSourceFile(.{
        .file = b.path("src/launcher/artwork/stb_image_impl.c"),
        .flags = &[_][]const u8{"-std=c99"},
    });
    ctx_tests.root_module.addIncludePath(b.path("src/launcher/artwork"));
    const run_ctx_tests = b.addRunArtifact(ctx_tests);
    run_ctx_tests.step.name = "run ctx_tests";
    const ctx_tests_step = b.step("ctx-tests", "Run launcher context ownership tests");
    ctx_tests_step.dependOn(&run_ctx_tests.step);
    test_step.dependOn(&run_ctx_tests.step);

    const dispatch_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/launcher/input_dispatch_test.zig"),
            .target = b.graph.host,
            .optimize = optimize,
            .link_libc = true,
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
            },
        }),
    });

    dispatch_tests.root_module.addCSourceFile(.{
        .file = b.path("src/launcher/artwork/stb_image_impl.c"),
        .flags = &[_][]const u8{"-std=c99"},
    });
    dispatch_tests.root_module.addIncludePath(b.path("src/launcher/artwork"));
    const run_dispatch_tests = b.addRunArtifact(dispatch_tests);
    run_dispatch_tests.step.name = "run dispatch_tests";
    const dispatch_tests_step = b.step("dispatch-tests", "Run launcher input dispatch host tests");
    dispatch_tests_step.dependOn(&run_dispatch_tests.step);
    test_step.dependOn(&run_dispatch_tests.step);

    const art_worker_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/launcher/artwork/art_worker_test.zig"),
            .target = b.graph.host,
            .optimize = optimize,
            .link_libc = true,
            .imports = &.{
                .{ .name = "art", .module = host_art_mod },
                .{ .name = "device", .module = test_dev_mod },
                .{ .name = "log", .module = test_log_mod },
            },
        }),
    });

    art_worker_tests.root_module.addCSourceFile(.{
        .file = b.path("src/launcher/artwork/stb_image_impl.c"),
        .flags = &[_][]const u8{"-std=c99"},
    });
    art_worker_tests.root_module.addIncludePath(b.path("src/launcher/artwork"));
    const run_art_worker_tests = b.addRunArtifact(art_worker_tests);
    run_art_worker_tests.step.name = "run art_worker_tests";
    const art_worker_tests_step = b.step("art-worker-tests", "Run launcher artwork worker host tests");
    art_worker_tests_step.dependOn(&run_art_worker_tests.step);
    test_step.dependOn(&run_art_worker_tests.step);

    const screenshot_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/launcher/artwork/screenshot_test.zig"),
            .target = b.graph.host,
            .optimize = optimize,
            .link_libc = true,
            .imports = &.{
                .{ .name = "device", .module = test_dev_mod },
                .{ .name = "z2d", .module = host_z2d_mod },
                .{ .name = "log", .module = test_log_mod },
                .{ .name = "core_frame", .module = host_core_frame_mod },
            },
        }),
    });
    const run_screenshot_tests = b.addRunArtifact(screenshot_tests);
    run_screenshot_tests.step.name = "run screenshot_tests";
    test_step.dependOn(&run_screenshot_tests.step);

    const run_screenshot_tests_tls = b.step("run-screenshot_tests", "Run the screenshot.zig host tests (SVB-06 decision surface)");
    run_screenshot_tests_tls.dependOn(&run_screenshot_tests.step);

    const host_art_worker_mod = b.createModule(.{
        .root_source_file = b.path("src/launcher/artwork/art_worker.zig"),
        .target = b.graph.host,
        .optimize = optimize,
        .link_libc = true,
        .imports = &.{
            .{ .name = "art", .module = host_art_mod },
            .{ .name = "device", .module = test_dev_mod },
            .{ .name = "log", .module = test_log_mod },
        },
    });

    const game_launch_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/launcher/runtime/game_launch_test.zig"),
            .target = b.graph.host,
            .optimize = optimize,
            .link_libc = true,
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
        }),
    });
    const run_game_launch_tests = b.addRunArtifact(game_launch_tests);
    run_game_launch_tests.step.name = "run game_launch_tests";
    const game_launch_tests_step = b.step("game-launch-tests", "Run production game-launch host tests");
    game_launch_tests_step.dependOn(&run_game_launch_tests.step);
    test_step.dependOn(&run_game_launch_tests.step);

    const host_game_launch_mod = b.createModule(.{
        .root_source_file = b.path("src/launcher/runtime/game_launch.zig"),
        .target = b.graph.host,
        .optimize = optimize,
        .link_libc = true,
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
    });

    const host_input_dispatch_mod = b.createModule(.{
        .root_source_file = b.path("src/launcher/input_dispatch.zig"),
        .target = b.graph.host,
        .optimize = optimize,
        .link_libc = true,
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
        },
    });

    const host_pending_launch_mod = b.createModule(.{
        .root_source_file = b.path("src/launcher/runtime/pending_launch.zig"),
        .target = b.graph.host,
        .optimize = optimize,
        .link_libc = true,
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
    const pending_launch_tests = b.addTest(.{ .root_module = test_module.create(b, host_pending_launch_mod, b.path("src/launcher/runtime/pending_launch_test.zig")) });
    const run_pending_launch_tests = b.addRunArtifact(pending_launch_tests);
    run_pending_launch_tests.step.name = "run pending_launch_tests";
    const pending_launch_tests_step = b.step("pending-launch-tests", "Run pending launcher request tests");
    pending_launch_tests_step.dependOn(&run_pending_launch_tests.step);
    test_step.dependOn(&run_pending_launch_tests.step);

    const host_coverflow_mod = b.createModule(.{
        .root_source_file = b.path("src/launcher/rendering/coverflow.zig"),
        .target = b.graph.host,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "art", .module = host_art_mod },
            .{ .name = "art_frame_plan", .module = host_art_frame_plan_mod },
            .{ .name = "atlas", .module = host_atlas_mod },
            .{ .name = "z2d", .module = host_z2d_mod },
            .{ .name = "device", .module = test_dev_mod },
        },
    });
    const coverflow_tests = b.addTest(.{ .root_module = test_module.create(b, host_coverflow_mod, b.path("src/launcher/rendering/coverflow_test.zig")) });
    const run_coverflow_tests = b.addRunArtifact(coverflow_tests);
    run_coverflow_tests.step.name = "run coverflow_tests";
    const coverflow_tests_step = b.step("coverflow-tests", "Run launcher coverflow host tests");
    coverflow_tests_step.dependOn(&run_coverflow_tests.step);
    test_step.dependOn(&run_coverflow_tests.step);
    const host_dar_mod = b.createModule(.{
        .root_source_file = b.path("src/launcher/runtime/dar.zig"),
        .target = b.graph.host,
        .optimize = optimize,
    });
    const host_fast_scroll_mod = b.createModule(.{
        .root_source_file = b.path("src/launcher/runtime/fast_scroll.zig"),
        .target = b.graph.host,
        .optimize = optimize,
    });
    const scheduler_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/launcher/runtime/scheduler_test.zig"),
            .target = b.graph.host,
            .optimize = optimize,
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
        }),
    });
    const run_scheduler_tests = b.addRunArtifact(scheduler_tests);
    run_scheduler_tests.step.name = "run scheduler_tests";
    test_step.dependOn(&run_scheduler_tests.step);
    const run_scheduler_tests_tls = b.step("run-scheduler_tests", "Run launcher scheduler host tests");
    run_scheduler_tests_tls.dependOn(&run_scheduler_tests.step);
    const host_chrome_layout_mod = modules.createLayout(b, b.graph.host, optimize);
    host_osd_mod.addImport("ui_layout", host_chrome_layout_mod);
    osd_tests.root_module.addImport("ui_layout", host_chrome_layout_mod);
    video_tests.root_module.addImport("ui_layout", host_chrome_layout_mod);
    save_state_menu_tests.root_module.addImport("ui_layout", host_chrome_layout_mod);
    const host_footer_mod = b.createModule(.{
        .root_source_file = b.path("src/ui/footer.zig"),
        .target = b.graph.host,
        .optimize = optimize,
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
    const footer_tests = b.addTest(.{ .root_module = test_module.create(b, host_footer_mod, b.path("src/ui/footer_test.zig")) });
    save_state_menu_tests.root_module.addImport("footer", host_footer_mod);
    save_state_menu_tests.root_module.addImport("theme", host_theme_mod);
    const run_footer_tests = b.addRunArtifact(footer_tests);
    test_step.dependOn(&run_footer_tests.step);
    const footer_tests_step = b.step("footer-tests", "Run launcher footer tests");
    footer_tests_step.dependOn(&run_footer_tests.step);
    const host_render_frame_mod = b.createModule(.{
        .root_source_file = b.path("src/launcher/rendering/render_frame.zig"),
        .target = b.graph.host,
        .optimize = optimize,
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
    const render_frame_tests = b.addTest(.{ .root_module = test_module.create(b, host_render_frame_mod, b.path("src/launcher/rendering/render_frame_test.zig")) });
    const run_render_frame_tests = b.addRunArtifact(render_frame_tests);
    test_step.dependOn(&run_render_frame_tests.step);
    const render_frame_tests_step = b.step("render-frame-tests", "Run launcher render frame tests");
    render_frame_tests_step.dependOn(&run_render_frame_tests.step);

    const host_boot_mod = b.createModule(.{
        .root_source_file = b.path("src/launcher/runtime/boot.zig"),
        .target = b.graph.host,
        .optimize = optimize,
        .link_libc = true,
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
    const boot_tests = b.addTest(.{ .root_module = test_module.create(b, host_boot_mod, b.path("src/launcher/runtime/boot_test.zig")) });
    const run_boot_tests = b.addRunArtifact(boot_tests);
    run_boot_tests.step.name = "run boot_tests";
    const boot_tests_step = b.step("boot-tests", "Run launcher boot host tests");
    boot_tests_step.dependOn(&run_boot_tests.step);
    test_step.dependOn(&run_boot_tests.step);

    const host_test_game_launch_mod = b.createModule(.{
        .root_source_file = b.path("src/launcher/testing/test_game_launch.zig"),
        .target = b.graph.host,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "systems", .module = host_argon_mod },
            .{ .name = "autosave", .module = host_autosave_mod },
            .{ .name = "input_map", .module = host_input_map_mod },
            .{ .name = "osd", .module = host_osd_mod },
        },
    });

    const host_launch_runtime_mod = b.createModule(.{
        .root_source_file = b.path("src/launcher/runtime/launch_runtime.zig"),
        .target = b.graph.host,
        .optimize = optimize,
        .link_libc = true,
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
    const launch_runtime_tests = b.addTest(.{ .root_module = test_module.create(b, host_launch_runtime_mod, b.path("src/launcher/runtime/launch_runtime_test.zig")) });
    const run_launch_runtime_tests = b.addRunArtifact(launch_runtime_tests);
    run_launch_runtime_tests.step.name = "run launch_runtime_tests";
    const launch_runtime_tests_step = b.step("launch-runtime-tests", "Run launcher launch runtime host tests");
    launch_runtime_tests_step.dependOn(&run_launch_runtime_tests.step);
    test_step.dependOn(&run_launch_runtime_tests.step);

    const host_scheduler_mod = b.createModule(.{
        .root_source_file = b.path("src/launcher/runtime/scheduler.zig"),
        .target = b.graph.host,
        .optimize = optimize,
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

    const host_art_schedule_mod = b.createModule(.{
        .root_source_file = b.path("src/launcher/runtime/art_schedule.zig"),
        .target = b.graph.host,
        .optimize = optimize,
        .link_libc = true,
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
    const art_schedule_tests = b.addTest(.{ .root_module = test_module.create(b, host_art_schedule_mod, b.path("src/launcher/runtime/art_schedule_test.zig")) });
    const run_art_schedule_tests = b.addRunArtifact(art_schedule_tests);
    run_art_schedule_tests.step.name = "run art_schedule_tests";
    const art_schedule_tests_step = b.step("art-schedule-tests", "Run launcher artwork scheduling host tests");
    art_schedule_tests_step.dependOn(&run_art_schedule_tests.step);
    test_step.dependOn(&run_art_schedule_tests.step);

    const host_input_runtime_mod = b.createModule(.{
        .root_source_file = b.path("src/launcher/runtime/input_runtime.zig"),
        .target = b.graph.host,
        .optimize = optimize,
        .link_libc = true,
        .imports = &.{
            .{ .name = "boot", .module = host_boot_mod },
            .{ .name = "launch_runtime", .module = host_launch_runtime_mod },
            .{ .name = "device", .module = test_dev_mod },
            .{ .name = "z2d", .module = host_z2d_mod },
            .{ .name = "dev_screenshot", .module = host_dev_screenshot_mod },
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
    const input_runtime_tests = b.addTest(.{ .root_module = test_module.create(b, host_input_runtime_mod, b.path("src/launcher/runtime/input_runtime_test.zig")) });
    const run_input_runtime_tests = b.addRunArtifact(input_runtime_tests);
    run_input_runtime_tests.step.name = "run input_runtime_tests";
    const input_runtime_tests_step = b.step("input-runtime-tests", "Run launcher input runtime host tests");
    input_runtime_tests_step.dependOn(&run_input_runtime_tests.step);
    test_step.dependOn(&run_input_runtime_tests.step);

    const host_marquee_mod = b.createModule(.{
        .root_source_file = b.path("src/launcher/rendering/marquee.zig"),
        .target = b.graph.host,
        .optimize = optimize,
    });
    const host_idle_mod = b.createModule(.{
        .root_source_file = b.path("src/shared/idle.zig"),
        .target = b.graph.host,
        .optimize = optimize,
    });
    const host_render_mod = b.createModule(.{
        .root_source_file = b.path("src/launcher/render_dispatch.zig"),
        .target = b.graph.host,
        .optimize = optimize,
        .link_libc = true,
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
            .{ .name = "launcher_transition", .module = host_launcher_transition_mod },
        },
    });
    const host_chrome_mod = b.createModule(.{
        .root_source_file = b.path("src/launcher/rendering/chrome.zig"),
        .target = b.graph.host,
        .optimize = optimize,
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
    const host_lifecycle_mod = b.createModule(.{
        .root_source_file = b.path("src/launcher/power/lifecycle.zig"),
        .target = b.graph.host,
        .optimize = optimize,
    });
    const host_daemon_mod = b.createModule(.{
        .root_source_file = b.path("src/launcher/power/daemon.zig"),
        .target = b.graph.host,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "device", .module = test_dev_mod },
            .{ .name = "fb", .module = test_fb_mod },
            .{ .name = "vol_brt", .module = host_vol_brt_mod },
            .{ .name = "power", .module = host_power_mod },
            .{ .name = "lifecycle", .module = host_lifecycle_mod },
            .{ .name = "log", .module = test_log_mod },
        },
    });

    const frame_loop_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/launcher/runtime/frame_loop_test.zig"),
            .target = b.graph.host,
            .optimize = optimize,
            .link_libc = true,
            .imports = &.{
                .{ .name = "device", .module = test_dev_mod },
                .{ .name = "dev_screenshot", .module = host_dev_screenshot_mod },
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
                .{ .name = "scheduler", .module = host_scheduler_mod },
                .{ .name = "input_runtime", .module = host_input_runtime_mod },
                .{ .name = "launch_runtime", .module = host_launch_runtime_mod },
                .{ .name = "art_schedule", .module = host_art_schedule_mod },
                .{ .name = "art_frame_plan", .module = host_art_frame_plan_mod },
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
        }),
    });
    const run_frame_loop_tests = b.addRunArtifact(frame_loop_tests);
    run_frame_loop_tests.step.name = "run frame_loop_tests";
    const frame_loop_tests_step = b.step("frame-loop-tests", "Run launcher frame loop host tests");
    frame_loop_tests_step.dependOn(&run_frame_loop_tests.step);
    test_step.dependOn(&run_frame_loop_tests.step);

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
        .{ .name = "marquee", .module = b.createModule(.{
            .root_source_file = b.path("src/launcher/rendering/marquee.zig"),
            .target = b.graph.host,
            .optimize = optimize,
        }) },
        .{ .name = "coverflow", .module = host_coverflow_mod },
        .{ .name = "footer", .module = host_footer_mod },
        .{ .name = "ui", .module = host_ui_mod },
    };
    const rom_renderer_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/launcher/screens/rom_browse/render_test.zig"),
            .target = b.graph.host,
            .optimize = optimize,
            .link_libc = true,
            .imports = renderer_test_imports,
        }),
    });
    const button_layout_renderer_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/launcher/screens/button_layout/render_test.zig"),
            .target = b.graph.host,
            .optimize = optimize,
            .link_libc = true,
            .imports = renderer_test_imports,
        }),
    });
    rom_renderer_tests.root_module.addImport("osd", host_osd_mod);
    const run_rom_renderer_tests = b.addRunArtifact(rom_renderer_tests);
    const run_button_layout_renderer_tests = b.addRunArtifact(button_layout_renderer_tests);
    run_rom_renderer_tests.step.name = "run rom_renderer_tests";
    run_button_layout_renderer_tests.step.name = "run button_layout_renderer_tests";
    test_step.dependOn(&run_rom_renderer_tests.step);
    test_step.dependOn(&run_button_layout_renderer_tests.step);
    const run_renderer_tests_tls = b.step("run-renderer_tests", "Run launcher renderer host tests");
    run_renderer_tests_tls.dependOn(&run_coverflow_tests.step);
    run_renderer_tests_tls.dependOn(&run_rom_renderer_tests.step);
    run_renderer_tests_tls.dependOn(&run_button_layout_renderer_tests.step);

    const charging_layout_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/launcher/power/charging_layout_test.zig"),
            .target = b.graph.host,
            .optimize = optimize,
            .imports = &.{.{ .name = "ui_layout", .module = host_chrome_layout_mod }},
        }),
    });
    const run_charging_layout_tests = b.addRunArtifact(charging_layout_tests);
    test_step.dependOn(&run_charging_layout_tests.step);
    const charging_layout_tests_step = b.step("charging-layout-tests", "Run charging geometry tests");
    charging_layout_tests_step.dependOn(&run_charging_layout_tests.step);
    const charging_render_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/launcher/power/charging_render_test.zig"),
            .target = b.graph.host,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "ui_layout", .module = host_chrome_layout_mod },
                .{ .name = "z2d", .module = host_z2d_mod },
                .{ .name = "atlas", .module = host_atlas_mod },
                .{ .name = "widgets", .module = host_widgets_mod },
                .{ .name = "device", .module = test_dev_mod },
            },
        }),
    });
    const run_charging_render_tests = b.addRunArtifact(charging_render_tests);
    test_step.dependOn(&run_charging_render_tests.step);
    charging_layout_tests_step.dependOn(&run_charging_render_tests.step);

    const shared_tmpfs_tests = b.addTest(.{
        .root_module = test_module.create(b, host_shared_tmpfs_mod, b.path("src/shared/tmpfs_test.zig")),
    });
    const run_shared_tmpfs_tests = b.addRunArtifact(shared_tmpfs_tests);
    test_step.dependOn(&run_shared_tmpfs_tests.step);

    const art_suite = b.addTest(.{ .root_module = test_module.create(b, host_art_mod, b.path("src/launcher/artwork/art_test.zig")) });
    art_suite.root_module.addImport("art", host_art_mod);
    const run_art_suite = b.addRunArtifact(art_suite);
    test_step.dependOn(&run_art_suite.step);

    const art_frame_plan_suite = b.addTest(.{ .root_module = test_module.create(b, host_art_frame_plan_mod, b.path("src/launcher/rendering/art_frame_plan_test.zig")) });
    art_frame_plan_suite.root_module.addImport("art_frame_plan", host_art_frame_plan_mod);
    const run_art_frame_plan_suite = b.addRunArtifact(art_frame_plan_suite);
    test_step.dependOn(&run_art_frame_plan_suite.step);

    const render_dispatch_suite = b.addTest(.{ .root_module = test_module.create(b, host_render_mod, b.path("src/launcher/render_dispatch_test.zig")) });
    const run_render_dispatch_suite = b.addRunArtifact(render_dispatch_suite);
    test_step.dependOn(&run_render_dispatch_suite.step);

    const chrome_suite = b.addTest(.{ .root_module = test_module.create(b, host_chrome_mod, b.path("src/launcher/rendering/chrome_test.zig")) });
    const run_chrome_suite = b.addRunArtifact(chrome_suite);
    test_step.dependOn(&run_chrome_suite.step);

    const screen_suites_module = test_module.create(b, rom_renderer_tests.root_module, b.path("src/launcher/screens_test.zig"));
    screen_suites_module.addImport("osd", host_osd_mod);
    const screen_suites = b.addTest(.{ .root_module = screen_suites_module });
    const run_screen_suites = b.addRunArtifact(screen_suites);
    test_step.dependOn(&run_screen_suites.step);

    const scripted_launch_suite = b.addTest(.{ .root_module = test_module.create(b, host_test_game_launch_mod, b.path("src/launcher/testing/test_game_launch_test.zig")) });
    const run_scripted_launch_suite = b.addRunArtifact(scripted_launch_suite);
    test_step.dependOn(&run_scripted_launch_suite.step);

    const charging_screen_module = test_module.create(b, frame_loop_tests.root_module, b.path("src/launcher/power/charging_screen_test.zig"));
    charging_screen_module.addImport("ui_layout", host_chrome_layout_mod);
    charging_screen_module.addImport("widgets", host_widgets_mod);
    const charging_screen_suite = b.addTest(.{ .root_module = charging_screen_module });
    const run_charging_screen_suite = b.addRunArtifact(charging_screen_suite);
    test_step.dependOn(&run_charging_screen_suite.step);

    const atlas_suite = b.addTest(.{ .root_module = test_module.create(b, host_atlas_mod, b.path("src/ui/atlas_test.zig")) });
    const run_atlas_suite = b.addRunArtifact(atlas_suite);
    test_step.dependOn(&run_atlas_suite.step);

    const widgets_suite = b.addTest(.{ .root_module = test_module.create(b, host_widgets_mod, b.path("src/ui/widgets_test.zig")) });
    const run_widgets_suite = b.addRunArtifact(widgets_suite);
    test_step.dependOn(&run_widgets_suite.step);

    const runner_suite = b.addTest(.{ .root_module = test_module.create(b, runner_control_tests.root_module, b.path("src/runner/runner_test.zig")) });
    const run_runner_suite = b.addRunArtifact(runner_suite);
    test_step.dependOn(&run_runner_suite.step);

    const settings_card_module = test_module.create(b, save_state_menu_tests.root_module, b.path("src/runner/settings_card_test.zig"));
    settings_card_module.addImport("input_map", host_input_map_mod);
    const settings_card_suite = b.addTest(.{ .root_module = settings_card_module });
    const run_settings_card_suite = b.addRunArtifact(settings_card_suite);
    b.step("runner-settings-card-tests", "Run runner settings card host tests").dependOn(&run_settings_card_suite.step);

    return .{ .aggregate = test_step, .device = test_dev_mod, .install_updater = install_host_updater };
}
