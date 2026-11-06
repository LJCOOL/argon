//! Registers deployment assembly, update archives, and package checks.

const std = @import("std");
const modules = @import("modules.zig");
const tests = @import("tests.zig");
const test_module = @import("test_module.zig");

/// Names the release profile `make dist` builds cores for.
const profile_name = "armv7-neon-gnueabihf-glibc217";
/// Receives `make -C vendor/argon dist` output: cores/<profile>/, common/systems/ and Roms/.
const argon_out = "zig-out/argon";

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

    const allow_unpushed_argon = b.option(bool, "allow-unpushed-argon", "Package a vendor/argon commit that is not on its remote (local testing only)") orelse false;
    const argon_cores = argon_out ++ "/cores/" ++ profile_name;
    const argon_systems = argon_out ++ "/common/systems";

    const err_msg = " || { echo 'Run `zig build` first, then re-run `zig build dist`' >&2; exit 1; }";
    const argon_clean = "test -z \"$(git -C vendor/argon status --porcelain --ignore-submodules=dirty)\"" ++
        " || { echo 'vendor/argon has uncommitted changes; commit them to argon first' >&2; exit 1; }";
    const argon_pushed = " && test -n \"$(git -C vendor/argon branch -r --contains HEAD)\"" ++
        " || { echo 'vendor/argon HEAD is not pushed; push it or pass -Dallow-unpushed-argon' >&2; exit 1; }";
    const preflight = b.addSystemCommand(&.{
        "sh", "-c",
        b.fmt(
            "test -f zig-out/bin/argon{s} && {s}{s}",
            .{ err_msg, argon_clean, if (allow_unpushed_argon) "" else argon_pushed },
        ),
    });
    assembly_step.dependOn(&preflight.step);

    // argon's Makefile owns core builds (including DSperate's DS_* options) and the Roms layout.
    const make_dist = b.addSystemCommand(&.{
        "sh", "-c",
        "rm -rf " ++ argon_systems ++ " " ++ argon_out ++ "/Roms && make -C vendor/argon dist PROFILES=" ++ profile_name ++
            " OUT=\"$(pwd)/" ++ argon_out ++ "\"",
    });
    make_dist.step.dependOn(&preflight.step);

    const mk_bin = b.addSystemCommand(&.{
        "sh", "-c", "mkdir -p " ++ profile_dir ++ " " ++ profile_dir ++ "/cores",
    });
    mk_bin.step.dependOn(&preflight.step);

    const cp_argon = b.addSystemCommand(&.{
        "sh", "-c", "cp -p zig-out/bin/argon " ++ profile_dir ++ "/argon",
    });
    cp_argon.step.dependOn(&mk_bin.step);
    assembly_step.dependOn(&cp_argon.step);

    const cp_cores = b.addSystemCommand(&.{
        "sh", "-c",
        "rm -f " ++ profile_dir ++ "/cores/*_libretro.so && for core in $(sed -n 's/^CORES := //p' vendor/argon/cores/Makefile); do" ++
            " cp -p " ++ argon_cores ++ "/${core}_libretro.so " ++ profile_dir ++ "/cores/ || exit 1; done",
    });
    cp_cores.step.dependOn(&cp_argon.step);
    cp_cores.step.dependOn(&make_dist.step);
    assembly_step.dependOn(&cp_cores.step);

    const mk_themes_dir = b.addSystemCommand(&.{
        "sh", "-c", "mkdir -p " ++ common_dir ++ "/system",
    });
    mk_themes_dir.step.dependOn(&preflight.step);
    const cp_themes = b.addSystemCommand(&.{
        "sh", "-c", "cp -p vendor/argon/themes.toml " ++ common_dir ++ "/system/themes.toml",
    });
    cp_themes.step.dependOn(&mk_themes_dir.step);
    assembly_step.dependOn(&cp_themes.step);

    const cp_systems = b.addSystemCommand(&.{
        "sh", "-c", "rm -rf " ++ common_dir ++ "/systems && mkdir -p " ++ common_dir ++ "/systems && cp -Rp " ++ argon_systems ++ "/. " ++ common_dir ++ "/systems/",
    });
    cp_systems.step.dependOn(&make_dist.step);
    assembly_step.dependOn(&cp_systems.step);

    // Each core's own license travels with the binaries, plus a pointer to the exact source.
    const cp_licenses = b.addSystemCommand(&.{
        "sh", "-c",
        "set -e; licenses=" ++ common_dir ++ "/licenses; rm -rf \"$licenses\"; mkdir -p \"$licenses/argon\";" ++
            " cp -p vendor/argon/LICENSE \"$licenses/argon/\";" ++
            " for dir in vendor/argon/cores/*/; do name=$(basename \"$dir\"); mkdir -p \"$licenses/$name\";" ++
            " find \"$dir\" -maxdepth 1 -type f \\( -iname 'copying*' -o -iname 'licen[cs]e*' -o -iname copyright \\) -exec cp -p {} \"$licenses/$name/\" \\; ;" ++
            " done;" ++
            " if [ -d vendor/argon/cores/parallel_n64 ]; then cp -p vendor/argon/cores/parallel_n64/mupen64plus-core/LICENSES \"$licenses/parallel_n64/\"; fi;" ++
            " cp -p vendor/argon/cores/libretro-common/include/libretro.h \"$licenses/libretro-common/\";" ++
            " for dir in \"$licenses\"/*/; do test -n \"$(ls \"$dir\")\" || { echo \"no license found for $dir\" >&2; exit 1; }; done;" ++
            " echo \"Source: https://github.com/LJCOOL/argon/tree/$(git -C vendor/argon rev-parse HEAD)\" > \"$licenses/SOURCE.txt\"",
    });
    cp_licenses.step.dependOn(&mk_themes_dir.step);
    cp_licenses.step.dependOn(&make_dist.step);
    assembly_step.dependOn(&cp_licenses.step);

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

    const cp_bootstrap_helper = b.addSystemCommand(&.{ "install", "-m", "0755" });
    cp_bootstrap_helper.addFileArg(updater_exe.getEmittedBin());
    cp_bootstrap_helper.addArg("dist/boot/bootstrap/armv7-neon-gnueabihf-glibc217/argon-update");
    cp_bootstrap_helper.step.dependOn(&mk_tmp_update.step);
    assembly_step.dependOn(&cp_bootstrap_helper.step);

    const cp_profile_helper = b.addSystemCommand(&.{ "install", "-m", "0755" });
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
    run_package.addArg(argon_out ++ "/Roms");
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
