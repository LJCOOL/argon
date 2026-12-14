//! Defines libretro ABI types and callbacks.
const std = @import("std");
const log_mod = @import("runner_log");

/// Exposes declarations from libretro C.
pub const c = @cImport({
    @cInclude("libretro.h");
});

/// Describes loaded game data.
pub const retro_game_info = c.retro_game_info;
/// Describes core identity and extensions.
pub const retro_system_info = c.retro_system_info;
/// Describes core geometry and timing.
pub const retro_system_av_info = c.retro_system_av_info;

/// Requests whether the core duplicates frames.
pub const RETRO_ENVIRONMENT_GET_CAN_DUPE: c_uint = 3;
/// Supplies core performance level.
pub const RETRO_ENVIRONMENT_SET_PERFORMANCE_LEVEL: c_uint = 8;
/// Requests the configured system directory.
pub const RETRO_ENVIRONMENT_GET_SYSTEM_DIRECTORY: c_uint = 9;
/// Selects the accepted core pixel format.
pub const RETRO_ENVIRONMENT_SET_PIXEL_FORMAT: c_uint = 10;
pub const RETRO_ENVIRONMENT_SET_SYSTEM_AV_INFO: c_uint = 32;
/// Supplies disk-control callbacks to the core.
pub const RETRO_ENVIRONMENT_SET_DISK_CONTROL_INTERFACE: c_uint = 13;
/// Receives the core's savestate quirk flags.
pub const RETRO_ENVIRONMENT_SET_SERIALIZATION_QUIRKS: c_uint = 44;
/// Marks cores that cannot unserialize before their first frame runs.
pub const RETRO_SERIALIZATION_QUIRK_MUST_INITIALIZE: u64 = 1 << 1;
/// Requests a configured core option value.
pub const RETRO_ENVIRONMENT_GET_VARIABLE: c_uint = 15;
/// Reports whether core options changed.
pub const RETRO_ENVIRONMENT_GET_VARIABLE_UPDATE: c_uint = 17;
/// Supplies the host logging callback.
pub const RETRO_ENVIRONMENT_GET_LOG_INTERFACE: c_uint = 27;
/// Requests the configured save directory.
pub const RETRO_ENVIRONMENT_GET_SAVE_DIRECTORY: c_uint = 31;

/// Marks experimental libretro environment commands.
pub const RETRO_ENVIRONMENT_EXPERIMENTAL: c_uint = 0x10000;
/// Requests the current audio and video enable mask.
pub const RETRO_ENVIRONMENT_GET_AUDIO_VIDEO_ENABLE: c_uint = 47 | RETRO_ENVIRONMENT_EXPERIMENTAL;

/// Enables video delivery through the audio/video mask.
pub const RETRO_AV_ENABLE_VIDEO: u32 = 1;
/// Enables audio delivery through the audio/video mask.
pub const RETRO_AV_ENABLE_AUDIO: u32 = 2;

/// Identifies the 0RGB1555 pixel format.
pub const RETRO_PIXEL_FORMAT_0RGB1555: u32 = 0;
/// Identifies the XRGB8888 pixel format.
pub const RETRO_PIXEL_FORMAT_XRGB8888: u32 = 1;
/// Identifies the RGB565 pixel format.
pub const RETRO_PIXEL_FORMAT_RGB565: u32 = 2;

/// Identifies no input device.
pub const RETRO_DEVICE_NONE: c_uint = 0;
/// Identifies the joypad input device.
pub const RETRO_DEVICE_JOYPAD: c_uint = 1;
/// Identifies the analog stick input device.
pub const RETRO_DEVICE_ANALOG: c_uint = 5;
/// Identifies pcsx_rearmed's DualShock, `RETRO_DEVICE_SUBCLASS(RETRO_DEVICE_ANALOG, 1)`.
pub const RETRO_DEVICE_DUALSHOCK: c_uint = 0x205;

/// Loads a game and, for `analog`, plugs a DualShock into port zero.
/// pcsx_rearmed puts standard pads in every port while loading, so this cannot happen any earlier.
pub fn loadGame(fns: *const CoreFns, info: *const c.retro_game_info, analog: bool) bool {
    if (!fns.retro_load_game(info)) return false;
    if (analog) if (fns.retro_set_controller_port_device) |set_port| set_port(0, RETRO_DEVICE_DUALSHOCK);
    return true;
}

