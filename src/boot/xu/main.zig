//! `argon-xu-init --hook`, run by the stock post-sysroot hook. It never returns: it execs the Argon start
//! script, or logs, syncs and powers off.
const std = @import("std");
const linux = std.os.linux;
const init = @import("init.zig");
const LinuxOps = @import("linux_ops.zig").LinuxOps;

var ops: LinuxOps = .{};

/// A panic must not end PID 1 (a PID 1 exit panics the kernel); the handler still logs and powers off.
pub const panic = std.debug.FullPanic(panicPowerOff);

fn panicPowerOff(msg: []const u8, _: ?usize) noreturn {
    ops.log("panic");
    powerOff(msg);
}

pub fn main(args: std.process.Init.Minimal) noreturn {
    const argv = args.args.vector;
    // `--check` lets the stock hook prove this binary runs before it execs; it touches nothing.
    if (argv.len > 1 and std.mem.eql(u8, std.mem.span(argv[1]), "--check")) linux.exit_group(0);
    const hook = argv.len > 1 and std.mem.eql(u8, std.mem.span(argv[1]), "--hook");
    if (!hook) powerOff("not-hook");
    switch (init.run(&ops)) {
        .exec_start => {
            const sh_argv = [_:null]?[*:0]const u8{ "/bin/sh", init.start_script };
            const envp = [_:null]?[*:0]const u8{"PATH=/usr/sbin:/usr/bin:/sbin:/bin"};
            const rc = linux.execve("/bin/sh", &sh_argv, &envp);
            var buf: [64]u8 = undefined;
            powerOff(std.fmt.bufPrint(&buf, "exec-failed errno={d}", .{@intFromEnum(linux.errno(rc))}) catch "exec-failed");
        },
        .poweroff => |reason| powerOff(reason),
    }
}

fn powerOff(reason: []const u8) noreturn {
    var buf: [128]u8 = undefined;
    ops.log(std.fmt.bufPrint(&buf, "poweroff: {s}", .{reason}) catch "poweroff");
    linux.sync();
    _ = linux.reboot(.MAGIC1, .MAGIC2, .POWER_OFF, null);
    while (true) {
        const req: linux.timespec = .{ .sec = 60, .nsec = 0 };
        _ = linux.nanosleep(&req, null);
    }
}
