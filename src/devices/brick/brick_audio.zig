//! Streams runner audio to the Brick codec through ALSA (`/dev/snd/pcmC0D0p`).

const sink = @import("../alsa/sink.zig");

/// The codec always runs stereo S16_LE at 48 kHz in four 512-frame periods.
const Brick = sink.Sink("/dev/snd/pcmC0D0p", .{});

pub const Channels = Brick.Channels;
pub const isLoaded = Brick.isLoaded;
pub const prime = Brick.prime;
pub const beginSend = Brick.beginSend;
pub const sendAndLimit = Brick.sendAndLimit;
pub const stopSend = Brick.stopSend;
