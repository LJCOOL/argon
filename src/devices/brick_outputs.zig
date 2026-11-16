//! Selects the TrimUI Brick output backends: the GPU launcher presenter, ION art memory, ALSA
//! audio and display-engine runner frames.

const gles_presenter = @import("brick/brick_gles_presenter.zig");

/// Composes launcher frames on the GPU; falls back to the CPU when it cannot.
pub const Presenter = gles_presenter.Presenter;
/// Supplies the presenter frame-submission descriptor.
pub const PresenterSubmitInfo = gles_presenter.SubmitInfo;
/// Supplies the presenter per-frame slot lease.
pub const PresenterLease = gles_presenter.Lease;
/// Supplies the presenter frame-completion report.
pub const PresenterCompletion = gles_presenter.Completion;
/// Presents runner frames on display-engine layers.
pub const FramePresenter = @import("brick/brick_frame_presenter.zig");
/// Streams runner audio to the Brick codec.
pub const AudioSink = @import("brick/brick_audio.zig");
/// Supplies artwork display memory in ION dma-bufs the GPU presenter samples directly.
pub const DisplayMemory = @import("brick/display_memory.zig").DisplayMemory;
