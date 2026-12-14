//! Registers deployment assembly, update archives, and package checks.

const std = @import("std");
const modules = @import("modules.zig");
const tests = @import("tests.zig");
const test_module = @import("test_module.zig");
const device_profiles = @import("device_profiles.zig");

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
    const release_layout_mod = b.createModule(.{
        .root_source_file = b.path("tools/release_layout.zig"),
        .target = b.graph.host,
        .optimize = optimize,
    });
    const package_writer_mod = b.createModule(.{
        .root_source_file = b.path("tools/zip_writer.zig"),
        .target = b.graph.host,
        .optimize = optimize,
        .imports = &.{.{ .name = "release_layout", .module = release_layout_mod }},
    });
    const package_module = b.createModule(.{
        .root_source_file = b.path("tools/make_update_package.zig"),
        .target = b.graph.host,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "manifest", .module = package_manifest_mod },
            .{ .name = "zip_writer", .module = package_writer_mod },
            .{ .name = "release_layout", .module = release_layout_mod },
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
pub fn register(b: *std.Build, config: modules.Config, releases: std.EnumArray(modules.Device, modules.Production), tools: Tools, host: tests.HostTests, xu_init: *std.Build.Step.Compile) void {
    const optimize = config.optimize;
    const version = config.version;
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
    const common_dir = "dist/common";
    var profile_ids: []const u8 = "";
    for (std.enums.values(modules.Device)) |device| {
        profile_ids = b.fmt("{s}{s}{s}", .{ profile_ids, if (profile_ids.len == 0) "" else " ", device_profiles.profileFor(device).id });
    }

    const allow_unpushed_argon = b.option(bool, "allow-unpushed-argon", "Package a vendor/argon commit that is not on its remote (local testing only)") orelse false;
    const argon_systems = argon_out ++ "/common/systems";

    const argon_clean = "test -z \"$(git -C vendor/argon status --porcelain --ignore-submodules=dirty)\"" ++
        " || { echo 'vendor/argon has uncommitted changes; commit them to argon first' >&2; exit 1; }";
    const argon_pushed = " && test -n \"$(git -C vendor/argon branch -r --contains HEAD)\"" ++
        " || { echo 'vendor/argon HEAD is not pushed; push it or pass -Dallow-unpushed-argon' >&2; exit 1; }";
    const preflight = b.addSystemCommand(&.{
        "sh",                                                                              "-c",
        b.fmt("{s}{s}", .{ argon_clean, if (allow_unpushed_argon) "" else argon_pushed }),
    });
    assembly_step.dependOn(&preflight.step);

    // argon's Makefile owns core builds (including DSperate's DS_* options) and the Roms layout.
    const make_dist = b.addSystemCommand(&.{
        "sh", "-c",
        b.fmt("rm -rf " ++ argon_systems ++ " " ++ argon_out ++ "/Roms && make -C vendor/argon dist PROFILES=\"{s}\"" ++
            " OUT=\"$(pwd)/" ++ argon_out ++ "\"", .{profile_ids}),
    });
    make_dist.step.dependOn(&preflight.step);

    // Every profile's cores must come from the same committed sources, so a savestate moves between devices.
    const core_manifest = b.addExecutable(.{
        .name = "argon-core-manifest",
        .root_module = b.createModule(.{
            .root_source_file = b.path("tools/core_manifest.zig"),
            .target = b.graph.host,
            .optimize = optimize,
        }),
    });
    const devices = std.enums.values(modules.Device);
    // Cores are copied into dist/ only after every profile's manifest agrees with the first.
    const manifests_checked = b.step("core-manifests-checked", "Compare every profile's core manifest");
    const first_manifest = b.fmt(argon_out ++ "/cores/{s}/cores.manifest", .{device_profiles.profileFor(devices[0]).id});
    for (devices[1..]) |device| {
        const check_manifest = b.addRunArtifact(core_manifest);
        check_manifest.addArgs(&.{ first_manifest, b.fmt(argon_out ++ "/cores/{s}/cores.manifest", .{device_profiles.profileFor(device).id}) });
        if (allow_unpushed_argon) check_manifest.addArg("--allow-dirty");
        check_manifest.has_side_effects = true;
        check_manifest.step.dependOn(&make_dist.step);
        manifests_checked.dependOn(&check_manifest.step);
    }

    // Each device's binaries come from this build graph, never from a possibly stale zig-out/bin.
    for (std.enums.values(modules.Device)) |device| {
        const production = releases.get(device);
        const id = device_profiles.profileFor(device).id;
        const profile_dir = b.fmt("dist/profiles/{s}", .{id});
        const mk_dirs = b.addSystemCommand(&.{ "mkdir", "-p", b.fmt("{s}/cores", .{profile_dir}), b.fmt("dist/boot/bootstrap/{s}", .{id}) });
        mk_dirs.step.dependOn(&preflight.step);
        for ([_]struct { *std.Build.Step.Compile, []const u8 }{
            .{ production.launcher, b.fmt("{s}/argon", .{profile_dir}) },
            .{ production.updater, b.fmt("{s}/argon-update", .{profile_dir}) },
            .{ production.updater, b.fmt("dist/boot/bootstrap/{s}/argon-update", .{id}) },
        }) |binary| {
            const install = b.addSystemCommand(&.{ "install", "-m", "0755" });
            install.addFileArg(binary[0].getEmittedBin());
            install.addArg(binary[1]);
            install.step.dependOn(&mk_dirs.step);
            assembly_step.dependOn(&install.step);
        }
        const cp_cores = b.addSystemCommand(&.{
            "sh", "-c",
            b.fmt("rm -f {0s}/cores/*_libretro.so && for core in $(sed -n 's/^CORES := //p' vendor/argon/cores/Makefile); do" ++
                " cp -p " ++ argon_out ++ "/cores/{1s}/${{core}}_libretro.so {0s}/cores/ || exit 1; done", .{ profile_dir, id }),
        });
        cp_cores.step.dependOn(&mk_dirs.step);
        cp_cores.step.dependOn(&make_dist.step);
        cp_cores.step.dependOn(manifests_checked);
        assembly_step.dependOn(&cp_cores.step);
    }

    const cp_hook = b.addSystemCommand(&.{ "sh", "-c", "mkdir -p dist/System/starts && install -m 0755 bootstrap/argon-brick-hook dist/System/starts/00-argon.sh" });
    cp_hook.step.dependOn(&preflight.step);
    assembly_step.dependOn(&cp_hook.step);

    // XU Mini M boot files and the stock Ports installer; inert on Flip and Brick cards.
    const cp_xu = b.addSystemCommand(&.{
        "sh", "-c",
        "mkdir -p dist/boot/xu dist/ports && install -m 0755 \"$0\" dist/boot/argon-xu-init" ++
            " && install -m 0755 bootstrap/argon-xu-start dist/boot/argon-xu-start" ++
            " && install -m 0644 bootstrap/xu/post-sysroot.sh dist/boot/xu/post-sysroot.sh" ++
            " && install -m 0755 bootstrap/xu/argon-xu-probe.sh dist/boot/xu/argon-xu-probe.sh" ++
            " && install -m 0755 'bootstrap/xu/Install Argon.sh' 'dist/ports/Install Argon.sh'",
    });
    cp_xu.addFileArg(xu_init.getEmittedBin());
    cp_xu.step.dependOn(&preflight.step);
    assembly_step.dependOn(&cp_xu.step);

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

    const mk_tmp_update = b.addSystemCommand(&.{ "mkdir", "-p", "dist/boot" });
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

    const cp_devices = b.addSystemCommand(&.{
        "sh", "-c", "cp -p bootstrap/devices.toml dist/devices.toml",
    });
    cp_devices.step.dependOn(&preflight.step);
    assembly_step.dependOn(&cp_devices.step);

    const run_image = b.addRunArtifact(package_exe);
    run_image.addArgs(&.{ "--image-only", "dist", version });
    run_image.step.dependOn(assembly_step);
    dist_step.dependOn(&run_image.step);

    const run_package = b.addRunArtifact(package_exe);
    run_package.addArgs(&.{ "--release-bundle", "dist", version });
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
