//! Selects the XU Mini M output backends: CPU framebuffer presenters that rotate into the
//! quarter-turned panel, heap art memory and ALSA audio.

const launcher_presenter = @import("../framebuffer/launcher_presenter.zig");
const screen = @import("screen.zig");
const sink = @import("../alsa/sink.zig");

/// Composes launcher frames on the CPU and rotates them into the panel.
pub const Presenter = launcher_presenter.Presenter(screen);
/// Supplies the presenter frame-submission descriptor.
pub const PresenterSubmitInfo = launcher_presenter.SubmitInfo;
/// Supplies the presenter per-frame slot lease.
pub const PresenterLease = launcher_presenter.Lease;
/// Supplies the presenter frame-completion report.
pub const PresenterCompletion = launcher_presenter.Completion;
/// Presents runner frames into rotated framebuffer pages.
pub const FramePresenter = @import("../framebuffer/frame_presenter.zig").FramePresenter(screen);
/// Streams runner audio to the codec. unverified: card 0, device 0 playback.
pub const AudioSink = sink.Sink("/dev/snd/pcmC0D0p", .{});
/// Supplies artwork memory from the heap; the CPU presenters read it directly.
pub const DisplayMemory = @import("../framebuffer/heap_memory.zig").DisplayMemory;
