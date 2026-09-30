//! Defines build checks and device graph.

const std = @import("std");

fn addUpdaterFsCompat(module: *std.Build.Module, b: *std.Build) void {
    module.addCSourceFile(.{
        .file = b.path("src/updater/fs_compat.c"),
        .flags = &[_][]const u8{"-std=c99"},
    });
}

fn addInputSourceFixtures(module: *std.Build.Module, b: *std.Build) void {
    module.addAnonymousImport("launcher_frame_loop_source", .{ .root_source_file = b.path("src/launcher/frame_loop.zig") });
    module.addAnonymousImport("launcher_input_runtime_source", .{ .root_source_file = b.path("src/launcher/input_runtime.zig") });
    module.addAnonymousImport("launcher_main_source", .{ .root_source_file = b.path("src/launcher/main.zig") });
}

/// Configures build, checks, and tests.
pub fn build(b: *std.Build) void {
    const Device = enum { flip, brick };
    const device = b.option(Device, "device", "Target device") orelse .flip;
    const version = b.option([]const u8, "version", "Release version") orelse "0.0.0";

    const build_options = b.addOptions();
    build_options.addOption(Device, "device", device);

    const target = b.resolveTargetQuery(.{
        .cpu_arch = .arm,
        .os_tag = .linux,
        .abi = .gnueabihf,
        .glibc_version = .{ .major = 2, .minor = 17, .patch = 0 },
        .cpu_model = .{ .explicit = &std.Target.arm.cpu.cortex_a7 },
    });

    const optimize = b.standardOptimizeOption(.{});

    const package_manifest_mod = b.createModule(.{
        .root_source_file = b.path("src/updater/manifest.zig"),
        .target = b.graph.host,
        .optimize = optimize,
    });
    addUpdaterFsCompat(package_manifest_mod, b);
    const package_writer_mod = b.createModule(.{
        .root_source_file = b.path("tools/zip_writer.zig"),
        .target = b.graph.host,
        .optimize = optimize,
    });
    const package_module = b.createModule(.{
        .root_source_file = b.path("tools/make_update_package.zig"),
        .target = b.graph.host,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "manifest", .module = package_manifest_mod },
            .{ .name = "zip_writer", .module = package_writer_mod },
        },
    });
    const package_tests = b.addTest(.{
        .root_module = package_module,
    });
    const run_package_tests = b.addRunArtifact(package_tests);
    const package_tests_step = b.step("package-tests", "Run release package tests");
    package_tests_step.dependOn(&run_package_tests.step);

    const atlas_gen = b.addExecutable(.{
        .name = "gen_atlas",
        .root_module = b.createModule(.{
            .root_source_file = b.path("tools/gen_atlas.zig"),
            .target = b.graph.host,
            .optimize = optimize,
            .link_libc = true,
        }),
    });

    const host_z2d_dep = b.dependency("z2d", .{ .target = b.graph.host, .optimize = optimize });
    const host_z2d_mod = host_z2d_dep.module("z2d");
    atlas_gen.root_module.addImport("z2d", host_z2d_mod);

    const host_ui_mod = b.createModule(.{
        .root_source_file = b.path("src/ui/ui.zig"),
        .target = b.graph.host,
        .optimize = optimize,
        .imports = &.{.{ .name = "z2d", .module = host_z2d_mod }},
    });

    b.installArtifact(atlas_gen);

    const atlas_step = b.step("atlas", "Generate font atlas files in src/ui/assets/");
    const run_atlas = b.addRunArtifact(atlas_gen);
    run_atlas.addArg("src/ui/assets/");
    atlas_step.dependOn(&run_atlas.step);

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

    const mi_gfx_backend_mod = b.createModule(.{
        .root_source_file = b.path("src/platform/mi_gfx.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });

    const font_mod = b.createModule(.{ .root_source_file = b.path("src/ui/font.zig") });
    exe.root_module.addImport("font", font_mod);

    const argon_named_mod = b.createModule(.{
        .root_source_file = b.path("src/launcher/argon.zig"),
        .imports = &.{
            .{ .name = "toml", .module = platform_mod },
        },
    });
    exe.root_module.addImport("argon", argon_named_mod);

    const display_mod = b.createModule(.{
        .root_source_file = b.path("src/launcher/display.zig"),
    });

    const art_mod = b.createModule(.{
        .root_source_file = b.path("src/launcher/art.zig"),
        .link_libc = true,
        .imports = &.{.{ .name = "mi_gfx_backend", .module = mi_gfx_backend_mod }},
    });
    art_mod.addIncludePath(b.path("src/launcher"));
    exe.root_module.addImport("art", art_mod);

    const row_cache_mod = b.createModule(.{
        .root_source_file = b.path("src/launcher/row_cache.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "art", .module = art_mod }},
    });
    exe.root_module.addImport("row_cache", row_cache_mod);

    const art_frame_plan_mod = b.createModule(.{
        .root_source_file = b.path("src/launcher/art_frame_plan.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "art", .module = art_mod }},
    });

    exe.root_module.addCSourceFile(.{
        .file = b.path("src/launcher/stb_image_impl.c"),
        .flags = &[_][]const u8{"-std=c99"},
    });
    exe.root_module.addIncludePath(b.path("src/launcher"));

    const device_mod = b.createModule(.{
        .root_source_file = b.path("src/devices/device.zig"),
        .target = target,
        .optimize = optimize,
    });
    device_mod.addImport("build_options", build_options.createModule());
    mi_gfx_backend_mod.addImport("device", device_mod);

    const launcher_update_mod = b.createModule(.{
        .root_source_file = b.path("src/shared/update.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "device", .module = device_mod }},
    });
    exe.root_module.addImport("update", launcher_update_mod);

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

    const z2d_dep = b.dependency("z2d", .{ .target = target, .optimize = optimize });
    const z2d_mod = z2d_dep.module("z2d");
    exe.root_module.addImport("z2d", z2d_mod);

    const background_cache_mod = b.createModule(.{
        .root_source_file = b.path("src/launcher/background_cache.zig"),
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
        },
    });
    exe.root_module.addImport("osd", osd_mod);

    const osd_layer_cache_mod = b.createModule(.{
        .root_source_file = b.path("src/launcher/osd_layer_cache.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "art", .module = art_mod },
            .{ .name = "osd", .module = osd_mod },
            .{ .name = "z2d", .module = z2d_mod },
        },
    });
    exe.root_module.addImport("osd_layer_cache", osd_layer_cache_mod);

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

    const browse_mod = b.createModule(.{
        .root_source_file = b.path("src/launcher/browse.zig"),
        .imports = &.{
            .{ .name = "argon", .module = argon_named_mod },
            .{ .name = "display", .module = display_mod },
        },
    });
    exe.root_module.addImport("browse", browse_mod);

    const recents_mod = b.createModule(.{
        .root_source_file = b.path("src/launcher/recents.zig"),
        .imports = &.{
            .{ .name = "argon", .module = argon_named_mod },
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
    addInputSourceFixtures(input_mod, b);
    exe.root_module.addImport("input", input_mod);

    const device_notify_mod = b.createModule(.{
        .root_source_file = b.path("src/shared/device_notify.zig"),
        .target = target,
        .optimize = optimize,
    });
    exe.root_module.addImport("device_notify", device_notify_mod);

    const view_mode_mod = b.createModule(.{
        .root_source_file = b.path("src/launcher/view_mode.zig"),
        .target = target,
        .optimize = optimize,
    });

    const test_dev_mod = b.createModule(.{
        .root_source_file = b.path("src/devices/test_device.zig"),
        .target = b.graph.host,
        .optimize = optimize,
    });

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
        .root_source_file = b.path("src/launcher/transition.zig"),
        .target = target,
        .optimize = optimize,
    });
    exe.root_module.addImport("launcher_transition", launcher_transition_mod);

    const marquee_mod = b.createModule(.{
        .root_source_file = b.path("src/launcher/marquee.zig"),
    });
    exe.root_module.addImport("marquee", marquee_mod);

    const dar_mod = b.createModule(.{
        .root_source_file = b.path("src/launcher/dar.zig"),
    });
    exe.root_module.addImport("dar", dar_mod);

    const fast_scroll_mod = b.createModule(.{
        .root_source_file = b.path("src/launcher/fast_scroll.zig"),
    });
    exe.root_module.addImport("fast_scroll", fast_scroll_mod);

    const coverflow_mod = b.createModule(.{
        .root_source_file = b.path("src/launcher/coverflow.zig"),
        .imports = &.{
            .{ .name = "art", .module = art_mod },
            .{ .name = "art_frame_plan", .module = art_frame_plan_mod },
            .{ .name = "atlas", .module = atlas_mod },
            .{ .name = "z2d", .module = z2d_mod },
        },
    });
    exe.root_module.addImport("coverflow", coverflow_mod);

    b.installArtifact(exe);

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

    const updater_theme_mod = b.createModule(.{
        .root_source_file = b.path("src/ui/theme.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "toml", .module = platform_mod },
            .{ .name = "device", .module = updater_device_mod },
        },
    });

    const updater_paths_mod = b.createModule(.{
        .root_source_file = b.path("src/updater/paths.zig"),
        .target = target,
        .optimize = optimize,
    });

    const updater_transaction_mod = b.createModule(.{
        .root_source_file = b.path("src/updater/transaction.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "paths.zig", .module = updater_paths_mod }},
    });
    addUpdaterFsCompat(updater_transaction_mod, b);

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
        .imports = &.{.{ .name = "z2d", .module = z2d_mod }},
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
            .{ .name = "theme", .module = updater_theme_mod },
            .{ .name = "ui", .module = updater_shared_ui_mod },
            .{ .name = "atlas", .module = updater_atlas_mod },
            .{ .name = "z2d", .module = z2d_mod },
            .{ .name = "fb", .module = updater_fb_mod },
            .{ .name = "ui_layout", .module = b.createModule(.{ .root_source_file = b.path("src/ui/ui_layout.zig"), .target = target, .optimize = optimize }) },
            .{ .name = "settings", .module = b.createModule(.{ .root_source_file = b.path("src/config/settings.zig"), .target = target, .optimize = optimize, .imports = &.{ .{ .name = "device", .module = updater_device_mod }, .{ .name = "toml", .module = platform_mod } } }) },
        },
    });

    updater_exe.root_module.addImport("device", updater_device_mod);
    updater_exe.root_module.addImport("paths.zig", updater_paths_mod);
    updater_exe.root_module.addImport("transaction", updater_transaction_mod);
    updater_exe.root_module.addImport("updater_ui", updater_ui_mod);
    b.installArtifact(updater_exe);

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

    const core_frame_tests = b.addTest(.{ .root_module = host_core_frame_mod });
    const run_core_frame_tests = b.addRunArtifact(core_frame_tests);
    run_core_frame_tests.step.name = "run core_frame_tests";
    test_step.dependOn(&run_core_frame_tests.step);
    const core_frame_tests_step = b.step("core-frame-tests", "Run native core-frame record tests");
    core_frame_tests_step.dependOn(&run_core_frame_tests.step);

    const dev_screenshot_tests = b.addTest(.{ .root_module = host_dev_screenshot_mod });
    const run_dev_screenshot_tests = b.addRunArtifact(dev_screenshot_tests);
    run_dev_screenshot_tests.step.name = "run dev_screenshot_tests";
    test_step.dependOn(&run_dev_screenshot_tests.step);
    const dev_screenshot_tests_step = b.step("dev-screenshot-tests", "Run development screenshot service tests");
    dev_screenshot_tests_step.dependOn(&run_dev_screenshot_tests.step);

    const settings_snapshot_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/runner/settings_snapshot.zig"),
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
            .root_source_file = b.path("src/runner/frame_benchmark.zig"),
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
            .root_source_file = b.path("src/runner/audio_perf.zig"),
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
            .root_source_file = b.path("src/updater/main.zig"),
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
            .root_source_file = b.path("src/launcher/lifecycle.zig"),
            .target = b.graph.host,
            .optimize = optimize,
        }),
    });
    const run_lifecycle_tests = b.addRunArtifact(lifecycle_tests);
    test_step.dependOn(&run_lifecycle_tests.step);
    const lifecycle_tests_step = b.step("lifecycle-tests", "Run launcher lifecycle policy tests");
    lifecycle_tests_step.dependOn(&run_lifecycle_tests.step);

    const host_launcher_transition_mod = b.createModule(.{
        .root_source_file = b.path("src/launcher/transition.zig"),
        .target = b.graph.host,
        .optimize = optimize,
    });

    const transition_tests = b.addTest(.{
        .root_module = host_launcher_transition_mod,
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
    const version_update_mod = b.createModule(.{
        .root_source_file = b.path("src/shared/update.zig"),
        .target = b.graph.host,
        .optimize = optimize,
        .imports = &.{.{ .name = "device", .module = test_dev_mod }},
    });
    version_tests.root_module.addImport("update", version_update_mod);
    const run_version_tests = b.addRunArtifact(version_tests);
    test_step.dependOn(&run_version_tests.step);
    const version_tests_step = b.step("version-tests", "Run updater version and path contract tests");
    version_tests_step.dependOn(&run_version_tests.step);

    const zip_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/updater/zip.zig"),
            .target = b.graph.host,
            .optimize = optimize,
        }),
    });
    addUpdaterFsCompat(zip_tests.root_module, b);
    zip_tests.root_module.addImport("device", test_dev_mod);
    const run_zip_tests = b.addRunArtifact(zip_tests);
    test_step.dependOn(&run_zip_tests.step);
    const zip_tests_step = b.step("zip-tests", "Run streaming updater ZIP tests");
    zip_tests_step.dependOn(&run_zip_tests.step);

    const manifest_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/updater/manifest.zig"),
            .target = b.graph.host,
            .optimize = optimize,
        }),
    });
    addUpdaterFsCompat(manifest_tests.root_module, b);
    manifest_tests.root_module.addImport("device", test_dev_mod);
    const run_manifest_tests = b.addRunArtifact(manifest_tests);
    test_step.dependOn(&run_manifest_tests.step);
    const manifest_tests_step = b.step("manifest-tests", "Run updater manifest validation tests");
    manifest_tests_step.dependOn(&run_manifest_tests.step);

    const transaction_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/updater/transaction.zig"),
            .target = b.graph.host,
            .optimize = optimize,
        }),
    });
    addUpdaterFsCompat(transaction_tests.root_module, b);
    const run_transaction_tests = b.addRunArtifact(transaction_tests);
    test_step.dependOn(&run_transaction_tests.step);
    const transaction_tests_step = b.step("transaction-tests", "Run transactional updater tests");
    transaction_tests_step.dependOn(&run_transaction_tests.step);

    const updater_fs_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/updater/fs_compat.zig"),
            .target = b.graph.host,
            .optimize = optimize,
        }),
    });
    addUpdaterFsCompat(updater_fs_tests.root_module, b);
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
            .root_source_file = b.path("src/ui/display_effect.zig"),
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
            .root_source_file = b.path("src/launcher/marquee.zig"),
            .target = b.graph.host,
            .optimize = optimize,
        }),
    });
    const run_marquee_tests = b.addRunArtifact(marquee_tests);
    test_step.dependOn(&run_marquee_tests.step);

    const dar_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/launcher/dar.zig"),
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
            .root_source_file = b.path("src/launcher/fast_scroll.zig"),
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
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/config/toml.zig"),
            .target = b.graph.host,
            .optimize = optimize,
        }),
    });
    const run_toml_tests = b.addRunArtifact(toml_tests);
    test_step.dependOn(&run_toml_tests.step);

    const display_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/launcher/display.zig"),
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
        .root_source_file = b.path("src/launcher/power.zig"),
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
            .root_source_file = b.path("src/ui/theme.zig"),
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

    const host_fb_mod = b.createModule(.{
        .root_source_file = b.path("src/platform/fb.zig"),
        .target = b.graph.host,
        .optimize = optimize,
    });

    const fb_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/platform/fb.zig"),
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
        .root_source_file = b.path("src/updater/transaction.zig"),
        .target = b.graph.host,
        .optimize = optimize,
        .imports = &.{.{ .name = "paths.zig", .module = host_updater_paths_mod }},
    });
    addUpdaterFsCompat(host_updater_transaction_mod, b);

    const host_theme_mod = b.createModule(.{
        .root_source_file = b.path("src/ui/theme.zig"),
        .target = b.graph.host,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "toml", .module = platform_mod },
            .{ .name = "device", .module = test_dev_mod },
        },
    });

    const host_updater_layout_mod = b.createModule(.{ .root_source_file = b.path("src/ui/ui_layout.zig"), .target = b.graph.host, .optimize = optimize });
    const host_updater_ui_mod = b.createModule(.{
        .root_source_file = b.path("src/updater/ui.zig"),
        .target = b.graph.host,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "device", .module = test_dev_mod },
            .{ .name = "transaction", .module = host_updater_transaction_mod },
            .{ .name = "theme", .module = host_theme_mod },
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
        },
    });

    const host_mi_gfx_backend_mod = b.createModule(.{
        .root_source_file = b.path("src/platform/mi_gfx.zig"),
        .target = b.graph.host,
        .optimize = optimize,
        .link_libc = true,
    });
    host_mi_gfx_backend_mod.addImport("device", test_dev_mod);

    const host_mi_gfx_presenter_mod = b.createModule(.{
        .root_source_file = b.path("src/launcher/mi_gfx_presenter.zig"),
        .target = b.graph.host,
        .optimize = optimize,
        .link_libc = true,
        .imports = &.{
            .{ .name = "device", .module = test_dev_mod },
            .{ .name = "fb", .module = host_fb_mod },
            .{ .name = "mi_gfx_backend", .module = host_mi_gfx_backend_mod },
            .{ .name = "z2d", .module = host_z2d_mod },
        },
    });

    const mi_gfx_presenter_tests = b.addTest(.{ .root_module = host_mi_gfx_presenter_mod });
    const run_mi_gfx_presenter_tests = b.addRunArtifact(mi_gfx_presenter_tests);
    run_mi_gfx_presenter_tests.step.name = "run mi_gfx_presenter_tests";
    const mi_gfx_presenter_tests_step = b.step("launcher-mi-gfx-presenter-tests", "Run launcher MI GFX presenter host tests");
    mi_gfx_presenter_tests_step.dependOn(&run_mi_gfx_presenter_tests.step);
    test_step.dependOn(&run_mi_gfx_presenter_tests.step);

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

    const video_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/runner/video.zig"),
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
                .{ .name = "mi_gfx_backend", .module = host_mi_gfx_backend_mod },
                .{ .name = "core_frame", .module = host_core_frame_mod },
            },
        }),
    });
    video_tests.root_module.addIncludePath(b.path("vendor/libretro-common/include"));
    video_tests.root_module.addIncludePath(b.path("src/runner"));
    video_tests.root_module.addIncludePath(b.path("src/launcher"));
    video_tests.root_module.addCSourceFile(.{
        .file = b.path("src/runner/scale_neon.c"),
        .flags = &.{ "-std=c11", "-O3" },
    });
    video_tests.root_module.addCSourceFile(.{
        .file = b.path("src/launcher/stb_image_impl.c"),
        .flags = &.{"-std=c99"},
    });
    const run_video_tests = b.addRunArtifact(video_tests);
    run_video_tests.step.name = "run video_tests";
    test_step.dependOn(&run_video_tests.step);
    const video_tests_step = b.step("video-tests", "Run runner video host tests");
    video_tests_step.dependOn(&run_video_tests.step);

    const save_state_menu_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/runner/save_state_menu.zig"),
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
                .{ .name = "mi_gfx_backend", .module = host_mi_gfx_backend_mod },
                .{ .name = "vol_brt", .module = host_vol_brt_mod },
                .{ .name = "atlas", .module = host_atlas_mod },
            },
        }),
    });
    save_state_menu_tests.root_module.addIncludePath(b.path("vendor/libretro-common/include"));
    save_state_menu_tests.root_module.addIncludePath(b.path("src/runner"));
    save_state_menu_tests.root_module.addIncludePath(b.path("src/launcher"));
    save_state_menu_tests.root_module.addCSourceFile(.{
        .file = b.path("src/runner/scale_neon.c"),
        .flags = &.{ "-std=c11", "-O3" },
    });
    save_state_menu_tests.root_module.addCSourceFile(.{
        .file = b.path("src/launcher/stb_image_impl.c"),
        .flags = &.{"-std=c99"},
    });
    const run_save_state_menu_tests = b.addRunArtifact(save_state_menu_tests);
    run_save_state_menu_tests.step.name = "run save_state_menu_tests";
    test_step.dependOn(&run_save_state_menu_tests.step);
    const save_state_menu_tests_step = b.step("save-state-menu-tests", "Run in-runner Save States menu tests");
    save_state_menu_tests_step.dependOn(&run_save_state_menu_tests.step);

    const mi_gfx_backend_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/platform/mi_gfx_test.zig"),
            .target = b.graph.host,
            .optimize = optimize,
            .link_libc = true,
            .imports = &.{.{ .name = "mi_gfx_backend", .module = host_mi_gfx_backend_mod }},
        }),
    });
    const run_mi_gfx_backend_tests = b.addRunArtifact(mi_gfx_backend_tests);
    run_mi_gfx_backend_tests.step.name = "run mi_gfx_backend_tests";
    test_step.dependOn(&run_mi_gfx_backend_tests.step);

    const mi_gfx_backend_impl_tests = b.addTest(.{ .root_module = host_mi_gfx_backend_mod });
    const run_mi_gfx_backend_impl_tests = b.addRunArtifact(mi_gfx_backend_impl_tests);
    run_mi_gfx_backend_impl_tests.step.name = "run mi_gfx_backend_impl_tests";
    test_step.dependOn(&run_mi_gfx_backend_impl_tests.step);

    const mi_gfx_backend_tests_step = b.step("mi-gfx-backend-tests", "Run shared MI GFX backend contract tests");
    mi_gfx_backend_tests_step.dependOn(&run_mi_gfx_backend_tests.step);
    mi_gfx_backend_tests_step.dependOn(&run_mi_gfx_backend_impl_tests.step);

    const mi_gfx_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/runner/mi_gfx_test.zig"),
            .target = b.graph.host,
            .optimize = optimize,
            .link_libc = true,
            .imports = &.{
                .{ .name = "display_effect", .module = host_display_effect_mod },
                .{ .name = "mi_gfx_backend", .module = host_mi_gfx_backend_mod },
                .{ .name = "device", .module = test_dev_mod },
            },
        }),
    });
    const run_mi_gfx_tests = b.addRunArtifact(mi_gfx_tests);
    run_mi_gfx_tests.step.name = "run mi_gfx_tests";
    test_step.dependOn(&run_mi_gfx_tests.step);
    const mi_gfx_tests_step = b.step("mi-gfx-tests", "Run MI_GFX ABI contract tests");
    mi_gfx_tests_step.dependOn(&run_mi_gfx_tests.step);

    host_settings_mod.addImport("osd", host_osd_mod);
    host_settings_mod.addImport("display_effect", host_display_effect_mod);

    host_vol_brt_mod.addImport("log", test_log_mod);

    const osd_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/ui/osd.zig"),
            .target = b.graph.host,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "z2d", .module = host_z2d_mod },
                .{ .name = "atlas", .module = host_atlas_mod },
                .{ .name = "ui", .module = host_ui_mod },
                .{ .name = "widgets", .module = host_widgets_mod },
                .{ .name = "display_effect", .module = host_display_effect_mod },
            },
        }),
    });
    const run_osd_tests = b.addRunArtifact(osd_tests);
    test_step.dependOn(&run_osd_tests.step);
    const osd_tests_step = b.step("osd-tests", "Run shared OSD tests");
    osd_tests_step.dependOn(&run_osd_tests.step);

    const console_settings_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/launcher/console_settings.zig"),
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
            .root_source_file = b.path("src/launcher/argon.zig"),
            .target = b.graph.host,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "toml", .module = platform_mod },
            },
        }),
    });
    const run_argon_tests = b.addRunArtifact(argon_tests);
    test_step.dependOn(&run_argon_tests.step);

    const input_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/input/input.zig"),
            .target = b.graph.host,
            .optimize = optimize,
            .imports = &.{.{ .name = "device", .module = test_dev_mod }},
        }),
    });
    addInputSourceFixtures(input_tests.root_module, b);
    const run_input_tests = b.addRunArtifact(input_tests);
    test_step.dependOn(&run_input_tests.step);
    const input_tests_step = b.step("input-tests", "Run launcher input host tests");
    input_tests_step.dependOn(&run_input_tests.step);

    const signal_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/runner/signal.zig"),
            .target = b.graph.host,
            .optimize = optimize,
        }),
    });
    const run_signal_tests = b.addRunArtifact(signal_tests);
    test_step.dependOn(&run_signal_tests.step);

    const savestate_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/runner/savestate.zig"),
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
            .root_source_file = b.path("src/runner/audio_ctl.zig"),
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
            .root_source_file = b.path("src/shared/idle.zig"),
            .target = b.graph.host,
            .optimize = optimize,
        }),
    });
    const run_idle_tests = b.addRunArtifact(idle_tests);
    test_step.dependOn(&run_idle_tests.step);

    const ff_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/runner/ff.zig"),
            .target = b.graph.host,
            .optimize = optimize,
        }),
    });
    const run_ff_tests = b.addRunArtifact(ff_tests);
    test_step.dependOn(&run_ff_tests.step);

    const daemon_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/launcher/daemon.zig"),
            .target = b.graph.host,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "device", .module = test_dev_mod },
                .{ .name = "fb", .module = test_fb_mod },
                .{ .name = "vol_brt", .module = host_vol_brt_mod },
                .{ .name = "backend", .module = test_backend_mod },
                .{ .name = "power", .module = host_power_mod },
                .{ .name = "lifecycle", .module = b.createModule(.{
                    .root_source_file = b.path("src/launcher/lifecycle.zig"),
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
            .root_source_file = b.path("src/launcher/power.zig"),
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
            .root_source_file = b.path("src/runner/input.zig"),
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
    test_step.dependOn(&run_argonrun_input_tests.step);
    const runner_input_tests_step = b.step("runner-input-tests", "Run runner input host tests");
    runner_input_tests_step.dependOn(&run_argonrun_input_tests.step);

    const vol_brt_tests = b.addTest(.{
        .root_module = host_vol_brt_mod,
    });
    const run_vol_brt_tests = b.addRunArtifact(vol_brt_tests);
    test_step.dependOn(&run_vol_brt_tests.step);

    const runner_control_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/runner/control_iteration.zig"),
            .target = b.graph.host,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "backend", .module = test_backend_mod },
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
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/ui/ui_layout.zig"),
            .target = b.graph.host,
            .optimize = optimize,
        }),
    });
    const run_ui_layout_tests = b.addRunArtifact(ui_layout_tests);
    test_step.dependOn(&run_ui_layout_tests.step);
    const ui_layout_tests_step = b.step("ui-layout-tests", "Run shared UI layout tests");
    ui_layout_tests_step.dependOn(&run_ui_layout_tests.step);

    const settings_tests = b.addTest(.{
        .root_module = host_settings_mod,
    });
    const run_settings_tests = b.addRunArtifact(settings_tests);
    test_step.dependOn(&run_settings_tests.step);
    const settings_tests_step = b.step("settings-tests", "Run shared settings tests");
    settings_tests_step.dependOn(&run_settings_tests.step);

    const host_argon_mod = b.createModule(.{
        .root_source_file = b.path("src/launcher/argon.zig"),
        .target = b.graph.host,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "toml", .module = platform_mod },
        },
    });

    const host_display_mod = b.createModule(.{
        .root_source_file = b.path("src/launcher/display.zig"),
        .target = b.graph.host,
        .optimize = optimize,
    });

    const host_browse_mod = b.createModule(.{
        .root_source_file = b.path("src/launcher/browse.zig"),
        .target = b.graph.host,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "argon", .module = host_argon_mod },
            .{ .name = "display", .module = host_display_mod },
            .{ .name = "log", .module = test_log_mod },
        },
    });

    const browse_tests = b.addTest(.{ .root_module = host_browse_mod });
    const run_browse_tests = b.addRunArtifact(browse_tests);
    run_browse_tests.step.name = "run browse_tests";
    test_step.dependOn(&run_browse_tests.step);
    const browse_tests_step = b.step("browse-tests", "Run browse tests");
    browse_tests_step.dependOn(&run_browse_tests.step);

    const host_recents_mod = b.createModule(.{
        .root_source_file = b.path("src/launcher/recents.zig"),
        .target = b.graph.host,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "argon", .module = host_argon_mod },
            .{ .name = "browse", .module = host_browse_mod },
            .{ .name = "display", .module = host_display_mod },
        },
    });

    const recents_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/launcher/recents.zig"),
            .target = b.graph.host,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "argon", .module = host_argon_mod },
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

    addInputSourceFixtures(host_input_mod, b);

    const host_device_notify_mod = b.createModule(.{
        .root_source_file = b.path("src/shared/device_notify.zig"),
        .target = b.graph.host,
        .optimize = optimize,
    });
    const device_notify_tests = b.addTest(.{ .root_module = host_device_notify_mod });
    const run_device_notify_tests = b.addRunArtifact(device_notify_tests);
    run_device_notify_tests.step.name = "run device_notify_tests";
    test_step.dependOn(&run_device_notify_tests.step);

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
        .root_source_file = b.path("src/launcher/view_mode.zig"),
        .target = b.graph.host,
        .optimize = optimize,
    });

    const view_mode_tests = b.addTest(.{ .root_module = host_view_mode_mod });
    const run_view_mode_tests = b.addRunArtifact(view_mode_tests);
    run_view_mode_tests.step.name = "run view_mode_tests";
    const view_mode_tests_step = b.step("view-mode-tests", "Run launcher browse-view host tests");
    view_mode_tests_step.dependOn(&run_view_mode_tests.step);
    test_step.dependOn(&run_view_mode_tests.step);
    const input_map_tests = b.addTest(.{ .root_module = host_input_map_mod });
    const run_input_map_tests = b.addRunArtifact(input_map_tests);
    const input_map_tests_step = b.step("input-map-tests", "Run button layout mapping tests");
    input_map_tests_step.dependOn(&run_input_map_tests.step);
    test_step.dependOn(&run_input_map_tests.step);

    host_osd_mod.addImport("input_map", host_input_map_mod);
    osd_tests.root_module.addImport("input_map", host_input_map_mod);

    const host_art_mod = b.createModule(.{
        .root_source_file = b.path("src/launcher/art.zig"),
        .target = b.graph.host,
        .optimize = optimize,
        .link_libc = true,
        .imports = &.{
            .{ .name = "log", .module = test_log_mod },
            .{ .name = "mi_gfx_backend", .module = host_mi_gfx_backend_mod },
        },
    });
    host_art_mod.addIncludePath(b.path("src/launcher"));

    const host_row_cache_mod = b.createModule(.{
        .root_source_file = b.path("src/launcher/row_cache.zig"),
        .target = b.graph.host,
        .optimize = optimize,
        .imports = &.{.{ .name = "art", .module = host_art_mod }},
    });
    const row_cache_tests = b.addTest(.{ .root_module = host_row_cache_mod });
    const run_row_cache_tests = b.addRunArtifact(row_cache_tests);
    const row_cache_tests_step = b.step("row-cache-tests", "Run launcher ROM row cache host tests");
    row_cache_tests_step.dependOn(&run_row_cache_tests.step);
    test_step.dependOn(&run_row_cache_tests.step);

    const host_background_cache_mod = b.createModule(.{
        .root_source_file = b.path("src/launcher/background_cache.zig"),
        .target = b.graph.host,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "art", .module = host_art_mod },
            .{ .name = "z2d", .module = host_z2d_mod },
        },
    });
    const background_cache_tests = b.addTest(.{ .root_module = host_background_cache_mod });
    const run_background_cache_tests = b.addRunArtifact(background_cache_tests);
    const background_cache_tests_step = b.step("background-cache-tests", "Run launcher background cache host tests");
    background_cache_tests_step.dependOn(&run_background_cache_tests.step);
    test_step.dependOn(&run_background_cache_tests.step);

    const host_osd_layer_cache_mod = b.createModule(.{
        .root_source_file = b.path("src/launcher/osd_layer_cache.zig"),
        .target = b.graph.host,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "art", .module = host_art_mod },
            .{ .name = "osd", .module = host_osd_mod },
            .{ .name = "z2d", .module = host_z2d_mod },
        },
    });
    const osd_layer_cache_tests = b.addTest(.{ .root_module = host_osd_layer_cache_mod });
    const run_osd_layer_cache_tests = b.addRunArtifact(osd_layer_cache_tests);
    const osd_layer_cache_tests_step = b.step("osd-layer-cache-tests", "Run launcher OSD layer cache host tests");
    osd_layer_cache_tests_step.dependOn(&run_osd_layer_cache_tests.step);
    test_step.dependOn(&run_osd_layer_cache_tests.step);

    const host_art_frame_plan_mod = b.createModule(.{
        .root_source_file = b.path("src/launcher/art_frame_plan.zig"),
        .target = b.graph.host,
        .optimize = optimize,
        .imports = &.{.{ .name = "art", .module = host_art_mod }},
    });
    host_mi_gfx_presenter_mod.addImport("art_frame_plan", host_art_frame_plan_mod);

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
        .root_source_file = b.path("src/launcher/screenshot.zig"),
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
        .root_source_file = b.path("src/launcher/autosave.zig"),
        .target = b.graph.host,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "argon", .module = host_argon_mod },
            .{ .name = "device", .module = test_dev_mod },
            .{ .name = "screenshot", .module = host_screenshot_mod },
            .{ .name = "log", .module = test_log_mod },
        },
    });
    const autosave_tests = b.addTest(.{ .root_module = host_autosave_mod });
    const run_autosave_tests = b.addRunArtifact(autosave_tests);
    run_autosave_tests.step.name = "run autosave_tests";
    const autosave_tests_step = b.step("autosave-tests", "Run latest autosave host tests");
    autosave_tests_step.dependOn(&run_autosave_tests.step);
    test_step.dependOn(&run_autosave_tests.step);

    const host_console_settings_mod = b.createModule(.{
        .root_source_file = b.path("src/launcher/console_settings.zig"),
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
        .root_source_file = b.path("src/launcher/test_runner.zig"),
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
            .root_source_file = b.path("src/launcher/ctx.zig"),
            .target = b.graph.host,
            .optimize = optimize,
            .link_libc = true,
            .imports = &.{
                .{ .name = "screen", .module = host_screen_mod },
                .{ .name = "art", .module = host_art_mod },
                .{ .name = "z2d", .module = host_z2d_mod },
                .{ .name = "browse", .module = host_browse_mod },
                .{ .name = "argon", .module = host_argon_mod },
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

    ctx_tests.root_module.addCSourceFile(.{
        .file = b.path("src/launcher/stb_image_impl.c"),
        .flags = &[_][]const u8{"-std=c99"},
    });
    ctx_tests.root_module.addIncludePath(b.path("src/launcher"));
    const run_ctx_tests = b.addRunArtifact(ctx_tests);
    run_ctx_tests.step.name = "run ctx_tests";
    const ctx_tests_step = b.step("ctx-tests", "Run launcher context ownership tests");
    ctx_tests_step.dependOn(&run_ctx_tests.step);
    test_step.dependOn(&run_ctx_tests.step);

    const dispatch_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/launcher/input_dispatch.zig"),
            .target = b.graph.host,
            .optimize = optimize,
            .link_libc = true,
            .imports = &.{
                .{ .name = "device", .module = test_dev_mod },
                .{ .name = "input", .module = host_input_mod },
                .{ .name = "screen", .module = host_screen_mod },
                .{ .name = "browse", .module = host_browse_mod },
                .{ .name = "argon", .module = host_argon_mod },
                .{ .name = "autosave", .module = host_autosave_mod },
                .{ .name = "art", .module = host_art_mod },
                .{ .name = "z2d", .module = host_z2d_mod },
                .{ .name = "osd", .module = host_osd_mod },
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
        .file = b.path("src/launcher/stb_image_impl.c"),
        .flags = &[_][]const u8{"-std=c99"},
    });
    dispatch_tests.root_module.addIncludePath(b.path("src/launcher"));
    const run_dispatch_tests = b.addRunArtifact(dispatch_tests);
    run_dispatch_tests.step.name = "run dispatch_tests";
    const dispatch_tests_step = b.step("dispatch-tests", "Run launcher input dispatch host tests");
    dispatch_tests_step.dependOn(&run_dispatch_tests.step);
    test_step.dependOn(&run_dispatch_tests.step);

    const art_worker_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/launcher/art_worker.zig"),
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
        .file = b.path("src/launcher/stb_image_impl.c"),
        .flags = &[_][]const u8{"-std=c99"},
    });
    art_worker_tests.root_module.addIncludePath(b.path("src/launcher"));
    const run_art_worker_tests = b.addRunArtifact(art_worker_tests);
    run_art_worker_tests.step.name = "run art_worker_tests";
    const art_worker_tests_step = b.step("art-worker-tests", "Run launcher artwork worker host tests");
    art_worker_tests_step.dependOn(&run_art_worker_tests.step);
    test_step.dependOn(&run_art_worker_tests.step);

    const screenshot_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/launcher/screenshot.zig"),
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
        .root_source_file = b.path("src/launcher/art_worker.zig"),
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
            .root_source_file = b.path("src/launcher/game_launch.zig"),
            .target = b.graph.host,
            .optimize = optimize,
            .link_libc = true,
            .imports = &.{
                .{ .name = "device", .module = test_dev_mod },
                .{ .name = "argon", .module = host_argon_mod },
                .{ .name = "autosave", .module = host_autosave_mod },
                .{ .name = "browse", .module = host_browse_mod },
                .{ .name = "runner", .module = test_runner_mod },
                .{ .name = "theme", .module = host_theme_mod },
                .{ .name = "input", .module = host_input_mod },
                .{ .name = "console_settings", .module = host_console_settings_mod },
                .{ .name = "tmpfs", .module = host_tmpfs_mod },
                .{ .name = "osd", .module = host_osd_mod },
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
        .root_source_file = b.path("src/launcher/game_launch.zig"),
        .target = b.graph.host,
        .optimize = optimize,
        .link_libc = true,
        .imports = &.{
            .{ .name = "device", .module = test_dev_mod },
            .{ .name = "argon", .module = host_argon_mod },
            .{ .name = "autosave", .module = host_autosave_mod },
            .{ .name = "browse", .module = host_browse_mod },
            .{ .name = "runner", .module = test_runner_mod },
            .{ .name = "theme", .module = host_theme_mod },
            .{ .name = "input", .module = host_input_mod },
            .{ .name = "console_settings", .module = host_console_settings_mod },
            .{ .name = "tmpfs", .module = host_tmpfs_mod },
            .{ .name = "osd", .module = host_osd_mod },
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
            .{ .name = "argon", .module = host_argon_mod },
            .{ .name = "autosave", .module = host_autosave_mod },
            .{ .name = "art", .module = host_art_mod },
            .{ .name = "z2d", .module = host_z2d_mod },
            .{ .name = "osd", .module = host_osd_mod },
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
        .root_source_file = b.path("src/launcher/pending_launch.zig"),
        .target = b.graph.host,
        .optimize = optimize,
        .link_libc = true,
        .imports = &.{
            .{ .name = "argon", .module = host_argon_mod },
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
    const pending_launch_tests = b.addTest(.{ .root_module = host_pending_launch_mod });
    const run_pending_launch_tests = b.addRunArtifact(pending_launch_tests);
    run_pending_launch_tests.step.name = "run pending_launch_tests";
    const pending_launch_tests_step = b.step("pending-launch-tests", "Run pending launcher request tests");
    pending_launch_tests_step.dependOn(&run_pending_launch_tests.step);
    test_step.dependOn(&run_pending_launch_tests.step);

    const host_coverflow_mod = b.createModule(.{
        .root_source_file = b.path("src/launcher/coverflow.zig"),
        .target = b.graph.host,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "art", .module = host_art_mod },
            .{ .name = "art_frame_plan", .module = host_art_frame_plan_mod },
            .{ .name = "atlas", .module = host_atlas_mod },
            .{ .name = "z2d", .module = host_z2d_mod },
        },
    });
    const coverflow_tests = b.addTest(.{ .root_module = host_coverflow_mod });
    const run_coverflow_tests = b.addRunArtifact(coverflow_tests);
    run_coverflow_tests.step.name = "run coverflow_tests";
    const coverflow_tests_step = b.step("coverflow-tests", "Run launcher coverflow host tests");
    coverflow_tests_step.dependOn(&run_coverflow_tests.step);
    test_step.dependOn(&run_coverflow_tests.step);
    const host_dar_mod = b.createModule(.{
        .root_source_file = b.path("src/launcher/dar.zig"),
        .target = b.graph.host,
        .optimize = optimize,
    });
    const host_fast_scroll_mod = b.createModule(.{
        .root_source_file = b.path("src/launcher/fast_scroll.zig"),
        .target = b.graph.host,
        .optimize = optimize,
    });
    const scheduler_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/launcher/scheduler.zig"),
            .target = b.graph.host,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "device", .module = test_dev_mod },
                .{ .name = "input", .module = host_input_mod },
                .{ .name = "screen", .module = host_screen_mod },
                .{ .name = "browse", .module = host_browse_mod },
                .{ .name = "argon", .module = host_argon_mod },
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
    const host_chrome_layout_mod = b.createModule(.{ .root_source_file = b.path("src/ui/ui_layout.zig"), .target = b.graph.host, .optimize = optimize });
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
    const footer_tests = b.addTest(.{ .root_module = host_footer_mod });
    save_state_menu_tests.root_module.addImport("footer", host_footer_mod);
    save_state_menu_tests.root_module.addImport("theme", host_theme_mod);
    const run_footer_tests = b.addRunArtifact(footer_tests);
    test_step.dependOn(&run_footer_tests.step);
    const footer_tests_step = b.step("footer-tests", "Run launcher footer tests");
    footer_tests_step.dependOn(&run_footer_tests.step);
    const host_render_frame_mod = b.createModule(.{
        .root_source_file = b.path("src/launcher/render_frame.zig"),
        .target = b.graph.host,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "z2d", .module = host_z2d_mod },
            .{ .name = "ui", .module = host_ui_mod },
            .{ .name = "art", .module = host_art_mod },
            .{ .name = "art_frame_plan", .module = host_art_frame_plan_mod },
            .{ .name = "row_cache", .module = host_row_cache_mod },
            .{ .name = "art_worker", .module = host_art_worker_mod },
            .{ .name = "launcher_transition", .module = host_launcher_transition_mod },
            .{ .name = "ui_layout", .module = host_chrome_layout_mod },
        },
    });
    // Host-only Brick simulator. It never links hardware libraries or opens device nodes.
    const brick_sim_device_mod = b.createModule(.{
        .root_source_file = b.path("src/devices/device.zig"),
        .target = b.graph.host,
        .optimize = optimize,
    });
    brick_sim_device_mod.addImport("build_options", build_options.createModule());
    const brick_sim_charging_mod = b.createModule(.{
        .root_source_file = b.path("src/launcher/charging_render.zig"),
        .target = b.graph.host,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "ui_layout", .module = host_chrome_layout_mod },
            .{ .name = "z2d", .module = host_z2d_mod },
            .{ .name = "atlas", .module = host_atlas_mod },
        },
    });
    const brick_sim_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/devices/brick_sim_test.zig"),
            .target = b.graph.host,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "device", .module = brick_sim_device_mod },
                .{ .name = "ui_layout", .module = host_chrome_layout_mod },
                .{ .name = "z2d", .module = host_z2d_mod },
                .{ .name = "charging_render", .module = brick_sim_charging_mod },
            },
        }),
    });
    const run_brick_sim_tests = b.addRunArtifact(brick_sim_tests);
    const brick_sim_step = b.step("brick-sim-tests", "Run simulated Brick host frame tests (NOT SAFE FOR REAL BRICK HARDWARE)");
    if (device == .brick) {
        brick_sim_step.dependOn(&run_brick_sim_tests.step);
    } else {
        brick_sim_step.dependOn(&b.addFail("brick-sim-tests requires -Ddevice=brick (host simulation only)").step);
    }
    const render_frame_tests = b.addTest(.{ .root_module = host_render_frame_mod });
    const run_render_frame_tests = b.addRunArtifact(render_frame_tests);
    test_step.dependOn(&run_render_frame_tests.step);
    const render_frame_tests_step = b.step("render-frame-tests", "Run launcher render frame tests");
    render_frame_tests_step.dependOn(&run_render_frame_tests.step);

    const host_boot_mod = b.createModule(.{
        .root_source_file = b.path("src/launcher/boot.zig"),
        .target = b.graph.host,
        .optimize = optimize,
        .link_libc = true,
        .imports = &.{
            .{ .name = "device", .module = test_dev_mod },
            .{ .name = "toml", .module = platform_mod },
            .{ .name = "settings", .module = host_settings_mod },
            .{ .name = "theme", .module = host_theme_mod },
            .{ .name = "console_settings", .module = host_console_settings_mod },
            .{ .name = "argon", .module = host_argon_mod },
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
    const boot_tests = b.addTest(.{ .root_module = host_boot_mod });
    const run_boot_tests = b.addRunArtifact(boot_tests);
    run_boot_tests.step.name = "run boot_tests";
    const boot_tests_step = b.step("boot-tests", "Run launcher boot host tests");
    boot_tests_step.dependOn(&run_boot_tests.step);
    test_step.dependOn(&run_boot_tests.step);

    const host_test_game_launch_mod = b.createModule(.{
        .root_source_file = b.path("src/launcher/test_game_launch.zig"),
        .target = b.graph.host,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "argon", .module = host_argon_mod },
            .{ .name = "autosave", .module = host_autosave_mod },
            .{ .name = "input_map", .module = host_input_map_mod },
            .{ .name = "osd", .module = host_osd_mod },
        },
    });

    const host_launch_runtime_mod = b.createModule(.{
        .root_source_file = b.path("src/launcher/launch_runtime.zig"),
        .target = b.graph.host,
        .optimize = optimize,
        .link_libc = true,
        .imports = &.{
            .{ .name = "argon", .module = host_argon_mod },
            .{ .name = "autosave", .module = host_autosave_mod },
            .{ .name = "boot", .module = host_boot_mod },
            .{ .name = "browse", .module = host_browse_mod },
            .{ .name = "game_launch", .module = host_test_game_launch_mod },
            .{ .name = "input_dispatch", .module = host_input_dispatch_mod },
            .{ .name = "input_map", .module = host_input_map_mod },
            .{ .name = "launcher_transition", .module = host_launcher_transition_mod },
            .{ .name = "osd", .module = host_osd_mod },
            .{ .name = "pending_launch", .module = host_pending_launch_mod },
            .{ .name = "runner", .module = test_runner_mod },
            .{ .name = "screen", .module = host_screen_mod },
            .{ .name = "theme", .module = host_theme_mod },
            .{ .name = "tmpfs", .module = host_tmpfs_mod },
            .{ .name = "z2d", .module = host_z2d_mod },
            .{ .name = "log", .module = test_log_mod },
        },
    });
    const launch_runtime_tests = b.addTest(.{ .root_module = host_launch_runtime_mod });
    const run_launch_runtime_tests = b.addRunArtifact(launch_runtime_tests);
    run_launch_runtime_tests.step.name = "run launch_runtime_tests";
    const launch_runtime_tests_step = b.step("launch-runtime-tests", "Run launcher launch runtime host tests");
    launch_runtime_tests_step.dependOn(&run_launch_runtime_tests.step);
    test_step.dependOn(&run_launch_runtime_tests.step);

    const host_scheduler_mod = b.createModule(.{
        .root_source_file = b.path("src/launcher/scheduler.zig"),
        .target = b.graph.host,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "device", .module = test_dev_mod },
            .{ .name = "input", .module = host_input_mod },
            .{ .name = "screen", .module = host_screen_mod },
            .{ .name = "browse", .module = host_browse_mod },
            .{ .name = "argon", .module = host_argon_mod },
            .{ .name = "input_dispatch", .module = host_input_dispatch_mod },
            .{ .name = "dar", .module = host_dar_mod },
            .{ .name = "fast_scroll", .module = host_fast_scroll_mod },
        },
    });

    const host_art_schedule_mod = b.createModule(.{
        .root_source_file = b.path("src/launcher/art_schedule.zig"),
        .target = b.graph.host,
        .optimize = optimize,
        .link_libc = true,
        .imports = &.{
            .{ .name = "art", .module = host_art_mod },
            .{ .name = "art_worker", .module = host_art_worker_mod },
            .{ .name = "argon", .module = host_argon_mod },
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
            .{ .name = "toml", .module = platform_mod },
            .{ .name = "scheduler", .module = host_scheduler_mod },
            .{ .name = "screen", .module = host_screen_mod },
            .{ .name = "settings", .module = host_settings_mod },
            .{ .name = "theme", .module = host_theme_mod },
            .{ .name = "tmpfs", .module = host_tmpfs_mod },
            .{ .name = "z2d", .module = host_z2d_mod },
        },
    });
    const art_schedule_tests = b.addTest(.{ .root_module = host_art_schedule_mod });
    const run_art_schedule_tests = b.addRunArtifact(art_schedule_tests);
    run_art_schedule_tests.step.name = "run art_schedule_tests";
    const art_schedule_tests_step = b.step("art-schedule-tests", "Run launcher artwork scheduling host tests");
    art_schedule_tests_step.dependOn(&run_art_schedule_tests.step);
    test_step.dependOn(&run_art_schedule_tests.step);

    const host_input_runtime_mod = b.createModule(.{
        .root_source_file = b.path("src/launcher/input_runtime.zig"),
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
            .{ .name = "argon", .module = host_argon_mod },
            .{ .name = "input_dispatch", .module = host_input_dispatch_mod },
            .{ .name = "game_launch", .module = host_game_launch_mod },
            .{ .name = "pending_launch", .module = host_pending_launch_mod },
            .{ .name = "autosave", .module = host_autosave_mod },
            .{ .name = "theme", .module = host_theme_mod },
            .{ .name = "settings", .module = host_settings_mod },
            .{ .name = "console_settings", .module = host_console_settings_mod },
            .{ .name = "tmpfs", .module = host_tmpfs_mod },
            .{ .name = "osd", .module = host_osd_mod },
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
    const input_runtime_tests = b.addTest(.{ .root_module = host_input_runtime_mod });
    const run_input_runtime_tests = b.addRunArtifact(input_runtime_tests);
    run_input_runtime_tests.step.name = "run input_runtime_tests";
    const input_runtime_tests_step = b.step("input-runtime-tests", "Run launcher input runtime host tests");
    input_runtime_tests_step.dependOn(&run_input_runtime_tests.step);
    test_step.dependOn(&run_input_runtime_tests.step);

    const host_marquee_mod = b.createModule(.{
        .root_source_file = b.path("src/launcher/marquee.zig"),
        .target = b.graph.host,
        .optimize = optimize,
    });
    const host_idle_mod = b.createModule(.{
        .root_source_file = b.path("src/shared/idle.zig"),
        .target = b.graph.host,
        .optimize = optimize,
    });
    const host_render_mod = b.createModule(.{
        .root_source_file = b.path("src/launcher/render_mod.zig"),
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
            .{ .name = "row_cache", .module = host_row_cache_mod },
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
        .root_source_file = b.path("src/launcher/chrome.zig"),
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
            .{ .name = "render_mod", .module = host_render_mod },
        },
    });
    const host_lifecycle_mod = b.createModule(.{
        .root_source_file = b.path("src/launcher/lifecycle.zig"),
        .target = b.graph.host,
        .optimize = optimize,
    });
    const host_daemon_mod = b.createModule(.{
        .root_source_file = b.path("src/launcher/daemon.zig"),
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
            .root_source_file = b.path("src/launcher/frame_loop.zig"),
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
                .{ .name = "render_mod", .module = host_render_mod },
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
                .{ .name = "mi_gfx_presenter", .module = host_mi_gfx_presenter_mod },
                .{ .name = "osd_layer_cache", .module = host_osd_layer_cache_mod },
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
        .{ .name = "row_cache", .module = host_row_cache_mod },
        .{ .name = "z2d", .module = host_z2d_mod },
        .{ .name = "screen", .module = host_screen_mod },
        .{ .name = "browse", .module = host_browse_mod },
        .{ .name = "atlas", .module = host_atlas_mod },
        .{ .name = "input_dispatch", .module = host_input_dispatch_mod },
        .{ .name = "widgets", .module = host_widgets_mod },
        .{ .name = "render_frame", .module = host_render_frame_mod },
        .{ .name = "marquee", .module = b.createModule(.{
            .root_source_file = b.path("src/launcher/marquee.zig"),
            .target = b.graph.host,
            .optimize = optimize,
        }) },
        .{ .name = "coverflow", .module = host_coverflow_mod },
        .{ .name = "footer", .module = host_footer_mod },
        .{ .name = "ui", .module = host_ui_mod },
    };
    const rom_renderer_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/launcher/screens/rom_browse/render.zig"),
            .target = b.graph.host,
            .optimize = optimize,
            .link_libc = true,
            .imports = renderer_test_imports,
        }),
    });
    const button_layout_renderer_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/launcher/screens/button_layout/render.zig"),
            .target = b.graph.host,
            .optimize = optimize,
            .link_libc = true,
            .imports = renderer_test_imports,
        }),
    });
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

    const run_msg = b.addSystemCommand(&.{ "sh", "-c", "echo 'argon is an ARM binary and cannot run on the host. Build with: zig build -Doptimize=ReleaseFast, then copy zig-out/bin/argon to the device (e.g. /mnt/SDCARD/argon) and launch it there.'; exit 1" });
    const run_step = b.step("run", "Explain how to copy the build to the device (cannot run on host)");
    run_step.dependOn(&run_msg.step);

    const fb_mod = b.createModule(.{
        .root_source_file = b.path("src/platform/fb.zig"),
        .target = target,
        .optimize = optimize,
    });
    exe.root_module.addImport("fb", fb_mod);

    const power_mod = b.createModule(.{
        .root_source_file = b.path("src/launcher/power.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "device", .module = device_mod },
            .{ .name = "fb", .module = fb_mod },
            .{ .name = "vol_brt", .module = vol_brt_mod },
            .{ .name = "backend", .module = test_backend_mod },
        },
    });

    const mi_gfx_presenter_mod = b.createModule(.{
        .root_source_file = b.path("src/launcher/mi_gfx_presenter.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .imports = &.{
            .{ .name = "device", .module = device_mod },
            .{ .name = "fb", .module = fb_mod },
            .{ .name = "mi_gfx_backend", .module = mi_gfx_backend_mod },
            .{ .name = "art_frame_plan", .module = art_frame_plan_mod },
            .{ .name = "z2d", .module = z2d_mod },
        },
    });
    exe.root_module.addImport("mi_gfx_presenter", mi_gfx_presenter_mod);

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

    runner_mod.addImport("backend", flip_backend_mod);
    runner_mod.addImport("mi_gfx_backend", mi_gfx_backend_mod);

    runner_mod.addImport("build_options", build_options.createModule());
    runner_mod.addIncludePath(b.path("vendor/libretro-common/include"));

    runner_mod.addCSourceFile(.{
        .file = b.path("src/runner/scale_neon.c"),
        .flags = &[_][]const u8{ "-std=c11", "-mfpu=neon-vfpv4", "-mfloat-abi=hard", "-marm", "-O3" },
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
        .flags = &[_][]const u8{ "-std=c11", "-mfpu=neon-vfpv4", "-mfloat-abi=hard", "-marm", "-O3" },
    });
    scale_neon_harness.root_module.addIncludePath(b.path("src/runner"));
    const scale_neon_target_test = b.step("scale-neon-target-test", "Compile the ARM NEON scaler comparison harness");
    scale_neon_target_test.dependOn(&scale_neon_harness.step);

    runner_mod.addIncludePath(b.path("src/launcher"));

    exe.root_module.addImport("runner", runner_mod);

    exe.root_module.addImport("device", device_mod);

    const log_mod = b.createModule(.{
        .root_source_file = b.path("src/launcher/log.zig"),
        .target = target,
        .optimize = optimize,
    });
    log_mod.addImport("device", device_mod);
    exe.root_module.addImport("log", log_mod);
    browse_mod.addImport("log", log_mod);

    vol_brt_mod.addImport("log", log_mod);

    art_mod.addImport("log", log_mod);

    runner_mod.addImport("log", log_mod);
    power_mod.addImport("log", log_mod);

    const art_worker_mod = b.createModule(.{
        .root_source_file = b.path("src/launcher/art_worker.zig"),
        .link_libc = true,
        .imports = &.{
            .{ .name = "art", .module = art_mod },
            .{ .name = "device", .module = device_mod },
            .{ .name = "log", .module = log_mod },
        },
    });
    art_worker_mod.addIncludePath(b.path("src/launcher"));
    exe.root_module.addImport("art_worker", art_worker_mod);

    const device_chrome_layout_mod = b.createModule(.{ .root_source_file = b.path("src/ui/ui_layout.zig"), .target = target, .optimize = optimize });
    osd_mod.addImport("ui_layout", device_chrome_layout_mod);
    runner_mod.addImport("ui_layout", device_chrome_layout_mod);
    exe.root_module.addImport("ui_layout", device_chrome_layout_mod);
    const render_frame_mod = b.createModule(.{
        .root_source_file = b.path("src/launcher/render_frame.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "z2d", .module = z2d_mod },
            .{ .name = "ui", .module = ui_mod },
            .{ .name = "art", .module = art_mod },
            .{ .name = "art_frame_plan", .module = art_frame_plan_mod },
            .{ .name = "row_cache", .module = row_cache_mod },
            .{ .name = "art_worker", .module = art_worker_mod },
            .{ .name = "launcher_transition", .module = launcher_transition_mod },
            .{ .name = "ui_layout", .module = device_chrome_layout_mod },
        },
    });
    exe.root_module.addImport("render_frame", render_frame_mod);

    const screenshot_mod = b.createModule(.{
        .root_source_file = b.path("src/launcher/screenshot.zig"),
        .imports = &.{
            .{ .name = "device", .module = device_mod },
            .{ .name = "z2d", .module = z2d_mod },
            .{ .name = "log", .module = log_mod },
            .{ .name = "core_frame", .module = core_frame_mod },
        },
    });
    exe.root_module.addImport("screenshot", screenshot_mod);

    const autosave_mod = b.createModule(.{
        .root_source_file = b.path("src/launcher/autosave.zig"),
        .imports = &.{
            .{ .name = "argon", .module = argon_named_mod },
            .{ .name = "device", .module = device_mod },
            .{ .name = "screenshot", .module = screenshot_mod },
        },
    });
    exe.root_module.addImport("autosave", autosave_mod);
    autosave_mod.addImport("log", log_mod);

    const console_settings_mod = b.createModule(.{
        .root_source_file = b.path("src/launcher/console_settings.zig"),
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
        .root_source_file = b.path("src/launcher/game_launch.zig"),
        .imports = &.{
            .{ .name = "device", .module = device_mod },
            .{ .name = "argon", .module = argon_named_mod },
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
            .{ .name = "argon", .module = argon_named_mod },
            .{ .name = "autosave", .module = autosave_mod },
            .{ .name = "art", .module = art_mod },
            .{ .name = "z2d", .module = z2d_mod },
            .{ .name = "osd", .module = osd_mod },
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
        .root_source_file = b.path("src/launcher/boot.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .imports = &.{
            .{ .name = "device", .module = device_mod },
            .{ .name = "toml", .module = platform_mod },
            .{ .name = "settings", .module = settings_mod },
            .{ .name = "theme", .module = theme_mod },
            .{ .name = "argon", .module = argon_named_mod },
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
        .root_source_file = b.path("src/launcher/pending_launch.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "argon", .module = argon_named_mod },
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
        .root_source_file = b.path("src/launcher/launch_runtime.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .imports = &.{
            .{ .name = "argon", .module = argon_named_mod },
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
        .root_source_file = b.path("src/launcher/scheduler.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "device", .module = device_mod },
            .{ .name = "z2d", .module = z2d_mod },
            .{ .name = "input", .module = input_mod },
            .{ .name = "screen", .module = screen_mod },
            .{ .name = "browse", .module = browse_mod },
            .{ .name = "argon", .module = argon_named_mod },
            .{ .name = "input_dispatch", .module = dispatch_mod },
            .{ .name = "dar", .module = dar_mod },
            .{ .name = "fast_scroll", .module = fast_scroll_mod },
        },
    });
    exe.root_module.addImport("scheduler", scheduler_mod);

    const art_schedule_mod = b.createModule(.{
        .root_source_file = b.path("src/launcher/art_schedule.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .imports = &.{
            .{ .name = "art", .module = art_mod },
            .{ .name = "art_worker", .module = art_worker_mod },
            .{ .name = "argon", .module = argon_named_mod },
            .{ .name = "browse", .module = browse_mod },
            .{ .name = "fast_scroll", .module = fast_scroll_mod },
            .{ .name = "input_dispatch", .module = dispatch_mod },
            .{ .name = "scheduler", .module = scheduler_mod },
            .{ .name = "screen", .module = screen_mod },
        },
    });
    exe.root_module.addImport("art_schedule", art_schedule_mod);

    const input_runtime_mod = b.createModule(.{
        .root_source_file = b.path("src/launcher/input_runtime.zig"),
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
            .{ .name = "argon", .module = argon_named_mod },
            .{ .name = "input_dispatch", .module = dispatch_mod },
            .{ .name = "dar", .module = dar_mod },
            .{ .name = "fast_scroll", .module = fast_scroll_mod },
            .{ .name = "art_worker", .module = art_worker_mod },
            .{ .name = "launch_runtime", .module = launch_runtime_mod },
            .{ .name = "scheduler", .module = scheduler_mod },
            .{ .name = "vol_brt", .module = vol_brt_mod },
            .{ .name = "osd", .module = osd_mod },
            .{ .name = "device_notify", .module = device_notify_mod },
        },
    });
    exe.root_module.addImport("input_runtime", input_runtime_mod);

    const daemon_mod = b.createModule(.{
        .root_source_file = b.path("src/launcher/daemon.zig"),
        .target = target,
        .optimize = optimize,
    });
    daemon_mod.addImport("device", device_mod);
    daemon_mod.addImport("vol_brt", vol_brt_mod);
    daemon_mod.addImport("power", power_mod);
    daemon_mod.addImport("lifecycle", b.createModule(.{
        .root_source_file = b.path("src/launcher/lifecycle.zig"),
        .target = target,
        .optimize = optimize,
    }));

    daemon_mod.addImport("log", log_mod);
    exe.root_module.addImport("daemon", daemon_mod);

    const charging_screen_mod = b.createModule(.{
        .root_source_file = b.path("src/launcher/charging_screen.zig"),
        .imports = &.{
            .{ .name = "ui_layout", .module = device_chrome_layout_mod },
            .{ .name = "device", .module = device_mod },
            .{ .name = "z2d", .module = z2d_mod },
            .{ .name = "ui", .module = ui_mod },
            .{ .name = "atlas", .module = atlas_mod },
            .{ .name = "input", .module = input_mod },
            .{ .name = "tmpfs", .module = tmpfs_mod },
            .{ .name = "daemon", .module = daemon_mod },
            .{ .name = "fb", .module = fb_mod },
            .{ .name = "idle", .module = idle_mod },
        },
    });
    exe.root_module.addImport("charging_screen", charging_screen_mod);

    const charging_layout_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/launcher/charging_layout.zig"),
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
            .root_source_file = b.path("src/launcher/charging_render.zig"),
            .target = b.graph.host,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "ui_layout", .module = host_chrome_layout_mod },
                .{ .name = "z2d", .module = host_z2d_mod },
                .{ .name = "atlas", .module = host_atlas_mod },
            },
        }),
    });
    const run_charging_render_tests = b.addRunArtifact(charging_render_tests);
    test_step.dependOn(&run_charging_render_tests.step);
    charging_layout_tests_step.dependOn(&run_charging_render_tests.step);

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
        .root_source_file = b.path("src/launcher/render_mod.zig"),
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
            .{ .name = "row_cache", .module = row_cache_mod },
            .{ .name = "marquee", .module = marquee_mod },
            .{ .name = "footer", .module = footer_mod },
            .{ .name = "input_dispatch", .module = dispatch_mod },
            .{ .name = "browse", .module = browse_mod },

            .{ .name = "art", .module = art_mod },

            .{ .name = "render_frame", .module = render_frame_mod },
            .{ .name = "launcher_transition", .module = launcher_transition_mod },
        },
    });
    exe.root_module.addImport("render_mod", render_mod);

    const chrome_mod = b.createModule(.{
        .root_source_file = b.path("src/launcher/chrome.zig"),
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
            .{ .name = "render_mod", .module = render_mod },
        },
    });
    exe.root_module.addImport("chrome", chrome_mod);

    const frame_loop_mod = b.createModule(.{
        .root_source_file = b.path("src/launcher/frame_loop.zig"),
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
            .{ .name = "render_mod", .module = render_mod },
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
            .{ .name = "mi_gfx_presenter", .module = mi_gfx_presenter_mod },
            .{ .name = "osd_layer_cache", .module = osd_layer_cache_mod },
            .{ .name = "background_cache", .module = background_cache_mod },
            .{ .name = "tmpfs", .module = tmpfs_mod },
            .{ .name = "vol_brt", .module = vol_brt_mod },
            .{ .name = "log", .module = log_mod },
        },
    });
    exe.root_module.addImport("frame_loop", frame_loop_mod);

    exe.root_module.addIncludePath(b.path("vendor/libretro-common/include"));

    const cores_step = b.step("cores", "Cross-compile all libretro cores for arm-linux-gnueabihf");
    const core_target = "arm-linux-gnueabihf.2.17.0";

    const CoreConfig = struct {
        name: []const u8,
        dir: []const u8,
        makefile: []const u8,
        output: []const u8,
        tag: []const u8,
        platform: []const u8 = "classic_armv7_a7",
        extra_make_args: []const u8 = "",
        neon_cflags: []const u8 = "-mfpu=neon-vfpv4 -mfloat-abi=hard -marm",
        patches: []const []const u8 = &.{},
        patches_base: []const u8 = "",

        uses_cxx: bool = false,
    };

    const core_configs = [_]CoreConfig{
        .{ .name = "gambatte", .dir = "vendor/cores/gambatte", .makefile = "Makefile.libretro", .output = "gambatte_libretro.so", .tag = "GB", .platform = "unix", .uses_cxx = true },

        .{ .name = "gpsp", .dir = "vendor/cores/gpsp", .makefile = "Makefile", .output = "gpsp_libretro.so", .tag = "GBA", .platform = "unix", .extra_make_args = " arch=arm CPU_ARCH=arm HAVE_DYNAREC=1", .neon_cflags = "" },
        .{
            .name = "fceumm",
            .dir = "vendor/cores/fceumm",
            .makefile = "Makefile.libretro",
            .output = "fceumm_libretro.so",
            .tag = "NES",
            .platform = "unix",
            .patches = &.{
                "vendor/patches/fceumm/0001-zig-no-undefined.patch",
            },
            .patches_base = "vendor/cores/fceumm",
        },

        .{
            .name = "snes9x2005_plus",
            .dir = "vendor/cores/snes9x2005",
            .makefile = "Makefile",
            .output = "snes9x2005_plus_libretro.so",
            .tag = "SNES",
            .platform = "unix",

            .neon_cflags = "-mfpu=neon-vfpv4 -mfloat-abi=hard -marm -mcpu=cortex_a7" ++
                " -ffast-math -fsingle-precision-constant -fomit-frame-pointer" ++
                " -Ofast -DNDEBUG" ++
                " -fno-stack-protector -fno-ident" ++
                " -falign-functions=1 -falign-jumps=1 -falign-loops=1" ++
                " -fno-unwind-tables -fno-asynchronous-unwind-tables -fno-unroll-loops" ++
                " -fmerge-all-constants -fno-math-errno" ++
                " -DLSB_FIRST -DFAST_ALIGNED_LSB_WORD_ACCESS -DRIGHTSHIFT_IS_SAR",
            .extra_make_args = " USE_BLARGG_APU=1",
        },

        .{
            .name = "mednafen_supafaust",
            .dir = "vendor/cores/beetle_supafaust",
            .makefile = "Makefile",
            .output = "mednafen_supafaust_libretro.so",
            .tag = "SNES",
            .platform = "unix",
            .uses_cxx = true,
            .neon_cflags = "-mfpu=neon-vfpv4 -mfloat-abi=hard -marm -mcpu=cortex_a7" ++
                " -ffast-math -fsingle-precision-constant -fomit-frame-pointer" ++
                " -Ofast -DNDEBUG" ++
                " -fno-stack-protector -fno-ident" ++
                " -falign-functions=1 -falign-jumps=1 -falign-loops=1" ++
                " -fno-unwind-tables -fno-asynchronous-unwind-tables -fno-unroll-loops" ++
                " -fmerge-all-constants -fno-math-errno",
            .extra_make_args = "",
            .patches = &.{
                "vendor/patches/supafaust/0001-drop-lto-flags.patch",
                "vendor/patches/supafaust/0002-honor-renderer-option.patch",
            },
            .patches_base = "vendor/cores/beetle_supafaust",
        },

        .{
            .name = "picodrive",
            .dir = "vendor/cores/picodrive",
            .makefile = "Makefile.libretro",
            .output = "picodrive_libretro.so",
            .tag = "MD",
            .platform = "unix",

            .neon_cflags = "-mfpu=neon-vfpv4 -mfloat-abi=hard -marm -mcpu=cortex_a7" ++
                " -ffast-math -fsingle-precision-constant -fomit-frame-pointer" ++
                " -Ofast -DNDEBUG" ++
                " -fno-stack-protector -fno-ident" ++
                " -falign-functions=1 -falign-jumps=1 -falign-loops=1" ++
                " -fno-unwind-tables -fno-asynchronous-unwind-tables -fno-unroll-loops" ++
                " -fmerge-all-constants -fno-math-errno",
            .extra_make_args = " ARCH=arm" ++
                " use_cyclone=0 use_fame=1 use_drz80=0 use_cz80=1" ++
                " asm_render=0 asm_memory=0 asm_ym2612=0 asm_misc=0" ++
                " asm_cdmemory=0 asm_32xdraw=0 asm_32xmemory=0 asm_mix=0" ++
                " use_svpdrc=0",
        },

        .{
            .name = "pcsx_rearmed",
            .dir = "vendor/cores/pcsx_rearmed",
            .makefile = "Makefile.libretro",
            .output = "pcsx_rearmed_libretro.so",
            .tag = "PS1",
            .platform = "unix",

            .neon_cflags = "-mfpu=neon-vfpv4 -mfloat-abi=hard -marm -mcpu=cortex_a7" ++
                " -ffast-math -fsingle-precision-constant -fomit-frame-pointer",
            .extra_make_args = " DYNAREC=ari64 BUILTIN_GPU=neon HAVE_NEON_ASM=1 HAVE_CHD=1 HAVE_PHYSICAL_CDROM=0 USE_ASYNC_CDROM=0 USE_LIBRETRO_VFS=1" ++
                " HAVE_NEON=1 CPU_ARCH=arm ARCH=arm OPTIMIZE=\"-Ofast -DNDEBUG=1\"",
        },

        .{
            .name = "dsperate",
            .dir = "src/runner/dsperate",
            .makefile = "Makefile.libretro",
            .output = "dsperate_libretro.so",
            .tag = "DS",
            .platform = "unix",
            .uses_cxx = true,
            .neon_cflags = "-mfpu=neon-vfpv4 -mfloat-abi=hard -marm -mcpu=cortex_a7 -O3 -DNDEBUG",
            .extra_make_args = " shared DSPERATE_JIT=1 DSPERATE_NEON=1 DSPERATE_HOST_ARM32=1 DSPERATE_A32_SUBSET=1" ++
                " DSPERATE_R3D_THREADS_DEFAULT=3 DSPERATE_2D_THREAD_DEFAULT=1",
            .patches = &.{
                "vendor/patches/dsperate/0001-zig-clang-compat.patch",
                "vendor/patches/dsperate/0002-armv7-neon-depth-unaligned.patch",
                "vendor/patches/dsperate/0003-fixed-worker-defaults.patch",
                "vendor/patches/dsperate/0004-jit-per-cpu-entries.patch",
            },
            .patches_base = "vendor/cores/dsperate",
        },
    };

    const clean_step = b.step("clean", "Restore core sources changed by builds");
    const clean_cmd = b.addSystemCommand(&.{ "sh", "tools/clean_build.sh" });
    clean_step.dependOn(&clean_cmd.step);

    const clean_tests_step = b.step("clean-tests", "Test build cleanup");
    const clean_tests_cmd = b.addSystemCommand(&.{ "sh", "tools/clean_build_test.sh" });
    clean_tests_step.dependOn(&clean_tests_cmd.step);

    const patch_state_test_cmd = b.addSystemCommand(&.{ "sh", "tools/patch_state_test.sh" });
    const patch_state_test_step = b.step("patch-state-tests", "Test incomplete patch detection");
    patch_state_test_step.dependOn(&patch_state_test_cmd.step);
    test_step.dependOn(&patch_state_test_cmd.step);

    inline for (core_configs) |core| {
        const shell_cmd = comptime blk: {
            var cmd: []const u8 = "";
            const patch_base = if (core.patches_base.len > 0) core.patches_base else core.dir;

            for (core.patches, 0..) |patch_path, i| {
                if (i > 0) cmd = cmd ++ " && ";
                cmd = cmd ++ "sh tools/apply_patch.sh '" ++ patch_base ++ "' '" ++ patch_path ++ "'";
            }
            if (cmd.len > 0) cmd = cmd ++ " && ";

            const cc_wrapper = if (core.uses_cxx) "tools/zig-cxx-wrapper.sh" else "tools/zig-cc-wrapper.sh";
            cmd = cmd ++
                "CFLAGS='" ++ core.neon_cflags ++ "' " ++
                "make -C '" ++ core.dir ++ "'" ++
                " -f '" ++ core.makefile ++ "'" ++
                " platform=" ++ core.platform ++
                core.extra_make_args ++
                " CC=\"$(pwd)/" ++ cc_wrapper ++ " -target " ++ core_target ++ "\"" ++
                " CXX=\"$(pwd)/" ++ cc_wrapper ++ " -target " ++ core_target ++ "\"" ++
                " AS=\"$(pwd)/tools/zig-cc-wrapper.sh -target " ++ core_target ++ "\"" ++
                " -j4";
            break :blk cmd;
        };

        const make_cmd = b.addSystemCommand(&.{ "sh", "-c", shell_cmd });
        const install_core = b.addInstallFile(
            b.path(core.dir ++ "/" ++ core.output),
            "cores/" ++ core.tag ++ "/" ++ core.output,
        );
        install_core.step.dependOn(&make_cmd.step);
        cores_step.dependOn(&install_core.step);
    }

    const dsperate_apply_patches_cmd = b.addSystemCommand(&.{
        "sh", "-c",
        "sh tools/apply_patch.sh 'vendor/cores/dsperate' 'vendor/patches/dsperate/0001-zig-clang-compat.patch' && " ++
            "sh tools/apply_patch.sh 'vendor/cores/dsperate' 'vendor/patches/dsperate/0002-armv7-neon-depth-unaligned.patch' && " ++
            "sh tools/apply_patch.sh 'vendor/cores/dsperate' 'vendor/patches/dsperate/0003-fixed-worker-defaults.patch' && " ++
            "sh tools/apply_patch.sh 'vendor/cores/dsperate' 'vendor/patches/dsperate/0004-jit-per-cpu-entries.patch'",
    });
    const dsperate_tests_cmd = b.addSystemCommand(&.{
        "make", "-C", "src/runner/dsperate", "-f", "Makefile.libretro", "host-test",
    });
    dsperate_tests_cmd.setEnvironmentVariable("ARGON_ROOT", "../../..");
    dsperate_tests_cmd.setEnvironmentVariable("HOST_CXX", "zig c++");
    const dsperate_tests_step = b.step("dsperate-tests", "Run DSperate host adapter tests");
    dsperate_tests_cmd.step.dependOn(&dsperate_apply_patches_cmd.step);
    dsperate_tests_step.dependOn(&dsperate_tests_cmd.step);
    test_step.dependOn(dsperate_tests_step);

    const dist_step = b.step("dist", "Assemble SD card deployment folder into dist/");

    const SystemPackage = struct {
        tag: []const u8,
        core: ?[]const u8,
        core_src_tag: ?[]const u8,
    };
    const system_packages = [_]SystemPackage{
        .{ .tag = "GB", .core = "gambatte_libretro.so", .core_src_tag = "GB" },
        .{ .tag = "GBA", .core = "gpsp_libretro.so", .core_src_tag = "GBA" },
        .{ .tag = "GG", .core = "picodrive_libretro.so", .core_src_tag = "MD" },
        .{ .tag = "MD", .core = "picodrive_libretro.so", .core_src_tag = "MD" },
        .{ .tag = "NES", .core = "fceumm_libretro.so", .core_src_tag = "NES" },
        .{ .tag = "PS1", .core = "pcsx_rearmed_libretro.so", .core_src_tag = "PS1" },
        .{ .tag = "SMS", .core = "picodrive_libretro.so", .core_src_tag = "MD" },
        .{ .tag = "SNES", .core = "snes9x2005_plus_libretro.so", .core_src_tag = "SNES" },
        .{ .tag = "SNES", .core = "mednafen_supafaust_libretro.so", .core_src_tag = "SNES" },

        .{ .tag = "DS", .core = "dsperate_libretro.so", .core_src_tag = "DS" },
    };

    const err_msg = " || { echo 'Run `zig build` and `zig build cores` first, then re-run `zig build dist`' >&2; exit 1; }";
    const preflight_script = comptime blk: {
        @setEvalBranchQuota(2000);
        var script: []const u8 =
            "test -f zig-out/bin/argon" ++ err_msg;

        var seen: []const u8 = "";
        for (system_packages) |pkg| {
            if (pkg.core != null and pkg.core_src_tag != null) {
                const key = pkg.core_src_tag.? ++ "/" ++ pkg.core.?;

                var already_seen = false;
                var start: usize = 0;
                while (start < seen.len) {
                    var end = start;
                    while (end < seen.len and seen[end] != '|') : (end += 1) {}
                    if (std.mem.eql(u8, seen[start..end], key)) {
                        already_seen = true;
                        break;
                    }
                    start = end + 1;
                }
                if (!already_seen) {
                    seen = seen ++ key ++ "|";
                    const core_path = "zig-out/cores/" ++ pkg.core_src_tag.? ++ "/" ++ pkg.core.?;
                    script = script ++ " && test -f " ++ core_path ++ err_msg;
                }
            }
        }
        break :blk script;
    };

    const preflight = b.addSystemCommand(&.{ "sh", "-c", preflight_script });
    dist_step.dependOn(&preflight.step);

    const mk_bin = b.addSystemCommand(&.{
        "sh", "-c", "mkdir -p dist/.bin",
    });
    mk_bin.step.dependOn(&preflight.step);

    const cp_argon = b.addSystemCommand(&.{
        "sh", "-c", "cp -p zig-out/bin/argon dist/.bin/argon",
    });
    cp_argon.step.dependOn(&mk_bin.step);
    dist_step.dependOn(&cp_argon.step);

    inline for (system_packages) |pkg| {
        const system_dir = "dist/.systems/" ++ pkg.tag ++ ".system";
        const mk_dirs_cmd = if (pkg.core != null)
            "mkdir -p " ++ system_dir ++ "/lib"
        else
            "mkdir -p " ++ system_dir;
        const mk_system_dir = b.addSystemCommand(&.{ "sh", "-c", mk_dirs_cmd });
        mk_system_dir.step.dependOn(&preflight.step);

        const cp_toml = b.addSystemCommand(&.{
            "sh", "-c", "cp -p systems/" ++ pkg.tag ++ ".system/system.toml " ++ system_dir ++ "/system.toml",
        });
        cp_toml.step.dependOn(&mk_system_dir.step);
        dist_step.dependOn(&cp_toml.step);

        const mk_themes_dir = b.addSystemCommand(&.{
            "sh", "-c", "mkdir -p dist/.system",
        });
        mk_themes_dir.step.dependOn(&preflight.step);

        const cp_themes = b.addSystemCommand(&.{
            "sh", "-c", "cp -p src/ui/assets/themes.toml dist/.system/themes.toml",
        });
        cp_themes.step.dependOn(&mk_themes_dir.step);
        dist_step.dependOn(&cp_themes.step);

        const cp_bezels = b.addSystemCommand(&.{
            "sh", "-c",
            "if [ -d systems/" ++ pkg.tag ++ ".system/bezels ]; then " ++
                "mkdir -p " ++ system_dir ++ "/bezels" ++
                " && cp -p systems/" ++ pkg.tag ++ ".system/bezels/*.png " ++ system_dir ++ "/bezels/; fi",
        });
        cp_bezels.step.dependOn(&mk_system_dir.step);
        dist_step.dependOn(&cp_bezels.step);

        if (pkg.core != null and pkg.core_src_tag != null) {
            const core_src = "zig-out/cores/" ++ pkg.core_src_tag.? ++ "/" ++ pkg.core.?;
            const core_dst = system_dir ++ "/lib/" ++ pkg.core.?;
            const cp_core = b.addSystemCommand(&.{
                "sh", "-c", "cp -p " ++ core_src ++ " " ++ core_dst,
            });
            cp_core.step.dependOn(&mk_system_dir.step);
            cp_core.step.dependOn(&cp_argon.step);
            dist_step.dependOn(&cp_core.step);
        }
    }

    const mk_tmp_update = b.addSystemCommand(&.{
        "sh", "-c", "mkdir -p dist/.tmp_update",
    });
    mk_tmp_update.step.dependOn(&preflight.step);

    const cp_updater = b.addSystemCommand(&.{
        "sh", "-c", "cp -p bootstrap/updater dist/.tmp_update/updater",
    });
    cp_updater.step.dependOn(&mk_tmp_update.step);
    dist_step.dependOn(&cp_updater.step);

    const package_exe = b.addExecutable(.{
        .name = "make_update_package",
        .root_module = package_module,
    });
    const run_package = b.addRunArtifact(package_exe);
    run_package.addArgs(&.{ "dist", "dist/argon.zip", version });
    run_package.addFileArg(updater_exe.getEmittedBin());
    run_package.step.dependOn(dist_step);
    const package_step = b.step("package", "Assemble deterministic Argon update archive");
    package_step.dependOn(&run_package.step);

    const install_package_exe = b.addInstallArtifact(package_exe, .{});
    const updater_integration_update_mod = b.createModule(.{
        .root_source_file = b.path("src/shared/update.zig"),
        .target = b.graph.host,
        .optimize = optimize,
        .imports = &.{.{ .name = "device", .module = test_dev_mod }},
    });
    const updater_integration_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/updater/integration_test.zig"),
            .target = b.graph.host,
            .optimize = optimize,
            .link_libc = true,
            .imports = &.{.{ .name = "update", .module = updater_integration_update_mod }},
        }),
    });
    addUpdaterFsCompat(updater_integration_tests.root_module, b);
    const run_updater_integration_tests = b.addRunArtifact(updater_integration_tests);
    run_updater_integration_tests.step.dependOn(&install_package_exe.step);
    run_updater_integration_tests.step.dependOn(&install_host_updater.step);
    run_updater_integration_tests.setEnvironmentVariable("ARGON_PACKAGE_GENERATOR", "zig-out/bin/make_update_package");
    run_updater_integration_tests.setEnvironmentVariable("ARGON_HOST_UPDATE_HELPER", b.getInstallPath(.bin, "argon-update-host"));
    test_step.dependOn(&run_updater_integration_tests.step);
    const updater_integration_tests_step = b.step(
        "updater-integration-tests",
        "Run end-to-end package installation tests",
    );
    updater_integration_tests_step.dependOn(&run_updater_integration_tests.step);
}
