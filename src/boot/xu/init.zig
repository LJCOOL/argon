//! The XU Mini M init, run as `argon-xu-init --hook` from the stock initramfs
//! post-sysroot hook: remount the Argon card rw, build an overlay root over the
//! stock SYSTEM mounted at /sysroot, and switch into it. Generic over `ops` so
//! host tests can script every syscall.
const std = @import("std");

pub const Outcome = union(enum) {
    /// The root is switched; exec `start_script`.
    exec_start,
    /// Reason text, logged before powering off.
    poweroff: []const u8,
};

pub const start_script = "/mnt/SDCARD/boot/argon-xu-start";
/// Where the stock hook mounted the Argon card, and its device.
pub const tf2_dir = "/argon-tf2";
pub const tf2_dev = "/dev/mmcblk1p1";
/// Log path after the root switch; before it, `tf2_dir` ++ "/" ++ `log_rel`.
pub const log_path = "/mnt/SDCARD/" ++ log_rel;
pub const log_rel = ".logs/argon-xu-init.log";

/// Lines the console also shows: only failures, so a normal boot leaves the panel clean.
pub fn consoleWorthy(line: []const u8) bool {
    for ([_][]const u8{ "fail ", "poweroff", "panic" }) |prefix| {
        if (std.mem.startsWith(u8, line, prefix)) return true;
    }
    return false;
}

pub const ms_rdonly: u32 = 1;
pub const ms_remount: u32 = 32;

pub fn run(ops: anytype) Outcome {
    return runSteps(ops) catch |err| switch (err) {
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

fn runSteps(ops: anytype) error{Step}!Outcome {
    // Best effort: a console that stays noisy is not worth a failed boot.
    ops.quietConsole();
    ops.log("argon-xu-init start");
    ops.mountFs(tf2_dev, tf2_dir, "vfat", ms_remount, null) catch |err|
        return fail(ops, "remount-tf2", err);
    ops.mkdirP(tf2_dir ++ "/.logs") catch {};
    ops.setLogFile(tf2_dir ++ "/" ++ log_rel);

    try mount(ops, "mount-rw", "tmpfs", "/rw", "tmpfs", 0, null);
    ops.mkdirP("/rw/upper") catch |err| return fail(ops, "mkdir-upper", err);
    ops.mkdirP("/rw/work") catch |err| return fail(ops, "mkdir-work", err);
    try mount(ops, "mount-overlay", "overlay", "/newroot", "overlay", 0, "lowerdir=/sysroot,upperdir=/rw/upper,workdir=/rw/work");

    try move(ops, "move-sdcard", tf2_dir, "/newroot/mnt/SDCARD");
    try move(ops, "move-flash", "/flash", "/newroot/flash");
    try move(ops, "move-dev", "/dev", "/newroot/dev");
    try move(ops, "move-proc", "/proc", "/newroot/proc");
    try move(ops, "move-sys", "/sys", "/newroot/sys");
    try mount(ops, "mount-tmp", "tmpfs", "/newroot/tmp", "tmpfs", 0, null);

    if (!ops.exists("/newroot" ++ start_script)) return fail(ops, "missing-start", error.NoEntry);
    ops.switchRoot("/newroot") catch |err| return fail(ops, "switch-root", err);
    ops.log("switched root");
    return .exec_start;
}
