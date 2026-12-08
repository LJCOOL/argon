//! Selects the XU Mini M output backends: CPU framebuffer presenters that rotate into the
//! quarter-turned panel, heap art memory and ALSA audio.

const fb_presenter = @import("xu_mini_m/fb_presenter.zig");
const sink = @import("alsa/sink.zig");

/// Composes launcher frames on the CPU and rotates them into the panel.
pub const Presenter = fb_presenter.Presenter;
/// Supplies the presenter frame-submission descriptor.
pub const PresenterSubmitInfo = fb_presenter.SubmitInfo;
/// Supplies the presenter per-frame slot lease.
pub const PresenterLease = fb_presenter.Lease;
/// Supplies the presenter frame-completion report.
pub const PresenterCompletion = fb_presenter.Completion;
/// Presents runner frames into rotated framebuffer pages.
pub const FramePresenter = @import("xu_mini_m/fb_frame_presenter.zig");
/// Streams runner audio to the codec. unverified: card 0, device 0 playback.
pub const AudioSink = sink.Sink("/dev/snd/pcmC0D0p", .{});
/// Supplies artwork memory from the heap; the CPU presenters read it directly.
pub const DisplayMemory = @import("xu_mini_m/heap_display_memory.zig").DisplayMemory;
