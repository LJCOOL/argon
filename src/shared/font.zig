//! Provides embedded Exo 2 font data.

/// Contains the regular Exo 2 font.
pub const exo2_data = @embedFile("assets/Exo2-Regular.ttf");
/// Contains the bold italic Exo font.
pub const exo2_bold_italic_data = @embedFile("assets/Exo2-BoldItalic.ttf");
