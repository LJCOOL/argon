"""Draws Argon's system overlays at any screen size.

Rebuilt from the generators behind the 752x560 Flip set. Every size is in
Flip pixels and multiplied by U = height / 560.
Usage: python3 tools/make_overlays.py vendor/argon/systems <width> <height>
Needs Pillow.
"""
import math, os, sys
from PIL import Image, ImageDraw, ImageFilter

SS = 4
SHELL, BEZEL = (14, 14, 16), (40, 40, 42)
GBC_STRIPES = [(220, 60, 60), (240, 170, 40), (70, 170, 90), (60, 120, 210)]
GB_STRIPES = [(128, 128, 134)] * 4
LENS, LENS_INNER = (34, 34, 37), (22, 22, 24)
GROOVE = (26, 26, 29)
SNES_BUTTONS = [((0, -1), (60, 110, 200)), ((1, 0), (210, 50, 50)), ((0, 1), (235, 190, 40)), ((-1, 0), (60, 160, 80))]
MD_GROOVE = [(15, 15, 17), (25, 25, 28), (27, 27, 30), (17, 17, 19), (13, 13, 15)]


class Canvas:
    def __init__(self, w, h, hole):
        self.w, self.h, self.hole = w, h, hole
        self.u = h / 560
        self.img = Image.new("RGBA", (w * SS, h * SS), SHELL + (255,))

    def s(self, v):
        return int(round(v * SS))

    @property
    def d(self):
        return ImageDraw.Draw(self.img)

    def rrect(self, box, r, fill):
        self.d.rounded_rectangle([self.s(v) for v in box], self.s(r), fill=fill + (255,))

    def ellipse(self, cx, cy, r, fill):
        self.d.ellipse([self.s(cx - r), self.s(cy - r), self.s(cx + r), self.s(cy + r)], fill=fill + (255,))

    def frame(self, pad, radius, colour=BEZEL):
        x0, y0, x1, y1 = self.hole
        self.rrect((x0 - pad, y0 - pad, x1 + pad, y1 + pad), radius, colour)

    def finish(self):
        img = self.img.resize((self.w, self.h), Image.LANCZOS)
        x0, y0, x1, y1 = self.hole
        ImageDraw.Draw(img).rectangle([x0, y0, x1 - 1, y1 - 1], fill=(0, 0, 0, 0))
        return img


def power_led(c, cx, cy, r):
    glow = Image.new("RGBA", c.img.size, (0, 0, 0, 0))
    g = r * 2.2
    ImageDraw.Draw(glow).ellipse([c.s(cx - g), c.s(cy - g), c.s(cx + g), c.s(cy + g)], fill=(255, 40, 40, 140))
    c.img.alpha_composite(glow.filter(ImageFilter.GaussianBlur(c.s(r * 0.9))))
    edge, core = (200, 30, 30), (255, 170, 160)
    for i in range(48):
        t = i / 47
        c.ellipse(cx, cy, r * (1 - t), tuple(int(edge[j] + (core[j] - edge[j]) * t * t) for j in range(3)))


def h_stripes(c, colours, x0, y0, length):
    u = c.u
    for i, col in enumerate(colours):
        y = y0 + i * 5 * u
        c.rrect((x0, y, x0 + length, y + 2 * u), u, col)


def v_stripes(c, colours, cx, y0, length):
    u = c.u
    for i, col in enumerate(colours):
        x = cx + (i * 5 - 8) * u
        c.rrect((x, y0, x + 2 * u, y0 + length), u, col)


def rect_fit(w, h, ar):
    full = h * ar
    dw, dh = (math.floor(full), h) if full <= w else (w, math.floor(w / ar))
    x, y = (w - dw) // 2, (h - dh) // 2
    return (x, y, x + dw, y + dh)


