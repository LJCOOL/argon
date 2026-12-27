//! Binds display and audio output types to the Flip backend.

const gfx_backend = @import("flip_gfx_backend");
const launcher_presenter = @import("flip_gfx_presenter");

/// Provides the launcher's asynchronous frame presenter.
pub const Presenter = launcher_presenter.Presenter;
/// Describes a frame submission handed to the presenter.
pub const PresenterSubmitInfo = launcher_presenter.SubmitInfo;
/// Holds a presenter slot reserved for one frame.
pub const PresenterLease = launcher_presenter.Lease;
/// Reports timing for a completed presenter frame.
pub const PresenterCompletion = launcher_presenter.Completion;

const flip_gfx = @import("flip_gfx");
const flip = flip_gfx.frame_presenter;
const flip_ao = @import("flip_ao");

/// Contract a device implements to compose and present runner frames.
pub const FramePresenter = struct {
    // Types.

    /// Describes one frame for the presenter without addresses or composition details.
    pub const FrameRequest = flip.FrameRequest;
    /// Names a retained composition layer: overlay, osd, or badge.
    pub const Layer = flip.Layer;
    /// Holds one prepared frame until it is presented or cancelled.
    pub const Frame = flip.Frame;
    /// Reports how a presentation attempt ended.
    pub const Status = flip.Status;
    /// Describes the framebuffer the presenter writes pages into.
    pub const DisplayLayout = flip.DisplayLayout;
    /// Reports whether presented frames land in framebuffer pages.
    pub const composes_pages = true;
    /// Reports that a framebuffer without spare pages is not presented to.
    pub const presents_single_page = false;

    // Lifecycle.

    /// Opens frame composition for a framebuffer layout and returns whether it can run.
    pub const init = flip.init;
    /// Releases composition resources.
    pub const deinit = flip.deinit;
    /// Reports whether composition resources are allocated.
    pub const isInitialized = flip.isInitialized;
    /// Reports whether the bound framebuffer can receive presented pages.
    pub const displayReady = flip.displayReady;
    /// Supplies the I/O instance used by the presenter.
    pub const setIo = flip.setIo;

    // Layers.

    /// Returns OSD layer dimensions for a screen width and UI scale.
    pub const osdLayerDimensions = flip.osdLayerDimensions;
    /// Returns the writable bytes of a layer, or null when unavailable.
    pub const layerBytes = flip.layerBytes;
    /// Returns a layer's ARGB8888 stride in bytes, or null when unavailable.
    pub const layerStrideBytes = flip.layerStrideBytes;

    // Staging.

    /// Returns the staging stride for an ARGB8888 width, or null when too wide.
    pub const stagingStrideBytes = flip.stagingStrideBytes;
    /// Returns the frame's writable staging pixels, or null when unallocated.
    pub const stagingPixels = flip.stagingPixels;
    /// Copies one complete display-native image into staging and returns success.
    pub const stageFullFrame = flip.stageFullFrame;
    /// Reports whether staging still holds the content marked with nonzero `key`.
    pub const stagingHolds = flip.stagingHolds;
    /// Records the key of the content just written to staging.
    pub const markStaging = flip.markStaging;
    /// Reports whether a layer still holds the content marked with nonzero `key`.
    pub const layerHolds = flip.layerHolds;
    /// Records the key of the content just written to a layer.
    pub const markLayer = flip.markLayer;
    /// Takes the staging allocation for a caller that reads it outside a frame.
    pub const acquireStaging = flip.acquireStaging;
    /// Releases staging; callable from the hardware completion callback.
    pub const releaseStaging = flip.releaseStaging;

    // Frames.

    /// Prepares a frame for a request, or returns null when it cannot be presented.
    pub const beginFrame = flip.beginFrame;
    /// Releases a prepared frame that will not be presented.
    pub const cancelFrame = flip.cancelFrame;
    /// Describes how a worker presents a prepared frame asynchronously and releases it.
    pub const submission = flip.submission;
    /// Presents a prepared frame synchronously, releases it, and reports the outcome.
    pub const present = flip.present;
    /// Rebuilds a failed frame's final pixels into a display page for software presentation.
    pub const recoverFrame = flip.recoverFrame;
};

/// Contract a device implements to stream runner audio.
pub const AudioSink = struct {
    /// Reports whether the audio output libraries are loaded.
    pub const isLoaded = flip_ao.isLoaded;
    /// Selects mono or interleaved stereo sample layout.
    pub const Channels = flip_ao.Channels;
    /// Loads and configures the output for a rate, layout, and latency in ms; returns success.
    pub const prime = flip_ao.prime;
    /// Starts the send session at a rate, channel layout, and latency target.
    pub const beginSend = flip_ao.beginSend;
    /// Sends interleaved samples with volume limiting and returns success.
    pub const sendAndLimit = flip_ao.sendAndLimit;
    /// Stops the send session.
    pub const stopSend = flip_ao.stopSend;
};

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
