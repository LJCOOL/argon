//! Public surface of the runner menu subsystem.

/// Runs event-driven runner control boundaries.
pub const control_iteration = @import("control_iteration.zig");

/// Publishes the latest control changes after a core call.
pub const ControlIteration = @import("control_ops.zig").ControlIteration;

/// Tracks hold timing and chord state across frames.
pub const MenuButton = @import("menu_button.zig").MenuButton;

/// Manages runner scale, overlay, and display-effect settings.
pub const settings_card = @import("settings_card.zig");

/// Coordinates the one-frame settings snapshot transition.
pub const settings_snapshot = @import("settings_snapshot.zig");
