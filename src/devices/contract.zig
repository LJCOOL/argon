//! Names what a device's `device.zig` and `outputs.zig` must provide. A device without a feature names the no-op from `common/`.
//! `backend.zig` is a separate module and is not listed here; the compiler checks it where shared code uses it.

/// Lists the members every device file must declare.
pub const hardware = [_][]const u8{
    "config",               "id",                   "profile_id",              "device_display_name",
    "cpu_clock",            "input",                "sticks",                  "shared_screen",
    "enableSpeakerAmp",     "readHeadphonePlugged", "isKeyHeld",               "displayRotator",
    "hall_sensor_sysfs",    "alsa_card_dir",        "axp_test_path",           "battery_capacity_path",
    "battery_status_path",  "suspend_state_path",   "brightness_persist_path", "volume_persist_path",
    "ui_scale_setting_key", "outputs",
};

/// Lists the members a device's `sticks` must declare.
pub const sticks = [_][]const u8{ "read", "close" };

/// Lists the members a device's `shared_screen` must declare.
pub const shared_screen = [_][]const u8{ "current", "use", "close", "take" };

/// Lists the members every `FramePresenter` must declare.
pub const frame_presenter = [_][]const u8{
    "FrameRequest",       "Layer",          "Frame",            "Status",               "DisplayLayout",
    "init",               "deinit",         "isInitialized",    "displayReady",         "setIo",
    "osdLayerDimensions", "layerBytes",     "layerStrideBytes", "stagingStrideBytes",   "stagingPixels",
    "stageFullFrame",     "acquireStaging", "releaseStaging",   "beginFrame",           "cancelFrame",
    "submission",         "present",        "recoverFrame",     "composes_pages",       "stagingHolds",
    "markStaging",        "layerHolds",     "markLayer",        "presents_single_page",
};

/// Lists the members every `AudioSink` must declare.
pub const audio_sink = [_][]const u8{
    "Channels", "isLoaded", "prime", "beginSend", "sendAndLimit", "stopSend",
};

/// Lists the members every launcher `Presenter` must declare.
pub const launcher_presenter = [_][]const u8{
    "init",   "start",         "enabled",          "acquire",           "cancel",
    "submit", "submitLayered", "drainCompletions", "takeCounters",      "waitForIdle",
    "stop",   "resume",        "deinit",           "needsWakeRecovery", "clearForWake",
};

/// Lists the members every `DisplayMemory` must declare.
pub const display_memory = [_][]const u8{ "Buffer", "isOpen", "alloc", "free", "flush" };

/// Lists the fields the launcher reads or writes on a `PresenterLease`.
pub const presenter_lease_fields = [_][]const u8{
    "surface", "pixels", "foreground_surface", "foreground_pixels",
};

/// Lists the fields the launcher fills in a `PresenterSubmitInfo`.
pub const presenter_submit_info_fields = [_][]const u8{
    "frame_start_ns", "acquire_wait_ns", "render_done_ns", "screen_kind",
};

/// Lists the fields the launcher reads from a `PresenterCompletion`.
pub const presenter_completion_fields = [_][]const u8{
    "frame_start_ns",     "screen_kind", "acquire_wait_ns", "render_ns",
    "hardware_submit_ns", "fence_ns",    "pan_ns",          "frame_end_ns",
};

/// Lists the fields the launcher reads from `Presenter.Counters`.
pub const presenter_counters_fields = [_][]const u8{ "coalesced", "failed" };

/// Fails compilation with every missing field of `Struct` named in one message.
pub fn requireFields(comptime what: []const u8, comptime Struct: type, comptime fields: []const []const u8) void {
    comptime {
        @setEvalBranchQuota(10_000);
        var missing: []const u8 = "";
        for (fields) |name| {
            if (!@hasField(Struct, name)) missing = missing ++ " " ++ name;
        }
        if (missing.len != 0) @compileError("device " ++ what ++ " is missing fields:" ++ missing);
    }
}

/// Checks the whole output surface a device must supply to the launcher and runner.
pub fn requireAll(
    comptime Presenter: type,
    comptime PresenterLease: type,
    comptime PresenterSubmitInfo: type,
    comptime PresenterCompletion: type,
    comptime FramePresenter: type,
    comptime AudioSink: type,
    comptime DisplayMemory: type,
) void {
    require("FramePresenter", FramePresenter, &frame_presenter);
    require("AudioSink", AudioSink, &audio_sink);
    require("Presenter", Presenter, &launcher_presenter);
    require("DisplayMemory", DisplayMemory, &display_memory);
    requireFields("Presenter.Counters", Presenter.Counters, &presenter_counters_fields);
    requireFields("PresenterLease", PresenterLease, &presenter_lease_fields);
    requireFields("PresenterSubmitInfo", PresenterSubmitInfo, &presenter_submit_info_fields);
    requireFields("PresenterCompletion", PresenterCompletion, &presenter_completion_fields);
}

/// Returns the names `T` does not declare, each after a space; empty when it declares them all.
pub fn missingMembers(comptime T: type, comptime names: []const []const u8) []const u8 {
    comptime {
        @setEvalBranchQuota(10_000);
        var missing: []const u8 = "";
        for (names) |name| {
            if (!@hasDecl(T, name)) missing = missing ++ " " ++ name;
        }
        return missing;
    }
}

/// Fails compilation with every missing member of `T` named in one message.
pub fn require(comptime what: []const u8, comptime T: type, comptime members: []const []const u8) void {
    comptime {
        const missing = missingMembers(T, members);
        if (missing.len != 0) @compileError("device " ++ what ++ " is missing members:" ++ missing);
    }
}
