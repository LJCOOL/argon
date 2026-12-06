//! Public surface of the runner video subsystem.

const video = @import("video.zig");

/// Returns the three checkpoint hashes captured during this video session.
pub const benchmarkFrameHashes = video.benchmarkFrameHashes;

/// Routes video entry points to the given state until `unbind`.
pub const bind = video.bind;

/// Cancels a pending settings preview request.
pub const cancelRawSnapshot = video.cancelRawSnapshot;

/// Discards a retained settings preview frame.
pub const clearRawSnapshot = video.clearRawSnapshot;

/// Releases a pending capture or retained Save States frame.
pub const clearSaveStateFrame = video.clearSaveStateFrame;

/// Submits the cached settings background with the current animated card.
pub const compositeAndSubmitSettingsFrame = video.compositeAndSubmitSettingsFrame;

/// Carries launcher settings used to compose a retained core frame.
pub const CorePreviewSettings = video.CorePreviewSettings;

/// Releases framebuffer, overlay, and mapping resources.
pub const deinit = video.deinit;

/// Dismisses the idle warning overlay.
pub const dismissIdleWarning = video.dismissIdleWarning;

/// Formats one 600-frame performance log line.
pub const formatFramePerformanceLog = video.formatFramePerformanceLog;

/// Returns core dimensions in pixels.
pub const getBaseDimensions = video.getBaseDimensions;

/// Opens framebuffer resources and loads overlays.
pub const init = video.init;

/// Shows the brightness overlay for a level change.
pub const notifyBrightnessChange = video.notifyBrightnessChange;

/// Shows the disc swap overlay.
pub const notifyDiscSwap = video.notifyDiscSwap;

/// Shows the N64 control layout overlay.
pub const notifyControlLayout = video.notifyControlLayout;

/// Shows a transient hint overlay.
pub const notifyHintOsd = video.notifyHintOsd;

/// Shows the idle warning overlay.
pub const notifyIdleWarning = video.notifyIdleWarning;

/// Shows the volume overlay for a level change.
pub const notifyVolumeChange = video.notifyVolumeChange;

/// Presents borrowed DS screens through hardware or composes the selected layout for software presentation.
pub const presentNativeDs = video.presentNativeDs;

/// Presents a runner-owned UI canvas through the normal framebuffer/page path.
pub const presentUiFrame = video.presentUiFrame;
/// Reports whether a UI frame must be presented even when nothing changed.
pub const uiPresentRequired = video.uiPresentRequired;
/// Settles a recorded hardware present failure; true when one was pending.
pub const settleUiDeferredFailure = video.settleUiDeferredFailure;
/// Presents a backdrop with a menu card blended over it, in hardware when possible.
pub const presentCardFrame = video.presentCardFrame;
/// Returns a fresh key naming content passed to `presentCardFrame`.
pub const newContentKey = video.newContentKey;
/// Tile rows for `CardPatch`.
pub const RowSpan = video.RowSpan;
/// Describes a menu card for `presentCardFrame`.
pub const CardTile = video.CardTile;
/// Converts a premultiplied card into the straight alpha the hardware layer blends.
pub const unpremultiplyCard = @import("video_settings.zig").unpremultiplyCard;
/// Describes an OSD tile and its logical position.
pub const OsdTile = @import("video_osd_plan.zig").OsdTile;

/// Describes a runner-video preview region in destination pixels.
pub const PreviewRect = video.PreviewRect;

/// Returns raw snapshot counters since the video session reset.
pub const rawCaptureStats = video.rawCaptureStats;

/// Counts successful raw snapshots since the video session reset.
pub const RawCaptureStats = video.RawCaptureStats;

/// Reports whether a retained settings preview frame is ready.
pub const rawSnapshotReady = video.rawSnapshotReady;

/// Stops blitting and releases mapped pages.
pub const releaseMmaBuffers = video.releaseMmaBuffers;

