#!/usr/bin/env python3
"""Generate a simple 192x192 launcher icon for Schizo (no PIL required)."""
import struct
import zlib
from pathlib import Path

SIZE = 192
OUT = Path(__file__).resolve().parent / "res" / "drawable" / "ic_launcher.png"

# 5x7 pixel glyph
GLYPH = [
    "10001",
    "10001",
    "10001",
    "10001",
    "10001",
    "01010",
    "00100",
]

def lerp(a, b, t):
    return int(round(a + (b - a) * t))

def px(x, y):
    t = (x + y) / (2.0 * (SIZE - 1))
    r = lerp(0x7C, 0x00, t)
    g = lerp(0x5C, 0xE5, t)
    b = lerp(0xFF, 0xC3, t)
    # soft highlight top-left
    dx, dy = x - 40, y - 30
    d = (dx * dx + dy * dy) ** 0.5
    if d < 130:
        k = (1 - d / 130) * 0.22
        r = min(255, int(r + (255 - r) * k))
        g = min(255, int(g + (255 - g) * k))
        b = min(255, int(b + (255 - b) * k))
    return r, g, b

def build():
    scale = 20
    gw, gh = 5 * scale, 7 * scale
    ox, oy = (SIZE - gw) // 2, (SIZE - gh) // 2
    rows = []
    for y in range(SIZE):
        row = bytearray([0])  # filter type 0
        for x in range(SIZE):
            r, g, b = px(x, y)
            row += bytes((r, g, b))
        rows.append(bytes(row))
    raw = b"".join(rows)

    # draw shadow + glyph as white
    img = [bytearray(row) for row in rows]
    for gy, line in enumerate(GLYPH):
        for gx, ch in enumerate(line):
            if ch != "1":
                continue
            for sy in range(scale):
                for sx in range(scale):
                    x = ox + gx * scale + sx
                    y = oy + gy * scale + sy
                    if 0 <= x < SIZE and 0 <= y < SIZE:
                        # shadow at +2,+3
                        for dx, dy in ((2, 3), (4, 5)):
                            xx, yy = x + dx, y + dy
                            if 0 <= xx < SIZE and 0 <= yy < SIZE:
                                p = img[yy]
                                base = 1 + xx * 3
                                p[base] = int(p[base] * 0.45)
                                p[base + 1] = int(p[base + 1] * 0.45)
                                p[base + 2] = int(p[base + 2] * 0.45)
                        p = img[y]
                        base = 1 + x * 3
                        p[base] = p[base + 1] = p[base + 2] = 255
    raw = b"".join(bytes(r) for r in img)

    def chunk(kind, data):
        c = struct.pack(">I", len(data)) + kind + data
        return c + struct.pack(">I", zlib.crc32(kind + data) & 0xFFFFFFFF)

    png = b"\x89PNG\r\n\x1a\n"
    png += chunk(b"IHDR", struct.pack(">IIBBBBB", SIZE, SIZE, 8, 2, 0, 0, 0))
    png += chunk(b"IDAT", zlib.compress(raw, 9))
    png += chunk(b"IEND", b"")
    OUT.parent.mkdir(parents=True, exist_ok=True)
    OUT.write_bytes(png)
    print("wrote", OUT, len(png), "bytes")

if __name__ == "__main__":
    build()
