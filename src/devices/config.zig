//! Defines compile-time display, input, device settings.

/// Declares which optional hardware a device has; generic code skips absent hardware.
pub const Capabilities = struct {
    /// Device can detect headphones; without it, one volume serves the speaker and headphones.
    headphone_jack: bool,
    /// Device has a speaker amplifier that must be enabled at boot.
    speaker_amp: bool,
    /// Device has a lid sensor that triggers power-off when closed.
    lid_sensor: bool,
    /// Device supports the experimental CPU PLL overclock path on this build.
    overclock: bool,
    /// Device has RGB lights driven by the theme accent.
    rgb_lights: bool,
    /// Device can suspend to RAM on a short power press.
    suspend_to_ram: bool,
};

/// Describes how the panel scans relative to the upright logical screen.
pub const PanelOrientation = enum {
    /// Panel scan order matches the logical screen.
    upright,
    /// Panel scan order is rotated 180 degrees from the logical screen.
    rotated_180,
    /// Panel is a quarter turn from the logical screen; physical size is `h` by `w`.
    rotated_90,
    /// Panel is a quarter turn the other way; physical size is `h` by `w`.
    rotated_270,
};

/// Names the key codes one analog stick's directions emit on the merged input device.
pub const StickDirections = struct { up: u16, down: u16, left: u16, right: u16 };

/// Names both sticks' direction codes.
pub const StickKeys = struct { left: StickDirections, right: StickDirections };

/// Holds both sticks' positions, scaled to +-32767 with right and down positive.
pub const StickPositions = struct { left_x: i16 = 0, left_y: i16 = 0, right_x: i16 = 0, right_y: i16 = 0 };

/// Groups hardware values for one target.
pub const DeviceConfig = struct {
    /// Sets framebuffer width in pixels.
    screen_width: u32,
    /// Sets framebuffer height in pixels.
    screen_height: u32,
    /// Preferred integer scale for native UI rendering.
    default_ui_scale: u8,
    /// Sets bytes per framebuffer pixel.
    bytes_per_pixel: u32,
    /// Selects the framebuffer node.
    fb_device: [:0]const u8,
    /// Selects the input event node.
    input_device: [:0]const u8,
    /// Describes the panel scan order relative to the logical screen.
    panel_orientation: PanelOrientation,
    /// Names the device for diagnostics.
    device_display_name: [:0]const u8,
    /// Declares the optional hardware present on this device.
    capabilities: Capabilities,

    /// Supplies Linux keycode for left shoulder.
    KEY_L: u16,
    /// Supplies Linux keycode for left trigger.
    KEY_L2: u16,
    /// Supplies Linux keycode for right trigger.
    KEY_R2: u16,
    /// Supplies Linux keycode for right shoulder.
    KEY_R: u16,
    /// Supplies Linux keycode for volume increase.
    KEY_VOL_UP: u16,
    /// Supplies Linux keycode for volume decrease.
    KEY_VOL_DOWN: u16,
    /// Supplies Linux keycode for brightness increase, or null when the device has no such button.
    KEY_BRIGHTNESS_UP: ?u16,
    /// Supplies Linux keycode for brightness decrease, or null when the device has no such button.
    KEY_BRIGHTNESS_DOWN: ?u16,
    /// Supplies Linux keycode for menu.
    KEY_MENU: u16,
    /// Supplies Linux keycode for up.
    KEY_UP: u16,
    /// Supplies Linux keycode for right.
    KEY_RIGHT: u16,
    /// Supplies Linux keycode for down.
    KEY_DOWN: u16,
    /// Supplies Linux keycode for left.
    KEY_LEFT: u16,
    /// Supplies Linux keycode for X.
    KEY_X: u16,
    /// Supplies Linux keycode for A.
    KEY_A: u16,
    /// Supplies Linux keycode for B.
    KEY_B: u16,
    /// Supplies Linux keycode for Y.
    KEY_Y: u16,
    /// Supplies Linux keycode for select.
    KEY_SELECT: u16,
    /// Supplies Linux keycode for start.
    KEY_START: u16,
    /// Supplies Linux keycode for power.
    KEY_POWER: u16,
    /// Names the codes analog stick directions arrive as; null without sticks.
    stick_keys: ?StickKeys = null,
};
