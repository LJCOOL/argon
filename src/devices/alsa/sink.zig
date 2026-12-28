//! Device-neutral ALSA playback sink; each instantiation owns its stream state.

const std = @import("std");
const linux = std.os.linux;
const log = @import("log");
const pcm = @import("pcm.zig");

const scratch_frames = 2048;

/// Selects mono or interleaved stereo sample layout.
pub const ChannelLayout = enum { mono, stereo };

/// Builds a sink streaming to `device_path` with the fixed hardware format `hw`.
pub fn Sink(comptime device_path: [:0]const u8, comptime hw: pcm.Config) type {
    return struct {
        pub const Channels = ChannelLayout;

        var pcm_fd: std.atomic.Value(i32) = .init(-1);
        var active: std.atomic.Value(bool) = .init(false);
        var stream_channels: Channels = .stereo;
        var target_frames: u32 = 0;
        var scratch: [scratch_frames * 2]i16 = undefined;

        fn sysIoctl(fd: i32, request: u32, arg: usize) isize {
            return @bitCast(linux.ioctl(fd, request, arg));
        }

        /// Reports whether the PCM device is open.
        pub fn isLoaded() bool {
            return pcm_fd.load(.acquire) >= 0;
        }

        fn primeFailed(step: []const u8, rc: isize) bool {
            var msg: [80]u8 = undefined;
            log.err(std.fmt.bufPrint(&msg, "audio: alsa prime failed ({s} {d})", .{ step, -rc }) catch "audio: alsa prime failed");
            return false;
        }

        /// Opens and configures the codec; the hardware format is fixed, so the arguments only shape later sends.
        pub fn prime(sample_rate: u32, channels: Channels, latency_ms: u32) bool {
            _ = .{ sample_rate, channels, latency_ms };
            if (isLoaded()) return true;
            // A busy device fails at once instead of stalling the prime thread; writes then block as usual.
            const open_rc: isize = @bitCast(linux.open(device_path, pcm.open_flags, 0));
            if (open_rc < 0) return primeFailed("open", open_rc);
            const fd: i32 = @intCast(open_rc);
            const status_flags = linux.fcntl(fd, linux.F.GETFL, 0);
            var rc: isize = @bitCast(linux.fcntl(fd, linux.F.SETFL, pcm.blockingStatusFlags(status_flags)));
            if (@as(isize, @bitCast(status_flags)) < 0 or rc < 0) {
                _ = linux.close(fd);
                return primeFailed("fcntl", if (rc < 0) rc else @as(isize, @bitCast(status_flags)));
            }

            var hw_params: pcm.HwParams = undefined;
            pcm.initHwParams(&hw_params, hw);
            rc = sysIoctl(fd, pcm.HW_PARAMS, @intFromPtr(&hw_params));
            if (rc < 0) {
                _ = linux.close(fd);
                return primeFailed("hw_params", rc);
            }
            var sw_params = pcm.initSwParams(hw);
            rc = sysIoctl(fd, pcm.SW_PARAMS, @intFromPtr(&sw_params));
            if (rc < 0) {
                _ = linux.close(fd);
                return primeFailed("sw_params", rc);
            }
            rc = sysIoctl(fd, pcm.PREPARE, 0);
            if (rc < 0) {
                _ = linux.close(fd);
                return primeFailed("prepare", rc);
            }
            pcm_fd.store(fd, .release);
            log.info("audio: alsa prime ok");
            return true;
        }

        /// Starts a send session with a channel layout and a queued-audio target in ms.
        pub fn beginSend(sample_rate: u32, channels: Channels, target_ms: u32) void {
            stream_channels = channels;
            target_frames = sample_rate * target_ms / 1000;
            active.store(true, .release);
        }

        fn sleepUs(us: u64) void {
            if (us == 0) return;
            const ts: linux.timespec = .{ .sec = @intCast(us / 1_000_000), .nsec = @intCast((us % 1_000_000) * 1000) };
            _ = linux.nanosleep(&ts, null);
        }

        /// Sends `frames` frames and bounds the backlog; inactive output sleeps for the frames' duration. Reports send success.
        pub fn sendAndLimit(buf: [*]const i16, frames: u32) bool {
            const fd = pcm_fd.load(.acquire);
            if (!active.load(.acquire) or fd < 0) {
                sleepUs(@as(u64, frames) * 1_000_000 / hw.rate);
                return true;
            }
            var sent = true;
            switch (stream_channels) {
                .stereo => sent = pcm.writeFrames(fd, &sysIoctl, buf[0 .. @as(usize, frames) * 2], frames),
                .mono => {
                    var done: u32 = 0;
                    while (done < frames) {
                        const n = @min(frames - done, scratch_frames);
                        const out = scratch[0 .. @as(usize, n) * 2];
                        pcm.upmixMono(buf[done .. done + n], out);
                        if (!pcm.writeFrames(fd, &sysIoctl, out, n)) sent = false;
                        done += n;
                    }
                },
            }
            var delay: c_long = 0;
            if (sysIoctl(fd, pcm.DELAY, @intFromPtr(&delay)) >= 0) sleepUs(pcm.excessSleepUs(delay, target_frames, hw.rate));
            return sent;
        }

        /// Discards queued audio, leaves the stream ready to start again, and ends the session.
        pub fn stopSend() void {
            if (!active.load(.acquire)) return;
            const fd = pcm_fd.load(.acquire);
            if (fd >= 0) {
                _ = sysIoctl(fd, pcm.DROP, 0);
                _ = sysIoctl(fd, pcm.PREPARE, 0);
            }
            active.store(false, .release);
        }
    };
}
