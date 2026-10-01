//! Shares canonical module aliases and fixtures between osd behavior groups.

/// Provides the canonical declaration to shared regression fixtures.
pub const subject = @import("../../osd.zig");

/// Provides the canonical declaration to shared regression fixtures.
pub const Layout = subject.Layout;

/// Provides the canonical declaration to shared regression fixtures.
pub const renderCardTile = subject.renderCardTile;

/// Provides the canonical declaration to shared regression fixtures.
pub const renderLayoutTile = subject.renderLayoutTile;

/// Provides the canonical declaration to shared regression fixtures.
pub const setSettingsButtonLayout = subject.setSettingsButtonLayout;

/// Provides the canonical declaration to shared regression fixtures.
pub const std = @import("std");

/// Provides the canonical declaration to shared regression fixtures.
pub const ui = subject.TestAccess.ui;

/// Provides the canonical declaration to shared regression fixtures.
pub const z2d = subject.TestAccess.z2d;