/// Identifies the pointer input device.
pub const RETRO_DEVICE_POINTER: c_uint = 6;
/// Selects the left analog stick.
pub const RETRO_DEVICE_INDEX_ANALOG_LEFT: c_uint = 0;
/// Selects the right analog stick.
pub const RETRO_DEVICE_INDEX_ANALOG_RIGHT: c_uint = 1;
/// Selects an analog stick's horizontal axis.
pub const RETRO_DEVICE_ID_ANALOG_X: c_uint = 0;
/// Selects an analog stick's vertical axis.
pub const RETRO_DEVICE_ID_ANALOG_Y: c_uint = 1;

/// Identifies the pointer X-axis query.
pub const RETRO_DEVICE_ID_POINTER_X: c_uint = 0;
/// Identifies the pointer Y-axis query.
pub const RETRO_DEVICE_ID_POINTER_Y: c_uint = 1;
/// Identifies the pointer pressed query.
pub const RETRO_DEVICE_ID_POINTER_PRESSED: c_uint = 2;

/// Describes the presentation requested for the next core frame.
pub const AvIntent = enum {
    normal,
    suppress_video,
    require_video,
};

/// Publishes the requested presentation for the next core frame.
pub fn setAvIntent(intent: AvIntent) void {
    env_state.av_enable_mask = switch (intent) {
        .normal, .require_video => RETRO_AV_ENABLE_VIDEO | RETRO_AV_ENABLE_AUDIO,
        .suppress_video => RETRO_AV_ENABLE_AUDIO,
    };
}

/// Sets the intent, then runs the core for one frame.
pub fn invokeCore(retro_run: *const fn () callconv(.c) void, intent: AvIntent) void {
    setAvIntent(intent);
    retro_run();
}

/// Identifies the B joypad button.
pub const RETRO_DEVICE_ID_JOYPAD_B: u16 = 0;
/// Identifies the Y joypad button.
pub const RETRO_DEVICE_ID_JOYPAD_Y: u16 = 1;
/// Identifies the Select joypad button.
pub const RETRO_DEVICE_ID_JOYPAD_SELECT: u16 = 2;
/// Identifies the Start joypad button.
pub const RETRO_DEVICE_ID_JOYPAD_START: u16 = 3;
/// Identifies the Up joypad button.
pub const RETRO_DEVICE_ID_JOYPAD_UP: u16 = 4;
/// Identifies the Down joypad button.
pub const RETRO_DEVICE_ID_JOYPAD_DOWN: u16 = 5;
/// Identifies the Left joypad button.
pub const RETRO_DEVICE_ID_JOYPAD_LEFT: u16 = 6;
/// Identifies the Right joypad button.
pub const RETRO_DEVICE_ID_JOYPAD_RIGHT: u16 = 7;
/// Identifies the A joypad button.
pub const RETRO_DEVICE_ID_JOYPAD_A: u16 = 8;
/// Identifies the X joypad button.
pub const RETRO_DEVICE_ID_JOYPAD_X: u16 = 9;
/// Identifies the L joypad button.
pub const RETRO_DEVICE_ID_JOYPAD_L: u16 = 10;
/// Identifies the R joypad button.
pub const RETRO_DEVICE_ID_JOYPAD_R: u16 = 11;
/// Identifies the L2 joypad button.
pub const RETRO_DEVICE_ID_JOYPAD_L2: u16 = 12;
/// Identifies the R2 joypad button.
pub const RETRO_DEVICE_ID_JOYPAD_R2: u16 = 13;
/// Identifies the L3 joypad button.
pub const RETRO_DEVICE_ID_JOYPAD_L3: u16 = 14;
/// Identifies the R3 joypad button.
pub const RETRO_DEVICE_ID_JOYPAD_R3: u16 = 15;