def rect_int(w, h, sw, sh):
    m = max(min(w // sw, h // sh), 1)
    dw, dh = min(sw * m, w), min(sh * m, h)
    x, y = (w - dw) // 2, (h - dh) // 2
    return (x, y, x + dw, y + dh)


LED_R = 7.8  # the unified GB/GBC power light


def gb_integer(w, h, stripes):
    c = Canvas(w, h, rect_int(w, h, 160, 144)); u = c.u; x0, y0, x1, y1 = c.hole
    pad = min(18 * u, y0)
    c.frame(pad, 12 * u)
    left = x0 - pad
    power_led(c, left / 2, 192 * u, LED_R * u)
    below = h - (y1 + pad)
    if below >= 30 * u:
        h_stripes(c, stripes, left, y1 + pad + (below - 17 * u) / 2, 120 * u)
    else:
        v_stripes(c, stripes, left / 2, h - 24 * u - 120 * u, 120 * u)
    return c.finish()


def gb_fit(w, h, stripes):
    c = Canvas(w, h, rect_fit(w, h, 10 / 9)); u = c.u; x0, _, x1, _ = c.hole
    c.rrect((x0 - 8 * u, 0, x1 + 8 * u, h), 0, BEZEL)
    cx = (x0 - 8 * u) / 2
    power_led(c, cx, 195 * u, LED_R * u)
    v_stripes(c, stripes, cx, h - 24 * u - 120 * u, 120 * u)
    return c.finish()


def gba_integer(w, h):
    # Plain frame, matching the GBC frame.
    c = Canvas(w, h, rect_int(w, h, 240, 160)); u = c.u
    c.frame(min(10 * u, c.hole[0], c.hole[1]), 12 * u)
    return c.finish()


def gba_fit(w, h):
    c = Canvas(w, h, rect_fit(w, h, 3 / 2)); u = c.u
    c.frame(6 * u, 0)
    return c.finish()


def snes_buttons(c, cx, cy, r, spread):
    for (dx, dy), col in SNES_BUTTONS:
        c.ellipse(cx + dx * spread, cy + dy * spread, r, col)


def snes_integer(w, h):
    c = Canvas(w, h, rect_int(w, h, 256, 224)); u = c.u; x0, y0, x1, y1 = c.hole
    y = 8 * u
    while y + 2 * u <= y0 - 14 * u - 4 * u:
        c.rrect((0, y, w, y + 2 * u), 0, GROOVE)
        c.rrect((0, h - y - 2 * u, w, h - y), 0, GROOVE)
        y += 8 * u
    pad = min(14 * u, y0)
    c.frame(pad, 10 * u)
    right = x1 + pad
    snes_buttons(c, (right + w) / 2, 280 * u, 10 * u, 20 * u)
    return c.finish()


def snes_fit(w, h):
    c = Canvas(w, h, rect_fit(w, h, 8 / 7)); u = c.u; x0, _, x1, _ = c.hole
    y = 380 * u
    while y + 2 * u <= 540 * u:
        c.rrect((0, y, x0, y + 2 * u), 0, GROOVE)
        c.rrect((x1, y, w, y + 2 * u), 0, GROOVE)
        y += 8 * u
    c.rrect((x0 - 8 * u, 0, x1 + 8 * u, h), 0, BEZEL)
    snes_buttons(c, (x1 + 8 * u + w) / 2, 260 * u, 7 * u, 13 * u)
    return c.finish()


def md_integer(w, h):
    c = Canvas(w, h, rect_int(w, h, 320, 224)); u = c.u; x0, y0, x1, y1 = c.hole
    for top in (6, 14, 22, 30):
        if (top + 5) * u <= y0 - 14 * u:
            for i, col in enumerate(MD_GROOVE):
                c.rrect((0, (top + i) * u, w, (top + i + 1) * u), 0, col)
    pad = min(14 * u, y0)
    c.frame(pad, 10 * u)
    below = h - (y1 + pad)
    by = y1 + pad + below / 2
    for i, bx in enumerate((636, 662, 688)):
        r = 9 * u
        if below < 2 * r + 12 * u:
            break  # no room under the frame
        cx, cy = x1 - (696 - bx) * u, by + (2 - i * 4) * u
        c.ellipse(cx, cy, r, (52, 52, 56))
        c.ellipse(cx, cy - 0.6 * u, r * 7.5 / 9, (30, 30, 33))
    return c.finish()


SETS = {
    "GB": {"integer": lambda w, h: gb_integer(w, h, GB_STRIPES), "fit": lambda w, h: gb_fit(w, h, GB_STRIPES)},
    "GBC": {"integer": lambda w, h: gb_integer(w, h, GBC_STRIPES), "fit": lambda w, h: gb_fit(w, h, GBC_STRIPES)},
    "GBA": {"integer": gba_integer, "fit": gba_fit},
    "SNES": {"integer": snes_integer, "fit": snes_fit},
    "MD": {"integer": md_integer},
}

if __name__ == "__main__":
    root, w, h = sys.argv[1], int(sys.argv[2]), int(sys.argv[3])
    for tag, modes in SETS.items():
        for mode, fn in modes.items():
            out = os.path.join(root, f"{tag}.system", "overlays", f"{w}x{h}.{mode}.png")
            fn(w, h).save(out, optimize=True)
            print(out)
