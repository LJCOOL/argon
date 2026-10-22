//! Names the members each device output namespace must provide.

/// Lists the members every `FramePresenter` must declare.
pub const frame_presenter = [_][]const u8{
    "Layer",                  "PlanSource",                 "PrimaryOperation",        "FrameLease",
    "loadLibs",               "initMma",                    "isInitialized",           "deinitMma",
    "closeDev",               "setIo",                      "setLogger",               "osdLayerDimensions",
    "layerBytes",             "layerStrideBytes",           "layerSource",             "overlayLayerUsedBytes",
    "stagingAllocationBytes", "stagingArgb8888StrideBytes", "stagingPtr",              "stagingSource",
    "stageFullArgb8888Frame", "acquireStaging",             "releaseStaging",          "clearSource",
    "prepareScanlineMask",    "scanlineMaskAvailable",      "scanlineMaskStrideBytes", "scanlineMaskSource",
    "prepareLcdMask",         "lcdMaskAvailable",           "lcdMaskStrideBytes",      "lcdMaskSource",
    "acquireFrameLease",      "releaseFrameLease",          "submitFramePlan",         "isValidPlanSource",
    "isValidArgb8888Blit",    "pagePhysicalAddress",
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