/// Stores required and optional C callbacks.
pub const CoreFns = struct {
    retro_api_version: *const fn () callconv(.c) c_uint,
    retro_init: *const fn () callconv(.c) void,
    retro_deinit: *const fn () callconv(.c) void,
    retro_set_environment: *const fn (c.retro_environment_t) callconv(.c) void,
    retro_set_video_refresh: *const fn (c.retro_video_refresh_t) callconv(.c) void,
    retro_set_audio_sample: *const fn (c.retro_audio_sample_t) callconv(.c) void,
    retro_set_audio_sample_batch: *const fn (c.retro_audio_sample_batch_t) callconv(.c) void,
    retro_set_input_poll: *const fn (c.retro_input_poll_t) callconv(.c) void,
    retro_set_input_state: *const fn (c.retro_input_state_t) callconv(.c) void,
    retro_get_system_info: *const fn (*c.retro_system_info) callconv(.c) void,
    retro_get_system_av_info: *const fn (*c.retro_system_av_info) callconv(.c) void,
    retro_load_game: *const fn (*const c.retro_game_info) callconv(.c) bool,
    retro_unload_game: *const fn () callconv(.c) void,
    retro_run: *const fn () callconv(.c) void,
    retro_serialize_size: *const fn () callconv(.c) usize,
    retro_serialize: *const fn (?*anyopaque, usize) callconv(.c) bool,
    retro_unserialize: *const fn (?*const anyopaque, usize) callconv(.c) bool,
    retro_get_memory_data: *const fn (c_uint) callconv(.c) ?*anyopaque,
    retro_get_memory_size: *const fn (c_uint) callconv(.c) usize,
    retro_set_controller_port_device: ?*const fn (c_uint, c_uint) callconv(.c) void,
    retro_cheat_reset: ?*const fn () callconv(.c) void,
    retro_cheat_set: ?*const fn (c_uint, bool, [*c]const u8) callconv(.c) void,
    retro_reset: ?*const fn () callconv(.c) void,
};

/// Resolves required symbols and controller support.
pub fn resolveCore(lib: *std.DynLib) error{CoreSymbolMissing}!CoreFns {
    return .{
        .retro_api_version = lib.lookup(*const fn () callconv(.c) c_uint, "retro_api_version") orelse return error.CoreSymbolMissing,
        .retro_init = lib.lookup(*const fn () callconv(.c) void, "retro_init") orelse return error.CoreSymbolMissing,
        .retro_deinit = lib.lookup(*const fn () callconv(.c) void, "retro_deinit") orelse return error.CoreSymbolMissing,
        .retro_set_environment = lib.lookup(*const fn (c.retro_environment_t) callconv(.c) void, "retro_set_environment") orelse return error.CoreSymbolMissing,
        .retro_set_video_refresh = lib.lookup(*const fn (c.retro_video_refresh_t) callconv(.c) void, "retro_set_video_refresh") orelse return error.CoreSymbolMissing,
        .retro_set_audio_sample = lib.lookup(*const fn (c.retro_audio_sample_t) callconv(.c) void, "retro_set_audio_sample") orelse return error.CoreSymbolMissing,
        .retro_set_audio_sample_batch = lib.lookup(*const fn (c.retro_audio_sample_batch_t) callconv(.c) void, "retro_set_audio_sample_batch") orelse return error.CoreSymbolMissing,
        .retro_set_input_poll = lib.lookup(*const fn (c.retro_input_poll_t) callconv(.c) void, "retro_set_input_poll") orelse return error.CoreSymbolMissing,
        .retro_set_input_state = lib.lookup(*const fn (c.retro_input_state_t) callconv(.c) void, "retro_set_input_state") orelse return error.CoreSymbolMissing,
        .retro_get_system_info = lib.lookup(*const fn (*c.retro_system_info) callconv(.c) void, "retro_get_system_info") orelse return error.CoreSymbolMissing,
        .retro_get_system_av_info = lib.lookup(*const fn (*c.retro_system_av_info) callconv(.c) void, "retro_get_system_av_info") orelse return error.CoreSymbolMissing,
        .retro_load_game = lib.lookup(*const fn (*const c.retro_game_info) callconv(.c) bool, "retro_load_game") orelse return error.CoreSymbolMissing,
        .retro_unload_game = lib.lookup(*const fn () callconv(.c) void, "retro_unload_game") orelse return error.CoreSymbolMissing,
        .retro_run = lib.lookup(*const fn () callconv(.c) void, "retro_run") orelse return error.CoreSymbolMissing,
        .retro_serialize_size = lib.lookup(*const fn () callconv(.c) usize, "retro_serialize_size") orelse return error.CoreSymbolMissing,
        .retro_serialize = lib.lookup(*const fn (?*anyopaque, usize) callconv(.c) bool, "retro_serialize") orelse return error.CoreSymbolMissing,
        .retro_unserialize = lib.lookup(*const fn (?*const anyopaque, usize) callconv(.c) bool, "retro_unserialize") orelse return error.CoreSymbolMissing,
        .retro_get_memory_data = lib.lookup(*const fn (c_uint) callconv(.c) ?*anyopaque, "retro_get_memory_data") orelse return error.CoreSymbolMissing,
        .retro_get_memory_size = lib.lookup(*const fn (c_uint) callconv(.c) usize, "retro_get_memory_size") orelse return error.CoreSymbolMissing,
        .retro_set_controller_port_device = lib.lookup(*const fn (c_uint, c_uint) callconv(.c) void, "retro_set_controller_port_device") orelse null,
        .retro_cheat_reset = lib.lookup(*const fn () callconv(.c) void, "retro_cheat_reset") orelse null,
        .retro_cheat_set = lib.lookup(*const fn (c_uint, bool, [*c]const u8) callconv(.c) void, "retro_cheat_set") orelse null,
        .retro_reset = lib.lookup(*const fn () callconv(.c) void, "retro_reset") orelse null,
    };
}

