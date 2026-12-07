//! The XU Mini M initramfs /init. It never returns: it execs the Argon start
//! script, or logs, syncs and powers off.
const std = @import("std");
const linux = std.os.linux;
const init = @import("init.zig");
const probe = @import("probe.zig");
const LinuxOps = @import("linux_ops.zig").LinuxOps;

/// Present in the probe kit's initramfs only.
const probe_marker = "/argon-probe-mode";

var ops: LinuxOps = .{};

/// A panic must not end PID 1 (a PID 1 exit panics the kernel); the handler still logs and powers off.
pub const panic = std.debug.FullPanic(panicPowerOff);

fn panicPowerOff(msg: []const u8, _: ?usize) noreturn {
    ops.log("panic");
    powerOff(msg);
}

pub fn main() noreturn {
    const mode: @import("cards.zig").Mode = if (ops.exists(probe_marker)) .probe else .argon;
    switch (init.run(&ops, mode)) {
        .exec_start => {
            const argv = [_:null]?[*:0]const u8{ "/bin/sh", init.start_script };
            const envp = [_:null]?[*:0]const u8{"PATH=/usr/sbin:/usr/bin:/sbin:/bin"};
            const rc = linux.execve("/bin/sh", &argv, &envp);
            var buf: [64]u8 = undefined;
            powerOff(std.fmt.bufPrint(&buf, "exec-failed errno={d}", .{@intFromEnum(linux.errno(rc))}) catch "exec-failed");
        },
        .probe_ready => |found| {
            probe.report(&ops, found);
            powerOff("probe-done");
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
