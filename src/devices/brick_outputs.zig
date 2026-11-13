//! Selects the TrimUI Brick output backends: ALSA audio, and inert display until the Brick presenter lands.

const host = @import("host_outputs.zig");

/// Supplies the launcher presenter; inert, so the launcher draws through its CPU fallback.
pub const Presenter = host.Presenter;
/// Supplies the presenter frame-submission descriptor.
pub const PresenterSubmitInfo = host.PresenterSubmitInfo;
/// Supplies the presenter per-frame slot lease.
pub const PresenterLease = host.PresenterLease;
/// Supplies the presenter frame-completion report.
pub const PresenterCompletion = host.PresenterCompletion;
/// Supplies the runner frame presenter; inert, so the runner draws through its software path.
pub const FramePresenter = host.FramePresenter;
/// Streams runner audio to the Brick codec.
pub const AudioSink = @import("brick/brick_audio.zig");
/// Supplies artwork display memory; never open on the Brick yet.
pub const DisplayMemory = host.DisplayMemory;
