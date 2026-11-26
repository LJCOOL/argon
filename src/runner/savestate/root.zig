//! Public surface of the runner savestate subsystem.

const savestate = @import("savestate.zig");
const save_state_overlay = @import("save_state_overlay.zig");

/// Carries the session values the menu needs.
pub const Config = save_state_overlay.Config;

/// Copies the current autosave and screenshot into Restore.
pub const copyToRestoreSlot = savestate.copyToRestoreSlot;

/// Loads bounded state data into core.
pub const load = savestate.load;

/// Loads available SRAM bytes into memory.
pub const loadSram = savestate.loadSram;

/// Owns the open menu and its canvas while visible.
pub const Overlay = save_state_overlay.Overlay;

/// Serializes state and optionally writes.
pub const saveAndDiscard = savestate.saveAndDiscard;

/// Writes bytes to a path atomically (temp file, fsync, rename).
pub const writeBytesAtomically = savestate.writeBytesAtomically;

/// Writes SRAM bytes to storage.
pub const writeSram = savestate.writeSram;
