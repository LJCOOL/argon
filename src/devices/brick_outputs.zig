//! Selects the TrimUI Brick output backends: ALSA audio and display-engine runner frames.

const host = @import("host_outputs.zig");

/// Supplies the launcher presenter; inert, so the launcher draws through its CPU fallback.
pub const Presenter = host.Presenter;
/// Supplies the presenter frame-submission descriptor.
pub const PresenterSubmitInfo = host.PresenterSubmitInfo;
/// Supplies the presenter per-frame slot lease.
pub const PresenterLease = host.PresenterLease;
/// Supplies the presenter frame-completion report.
pub const PresenterCompletion = host.PresenterCompletion;
/// Presents runner frames on display-engine layers.
pub const FramePresenter = @import("brick/brick_frame_presenter.zig");
/// Streams runner audio to the Brick codec.
pub const AudioSink = @import("brick/brick_audio.zig");
/// Supplies artwork display memory in ION dma-bufs the GPU presenter samples directly.
pub const DisplayMemory = @import("brick/display_memory.zig").DisplayMemory;
