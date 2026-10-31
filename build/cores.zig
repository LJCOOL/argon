//! Registers libretro core builds and adapter tests.

const std = @import("std");
const modules = @import("modules.zig");
const device_profiles = @import("device_profiles.zig");

/// Registers core commands and preserves their existing aggregate test dependencies.
pub fn register(b: *std.Build, config: modules.Config, aggregate: *std.Build.Step) void {
    const profile = device_profiles.profileFor(config.device);
    const core_target = profile.core_target;
    const simd_cflags = std.mem.join(b.allocator, " ", profile.simd_cflags) catch @panic("OOM");
    const test_step = aggregate;
    const ds_lto = b.option(bool, "ds-thinlto", "Enable ThinLTO for DSperate (default: true)") orelse true;
    const ds_pgo = b.option([]const u8, "ds-pgo", "DSperate PGO mode: off, generate, use") orelse "off";
    const ds_profile_runtime = b.option([]const u8, "ds-profile-runtime", "Absolute ARM LLVM profile runtime archive for PGO training") orelse "";
    const ds_profile = b.option([]const u8, "ds-profile", "Absolute LLVM profdata path for DSperate PGO") orelse "";

    const cores_step = b.step("cores", "Cross-compile all libretro cores for the device profile target");

    const CoreConfig = struct {
        name: []const u8,
        dir: []const u8,
        makefile: []const u8,
        output: []const u8,
        tag: []const u8,
        platform: []const u8 = "classic_armv7_a7",
        extra_make_args: []const u8 = "",
        simd: bool = true,
        tuned: bool = false,
        extra_cflags: []const u8 = "",
        uses_cxx: bool = false,
        c_wrapper: []const u8 = "",
    };

    const core_configs = [_]CoreConfig{
        .{ .name = "gambatte", .dir = "vendor/cores/gambatte", .makefile = "Makefile.libretro", .output = "gambatte_libretro.so", .tag = "GB", .platform = "unix", .uses_cxx = true },

        .{ .name = "gpsp", .dir = "vendor/cores/gpsp", .makefile = "Makefile", .output = "gpsp_libretro.so", .tag = "GBA", .platform = "unix", .extra_make_args = " arch=arm CPU_ARCH=arm HAVE_DYNAREC=1", .simd = false },
        .{
            .name = "fceumm",
            .dir = "vendor/cores/fceumm",
            .makefile = "Makefile.libretro",
            .output = "fceumm_libretro.so",
            .tag = "NES",
            .platform = "unix",
        },

        .{
            .name = "snes9x2005_plus",
            .dir = "vendor/cores/snes9x2005",
            .makefile = "Makefile",
            .output = "snes9x2005_plus_libretro.so",
            .tag = "SNES",
            .platform = "unix",

            .tuned = true,
            .extra_cflags = " -ffast-math -fsingle-precision-constant -fomit-frame-pointer" ++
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
            .tuned = true,
            .extra_cflags = " -ffast-math -fsingle-precision-constant -fomit-frame-pointer" ++
                " -Ofast -DNDEBUG" ++
                " -fno-stack-protector -fno-ident" ++
                " -falign-functions=1 -falign-jumps=1 -falign-loops=1" ++
                " -fno-unwind-tables -fno-asynchronous-unwind-tables -fno-unroll-loops" ++
                " -fmerge-all-constants -fno-math-errno",
            .extra_make_args = "",
        },

        .{
            .name = "picodrive",
            .dir = "vendor/cores/picodrive",
            .makefile = "Makefile.libretro",
            .output = "picodrive_libretro.so",
            .tag = "MD",
            .platform = "unix",

            .tuned = true,
            .extra_cflags = " -ffast-math -fsingle-precision-constant -fomit-frame-pointer" ++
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

            .tuned = true,
            .extra_cflags = " -ffast-math -fsingle-precision-constant -fomit-frame-pointer",
            .extra_make_args = " DYNAREC=ari64 BUILTIN_GPU=neon HAVE_NEON_ASM=1 HAVE_CHD=1 HAVE_PHYSICAL_CDROM=0 USE_ASYNC_CDROM=0 USE_LIBRETRO_VFS=1" ++
                " HAVE_NEON=1 CPU_ARCH=arm ARCH=arm OPTIMIZE=\"-Ofast -DNDEBUG=1\"",
        },

        .{
            .name = "dsperate",
            .c_wrapper = "tools/zig-cc-wrapper.sh",
            .dir = "src/runner/dsperate",
            .makefile = "Makefile.libretro",
            .output = "dsperate_libretro.so",
            .tag = "DS",
            .platform = "unix",
            .uses_cxx = true,
            .tuned = true,
            .extra_cflags = " -O3 -DNDEBUG",
            .extra_make_args = " shared DSPERATE_JIT=1 DSPERATE_NEON=1 DSPERATE_HOST_ARM32=1 DSPERATE_A32_SUBSET=1" ++
                " DSPERATE_R3D_THREADS_DEFAULT=1 DSPERATE_2D_THREAD_DEFAULT=1",
        },

        .{
            .name = "parallel_n64",
            .c_wrapper = "tools/zig-cc-wrapper.sh",
            .dir = "vendor/cores/parallel_n64",
            .makefile = "Makefile",
            .output = "parallel_n64_libretro.so",
            .tag = "N64",
            .platform = "unix",
            .uses_cxx = true,
            .tuned = true,
            .extra_cflags = " -O3 -DNDEBUG -ffast-math -DNO_ASM -DARM -D__arm__ -DARM_ASM -D__NEON_OPT -DNOSSE -DARM_FIX -DNO_64DD -DPARALLEL_MAX_WORKERS=2u -DCART_ROM_MAX_BYTES=0x2000000 -DNEW_DYNAREC_CACHE_SHIFT=24 -DSOFT_STATS",
            .extra_make_args = " GIT_VERSION= WITH_DYNAREC=arm HAVE_NEON=1 HAVE_OPENGL=0 GLES=0 HAVE_PARALLEL=0 HAVE_PARALLEL_RSP=0 HAVE_THR_AL=1 HAVE_SOFT=1",
        },
    };

    inline for (core_configs) |core| {
        const dir = coreDir(config.device, core.dir);
        const cc_wrapper = if (core.uses_cxx) "tools/zig-cxx-wrapper.sh" else "tools/zig-cc-wrapper.sh";
        const c_wrapper = if (core.c_wrapper.len > 0) core.c_wrapper else cc_wrapper;
        const cflags = b.fmt("{s}{s}{s}{s}", .{
            if (core.simd) simd_cflags else "",
            if (core.tuned) " " else "",
            if (core.tuned) profile.cpu_cflag else "",
            core.extra_cflags,
        });
        const shell_cmd = b.fmt(
            "CFLAGS='{s}' make -C '{s}' -f '{s}' platform={s}{s}" ++
                " CC=\"$(pwd)/{s} -target {s}\"" ++
                " CXX=\"$(pwd)/{s} -target {s}\"" ++
                " AS=\"$(pwd)/tools/zig-cc-wrapper.sh -target {s}\" -j4",
            .{
                cflags,    dir,         core.makefile, core.platform, core.extra_make_args,
                c_wrapper, core_target, cc_wrapper,    core_target,   core_target,
            },
        );

        const make_cmd = b.addSystemCommand(&.{ "sh", "-c", shell_cmd });
        if (comptime std.mem.eql(u8, core.name, "dsperate")) {
            make_cmd.setEnvironmentVariable("DSPERATE_LTO", if (ds_lto) "1" else "0");
            make_cmd.setEnvironmentVariable("DSPERATE_PGO", ds_pgo);
            make_cmd.setEnvironmentVariable("DSPERATE_PROFILE", ds_profile);
            make_cmd.setEnvironmentVariable("DSPERATE_PROFILE_RUNTIME", ds_profile_runtime);
            make_cmd.setEnvironmentVariable("AR", "zig ar");
        }
        const install_core = b.addInstallFile(
            b.path(b.fmt("{s}/{s}", .{ dir, core.output })),
            "cores/" ++ core.tag ++ "/" ++ core.output,
        );
        install_core.step.dependOn(&make_cmd.step);
        cores_step.dependOn(&install_core.step);
    }

    const build_tests = b.addTest(.{ .root_module = b.createModule(.{
        .root_source_file = b.path("build/cores.zig"),
        .target = b.graph.host,
    }) });
    test_step.dependOn(&b.addRunArtifact(build_tests).step);

    const dsperate_tests_cmd = b.addSystemCommand(&.{
        "make", "-C", "src/runner/dsperate", "-f", "Makefile.libretro", "host-test",
    });
    dsperate_tests_cmd.setEnvironmentVariable("ARGON_ROOT", "../../..");
    dsperate_tests_cmd.setEnvironmentVariable("HOST_CXX", "zig c++");
    dsperate_tests_cmd.setEnvironmentVariable("CC", "zig cc -fno-sanitize=undefined");
    dsperate_tests_cmd.setEnvironmentVariable("AR", "zig ar");
    const dsperate_tests_step = b.step("dsperate-tests", "Run DSperate host adapter tests");
    dsperate_tests_step.dependOn(&dsperate_tests_cmd.step);
    test_step.dependOn(dsperate_tests_step);
}

/// Returns the source dir for a core on a device; devices with conflicting patches map to their own submodule.
pub fn coreDir(device: modules.Device, comptime shared_dir: []const u8) []const u8 {
    return switch (device) {
        .flip => shared_dir,
    };
}

test "coreDir maps every device to the shared dir" {
    inline for (comptime std.meta.tags(modules.Device)) |device| {
        try std.testing.expectEqualStrings("vendor/cores/dsperate", coreDir(device, "vendor/cores/dsperate"));
    }
}
