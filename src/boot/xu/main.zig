//! `argon-xu-init --hook`, run by the stock post-sysroot hook; `--check` exits 0.
const std = @import("std");
const linux = std.os.linux;
const init = @import("init.zig");
const LinuxOps = @import("linux_ops.zig").LinuxOps;

var ops: LinuxOps = .{};

/// In hook mode this process is the stock init's PID 1; a panic must not exit it, so the handler powers off.
pub const panic = std.debug.FullPanic(panicPowerOff);

fn panicPowerOff(msg: []const u8, _: ?usize) noreturn {
    ops.log("panic");
    powerOff(msg);
}

pub fn main(args: std.process.Init.Minimal) noreturn {
    const argv = args.args.vector;
    const arg: []const u8 = if (argv.len > 1) std.mem.span(argv[1]) else "";
    if (std.mem.eql(u8, arg, "--check")) linux.exit_group(0);
    if (!std.mem.eql(u8, arg, "--hook")) {
        const usage = "usage: argon-xu-init --hook | --check\n";
        _ = linux.write(2, usage, usage.len);
        linux.exit_group(2);
    }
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
