//! Shares canonical module aliases and fixtures between video behavior groups.

/// Provides the canonical declaration to shared regression fixtures.
pub const subject = @import("../../video.zig");

/// Provides the canonical declaration to shared regression fixtures.
pub const OsdTile = subject.TestAccess.OsdTile;

/// Provides the canonical declaration to shared regression fixtures.
pub const OverlaySpan = subject.TestAccess.OverlaySpan;

/// Provides the canonical declaration to shared regression fixtures.
pub const RawCaptureStats = subject.RawCaptureStats;

/// Provides the canonical declaration to shared regression fixtures.
pub const SETTINGS_CARD_X_LOGICAL = subject.TestAccess.SETTINGS_CARD_X_LOGICAL;

/// Provides the canonical declaration to shared regression fixtures.
pub const SoftwareFrame = subject.TestAccess.SoftwareFrame;

/// Provides the canonical declaration to shared regression fixtures.
pub const activeOsdState = subject.TestAccess.activeOsdState;

/// Provides the canonical declaration to shared regression fixtures.
pub const tileRect = subject.TestAccess.tileRect;

/// Provides the canonical declaration to shared regression fixtures.
pub const visibleOsdTile = subject.TestAccess.visibleOsdTile;

/// Provides the canonical declaration to shared regression fixtures.
pub const core_frame = subject.TestAccess.core_frame;

/// Provides the canonical declaration to shared regression fixtures.
pub const device = subject.TestAccess.device;

/// Provides the canonical declaration to shared regression fixtures.
pub const framebuffer = subject.TestAccess.framebuffer;

/// Provides the canonical declaration to shared regression fixtures.
pub const libretro = subject.TestAccess.libretro;

/// Provides the canonical declaration to shared regression fixtures.
pub const osd = subject.TestAccess.osd;

/// Provides the canonical declaration to shared regression fixtures.
pub const osd_state = subject.TestAccess.osd_state;

/// Provides the canonical declaration to shared regression fixtures.
pub const rawCaptureStats = subject.rawCaptureStats;

/// Provides the canonical declaration to shared regression fixtures.
pub const resetState = subject.resetState;

/// Provides the canonical declaration to shared regression fixtures.
pub const scale_state = subject.TestAccess.scale_state;

/// Provides the canonical declaration to shared regression fixtures.
pub const std = @import("std");

/// Provides the canonical declaration to shared regression fixtures.
pub const videoRefreshCallback = subject.videoRefreshCallback;

/// Provides the canonical declaration to shared regression fixtures.
pub const video_state = subject.TestAccess.video_state;

/// Provides the canonical declaration to shared regression fixtures.
pub const z2d = subject.TestAccess.z2d;

/// Shares the original helper with its allocation ownership unchanged.
pub fn activeOsdTile() ?OsdTile {
    return switch (activeOsdState()) {
        .inactive, .unavailable => null,
        .offscreen, .visible => |tile| tile,
    };
}
