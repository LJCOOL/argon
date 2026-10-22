//! Binds display and audio output types to the MI implementations.

const gfx_backend = @import("mi_gfx_backend");
const launcher_presenter = @import("mi_gfx_presenter");

/// Provides the launcher's asynchronous frame presenter.
pub const Presenter = launcher_presenter.Presenter;
/// Describes a frame submission handed to the presenter.
pub const PresenterSubmitInfo = launcher_presenter.SubmitInfo;
/// Holds a presenter slot reserved for one frame.
pub const PresenterLease = launcher_presenter.Lease;
/// Reports timing for a completed presenter frame.
pub const PresenterCompletion = launcher_presenter.Completion;

/// Composes runner frames from layered display sources.
pub const FramePresenter = @import("mi_gfx");

/// Streams runner audio to the device output.
pub const AudioSink = @import("mi_ao");

/// Exposes device display memory used for artwork buffers.
pub const DisplayMemory = struct {
    /// Identifies one display-memory allocation.
    pub const Buffer = gfx_backend.MmaBuffer;
    /// Reports whether the display backend is open.
    pub const isOpen = gfx_backend.isOpen;
    /// Allocates a display-memory buffer or returns null.
    pub const alloc = gfx_backend.allocMma;
    /// Releases a display-memory buffer.
    pub const free = gfx_backend.freeMma;
    /// Flushes CPU writes to a display-memory buffer.
    pub const flush = gfx_backend.flushMma;
};
