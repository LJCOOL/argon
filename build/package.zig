//! Registers deployment assembly, update archives, and package checks.

const std = @import("std");
const modules = @import("modules.zig");
const tests = @import("tests.zig");
const test_module = @import("test_module.zig");

/// Returns the host package generator and its installation step.
pub const Tools = struct {
    /// Supplies the package generator module.
    module: *std.Build.Module,
    /// Supplies installation of the package generator executable.
    install_generator: *std.Build.Step.InstallArtifact,
};

/// Constructs the host generator and registers its existing package tests.
pub fn createTools(b: *std.Build, config: modules.Config) Tools {
    const optimize = config.optimize;

    const package_manifest_mod = b.createModule(.{
        .root_source_file = b.path("src/updater/manifest.zig"),
        .target = b.graph.host,
        .optimize = optimize,
        .link_libc = true,
    });
    modules.addUpdaterFsCompat(b, package_manifest_mod);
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
        .root_module = test_module.create(b, package_module, b.path("tools/make_update_package_test.zig")),
    });
    const run_package_tests = b.addRunArtifact(package_tests);
    const package_tests_step = b.step("package-tests", "Run release package tests");
    package_tests_step.dependOn(&run_package_tests.step);
    const release_tests = b.addTest(.{
        .root_module = test_module.create(b, package_module, b.path("tools/release_bundle_test.zig")),
    });
    package_tests_step.dependOn(&b.addRunArtifact(release_tests).step);

    const package_exe = b.addExecutable(.{ .name = "make_update_package", .root_module = package_module });
    const install_package_exe = b.addInstallArtifact(package_exe, .{});
    return .{ .module = package_module, .install_generator = install_package_exe };
}

