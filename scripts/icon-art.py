#!/usr/bin/env python3
"""Draws Peek's app icon: Resources/Peek.icon/Assets/PeekIcon.svg.

The new tab page's dotted globe, up close: the sphere is larger than the tile and set toward the bottom
right, so its edge curves across the top left and the rest runs off the corner. It uses the app's dither
(Dither.sphere in Sources/Peek/Core/Look.swift: 4x4 Bayer threshold, lit side dense, lat/long lines,
fading toward the bottom) and GlobeView's chrome bands. Two changes for legibility: grid lines and the rim
are drawn at full brightness and never drop out, and the dithered shading between them is a little dimmer.
Dots are large (48px cells) so they stay crisp when macOS scales the artwork to Dock sizes.

Usage: scripts/icon-art.py
"""
import math
from pathlib import Path

OUT = Path(__file__).resolve().parent.parent / 'Resources/Peek.icon/Assets/PeekIcon.svg'
CANVAS = 1024
CELL = 48                 # px per dot: big enough to stay crisp after macOS scales the icon for the Dock
CELLS = 23                # dots across the sphere: 1104px, a bit bigger than the tile
ORIGIN = (192, 240)       # the sphere's top-left: tucked into the bottom-right corner
DOT = CELL * 0.41         # dot radius, the app's 18% gap
PHASE = -0.7              # how far it has turned
SHADE_ALPHA = 0.7         # shading dots, relative to line dots
BAYER = [(v + 0.5) / 16 for v in (0, 8, 2, 10, 12, 4, 14, 6, 3, 11, 1, 9, 15, 7, 13, 5)]
CHROME = (('0', '#FFFFFF'), ('0.3', '#9A9DA3'), ('0.5', '#F4F5F7'), ('0.72', '#55585E'), ('1', '#D6D8DC'))


def sample(nx, ny, phase, step=math.pi / 7, w=0.11):
    """Dither.sphere, split in two: (on a line or the rim, shading 0...1, fade 0...1). None outside."""
    r2 = nx * nx + ny * ny
    fade = 1 - ((ny + 1) / 2) * 0.55
    # The outline: every dot the circle passes through, one dot wide and unbroken, lit like the sphere so it
    # brightens toward the light and dims away from it. Just inside, a narrow clear band, so meridians can
    # come close to the edge without merging into a bulge.
    from_edge = (1 - math.sqrt(r2)) * CELLS / 2  # in dots; negative outside
    if from_edge <= -0.5:
        return None
    if from_edge < 0.5:
        r = math.sqrt(r2) or 1
        lit = max(0, -0.45 * nx / r - 0.55 * ny / r)  # the light's direction, on the outline
        return 'rim', 0.45 + 0.55 * min(1, lit * 1.6), fade
    if from_edge < 1.0:
        return False, 0, fade
    z = math.sqrt(1 - r2)
    ca, sa = math.cos(phase), math.sin(phase)
    xr, zr = nx * ca - z * sa, nx * sa + z * ca
    lat, lon = math.asin(ny), math.atan2(xr, zr)

    def off(v):
        return abs(math.fmod(math.fmod(v / step, 1) + 1.5, 1) - 0.5)

    light = max(0, -0.45 * nx - 0.55 * ny + 0.7 * z)
    on_line = off(lat) < w or off(lon) < w * 1.2 / max(0.25, math.cos(lat))
    return on_line, light * 0.55 * fade, fade


def main():
    ox, oy = ORIGIN
    dots = []
    for j in range(CELLS):
        for i in range(CELLS):
            nx = ((i + 0.5) / CELLS) * 2 - 1
            ny = ((j + 0.5) / CELLS) * 2 - 1
            s = sample(nx * 1.04, ny * 1.04, PHASE)
            if s is None:
                continue
            on_line, shade, fade = s
            cx, cy = ox + i * CELL + CELL / 2, oy + j * CELL + CELL / 2
            if cx - DOT > CANVAS or cy - DOT > CANVAS:
                continue
            t = BAYER[(j % 4) * 4 + (i % 4)]
            if on_line == 'rim':
                dots.append(f'<circle cx="{cx:.0f}" cy="{cy:.0f}" r="{DOT:.1f}" fill-opacity="{shade:.2f}"/>')
            elif on_line and 0.95 * fade > t * 0.6:
                dots.append(f'<circle cx="{cx:.0f}" cy="{cy:.0f}" r="{DOT:.1f}"/>')
            elif shade > t:
                dots.append(f'<circle cx="{cx:.0f}" cy="{cy:.0f}" r="{DOT:.1f}" fill-opacity="{SHADE_ALPHA}"/>')
    stops = ''.join(f'<stop offset="{o}" stop-color="{c}"/>' for o, c in CHROME)
    OUT.write_text(f'<svg xmlns="http://www.w3.org/2000/svg" width="{CANVAS}" height="{CANVAS}" viewBox="0 0 {CANVAS} {CANVAS}">'
                   f'<defs><linearGradient id="chrome" gradientUnits="userSpaceOnUse" x1="0" y1="{CANVAS}" '
                   f'x2="{CANVAS}" y2="0">{stops}</linearGradient></defs>'
                   f'<g fill="url(#chrome)">{"".join(dots)}</g></svg>\n')
    print(f'{OUT}: {len(dots)} dots')


if __name__ == '__main__':
    main()