/// Stores core option and C value.
pub const CoreOptionZ = struct {
    key: []const u8,

    value_z: ?[*:0]const u8,
};

/// Stores the C-compatible system path.
pub var g_system_dir: [*:0]const u8 = "";

/// Stores the C-compatible save directory.
pub var g_save_dir: [*:0]const u8 = "";

/// Stores currently available core options.
pub var g_core_options: []const CoreOptionZ = &.{};

/// Stores mutable environment state.
pub const env_state = struct {
    /// Stores the selected core pixel format.
    pub var pixel_format: u32 = RETRO_PIXEL_FORMAT_0RGB1555;

    pub var av_enable_mask: u32 = RETRO_AV_ENABLE_VIDEO | RETRO_AV_ENABLE_AUDIO;

    /// Stores optional disk-control callback.
    pub var disk_control_callback: ?c.retro_disk_control_callback = null;

    /// Stores the savestate quirk flags the core declared.
    pub var serialization_quirks: u64 = 0;
};

/// Reports whether the core must run one frame before a savestate can load.
pub fn loadNeedsFirstFrame() bool {
    return env_state.serialization_quirks & RETRO_SERIALIZATION_QUIRK_MUST_INITIALIZE != 0;
}

/// Private synchronous handoff; pointers are borrowed only during the call.
pub const ARGON_ENVIRONMENT_DS_NATIVE_FRAME: c_uint = 0x20000001;
pub const DsNativeFrame = extern struct {
    version: u32,
    top: ?[*]const u32,
    bottom: ?[*]const u32,
};
pub var ds_native_present: ?*const fn (*const DsNativeFrame) bool = null;

/// Receives the core's new audio sample rate when it changes mid-run.
pub var sample_rate_changed: ?*const fn (f64) void = null;
/// Receives the frame rate from a core's system AV info change.
pub var fps_changed: ?*const fn (f64) void = null;

