//! Runs the native Argon update transaction helper.

const std = @import("std");
const device = @import("device");
const paths = @import("paths.zig");
const transaction = @import("transaction");
const updater_ui = @import("updater_ui");

const WorkerOutcome = union(enum) {
    result: transaction.RunResult,
    failure: anyerror,
};

const Worker = struct {
    engine: *transaction.Engine,
    outcome: ?WorkerOutcome = null,
    done: std.atomic.Value(bool) = .init(false),

    fn run(self: *@This()) void {
        const result = self.engine.run() catch |err| {
            self.outcome = .{ .failure = err };
            self.done.store(true, .release);
            return;
        };
        self.outcome = .{ .result = result };
        self.done.store(true, .release);
    }
};

/// Maps transaction outcomes to the supervisor shell protocol.
pub fn exitCode(result: transaction.RunResult) u8 {
    return switch (result) {
        .committed, .rolled_back, .rejected, .no_update => 0,
    };
}

/// Maps unrecoverable helper errors to the supervisor shell protocol.
pub fn errorExitCode(_: anyerror) u8 {
    return 1;
}

fn finalProgressEvent(result: transaction.RunResult) ?transaction.ProgressEvent {
    return if (result == .rejected) null else .{ .stage = .ready_to_launch };
}

fn writeDiagnostic(io: std.Io, stdout: std.Io.File, comptime prefix: []const u8, err: anyerror) void {
    var diagnostic: [128]u8 = undefined;
    const message = std.fmt.bufPrint(&diagnostic, prefix ++ " error={s}\n", .{@errorName(err)}) catch prefix ++ "\n";
    stdout.writeStreamingAll(io, message) catch {}; // best-effort: progress output to a closed stdout must not abort the update
}

fn runSynchronously(engine: *transaction.Engine, io: std.Io, stdout: std.Io.File) noreturn {
    const result = engine.run() catch |err| {
        var diagnostic: [128]u8 = undefined;
        const message = std.fmt.bufPrint(&diagnostic, "result: error={s}\n", .{@errorName(err)}) catch "result: error\n";
        stdout.writeStreamingAll(io, message) catch {}; // best-effort: progress output to a closed stdout must not abort the update
        std.process.exit(errorExitCode(err));
    };

    var diagnostic: [64]u8 = undefined;
    const message = std.fmt.bufPrint(&diagnostic, "result: {s}\n", .{@tagName(result)}) catch "result: complete\n";
    stdout.writeStreamingAll(io, message) catch {}; // best-effort: progress output to a closed stdout must not abort the update
    std.process.exit(exitCode(result));
}

fn finishOutcome(outcome: WorkerOutcome, io: std.Io, stdout: std.Io.File) noreturn {
    switch (outcome) {
        .result => |result| {
            var diagnostic: [64]u8 = undefined;
            const message = std.fmt.bufPrint(&diagnostic, "result: {s}\n", .{@tagName(result)}) catch "result: complete\n";
            stdout.writeStreamingAll(io, message) catch {}; // best-effort: progress output to a closed stdout must not abort the update
            std.process.exit(exitCode(result));
        },
        .failure => |err| {
            var diagnostic: [128]u8 = undefined;
            const message = std.fmt.bufPrint(&diagnostic, "result: error={s}\n", .{@errorName(err)}) catch "result: error\n";
            stdout.writeStreamingAll(io, message) catch {}; // best-effort: progress output to a closed stdout must not abort the update
            std.process.exit(errorExitCode(err));
        },
    }
}

/// Names this helper's version; releases set `minimum_updater` against it.
pub const updater_version = transaction.Version{ .major = 1, .minor = 1, .patch = 0 };

/// Runs one native update transaction against the active device layout.
pub fn main(init: std.process.Init) void {
    const io = init.io;
    const stdout = std.Io.File.stdout();

    stdout.writeStreamingAll(io, "phase: run\n") catch {}; // best-effort: progress output to a closed stdout must not abort the update

    var engine = transaction.Engine{
        .allocator = std.heap.c_allocator,
        .io = io,
        .layout = paths.Layout.init(init.environ_map.get("ARGON_ROOT") orelse device.sdcard_path),
        .target = "flip",
        .profile = paths.flip_profile_id,
        .updater_version = updater_version,
        .log_file = stdout,
    };

    const args = init.minimal.args.toSlice(init.arena.allocator()) catch std.process.exit(1);
    if (args.len > 1) {
        if (args.len != 2 or !std.mem.eql(u8, args[1], "--rollback")) std.process.exit(1);
        const result = engine.requestRollback() catch |err| {
            writeDiagnostic(io, stdout, "rollback:", err);
            std.process.exit(1);
        };
        std.process.exit(exitCode(result));
    }

    var presenter = updater_ui.Presenter.init(std.heap.c_allocator, io) catch |err| {
        writeDiagnostic(io, stdout, "display: progress unavailable", err);
        engine.progress = null;
        runSynchronously(&engine, io, stdout);
    };
    var store = updater_ui.ProgressStore.init(io);
    engine.progress = store.sink();

    var worker = Worker{ .engine = &engine };
    var thread = std.Thread.spawn(.{}, Worker.run, .{&worker}) catch |err| {
        writeDiagnostic(io, stdout, "display: progress thread unavailable", err);
        presenter.deinit();
        engine.progress = null;
        runSynchronously(&engine, io, stdout);
    };

    var draw_enabled = true;
    var spinner_phase: f64 = 0.0;
    while (!worker.done.load(.acquire)) {
        if (draw_enabled) {
            presenter.draw(store.snapshot(), spinner_phase) catch |err| {
                writeDiagnostic(io, stdout, "display: progress draw failed", err);
                draw_enabled = false;
            };
            spinner_phase = @mod(spinner_phase + 0.1, 1.0);
        }
        std.Io.sleep(io, std.Io.Duration.fromMilliseconds(100), .awake) catch {}; // best-effort: an interrupted sleep only shortens the display delay
    }

    thread.join();
    const outcome = worker.outcome.?;
    switch (outcome) {
        .result => |result| {
            if (finalProgressEvent(result)) |event| store.sink().publish(event);
        },
        .failure => {},
    }

    if (draw_enabled) {
        presenter.draw(store.snapshot(), spinner_phase) catch |err| {
            writeDiagnostic(io, stdout, "display: progress draw failed", err);
        };
    }
    presenter.deinit();

    finishOutcome(outcome, io, stdout);
}

const ModuleTestOwner = @This();

/// Exposes required internals only to regression test builds.
pub const TestAccess = if (@import("builtin").is_test) struct {
    /// Provides the original declaration for regression tests.
    pub const finalProgressEvent = ModuleTestOwner.finalProgressEvent;
    /// Provides the original declaration for regression tests.
    pub const transaction = ModuleTestOwner.transaction;
} else struct {};
