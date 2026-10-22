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

const mi_gfx = @import("mi_gfx");
const mi_ao = @import("mi_ao");

/// Contract a device implements to compose and present runner frames.
pub const FramePresenter = struct {
    // Types.

    /// Names a retained composition layer: overlay, osd, or badge.
    pub const Layer = mi_gfx.Layer;
    /// Describes one plan source: kind, device address, geometry, and used bytes.
    pub const PlanSource = mi_gfx.PlanSource;
    /// Describes a primary copy with destination geometry and rotation.
    pub const PrimaryOperation = mi_gfx.PrimaryOperation;
    /// Holds one frame's plan slot until released.
    pub const FrameLease = mi_gfx.FrameLease;

    // Lifecycle.

    /// Loads vendor libraries and returns whether the presenter can run.
    pub const loadLibs = mi_gfx.loadLibs;
    /// Allocates presenter memory and returns success.
    pub const initMma = mi_gfx.initMma;
    /// Reports whether presenter memory is allocated.
    pub const isInitialized = mi_gfx.isInitialized;
    /// Releases presenter memory.
    pub const deinitMma = mi_gfx.deinitMma;
    /// Closes the display device handle.
    pub const closeDev = mi_gfx.closeDev;
    /// Supplies the I/O instance used by the presenter.
    pub const setIo = mi_gfx.setIo;
    /// Installs the diagnostic log sink, or clears it with null.
    pub const setLogger = mi_gfx.setLogger;

    // Layers and geometry.

    /// Returns OSD layer dimensions for a screen width and UI scale.
    pub const osdLayerDimensions = mi_gfx.osdLayerDimensions;
    /// Returns the writable bytes of a layer, or null when unavailable.
    pub const layerBytes = mi_gfx.layerBytes;
    /// Returns a layer's ARGB8888 stride in bytes, or null when unavailable.
    pub const layerStrideBytes = mi_gfx.layerStrideBytes;
    /// Describes a layer as a plan source, or null when invalid.
    pub const layerSource = mi_gfx.layerSource;
    /// Returns the full-page ARGB8888 overlay capacity in bytes.
    pub const overlayLayerUsedBytes = mi_gfx.overlayLayerUsedBytes;

    // Staging.

    /// Returns the staging allocation size in bytes.
    pub const stagingAllocationBytes = mi_gfx.stagingAllocationBytes;
    /// Returns the ARGB8888 staging stride for a width, or null when too wide.
    pub const stagingArgb8888StrideBytes = mi_gfx.stagingArgb8888StrideBytes;
    /// Returns the writable staging pointer, or null when unallocated.
    pub const stagingPtr = mi_gfx.stagingPtr;
    /// Describes staging as a plan source, or null when invalid.
    pub const stagingSource = mi_gfx.stagingSource;
    /// Copies a full ARGB8888 frame into staging and returns success.
    pub const stageFullArgb8888Frame = mi_gfx.stageFullArgb8888Frame;
    /// Takes the staging allocation for a frame.
    pub const acquireStaging = mi_gfx.acquireStaging;
    /// Releases staging; callable from the hardware completion callback.
    pub const releaseStaging = mi_gfx.releaseStaging;

    // Masks.

    /// Returns a plan source for the cleared background, or null when unavailable.
    pub const clearSource = mi_gfx.clearSource;
    /// Loads scanline coverage and returns success.
    pub const prepareScanlineMask = mi_gfx.prepareScanlineMask;
    /// Reports whether a scanline mask is loaded.
    pub const scanlineMaskAvailable = mi_gfx.scanlineMaskAvailable;
    /// Returns the scanline mask stride, or null when unavailable.
    pub const scanlineMaskStrideBytes = mi_gfx.scanlineMaskStrideBytes;
    /// Describes the scanline mask as a plan source, or null when unavailable.
    pub const scanlineMaskSource = mi_gfx.scanlineMaskSource;
    /// Builds the LCD mask for destination geometry and sampling tables; returns success.
    pub const prepareLcdMask = mi_gfx.prepareLcdMask;
    /// Reports whether an LCD mask is loaded.
    pub const lcdMaskAvailable = mi_gfx.lcdMaskAvailable;
    /// Returns the LCD mask stride, or null when unavailable.
    pub const lcdMaskStrideBytes = mi_gfx.lcdMaskStrideBytes;
    /// Describes the LCD mask as a plan source, or null when unavailable.
    pub const lcdMaskSource = mi_gfx.lcdMaskSource;

    // Frame submission.

    /// Acquires a frame lease, or returns null when none is free.
    pub const acquireFrameLease = mi_gfx.acquireFrameLease;
    /// Releases a frame lease; callable from the hardware completion callback.
    pub const releaseFrameLease = mi_gfx.releaseFrameLease;
    /// Submits a leased frame plan to a display page address and returns a status code.
    pub const submitFramePlan = mi_gfx.submitFramePlan;
    /// Validates a plan source against device limits.
    pub const isValidPlanSource = mi_gfx.isValidPlanSource;
    /// Validates ARGB8888 blit bounds.
    pub const isValidArgb8888Blit = mi_gfx.isValidArgb8888Blit;
    /// Computes a display page's physical address from base, page, and geometry.
    pub const pagePhysicalAddress = mi_gfx.pagePhysicalAddress;
};

/// Contract a device implements to stream runner audio.
pub const AudioSink = struct {
    /// Reports whether the audio output libraries are loaded.
    pub const isLoaded = mi_ao.isLoaded;
    /// Selects mono or interleaved stereo sample layout.
    pub const Channels = mi_ao.Channels;
    /// Loads and configures the output for a rate, layout, and latency in ms; returns success.
    pub const prime = mi_ao.prime;
    /// Starts the send session at a rate, channel layout, and latency target.
    pub const beginSend = mi_ao.beginSend;
    /// Sends interleaved samples with volume limiting and returns success.
    pub const sendAndLimit = mi_ao.sendAndLimit;
    /// Stops the send session.
    pub const stopSend = mi_ao.stopSend;

    /// Installs the diagnostic log sink, or clears it with null.
    pub fn setLogger(log_fn: ?*const fn (msg: []const u8) void) void {
        mi_ao.logFn = log_fn;
    }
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