/// Replaces decoded overlay pixels from path.
pub const reloadOverlay = video.reloadOverlay;

/// Advances the brightness overlay animation.
pub const renderBrightnessOsdIfActive = video.renderBrightnessOsdIfActive;

/// Draws a native frame using the current viewport, overlay, and display-effect settings.
pub const renderCorePreview = video.renderCorePreview;
/// Reorders logical pixels into panel order in place.
pub const toPanelOrder = @import("video_settings.zig").toPanelOrder;

/// Composes a retained frame with temporary launcher settings and restores active game settings afterward.
pub const renderCorePreviewWithSettings = video.renderCorePreviewWithSettings;

/// Runs the timed CRT shutdown transition.
pub const renderCrtShutdown = video.renderCrtShutdown;
/// Runs the timed CRT wake transition.
pub const renderCrtWake = video.renderCrtWake;

/// Advances the disc overlay animation.
pub const renderDiscOsdIfActive = video.renderDiscOsdIfActive;

/// Advances overlay animation once per frame.
pub const renderOsdAnimState = video.renderOsdAnimState;

/// Advances the active overlay animation.
pub const renderOsdIfActive = video.renderOsdIfActive;

/// Requests a one-shot hash of the next valid software frame for a checkpoint.
pub const requestBenchmarkFrameHash = video.requestBenchmarkFrameHash;

/// Requests that the next valid software frame be retained for settings preview.
pub const requestRawSnapshot = video.requestRawSnapshot;

/// Starts or continues retaining the latest valid core frame for Save States.
pub const requestSaveStateFrame = video.requestSaveStateFrame;
/// Returns UI time: simulated while a recording captures a menu, monotonic otherwise.
pub const uiNowNs = @import("video_clock.zig").nowNs;
/// Steps the fixed-rate menu recording clock once per runner loop.
pub const stepMenuRecordClock = @import("video_clock.zig").stepMenuRecordClock;
/// Re-exports the recorded core frame rate setter.
pub const setCoreFps = @import("video_state.zig").setCoreFps;

/// Clears the current performance-log window without changing lifetime totals.
pub const resetRawCaptureWindow = video.resetRawCaptureWindow;

/// Resets scale, OSD, and frame state.
pub const resetState = video.resetState;

/// Samples and resets page-pan timing counters.
pub const samplePanStats = video.samplePanStats;

/// Materializes a native DS preview on demand, or returns the retained generic frame.
pub const saveStateFrameView = video.saveStateFrameView;

/// Selects the display effect used by subsequent video frames.
pub const setDisplayEffect = video.setDisplayEffect;

/// Selects the DS composition for subsequent frames and recomposes the retained settings preview.
pub const setDsLayout = video.setDsLayout;

/// Sets the colours used by overlay rendering.
pub const setOsdThemeColours = video.setOsdThemeColours;

/// Updates scaling geometry and lookup tables.
pub const setScaleParams = video.setScaleParams;

/// Selects launcher UI scale for OSD geometry without changing core video scaling.
pub const setUiScale = video.setUiScale;

/// Aggregates the runner-owned video state; the runner binds one instance.
pub const State = video.State;

/// Stops the framebuffer worker without releasing presenter resources.
pub const stopMmaWorker = video.stopMmaWorker;

/// Takes and clears the most recent checkpoint hash cost.
pub const takeBenchmarkHashCostNs = video.takeBenchmarkHashCostNs;

/// Toggles DS screens and refreshes any retained settings preview.
pub const toggleDsScreens = video.toggleDsScreens;

/// Stops routing video entry points to any state.
pub const unbind = video.unbind;

/// Receives each core frame from libretro and presents it on the runner thread.
pub const videoRefreshCallback = video.videoRefreshCallback;

/// Encodes the retained native frame to its existing `.screenshot.raw` path.
pub const writeSaveStateFrame = video.writeSaveStateFrame;
