//! Public surface of the runner core subsystem.

const core_library = @import("core_library.zig");
const core_options = @import("core_options.zig");
const core_startup = @import("core_startup.zig");

/// Allocates a libretro option array, degrading to empty or null values on allocation failure.
pub const buildCoreOptions = core_options.build;

/// Routes port zero to a joypad and disables the other ports.
pub const configurePorts = core_startup.configurePorts;

/// Logs the core frame rate and audio sample rate.
pub const logAvInfo = core_startup.logAvInfo;

/// Logs the label with milliseconds elapsed since the session started.
pub const logSince = core_startup.logSince;

/// Opens the core library, or logs the dlerror text and returns null.
pub const openCoreLibrary = core_library.open;
/// Logs system and process memory figures under a label.
pub const logCoreMemory = core_library.logMemory;
/// Returns free heap pages from every malloc arena to the kernel.
pub const trimHeap = core_library.trimHeap;

/// Frees an array from build; clear any libretro reference to it first.
pub const releaseCoreOptions = core_options.release;

/// Starts audio for the sample rate and logs the prime-join and total startup time.
pub const startAudio = core_startup.startAudio;
