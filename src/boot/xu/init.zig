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
/// What each partition in `part_names[0..part_count]` held; null when it did not mount.
var part_info: [max_parts]?cards.Partition = undefined;
var part_count: usize = 0;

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
        if (mode == .probe) writeRescue(ops);
        return .{ .poweroff = reason };
    };

    var path_a: [64]u8 = undefined;
    var path_b: [64]u8 = undefined;
    const argon_dir = pathPrint(&path_a, "/cards/{s}", .{found.argon});
    const argon_dev = pathPrint(&path_b, "/dev/{s}", .{found.argon});
    ops.mountFs(argon_dev, argon_dir, "vfat", ms_remount, null) catch |err|
        return fail(ops, "remount-argon", err);
    {
        var log_dir: [96]u8 = undefined;
        var log_file: [128]u8 = undefined;
        ops.mkdirP(pathPrint(&log_dir, "/cards/{s}/.logs", .{found.argon})) catch {};
        ops.setLogFile(pathPrint(&log_file, "/cards/{s}/" ++ log_rel, .{found.argon}));
    }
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
    try mount(ops, "mount-overlay", "overlay", "/newroot", "overlay", 0, "lowerdir=/lower,upperdir=/rw/upper,workdir=/rw/work");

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
    part_count = 0; // names in `part_names[0..part_count]` were tried
    var last_err: cards.SelectError = error.NoStockBoot;
    var poll: usize = 0;
    while (poll < poll_limit) : (poll += 1) {
        if (poll > 0) ops.sleepMs(poll_interval_ms);
        var list_buf: [16][32]u8 = undefined;
        for (ops.listPartitions(&list_buf)) |name| {
            if (part_count == max_parts or name.len > 32 or seen(name)) continue;
            @memcpy(part_names[part_count][0..name.len], name);
            part_lens[part_count] = name.len;
            const stored = part_names[part_count][0..name.len];
            part_info[part_count] = probePartition(ops, stored);
            part_count += 1;
            if (part_info[part_count - 1]) |p| {
                parts[count] = p;
                count += 1;
            }
        }
        if (cards.select(parts[0..count], mode)) |found| return found else |err| last_err = err;
    }
    return last_err;
}

fn seen(name: []const u8) bool {
    for (part_names[0..part_count], part_lens[0..part_count]) |*n, len| {
        if (std.mem.eql(u8, n[0..len], name)) return true;
    }
    return false;
}

/// Probe mode found no usable card pair: write what it saw to the first
/// partition with `argon-probe/`, never one holding KERNEL or SYSTEM.
fn writeRescue(ops: anytype) void {
    const rescue = for (part_info[0..part_count]) |info| {
        const p = info orelse continue;
        if (p.has_probe_dir and !p.has_kernel and !p.has_system) break p;
    } else {
        ops.log("rescue: no probe card");
        return;
    };
    var dir_buf: [64]u8 = undefined;
    var dev_buf: [64]u8 = undefined;
    const dir = pathPrint(&dir_buf, "/cards/{s}", .{rescue.name});
    ops.mountFs(pathPrint(&dev_buf, "/dev/{s}", .{rescue.name}), dir, "vfat", ms_remount, null) catch |err| {
        var buf: [96]u8 = undefined;
        ops.log(std.fmt.bufPrint(&buf, "rescue remount failed: {t}", .{err}) catch "rescue remount failed");
        return;
    };
    var report_buf: [96]u8 = undefined;
    const report = pathPrint(&report_buf, "/cards/{s}/argon-probe/report", .{rescue.name});
    ops.mkdirP(report) catch |err| {
        var buf: [96]u8 = undefined;
        ops.log(std.fmt.bufPrint(&buf, "rescue mkdir failed: {t}", .{err}) catch "rescue mkdir failed");
        return;
    };
    var path_buf: [160]u8 = undefined;
    ops.setLogFile(pathPrint(&path_buf, "{s}/argon-xu-init.log", .{report}));
    ops.copyFile("/proc/partitions", pathPrint(&path_buf, "{s}/proc-partitions.txt", .{report})) catch
        ops.log("rescue: proc-partitions.txt failed");

    var body: [max_parts * 96]u8 = undefined;
    var len: usize = 0;
    for (part_names[0..part_count], part_lens[0..part_count], part_info[0..part_count]) |*n, name_len, info| {
        const line = if (info) |p| std.fmt.bufPrint(body[len..], "{s} kernel={s} system={s} supervisor={s} probe_dir={s}\n", .{
            n[0..name_len], yesNo(p.has_kernel), yesNo(p.has_system), yesNo(p.has_supervisor), yesNo(p.has_probe_dir),
        }) else std.fmt.bufPrint(body[len..], "{s} unmountable\n", .{n[0..name_len]});
        len += (line catch break).len;
    }
    ops.writeFile(pathPrint(&path_buf, "{s}/partitions.txt", .{report}), body[0..len]) catch
        ops.log("rescue: partitions.txt failed");
}

fn yesNo(b: bool) []const u8 {
    return if (b) "yes" else "no";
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
