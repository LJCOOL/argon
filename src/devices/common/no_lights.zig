//! Stands in for the light controls on devices without RGB lights.
//! Build scripts add this file as the named module `no_lights`, because each backend is its own module.

/// Disables scaling.
pub const scale_max: u32 = 0;
/// Leaves accents unchanged.
pub const gamma: f32 = 1.0;
/// Does nothing.
pub fn write(_: u24, _: u32) error{IO}!void {}