/// Handles environment commands through C ABI.
pub fn environmentCallback(cmd: c_uint, data: ?*anyopaque) callconv(.c) bool {
    return switch (cmd) {
        ARGON_ENVIRONMENT_DS_NATIVE_FRAME => blk: {
            const d = data orelse break :blk false;
            const present = ds_native_present orelse break :blk false;
            break :blk present(@ptrCast(@alignCast(d)));
        },
        RETRO_ENVIRONMENT_GET_AUDIO_VIDEO_ENABLE => blk: {
            const output = data orelse break :blk false;
            @as(*u32, @ptrCast(@alignCast(output))).* = env_state.av_enable_mask;
            break :blk true;
        },
        RETRO_ENVIRONMENT_GET_CAN_DUPE => blk: {
            if (data) |d| @as(*bool, @ptrCast(@alignCast(d))).* = true;
            break :blk true;
        },
        RETRO_ENVIRONMENT_SET_PERFORMANCE_LEVEL => true,
        RETRO_ENVIRONMENT_GET_SYSTEM_DIRECTORY => blk: {
            if (data) |d| @as(*[*:0]const u8, @ptrCast(@alignCast(d))).* = g_system_dir;
            break :blk true;
        },
        RETRO_ENVIRONMENT_SET_PIXEL_FORMAT => blk: {
            if (data) |d| env_state.pixel_format = @as(*u32, @ptrCast(@alignCast(d))).*;
            break :blk true;
        },

        RETRO_ENVIRONMENT_SET_SYSTEM_AV_INFO => blk: {
            const d = data orelse break :blk false;
            const info: *const c.retro_system_av_info = @ptrCast(@alignCast(d));
            if (sample_rate_changed) |hook| hook(info.timing.sample_rate);
            if (fps_changed) |hook| if (info.timing.fps > 0.0) hook(info.timing.fps);
            break :blk true;
        },
        RETRO_ENVIRONMENT_GET_VARIABLE => blk: {
            const rv = if (data) |d| @as(*c.retro_variable, @ptrCast(@alignCast(d))) else break :blk false;
            if (rv.key) |key_ptr| {
                var key_len: usize = 0;
                while (key_ptr[key_len] != 0) key_len += 1;
                const key: []const u8 = key_ptr[0..key_len];

                for (g_core_options) |opt| {
                    if (std.mem.eql(u8, opt.key, key)) {
                        rv.value = opt.value_z orelse "";
                        break :blk true;
                    }
                }
            }

            break :blk false;
        },
        RETRO_ENVIRONMENT_GET_VARIABLE_UPDATE => blk: {
            if (data) |d| @as(*bool, @ptrCast(@alignCast(d))).* = false;
            break :blk true;
        },
        RETRO_ENVIRONMENT_GET_SAVE_DIRECTORY => blk: {
            if (data) |d| @as(*[*:0]const u8, @ptrCast(@alignCast(d))).* = g_save_dir;
            break :blk true;
        },
        RETRO_ENVIRONMENT_GET_LOG_INTERFACE => blk: {
            if (data) |d| {
                const cb: *c.retro_log_callback = @ptrCast(@alignCast(d));
                cb.log = @ptrCast(&log_mod.argonLogCallback);
            }
            break :blk true;
        },

        RETRO_ENVIRONMENT_SET_SERIALIZATION_QUIRKS => blk: {
            const d = data orelse break :blk false;
            env_state.serialization_quirks = @as(*const u64, @ptrCast(@alignCast(d))).*;
            break :blk true;
        },
        RETRO_ENVIRONMENT_SET_DISK_CONTROL_INTERFACE => blk: {
            if (data) |d| {
                env_state.disk_control_callback =
                    @as(*const c.retro_disk_control_callback, @ptrCast(@alignCast(d))).*;
            } else {
                env_state.disk_control_callback = null;
            }
            break :blk true;
        },
        else => false,
    };
}

test "audio video environment returns current masks" {
    try std.testing.expectEqual(@as(c_uint, 65583), RETRO_ENVIRONMENT_GET_AUDIO_VIDEO_ENABLE);
    var mask: u32 = 0;
    setAvIntent(.normal);
    try std.testing.expect(environmentCallback(RETRO_ENVIRONMENT_GET_AUDIO_VIDEO_ENABLE, &mask));
    try std.testing.expectEqual(@as(u32, 3), mask);

    setAvIntent(.suppress_video);
    try std.testing.expect(environmentCallback(RETRO_ENVIRONMENT_GET_AUDIO_VIDEO_ENABLE, &mask));
    try std.testing.expectEqual(@as(u32, 2), mask);

    setAvIntent(.require_video);
    try std.testing.expect(environmentCallback(RETRO_ENVIRONMENT_GET_AUDIO_VIDEO_ENABLE, &mask));
    try std.testing.expectEqual(@as(u32, 3), mask);
}

test "audio video environment rejects null output without writing" {
    setAvIntent(.suppress_video);
    try std.testing.expect(!environmentCallback(RETRO_ENVIRONMENT_GET_AUDIO_VIDEO_ENABLE, null));
    var mask: u32 = 0;
    try std.testing.expect(environmentCallback(RETRO_ENVIRONMENT_GET_AUDIO_VIDEO_ENABLE, &mask));
    try std.testing.expectEqual(@as(u32, 2), mask);
}

