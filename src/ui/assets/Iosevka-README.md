# Iosevka

Source: https://github.com/be5invis/Iosevka/releases/tag/v34.9.0

Bundled static Regular and Bold Italic faces from `PkgTTF-Iosevka-34.9.0.zip`,
subset to U+0020-007E and U+00A0-00FF, matching the atlas generator.
The subset avoids a 16-bit horizontal-metrics overflow in z2d with the full fonts.

To reproduce with FontTools 4.67.0, extract the upstream archive into a temporary
directory, then run from that directory with the repository's absolute path:

```sh
pyftsubset Iosevka-Regular.ttf --unicodes=U+0020-007E,U+00A0-00FF --layout-features= --name-IDs='*' --name-legacy --name-languages='*' --output-file=/path/to/argon2/src/ui/assets/Iosevka-Regular.ttf
pyftsubset Iosevka-BoldItalic.ttf --unicodes=U+0020-007E,U+00A0-00FF --layout-features= --name-IDs='*' --name-legacy --name-languages='*' --output-file=/path/to/argon2/src/ui/assets/Iosevka-BoldItalic.ttf
```
License: `Iosevka-LICENSE.md`.
Generate `atlas_iosevka_*.atlas` with `./dev zig build atlas`.
