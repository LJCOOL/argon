//! Registers host checks and the initramfs /init for the Magicx XU Mini M boot chain.
const std = @import("std");

/// Adds the `xu-boot-tests` step (attached to the aggregate `test` step), the
/// `argon-xu-init` step installing the static aarch64 /init, and the
/// `xu-initrd` and `xu-probe-dist` steps that pack it into initrd images.
pub fn register(b: *std.Build) void {
    const step = b.step("xu-boot-tests", "Run XU Mini M boot chain host tests");
    for ([_][]const u8{ "src/boot/xu/cards_test.zig", "src/boot/xu/init_test.zig", "src/boot/xu/probe_test.zig", "tools/mkcpio_test.zig" }) |path| {
        const unit = b.addTest(.{ .root_module = b.createModule(.{
            .root_source_file = b.path(path),
            .target = b.graph.host,
        }) });
        step.dependOn(&b.addRunArtifact(unit).step);
    }
    step.dependOn(&b.addSystemCommand(&.{ "python3", "bootstrap/xu/boot_ini_test.py" }).step);
    if (b.top_level_steps.get("test")) |test_step| test_step.step.dependOn(step);

    const exe = b.addExecutable(.{
        .name = "argon-xu-init",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/boot/xu/main.zig"),
            .target = b.resolveTargetQuery(.{
                .cpu_arch = .aarch64,
                .os_tag = .linux,
                .abi = .musl,
                .cpu_model = .{ .explicit = &std.Target.aarch64.cpu.cortex_a35 },
            }),
            .optimize = .ReleaseSmall,
            .strip = true,
        }),
        .linkage = .static,
    });
    const init_step = b.step("argon-xu-init", "Build the XU Mini M initramfs /init");
    init_step.dependOn(&b.addInstallArtifact(exe, .{}).step);

    const mkcpio = b.addExecutable(.{
        .name = "mkcpio",
        .root_module = b.createModule(.{
            .root_source_file = b.path("tools/mkcpio.zig"),
            .target = b.graph.host,
        }),
    });

    const initrd = packInitrd(b, mkcpio, exe, "argon-xu-initrd", false);
    const initrd_step = b.step("xu-initrd", "Build the XU Mini M Argon initrd");
    initrd_step.dependOn(&b.addInstallFile(initrd, "xu/argon-xu-initrd").step);

    const probe_initrd = packInitrd(b, mkcpio, exe, "argon-xu-probe-initrd", true);
    const probe_dist = b.addUpdateSourceFiles();
    probe_dist.addCopyFileToSource(b.path("bootstrap/xu/probe-boot.ini"), "dist/xu-probe/TF1/boot.ini");
    probe_dist.addCopyFileToSource(probe_initrd, "dist/xu-probe/TF2/argon-probe/argon-xu-probe-initrd");
    probe_dist.addCopyFileToSource(b.path("bootstrap/xu/README.txt"), "dist/xu-probe/README.txt");
    b.step("xu-probe-dist", "Build the XU Mini M first-boot probe kit in dist/xu-probe").dependOn(&probe_dist.step);
}

/// Packs `/init` and the fixed initramfs skeleton into a gzip newc archive.
fn packInitrd(b: *std.Build, mkcpio: *std.Build.Step.Compile, init_exe: *std.Build.Step.Compile, name: []const u8, probe: bool) std.Build.LazyPath {
    const staging = b.addWriteFiles();
    _ = staging.addCopyFile(init_exe.getEmittedBin(), "init");
    if (probe) _ = staging.add("argon-probe-mode", "");
    const spec = staging.add("spec", b.fmt(
        \\dir /proc 0755
        \\dir /sys 0755
        \\dir /dev 0755
        \\nod /dev/console 0600 c 5 1
        \\dir /cards 0755
        \\dir /lower 0755
        \\dir /rw 0755
        \\dir /newroot 0755
        \\file /init 0755 init
        \\{s}
    , .{if (probe) "file /argon-probe-mode 0644 argon-probe-mode\n" else ""}));
    const run = b.addRunArtifact(mkcpio);
    const out = run.addOutputFileArg(name);
    run.addFileArg(spec);
    return out;
}
