#!/usr/bin/env python3
"""Draws the app icon (a ringing bell on a dark rounded square) and writes Resources/AppIcon.icns.

Standard library only: the 1024 px image is drawn with distance functions and written as PNG by hand, then `sips`
makes the smaller sizes and `iconutil` packs them, both shipped with macOS.
Usage: python3 scripts/make_icon.py [--png preview.png]
"""

import argparse
import math
import shutil
import struct
import subprocess
import sys
import tempfile
import zlib
from pathlib import Path

SIZE: int = 1024
REPO: Path = Path(__file__).resolve().parent.parent
OUTPUT: Path = REPO / "Resources" / "AppIcon.icns"

Color = tuple[float, float, float]


def hex_color(text: str) -> Color:
    return (int(text[1:3], 16) / 255, int(text[3:5], 16) / 255, int(text[5:7], 16) / 255)


BACKGROUND_TOP: Color = hex_color("#323846")
BACKGROUND_BOTTOM: Color = hex_color("#15181F")
BELL_TOP: Color = hex_color("#FF9A45")
BELL_BOTTOM: Color = hex_color("#E5484D")
CLAPPER: Color = hex_color("#B8333A")
WAVES: Color = hex_color("#FFC53D")


def clamp(value: float) -> float:
    return 0.0 if value < 0.0 else 1.0 if value > 1.0 else value


def mix(a: Color, b: Color, t: float) -> Color:
    return (a[0] + (b[0] - a[0]) * t, a[1] + (b[1] - a[1]) * t, a[2] + (b[2] - a[2]) * t)


def rounded_square(u: float, v: float) -> float:
    """Signed distance, in units of the canvas, to the macOS icon body: 824 px with a 185 px corner radius."""
    half: float = 412 / SIZE
    radius: float = 185 / SIZE
    qx: float = abs(u) - half + radius
    qy: float = abs(v - 0.5) - half + radius
    outside: float = math.hypot(max(qx, 0.0), max(qy, 0.0))
    return outside + min(max(qx, qy), 0.0) - radius


def bell(u: float, v: float) -> float:
    """Coverage of the bell body: a dome, flaring sides and a rounded lip."""
    pixel: float = 1 / SIZE
    coverage: float = 0.0
    if v <= 0.40:
        coverage = clamp((0.14 - math.hypot(u, v - 0.40)) / pixel + 0.5)
    elif v <= 0.63:
        t: float = (v - 0.40) / 0.23
        width: float = 0.14 + 0.09 * t * t
        coverage = clamp((width - abs(u)) / pixel + 0.5)
    # The lip: a capsule across the bottom
    qx: float = abs(u) - 0.255 + 0.03
    qy: float = abs(v - 0.645) - 0.03 + 0.03
    lip: float = math.hypot(max(qx, 0.0), max(qy, 0.0)) + min(max(qx, qy), 0.0) - 0.03
    return max(coverage, clamp(-lip / pixel + 0.5))


def disc(u: float, v: float, cu: float, cv: float, radius: float) -> float:
    return clamp((radius - math.hypot(u - cu, v - cv)) * SIZE + 0.5)


def waves(u: float, v: float) -> float:
    """Two arcs on each side of the bell, within 24 degrees of the horizontal, with round ends."""
    best: float = 0.0
    for radius in (0.30, 0.355):
        dx: float = abs(u)
        dy: float = v - 0.45
        angle: float = math.atan2(dy, dx)
        limit: float = math.radians(24)
        if abs(angle) <= limit:
            distance: float = abs(math.hypot(dx, dy) - radius)
        else:
            end: float = math.copysign(limit, angle)
            distance = math.hypot(dx - radius * math.cos(end), dy - radius * math.sin(end))
        best = max(best, clamp((0.016 - distance) * SIZE + 0.5))
    return best


def render() -> bytes:
    rows: list[bytes] = []
    for y in range(SIZE):
        v: float = (y + 0.5) / SIZE
        row: bytearray = bytearray([0])
        background: Color = mix(BACKGROUND_TOP, BACKGROUND_BOTTOM, clamp((v - 0.09) / 0.82))
        bell_color: Color = mix(BELL_TOP, BELL_BOTTOM, clamp((v - 0.22) / 0.46))
        for x in range(SIZE):
            u: float = (x + 0.5) / SIZE - 0.5
            alpha: float = clamp(-rounded_square(u, v) * SIZE + 0.5)
            if alpha == 0.0:
                row += b"\x00\x00\x00\x00"
                continue
            color: Color = background
            if 0.18 < v < 0.78:
                layers: list[tuple[float, Color]] = [
                    (waves(u, v), WAVES),
                    (disc(u, v, 0.0, 0.715, 0.05), CLAPPER),
                    (max(bell(u, v), disc(u, v, 0.0, 0.245, 0.034)), bell_color),
                ]
                for coverage, layer in layers:
                    if coverage > 0.0:
                        color = mix(color, layer, coverage)
            row += bytes((round(color[0] * 255), round(color[1] * 255), round(color[2] * 255), round(alpha * 255)))
        rows.append(bytes(row))
    return b"".join(rows)


def png(pixels: bytes) -> bytes:
    def chunk(kind: bytes, data: bytes) -> bytes:
        return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data))

    header: bytes = struct.pack(">IIBBBBB", SIZE, SIZE, 8, 6, 0, 0, 0)
    return b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", header) + chunk(b"IDAT", zlib.compress(pixels, 9)) + chunk(b"IEND", b"")


def main() -> int:
    parser: argparse.ArgumentParser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--png", type=Path, help="also write the 1024 px image here")
    arguments: argparse.Namespace = parser.parse_args()
    image: bytes = png(render())
    if arguments.png:
        arguments.png.write_bytes(image)
    with tempfile.TemporaryDirectory() as folder:
        master: Path = Path(folder) / "icon.png"
        master.write_bytes(image)
        iconset: Path = Path(folder) / "AppIcon.iconset"
        iconset.mkdir()
        for points in (16, 32, 128, 256, 512):
            for scale in (1, 2):
                name: str = f"icon_{points}x{points}" + ("@2x" if scale == 2 else "") + ".png"
                pixels: int = points * scale
                if pixels == SIZE:
                    shutil.copy(master, iconset / name)
                else:
                    subprocess.run(["/usr/bin/sips", "-z", str(pixels), str(pixels), str(master), "--out", str(iconset / name)],
                                   check=True, capture_output=True)
        OUTPUT.parent.mkdir(exist_ok=True)
        subprocess.run(["/usr/bin/iconutil", "-c", "icns", str(iconset), "-o", str(OUTPUT)], check=True)
    print(f"Wrote {OUTPUT.relative_to(REPO)}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
