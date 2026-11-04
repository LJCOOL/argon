//! Registers libretro core builds from vendor/argon and the DS adapter tests.

const std = @import("std");
const modules = @import("modules.zig");

/// Names the release profile directory the cores are built for.
pub const profile_name = "armv7-neon-gnueabihf-glibc217";
/// Receives `make -C vendor/argon` output: cores/<profile>/ and common/systems/.
pub const argon_out = "zig-out/argon";

/// Registers core commands and preserves their existing aggregate test dependencies.
pub fn register(b: *std.Build, config: modules.Config, aggregate: *std.Build.Step) void {
    _ = config;
    const ds_lto = b.option(bool, "ds-thinlto", "Enable ThinLTO for DSperate (default: true)") orelse true;
    const ds_pgo = b.option([]const u8, "ds-pgo", "DSperate PGO mode: off, generate, use") orelse "off";
    const ds_profile_runtime = b.option([]const u8, "ds-profile-runtime", "Absolute ARM LLVM profile runtime archive for PGO training") orelse "";
    const ds_profile = b.option([]const u8, "ds-profile", "Absolute LLVM profdata path for DSperate PGO") orelse "";

    const cores_step = b.step("cores", "Cross-compile all libretro cores from vendor/argon");
    const make_cores = b.addSystemCommand(&.{
        "sh",                                                                                   "-c",
        "make -C vendor/argon cores PROFILES=" ++ profile_name ++ " OUT=\"$(pwd)/" ++ argon_out ++ "\"" ++
            " DS_THINLTO=\"$1\" DS_PGO=\"$2\" DS_PROFILE=\"$3\" DS_PROFILE_RUNTIME=\"$4\"", "sh",
        if (ds_lto) "1" else "0",                                                                ds_pgo,
        ds_profile,                                                                              ds_profile_runtime,
    });
    cores_step.dependOn(&make_cores.step);

    const dsperate_tests_cmd = b.addSystemCommand(&.{
        "make", "-C", "vendor/argon/cores/dsperate/libretro", "-f", "Makefile.libretro", "host-test",
    });
    dsperate_tests_cmd.setEnvironmentVariable("HOST_CXX", "zig c++");
    dsperate_tests_cmd.setEnvironmentVariable("CC", "zig cc -fno-sanitize=undefined");
    dsperate_tests_cmd.setEnvironmentVariable("AR", "zig ar");
    const dsperate_tests_step = b.step("dsperate-tests", "Run DSperate host adapter tests");
    dsperate_tests_step.dependOn(&dsperate_tests_cmd.step);
    aggregate.dependOn(dsperate_tests_step);
}
