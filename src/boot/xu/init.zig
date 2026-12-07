//! The XU Mini M initramfs /init sequence: find the stock boot card and the
//! Argon card, build an overlay root over the stock SYSTEM image, and switch
//! into it. Generic over `ops` so host tests can script every syscall.
const std = @import("std");
const cards = @import("cards.zig");

pub const Cards = cards.Cards;

pub const Outcome = union(enum) {
    /// The root is switched; exec `start_script`.
    exec_start,
    /// Probe mode: both cards are mounted at `/cards/<name>`, the Argon card rw.
    probe_ready: Cards,
    /// Reason text, logged before powering off.
    poweroff: []const u8,
};

pub const start_script = "/mnt/SDCARD/boot/argon-xu-start";
/// Log path after the root switch; before it, `/cards/<argon>/` ++ `log_rel`.
pub const log_path = "/mnt/SDCARD/" ++ log_rel;
pub const log_rel = ".logs/argon-xu-init.log";

pub const ms_rdonly: u32 = 1;
pub const ms_remount: u32 = 32;

pub const poll_interval_ms: u32 = 50;
pub const poll_limit: usize = 100;
const max_parts = 16;

/// Partition names found so far. Module-level so the slices in a returned
/// `.probe_ready` outlive `run`; /init is single-threaded.
var part_names: [max_parts][32]u8 = undefined;
var part_lens: [max_parts]usize = undefined;

pub fn run(ops: anytype, mode: cards.Mode) Outcome {
    return runSteps(ops, mode) catch |err| switch (err) {
        error.Step => .{ .poweroff = failed_step },
    };
}

/// Name of the step that failed; set right before returning `error.Step`.
var failed_step: []const u8 = "";

fn fail(ops: anytype, step: []const u8, err: anyerror) error{Step} {
    var buf: [128]u8 = undefined;
    ops.log(std.fmt.bufPrint(&buf, "fail {s}: {t}", .{ step, err }) catch step);
    failed_step = step;
    return error.Step;
}

fn mount(ops: anytype, step: []const u8, src: []const u8, dst: []const u8, fstype: []const u8, flags: u32, data: ?[]const u8) error{Step}!void {
    ops.mkdirP(dst) catch |err| return fail(ops, step, err);
    ops.mountFs(src, dst, fstype, flags, data) catch |err| return fail(ops, step, err);
}

fn move(ops: anytype, step: []const u8, src: []const u8, dst: []const u8) error{Step}!void {
    ops.mkdirP(dst) catch |err| return fail(ops, step, err);
    ops.moveMount(src, dst) catch |err| return fail(ops, step, err);
}

fn runSteps(ops: anytype, mode: cards.Mode) error{Step}!Outcome {
    ops.log("argon-xu-init start");
    try mount(ops, "mount-proc", "proc", "/proc", "proc", 0, null);
    try mount(ops, "mount-sys", "sysfs", "/sys", "sysfs", 0, null);
    try mount(ops, "mount-dev", "devtmpfs", "/dev", "devtmpfs", 0, null);

    const found = findCards(ops, mode) catch |err| {
        const reason = switch (err) {
            error.NoStockBoot => "no-stock-boot",
            error.NoArgonCard => "no-argon-card",
        };
        return .{ .poweroff = reason };
    };

    var path_a: [64]u8 = undefined;
    var path_b: [64]u8 = undefined;
    const argon_dir = pathPrint(&path_a, "/cards/{s}", .{found.argon});
    const argon_dev = pathPrint(&path_b, "/dev/{s}", .{found.argon});
    ops.mountFs(argon_dev, argon_dir, "vfat", ms_remount, null) catch |err|
        return fail(ops, "remount-argon", err);
    {
        var buf: [96]u8 = undefined;
        ops.log(std.fmt.bufPrint(&buf, "boot={s} argon={s}", .{ found.boot, found.argon }) catch "cards");
    }

    if (mode == .probe) return .{ .probe_ready = found };

    var path_c: [64]u8 = undefined;
    const system = pathPrint(&path_c, "/cards/{s}/SYSTEM", .{found.boot});
    var loop_buf: [32]u8 = undefined;
    const loop_dev = ops.loopAttachReadOnly(system, &loop_buf) catch |err|
        return fail(ops, "loop-system", err);
    try mount(ops, "mount-system", loop_dev, "/lower", "squashfs", ms_rdonly, null);

    try mount(ops, "mount-rw", "tmpfs", "/rw", "tmpfs", 0, null);
    ops.mkdirP("/rw/upper") catch |err| return fail(ops, "mkdir-upper", err);
    ops.mkdirP("/rw/work") catch |err| return fail(ops, "mkdir-work", err);
    try mount(ops, "overlay-failed", "overlay", "/newroot", "overlay", 0, "lowerdir=/lower,upperdir=/rw/upper,workdir=/rw/work");

    const boot_dir = pathPrint(&path_b, "/cards/{s}", .{found.boot});
    ops.mkdirP("/newroot/mnt/SDCARD") catch |err| return fail(ops, "mkdir-sdcard", err);
    ops.mkdirP("/newroot/flash") catch |err| return fail(ops, "mkdir-flash", err);
    try move(ops, "move-sdcard", argon_dir, "/newroot/mnt/SDCARD");
    try move(ops, "move-flash", boot_dir, "/newroot/flash");
    try move(ops, "move-dev", "/dev", "/newroot/dev");
    try move(ops, "move-proc", "/proc", "/newroot/proc");
    try move(ops, "move-sys", "/sys", "/newroot/sys");
    try mount(ops, "mount-tmp", "tmpfs", "/newroot/tmp", "tmpfs", 0, null);

    ops.switchRoot("/newroot") catch |err| return fail(ops, "switch-root", err);
    ops.log("switched root");
    return .exec_start;
}