/// Registers deployment, deterministic archives, and updater integration dependencies.
pub fn register(b: *std.Build, config: modules.Config, production: modules.Production, tools: Tools, host: tests.HostTests) void {
    const optimize = config.optimize;
    const version = config.version;
    const updater_exe = production.updater;
    const test_step = host.aggregate;
    const install_host_updater = host.install_updater;
    const install_package_exe = tools.install_generator;
    const package_exe = tools.install_generator.artifact;

    const dist_step = b.step("dist", "Assemble SD card deployment folder into dist/");
    const assembly_step = b.step("dist-stage", "Stage validated runtime source files");
    const image_tests = b.addSystemCommand(&.{ "sh", "tools/make_runtime_image_test.sh" });
    const image_tests_step = b.step("runtime-image-tests", "Verify deterministic runtime images");
    image_tests_step.dependOn(&image_tests.step);
    const loop_probe_step = b.step("loop-probe-dist", "Assemble the optional Mini Flip loop probe overlay");
    const profile_dir = "dist/profiles/armv7-neon-gnueabihf-glibc217";
    const common_dir = "dist/common";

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
        .{ .tag = "N64", .core = "parallel_n64_libretro.so", .core_src_tag = "N64" },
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
    assembly_step.dependOn(&preflight.step);

    const mk_bin = b.addSystemCommand(&.{
        "sh", "-c", "mkdir -p " ++ profile_dir ++ " " ++ profile_dir ++ "/cores",
    });
    mk_bin.step.dependOn(&preflight.step);

    const cp_argon = b.addSystemCommand(&.{
        "sh", "-c", "cp -p zig-out/bin/argon " ++ profile_dir ++ "/argon",
    });
    cp_argon.step.dependOn(&mk_bin.step);
    assembly_step.dependOn(&cp_argon.step);

    const mk_themes_dir = b.addSystemCommand(&.{
        "sh", "-c", "mkdir -p " ++ common_dir ++ "/system",
    });
    mk_themes_dir.step.dependOn(&preflight.step);
    const cp_themes = b.addSystemCommand(&.{
        "sh", "-c", "cp -p src/ui/assets/themes.toml " ++ common_dir ++ "/system/themes.toml",
    });
    cp_themes.step.dependOn(&mk_themes_dir.step);
    assembly_step.dependOn(&cp_themes.step);

    inline for (system_packages, 0..) |pkg, pkg_index| {
        const system_dir = common_dir ++ "/systems/" ++ pkg.tag ++ ".system";
        const mk_dirs_cmd = "mkdir -p " ++ system_dir;
        const mk_system_dir = b.addSystemCommand(&.{ "sh", "-c", mk_dirs_cmd });
        mk_system_dir.step.dependOn(&preflight.step);

        const cp_toml = b.addSystemCommand(&.{
            "sh", "-c", "cp -p systems/" ++ pkg.tag ++ ".system/system.toml " ++ system_dir ++ "/system.toml",
        });
        cp_toml.step.dependOn(&mk_system_dir.step);
        assembly_step.dependOn(&cp_toml.step);

        const cp_bezels = b.addSystemCommand(&.{
            "sh", "-c",
            "if [ -d systems/" ++ pkg.tag ++ ".system/bezels ]; then " ++
                "mkdir -p " ++ system_dir ++ "/bezels" ++
                " && cp -Rp systems/" ++ pkg.tag ++ ".system/bezels/. " ++ system_dir ++ "/bezels/; fi",
        });
        cp_bezels.step.dependOn(&mk_system_dir.step);
        assembly_step.dependOn(&cp_bezels.step);

        if (pkg.core != null and pkg.core_src_tag != null) {
            const already_packaged = comptime blk: {
                for (system_packages[0..pkg_index]) |earlier| {
                    if (earlier.core) |core| {
                        if (std.mem.eql(u8, core, pkg.core.?)) break :blk true;
                    }
                }
                break :blk false;
            };
            if (!already_packaged) {
                const core_src = "zig-out/cores/" ++ pkg.core_src_tag.? ++ "/" ++ pkg.core.?;
                const core_dst = profile_dir ++ "/cores/" ++ pkg.core.?;
                const cp_core = b.addSystemCommand(&.{
                    "sh", "-c", "cp -p " ++ core_src ++ " " ++ core_dst,
                });
                cp_core.step.dependOn(&cp_argon.step);
                assembly_step.dependOn(&cp_core.step);
            }
        }
    }

    const mk_tmp_update = b.addSystemCommand(&.{
        "sh", "-c", "mkdir -p dist/boot/bootstrap/armv7-neon-gnueabihf-glibc217",
    });
    mk_tmp_update.step.dependOn(&preflight.step);

    const module_dir = b.option([]const u8, "deployment-module-dir", "Verified deployment module artifacts") orelse "bootstrap/early-module/artifacts";
    const stage_boot = b.addSystemCommand(&.{
        "python3",      "tools/make_early_boot_overlay.py", "--module-dir", module_dir,
        "--loop",       "bootstrap/argon-miyoo-loop.ko",    "--blocker",    "bootstrap/argon-stock-block",
        "--supervisor", "bootstrap/argon-supervisor",       "--helper",     "bootstrap/argon-early-start",
        "--stage-dir",  "dist",
    });
    stage_boot.step.dependOn(&mk_tmp_update.step);
    assembly_step.dependOn(&stage_boot.step);

    const mk_loop_probe = b.addSystemCommand(&.{
        "sh", "-c", "mkdir -p dist/loop-probe/.tmp_update",
    });
    loop_probe_step.dependOn(&mk_loop_probe.step);

    inline for (.{
        .{ "bootstrap/updater", "dist/loop-probe/.tmp_update/updater" },
        .{ "bootstrap/argon-miyoo-loop.ko", "dist/loop-probe/.tmp_update/argon-miyoo-loop.ko" },
        .{ "bootstrap/argon-filesystem-probe.sqfs", "dist/loop-probe/.tmp_update/argon-filesystem-probe.sqfs" },
    }) |file| {
        const copy_file = b.addSystemCommand(&.{ "cp", "-p", file[0], file[1] });
        copy_file.step.dependOn(&mk_loop_probe.step);
        loop_probe_step.dependOn(&copy_file.step);
    }

    const cp_bootstrap_helper = b.addSystemCommand(&.{ "cp", "-p" });
    cp_bootstrap_helper.addFileArg(updater_exe.getEmittedBin());
    cp_bootstrap_helper.addArg("dist/boot/bootstrap/armv7-neon-gnueabihf-glibc217/argon-update");
    cp_bootstrap_helper.step.dependOn(&mk_tmp_update.step);
    assembly_step.dependOn(&cp_bootstrap_helper.step);

    const cp_profile_helper = b.addSystemCommand(&.{ "cp", "-p" });
    cp_profile_helper.addFileArg(updater_exe.getEmittedBin());
    cp_profile_helper.addArg(profile_dir ++ "/argon-update");
    cp_profile_helper.step.dependOn(&mk_bin.step);
    assembly_step.dependOn(&cp_profile_helper.step);

    const cp_devices = b.addSystemCommand(&.{
        "sh", "-c", "cp -p bootstrap/devices-flip.toml dist/devices.toml",
    });
    cp_devices.step.dependOn(&mk_bin.step);
    assembly_step.dependOn(&cp_devices.step);

    const run_image = b.addRunArtifact(package_exe);
    run_image.addArgs(&.{ "--image-only", "dist", version });
    run_image.addFileArg(updater_exe.getEmittedBin());
    run_image.step.dependOn(assembly_step);
    dist_step.dependOn(&run_image.step);

    const run_package = b.addRunArtifact(package_exe);
    run_package.addArgs(&.{ "--release-bundle", "dist", version });
    run_package.addFileArg(updater_exe.getEmittedBin());
    run_package.step.dependOn(dist_step);
    const package_step = b.step("package", "Assemble deterministic installer release bundle");
    package_step.dependOn(&run_package.step);

    const updater_integration_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/updater/integration_test.zig"),
            .target = b.graph.host,
            .optimize = optimize,
            .link_libc = true,
        }),
    });
    modules.addUpdaterFsCompat(b, updater_integration_tests.root_module);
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

    const profile_transaction_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/updater/profile_transaction_test.zig"),
            .target = b.graph.host,
            .optimize = optimize,
            .link_libc = true,
        }),
    });
    modules.addUpdaterFsCompat(b, profile_transaction_tests.root_module);
    const run_profile_transaction_tests = b.addRunArtifact(profile_transaction_tests);
    run_profile_transaction_tests.step.dependOn(&install_package_exe.step);
    run_profile_transaction_tests.setEnvironmentVariable("ARGON_PACKAGE_GENERATOR", "zig-out/bin/make_update_package");
    const profile_transaction_tests_step = b.step("profile-transaction-tests", "Run versioned Flip update tests");
    profile_transaction_tests_step.dependOn(&run_profile_transaction_tests.step);
    const transaction_tests_step = b.step("transaction-tests", "Run current Flip transaction tests");
    transaction_tests_step.dependOn(&run_profile_transaction_tests.step);
    test_step.dependOn(&run_profile_transaction_tests.step);
}