test "audio video intent resets to normal between sessions" {
    setAvIntent(.suppress_video);
    setAvIntent(.normal);
    var mask: u32 = 0;
    try std.testing.expect(environmentCallback(RETRO_ENVIRONMENT_GET_AUDIO_VIDEO_ENABLE, &mask));
    try std.testing.expectEqual(@as(u32, 3), mask);
}

test "native DS environment handoff is optional and rejects invalid data" {
    ds_native_present = null;
    defer ds_native_present = null;
    var frame = DsNativeFrame{ .version = 1, .top = null, .bottom = null };
    try std.testing.expect(!environmentCallback(ARGON_ENVIRONMENT_DS_NATIVE_FRAME, &frame));
    const Hook = struct {
        fn present(f: *const DsNativeFrame) bool {
            return f.version == 1;
        }
    };
    ds_native_present = Hook.present;
    try std.testing.expect(!environmentCallback(ARGON_ENVIRONMENT_DS_NATIVE_FRAME, null));
    try std.testing.expect(environmentCallback(ARGON_ENVIRONMENT_DS_NATIVE_FRAME, &frame));
    frame.version = 2;
    try std.testing.expect(!environmentCallback(ARGON_ENVIRONMENT_DS_NATIVE_FRAME, &frame));
}

test "a DualShock stays plugged in after the core resets its ports on load" {
    const Core = struct {
        var port_zero: c_uint = 0;
        var loads = true;
        fn setPort(port: c_uint, kind: c_uint) callconv(.c) void {
            if (port == 0) port_zero = kind;
        }
        // pcsx_rearmed puts a standard pad in every port here.
        fn loadGame(_: *const c.retro_game_info) callconv(.c) bool {
            port_zero = RETRO_DEVICE_JOYPAD;
            return loads;
        }
    };
    var fns: CoreFns = undefined;
    fns.retro_set_controller_port_device = Core.setPort;
    fns.retro_load_game = Core.loadGame;
    const info = std.mem.zeroes(c.retro_game_info);

    try std.testing.expect(loadGame(&fns, &info, true));
    try std.testing.expectEqual(@as(c_uint, 0x205), Core.port_zero);
    try std.testing.expect(loadGame(&fns, &info, false));
    try std.testing.expectEqual(RETRO_DEVICE_JOYPAD, Core.port_zero);
    Core.loads = false;
    try std.testing.expect(!loadGame(&fns, &info, true));
    try std.testing.expectEqual(RETRO_DEVICE_JOYPAD, Core.port_zero);
}

test "system av info change forwards the new sample rate" {
    const Hook = struct {
        var seen: f64 = 0;
        fn changed(rate: f64) void {
            seen = rate;
        }
    };
    sample_rate_changed = Hook.changed;
    defer sample_rate_changed = null;
    var info = std.mem.zeroes(c.retro_system_av_info);
    info.timing.sample_rate = 22050;
    try std.testing.expect(environmentCallback(RETRO_ENVIRONMENT_SET_SYSTEM_AV_INFO, &info));
    try std.testing.expectEqual(@as(f64, 22050), Hook.seen);
}

test "system av info change forwards the new frame rate" {
    const Hook = struct {
        var seen: f64 = 0;
        fn changed(fps: f64) void {
            seen = fps;
        }
    };
    fps_changed = Hook.changed;
    defer fps_changed = null;
    var info = std.mem.zeroes(c.retro_system_av_info);
    info.timing.fps = 50.0;
    try std.testing.expect(environmentCallback(RETRO_ENVIRONMENT_SET_SYSTEM_AV_INFO, &info));
    try std.testing.expectEqual(@as(f64, 50.0), Hook.seen);
}

test "serialization quirks record that loads must wait for the first frame" {
    env_state.serialization_quirks = 0;
    try std.testing.expect(!loadNeedsFirstFrame());
    var quirks: u64 = RETRO_SERIALIZATION_QUIRK_MUST_INITIALIZE;
    try std.testing.expect(environmentCallback(RETRO_ENVIRONMENT_SET_SERIALIZATION_QUIRKS, &quirks));
    try std.testing.expect(loadNeedsFirstFrame());
    env_state.serialization_quirks = 0;
}