/// Polls for partitions, mounting each new one read-only, until `select` succeeds.
fn findCards(ops: anytype, mode: cards.Mode) cards.SelectError!Cards {
    var parts: [max_parts]cards.Partition = undefined;
    var count: usize = 0;
    var attempted: usize = 0; // names in `part_names[0..attempted]` were tried
    var last_err: cards.SelectError = error.NoStockBoot;
    var poll: usize = 0;
    while (poll < poll_limit) : (poll += 1) {
        if (poll > 0) ops.sleepMs(poll_interval_ms);
        var list_buf: [16][32]u8 = undefined;
        for (ops.listPartitions(&list_buf)) |name| {
            if (attempted == max_parts or name.len > 32 or seen(name, attempted)) continue;
            @memcpy(part_names[attempted][0..name.len], name);
            part_lens[attempted] = name.len;
            const stored = part_names[attempted][0..name.len];
            attempted += 1;
            if (probePartition(ops, stored)) |p| {
                parts[count] = p;
                count += 1;
            }
        }
        if (cards.select(parts[0..count], mode)) |found| return found else |err| last_err = err;
    }
    return last_err;
}

fn seen(name: []const u8, attempted: usize) bool {
    for (part_names[0..attempted], part_lens[0..attempted]) |*n, len| {
        if (std.mem.eql(u8, n[0..len], name)) return true;
    }
    return false;
}

/// Mounts `/dev/<name>` read-only at `/cards/<name>`; null when it does not mount.
fn probePartition(ops: anytype, name: []const u8) ?cards.Partition {
    var dir_buf: [64]u8 = undefined;
    var dev_buf: [64]u8 = undefined;
    const dir = pathPrint(&dir_buf, "/cards/{s}", .{name});
    const dev = pathPrint(&dev_buf, "/dev/{s}", .{name});
    ops.mkdirP(dir) catch return null;
    ops.mountFs(dev, dir, "vfat", ms_rdonly, null) catch return null;
    return .{
        .name = name,
        .has_kernel = existsIn(ops, dir, "KERNEL"),
        .has_system = existsIn(ops, dir, "SYSTEM"),
        .has_supervisor = existsIn(ops, dir, "boot/argon-supervisor"),
        .has_probe_dir = existsIn(ops, dir, "argon-probe"),
    };
}

fn existsIn(ops: anytype, dir: []const u8, rel: []const u8) bool {
    var buf: [128]u8 = undefined;
    return ops.exists(pathPrint(&buf, "{s}/{s}", .{ dir, rel }));
}

/// Names are at most 32 bytes, so every path here fits its buffer.
fn pathPrint(buf: []u8, comptime fmt: []const u8, args: anytype) []const u8 {
    return std.fmt.bufPrint(buf, fmt, args) catch unreachable;
}
