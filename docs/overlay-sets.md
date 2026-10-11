# Overlay sets

Each system defines one overlay set per rendering resolution in its `system.toml`. Argon automatically selects the set matching the device's screen width and height. Devices with the same rendering resolution share that set.

```toml
[overlays.752x560]
fit = ["bezels/752x560/3x2.png"]
integer = ["bezels/752x560/3x2.png"]

[overlays.1024x768]
fit = ["bezels/1024x768/3x2.png"]
integer = ["bezels/1024x768/3x2.png"]
```

Use positive decimal dimensions separated by a lowercase `x`, without leading zeros. Use Argon's rendering dimensions from `device.config`: Flip uses `752x560`; the Brick simulator uses `1024x768`.

Store PNGs in `systems/<TAG>.system/bezels/<width>x<height>/`. Paths in the arrays are relative to the system directory. Parent-directory traversal and absolute paths are invalid. Each image must exactly match the device's rendering dimensions; Argon does not resize overlays.

The `fit` and `integer` arrays list the available overlays for each screen-size mode, in selection order. An omitted array has no overlays. Stretch mode continues to disable overlays.

If the system has no set for the device's resolution, Argon offers no overlays. It does not fall back to another resolution. Missing or invalid images retain the existing loader warnings and remain unavailable for rendering.

Release packaging includes all supplied resolution directories in common system assets. The existing artwork supplies the `752x560` sets; `1024x768` artwork must be supplied separately.

## Migrating existing configurations

Replace `[overlays]` with `[overlays.<width>x<height>]`, move the images into the matching resolution directory, and update the array paths. Unqualified `[overlays]` tables no longer supply choices. Existing persisted overlay indices retain their meaning within the selected mode's ordered list and use the existing bounds handling.
