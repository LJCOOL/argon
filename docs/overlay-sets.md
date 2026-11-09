# Overlays

A system has at most one overlay per rendering resolution and screen-size mode. Argon finds it by filename; `system.toml` does not list overlays.

## Filenames

```
<width>x<height>.fit.png
<width>x<height>.integer.png
<width>x<height>.overscale.png
```

Width and height are Argon's rendering dimensions from `device.config` (Flip: `752x560`). Each image must match them exactly; Argon does not resize overlays.

## Locations

1. `/mnt/SDCARD/Overlays/<TAG>/<file>` — SD card override. The `<TAG>` folder matches the system tag case-insensitively.
2. `<system dir>/overlays/<file>` — the overlay shipped in the system package, or in a `/mnt/SDCARD/Systems/<TAG>.system` override.

Argon checks each mode separately, so an override for `752x560.fit.png` replaces only the fit overlay. Lookup happens once when systems are scanned at launcher start.

## Modes

- Fit uses `.fit.png`.
- Integer uses `.integer.png`.
- Overscale uses `.overscale.png`.
- Stretch never shows an overlay.

There is no fallback between modes or resolutions. A mode without its file has no overlay.

## Setting

The in-game Overlay row is On or Off. It reads None when the current mode has no overlay and Unavailable in Stretch. The choice persists in `settings.toml` as `overlay = "on"` or `"off"` and survives switching to a mode without an overlay.

Older `overlay_index` values read as On when greater than zero and Off otherwise. `[overlays]` and `[overlays.<W>x<H>]` tables in `system.toml` are ignored.
