//! Re-exports the supported TOML parsing surface.

const _toml = @import("toml.zig");
/// Re-exports general system parsing.
pub const parse = _toml.parse;
/// Re-exports single-theme parsing with defaults.
pub const parseTheme = _toml.parseTheme;
/// Re-exports theme-array parsing and allocation.
pub const parseThemesArray = _toml.parseThemesArray;
/// Re-exports launcher settings parsing.
pub const parseSettings = _toml.parseSettings;
/// Re-exports generic top-level string parsing.
pub const parseStringSetting = _toml.parseStringSetting;
/// Re-exports top-level boolean parsing.
pub const parseBoolSetting = _toml.parseBoolSetting;
/// Re-exports section boolean parsing.
pub const parseSectionBool = _toml.parseSectionBool;
/// Re-exports section string parsing.
pub const parseSectionString = _toml.parseSectionString;
/// Re-exports the parsed theme type.
pub const Theme = _toml.Theme;
/// Re-exports theme allocation cleanup.
pub const freeThemes = _toml.freeThemes;
/// Re-exports parsed-system allocation cleanup.
pub const freeParseResult = _toml.freeParseResult;
/// Re-exports core-option data.
pub const CoreOption = _toml.CoreOption;
/// Re-exports single-theme parse output.
pub const ThemeResult = _toml.ThemeResult;
/// Re-exports system parse output.
pub const ParseResult = _toml.ParseResult;
