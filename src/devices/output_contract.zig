//! Names the members each device output namespace must provide.

/// Lists the members every `FramePresenter` must declare.
pub const frame_presenter = [_][]const u8{
    "FrameRequest",  "Layer",              "Frame",          "Status",           "DisplayLayout",
    "init",          "deinit",             "isInitialized",  "displayReady",     "setIo",
    "setLogger",     "osdLayerDimensions", "layerBytes",     "layerStrideBytes", "stagingStrideBytes",
    "stagingPixels", "stageFullFrame",     "acquireStaging", "releaseStaging",   "beginFrame",
    "cancelFrame",   "submission",         "present",        "recoverFrame",
};

/// Lists the members every `AudioSink` must declare.
pub const audio_sink = [_][]const u8{
    "Channels", "isLoaded", "prime", "beginSend", "sendAndLimit", "stopSend", "setLogger",
};

/// Fails compilation with every missing member of `Backend` named in one message.
pub fn require(comptime what: []const u8, comptime Backend: type, comptime members: []const []const u8) void {
    comptime {
        @setEvalBranchQuota(10_000);
        var missing: []const u8 = "";
        for (members) |name| {
            if (!@hasDecl(Backend, name)) missing = missing ++ " " ++ name;
        }
        if (missing.len != 0) @compileError("device " ++ what ++ " is missing members:" ++ missing);
    }
}
