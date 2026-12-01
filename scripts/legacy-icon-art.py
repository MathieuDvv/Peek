#!/usr/bin/env python3
"""Draws Peek Legacy's app icon, the grid sphere: Resources/PeekLegacy.icon/Assets/PeekIcon.svg.

The in-app mark (PeekMark.svg) has 16 hairline meridians, which is right at 150 pt but turns to mush at
Dock and Finder sizes: 9/1024 lines are about one pixel wide there, the meridians blur together at the
pole, and the faded bottom breaks up. The icon uses the same projection (tilted 30 degrees toward the
viewer, near side only) with a larger sphere, fewer and heavier lines, and a gentler fade.

Usage: scripts/legacy-icon-art.py
"""
import math
from pathlib import Path

CANVAS = 1024
CX = CY = CANVAS / 2
R = 372             # sphere fills ~73% of the tile, like the system's own glyphs
TILT = math.radians(30)
MERIDIANS = 10      # every 36 degrees: about five visible, distinct even at the pole
PARALLELS = (35, 0, -35)
STROKE = 30         # ~3.75 px in a 128 px Dock tile, ~1 px at 32 px
OUT = Path(__file__).resolve().parent.parent / 'Resources/PeekLegacy.icon/Assets/PeekIcon.svg'


def project(lat, lon):
    x = math.cos(lat) * math.sin(lon)
    y = math.sin(lat)
    z = math.cos(lat) * math.cos(lon)
    y2 = y * math.cos(TILT) - z * math.sin(TILT)
    z2 = y * math.sin(TILT) + z * math.cos(TILT)
    return CX + R * x, CY - R * y2, z2


def visible(samples, shortest=0):
    """Path data for the near side of a sampled curve, ending exactly on the outline. Pieces shorter than
    `shortest` are left out: at icon weight they read as dots, not lines."""
    def cross(a, b):
        t = a[2] / (a[2] - b[2])
        return a[0] + (b[0] - a[0]) * t, a[1] + (b[1] - a[1]) * t

    pieces, piece = [], None
    for i, p in enumerate(samples):
        if p[2] >= 0:
            if piece is None:
                piece = [cross(samples[i - 1], p)] if i > 0 and samples[i - 1][2] < 0 else []
            piece.append(p[:2])
        elif piece is not None:
            piece.append(cross(samples[i - 1], p))
            pieces.append(piece)
            piece = None
    if piece is not None:
        pieces.append(piece)

    def length(points):
        return sum(math.dist(a, b) for a, b in zip(points, points[1:]))

    return ' '.join(
        ' '.join(f'{"M" if j == 0 else "L"}{x:.1f} {y:.1f}' for j, (x, y) in enumerate(points))
        for points in pieces if len(points) > 1 and length(points) >= shortest)


def main():
    paths = []
    for lat in PARALLELS:
        rad = math.radians(lat)
        samples = [project(rad, 2 * math.pi * k / 180) for k in range(181)]
        # Start on the far side so the near arc comes out as one piece.
        far = min(range(180), key=lambda k: samples[k][2])
        paths.append(visible(samples[far:180] + samples[:far + 1]))
    for m in range(MERIDIANS):
        lon = 2 * math.pi * m / MERIDIANS
        paths.append(visible([project(math.pi / 2 - math.pi * k / 120, lon) for k in range(121)], shortest=0.6 * R))

    top, bottom = CY - R - STROKE, CY + R + STROKE
    svg = (
        f'<svg xmlns="http://www.w3.org/2000/svg" width="{CANVAS}" height="{CANVAS}" viewBox="0 0 {CANVAS} {CANVAS}">'
        f'<defs><linearGradient id="ink" gradientUnits="userSpaceOnUse" x1="0" y1="{top:.0f}" x2="0" y2="{bottom:.0f}">'
        '<stop offset="0" stop-color="#FFFFFF" stop-opacity="1"/>'
        '<stop offset="0.6" stop-color="#FFFFFF" stop-opacity="0.85"/>'
        '<stop offset="1" stop-color="#FFFFFF" stop-opacity="0.42"/>'
        '</linearGradient></defs>'
        f'<g fill="none" stroke="url(#ink)" stroke-width="{STROKE}" stroke-linecap="round" stroke-linejoin="round">'
        f'<circle cx="{CX:.0f}" cy="{CY:.0f}" r="{R}"/>'
        + ''.join(f'<path d="{d}"/>' for d in paths if d)
        + '</g></svg>\n'
    )
    OUT.write_text(svg)
    print(f'Wrote {OUT.relative_to(OUT.parents[3])}')


if __name__ == '__main__':
    main()
