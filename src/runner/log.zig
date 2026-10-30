//! Forwards runner logging to the shared log and formats core messages.
const log = @import("log");

/// Opens the shared log.
pub const open = log.open;
/// Writes a levelled message to the shared log.
pub const write = log.write;
/// Writes an informational message.
pub const info = log.info;
/// Writes a warning message.
pub const warn = log.warn;
/// Writes an error message.
pub const err = log.err;
/// Closes the shared log.
pub const close = log.close;

/// Receives a libretro core log callback implemented in C; pass this pointer to cores.
pub extern fn argonLogCallback(level: c_int, fmt: [*:0]const u8, ...) callconv(.c) void;

/// Writes a C-formatted core message with a level prefix.
export fn argonLogWrite(level: c_int, msg: [*]const u8, len: usize) void {
    const prefix: []const u8 = switch (level) {
        2 => "WARN",
        3 => "ERROR",
        else => "INFO",
    };
    write(prefix, msg[0..len]);
}
