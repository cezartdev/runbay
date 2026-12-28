"""Draws the program's icon: a ship loaded with containers in a green porthole.

    python assets/make_icon.py        # needs Pillow

Writes `runbay.ico` next to this file, which `package.blood` declares in `windows.icon`, and `runbay.png`,
which the installer shows.

- Measures are hundredths of the side, except in `SNAPPED_SIZES`: with few pixels the boxes must fall on
  whole pixels or they blur, so those are given in pixels (box side, gap, top of the first box, and deck
  and keel of the hull). Three boxes and two gaps add up to an odd number, so an even side shifts the
  drawing half a pixel to the right.
- The 256-pixel image is a PNG; the others are 32-bit BMP, which every icon reader understands.
"""
import io
import math
import struct
from pathlib import Path

from PIL import Image, ImageDraw

SIZES = [16, 20, 24, 25, 28, 30, 32, 35, 40, 48, 64, 128, 256]
TOP, BOTTOM, INK, SEA = (0x23, 0xB8, 0x77), (0x0A, 0x74, 0x48), "#ffffff", (0x07, 0x5A, 0x38)


SNAPPED_SIZES = {20: (3, 1, 2, 14, 18), 24: (3, 1, 3, 15, 20), 25: (3, 1, 4, 16, 21)}


def draw(size: int) -> Image.Image:
    canvas = size * 8
    img = Image.new("RGBA", (canvas, canvas))
    pen = ImageDraw.Draw(img)
    for y in range(canvas):
        t = y / canvas
        pen.line((0, y, canvas, y), fill=tuple(round(a + (b - a) * t) for a, b in zip(TOP, BOTTOM)))
    side, gap, top, deck, keel, middle = 13.0, 3.0, 15.0, 64.0, 84.0, 50.0
    if size in SNAPPED_SIZES:
        side, gap, top, deck, keel = (n * 100 / size for n in SNAPPED_SIZES[size])
        middle += (size + 1) % 2 * 50 / size
    scale = canvas / 100
    step = side + gap
    for row, count in enumerate((1, 2, 3)):
        for i in range(count):
            x = middle - (count * step - gap) / 2 + i * step
            y = top + row * step
            box = [round(n * scale) for n in (x, y, x + side, y + side)]
            pen.rounded_rectangle((box[0], box[1], box[2] - 1, box[3] - 1), radius=0 if size in SNAPPED_SIZES else 2.2 * scale, fill=INK)

    pen.polygon([(x * scale, y * scale) for x, y in ((middle - 34, deck), (middle + 34, deck), (middle + 24, keel), (middle - 24, keel))], fill=INK)
    wave = [(x / 4, keel - 6 + 2.6 * math.sin(x / 4 / 100 * math.tau * 3.5)) for x in range(401)]
    pen.polygon([(x * scale, y * scale) for x, y in [*wave, (100, 100), (0, 100)]], fill=SEA)

    porthole = Image.new("L", (canvas, canvas), 0)
    ImageDraw.Draw(porthole).ellipse((0, 0, canvas - 1, canvas - 1), fill=255)
    img.putalpha(porthole)
    return img.resize((size, size), Image.BOX if size in SNAPPED_SIZES else Image.LANCZOS)


def image_bytes(img: Image.Image) -> bytes:
    size = img.width
    out = io.BytesIO()
    if size == 256:
        img.save(out, "PNG")
        return out.getvalue()
    head = struct.pack("<IiiHHIIiiII", 40, size, size * 2, 1, 32, 0, 0, 0, 0, 0, 0)
    pixels = img.transpose(Image.FLIP_TOP_BOTTOM).tobytes("raw", "BGRA")
    mask = bytes((size + 31) // 32 * 4 * size)
    return head + pixels + mask


def entry(size: int, data: bytes) -> bytes:
    return struct.pack("<BBBBHHI", size % 256, size % 256, 0, 0, 1, 32, len(data))


def main():
    here = Path(__file__).parent
    images = [(s, image_bytes(draw(s))) for s in SIZES]
    header = struct.pack("<HHH", 0, 1, len(images))

    offset = 6 + 16 * len(images)
    table = b""
    for size, data in images:
        table += entry(size, data) + struct.pack("<I", offset)
        offset += len(data)
    (here / "runbay.ico").write_bytes(header + table + b"".join(d for _, d in images))
    (here / "runbay.png").write_bytes(images[-1][1])


if __name__ == "__main__":
    main()
