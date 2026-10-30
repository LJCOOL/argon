//! Public surface of the runner ROM subsystem.

const rom_loader = @import("rom_loader.zig");
const bios_check = @import("bios_check.zig");
const disc_swap = @import("disc_swap.zig");

/// Logs a warning when the BIOS directory is missing or holds no known PS1 BIOS file.
pub const checkBios = bios_check.check;

/// Reads ROM content ahead of runner startup and hands it to the runner.
pub const launch_prefetch = @import("launch_prefetch.zig");

/// Owns ROM buffers that the game info points into.
pub const LoadedRom = rom_loader.Loaded;

/// Resolves ROM content for the core, calling retro_deinit on every failure.
pub const loadRom = rom_loader.load;

/// Shows the change-disc hint only for multi-disc content.
pub const refreshDiscHint = disc_swap.refreshDiscHint;

/// Starts an eject on a pending request, then advances to the next disc one frame later.
pub const stepDiscSwap = disc_swap.step;
