"""Draws the app icon: a spade made of the 13x13 hand-range grid, its cells
coloured with the solver's action colours (app/lib/src/solution/action_style.dart).

    python tools/make_icon.py

Writes the Android launcher icons (legacy and adaptive), the Windows .ico and a 1024 px master
(app/assets/icon/icon.png). Needs Pillow.
"""

from pathlib import Path

from PIL import Image, ImageDraw

ROOT = Path(__file__).resolve().parent.parent
APP = ROOT / "app"

S = 1024          # master size
SS = 4            # supersampling for smooth edges
N = 13            # grid cells per side

BG_TOP = (0x22, 0x30, 0x42)
BG_BOTTOM = (0x10, 0x17, 0x21)
COLORS = [         # from strong to weak hands, as the grid runs from AA down to 22/32o
    (0x8E, 0x2A, 0x4A),  # all-in
    (0xD9, 0x53, 0x4F),  # big bet
    (0xF0, 0xA8, 0x60),  # small bet
    (0x45, 0xA3, 0x6B),  # check / call
    (0x3D, 0x7C, 0xB8),  # fold
]


# The spade, one character per grid cell.
SPADE = [
    "......X......",
    ".....XXX.....",
    "....XXXXX....",
    "...XXXXXXX...",
    "..XXXXXXXXX..",
    ".XXXXXXXXXXX.",
    "XXXXXXXXXXXXX",
    "XXXXXXXXXXXXX",
    "XXXXXXXXXXXXX",
    ".XXXXXXXXXXX.",
    "..XXX.X.XXX..",
    ".....XXX.....",
    "....XXXXX....",
]
EMPTY = (0x27, 0x33, 0x45)  # cells outside the spade


def colours():
    """Colour per spade cell. Strength falls off from the top-left corner, as
    in a range chart; the cells are split evenly between the actions."""
    cells = [(r, c) for r in range(N) for c in range(N) if SPADE[r][c] == "X"]
    cells.sort(key=lambda rc: (rc[0] + rc[1], rc[0]))
    return {
        rc: COLORS[i * len(COLORS) // len(cells)] for i, rc in enumerate(cells)
    }


def gradient(size):
    """The background: a dark vertical gradient."""
    img = Image.new("RGBA", (size, size))
    d = ImageDraw.Draw(img)
    for y in range(size):
        t = y / (size - 1)
        c = tuple(round(a + (b - a) * t) for a, b in zip(BG_TOP, BG_BOTTOM))
        d.line([(0, y), (size, y)], fill=c + (255,))
    return img


def draw_grid(img, margin, monochrome=False):
    """Draws the grid onto `img`, `margin` pixels in from every edge. In
    `monochrome`, only the spade, in white: themed icons use just its alpha."""
    size = img.width
    d = ImageDraw.Draw(img)
    cell = (size - 2 * margin) / N
    gap = cell * 0.12
    fill = colours()
    for row in range(N):
        for col in range(N):
            if monochrome and (row, col) not in fill:
                continue
            x0 = margin + col * cell + gap / 2
            y0 = margin + row * cell + gap / 2
            d.rounded_rectangle(
                [x0, y0, x0 + cell - gap, y0 + cell - gap],
                radius=cell * 0.2,
                fill=(255, 255, 255, 255)
                if monochrome
                else fill.get((row, col), EMPTY) + (255,),
            )


def draw_master():
    """The full icon: the grid on the background, in a rounded square."""
    size = S * SS
    img = Image.new("RGBA", (size, size), (0, 0, 0, 0))
    mask = Image.new("L", (size, size), 0)
    ImageDraw.Draw(mask).rounded_rectangle(
        [0, 0, size - 1, size - 1], radius=int(size * 0.22), fill=255
    )
    img.paste(gradient(size), (0, 0), mask)
    draw_grid(img, size * 0.13)
    return img.resize((S, S), Image.LANCZOS)


def draw_adaptive_layers():
    """Android 8+ adaptive icon layers on the 108 dp canvas. The launcher
    masks them to its own shape and shows only the middle 72 dp; the spade
    stays inside the 66 dp safe circle, the faint grid corners may be cut."""
    size = S * SS
    foreground = Image.new("RGBA", (size, size), (0, 0, 0, 0))
    draw_grid(foreground, size * (108 - 60) / 2 / 108)  # a 60 dp grid
    monochrome = Image.new("RGBA", (size, size), (0, 0, 0, 0))
    draw_grid(monochrome, size * (108 - 60) / 2 / 108, monochrome=True)
    return [
        layer.resize((S, S), Image.LANCZOS)
        for layer in (foreground, gradient(size), monochrome)
    ]


ADAPTIVE_XML = """<?xml version="1.0" encoding="utf-8"?>
<!-- Written by tools/make_icon.py. -->
<adaptive-icon xmlns:android="http://schemas.android.com/apk/res/android">
    <background android:drawable="@mipmap/ic_launcher_background"/>
    <foreground android:drawable="@mipmap/ic_launcher_foreground"/>
    <monochrome android:drawable="@mipmap/ic_launcher_monochrome"/>
</adaptive-icon>
"""


def main():
    master = draw_master()
    out = APP / "assets" / "icon"
    out.mkdir(parents=True, exist_ok=True)
    master.save(out / "icon.png")

    # Android launcher icons.
    for folder, px in {
        "mipmap-mdpi": 48,
        "mipmap-hdpi": 72,
        "mipmap-xhdpi": 96,
        "mipmap-xxhdpi": 144,
        "mipmap-xxxhdpi": 192,
    }.items():
        master.resize((px, px), Image.LANCZOS).save(
            APP / "android" / "app" / "src" / "main" / "res" / folder / "ic_launcher.png"
        )

    # Android 8+: adaptive icon layers, 108 dp per side.
    foreground, background, monochrome = draw_adaptive_layers()
    for folder, px in {
        "mipmap-mdpi": 108,
        "mipmap-hdpi": 162,
        "mipmap-xhdpi": 216,
        "mipmap-xxhdpi": 324,
        "mipmap-xxxhdpi": 432,
    }.items():
        res = APP / "android" / "app" / "src" / "main" / "res" / folder
        foreground.resize((px, px), Image.LANCZOS).save(res / "ic_launcher_foreground.png")
        background.resize((px, px), Image.LANCZOS).save(res / "ic_launcher_background.png")
        monochrome.resize((px, px), Image.LANCZOS).save(res / "ic_launcher_monochrome.png")
    anydpi = APP / "android" / "app" / "src" / "main" / "res" / "mipmap-anydpi-v26"
    anydpi.mkdir(exist_ok=True)
    (anydpi / "ic_launcher.xml").write_text(ADAPTIVE_XML, encoding="utf-8")

    # Windows: one .ico with every size Explorer and the taskbar ask for.
    master.save(
        APP / "windows" / "runner" / "resources" / "app_icon.ico",
        sizes=[(16, 16), (24, 24), (32, 32), (48, 48), (64, 64), (128, 128), (256, 256)],
    )


if __name__ == "__main__":
    main()
