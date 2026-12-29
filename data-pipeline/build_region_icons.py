#!/usr/bin/env python3
"""Generate simple black-on-transparent region silhouette icons."""
from __future__ import annotations

import argparse
from pathlib import Path

from PIL import Image, ImageDraw

BLACK = (0, 0, 0, 255)
CLEAR = (0, 0, 0, 0)


def canvas():
    image = Image.new("RGBA", (512, 512), CLEAR)
    return image, ImageDraw.Draw(image)


def finish(image, output: Path):
    output.parent.mkdir(parents=True, exist_ok=True)
    image.resize((128, 128), Image.Resampling.LANCZOS).save(output)


def jagged_mountains(draw, snow=False):
    draw.polygon([(44, 412), (144, 218), (205, 330), (284, 150), (365, 330), (426, 236), (488, 412)], fill=BLACK)
    if snow:
        draw.polygon([(284, 150), (248, 224), (283, 204), (320, 226)], fill=CLEAR)


def pine(draw, x, y, scale=1.0):
    w = int(72 * scale)
    h = int(190 * scale)
    trunk_w = int(14 * scale)
    draw.rectangle((x - trunk_w // 2, y - h // 3, x + trunk_w // 2, y + h // 2), fill=BLACK)
    for index, width in enumerate((0.55, 0.82, 1.0)):
        top = y - h // 2 + int(index * h * 0.24)
        bottom = top + int(h * 0.42)
        half = int(w * width / 2)
        draw.polygon([(x, top), (x - half, bottom), (x + half, bottom)], fill=BLACK)


def draw_sequoia(draw):
    draw.polygon([(36, 420), (130, 286), (212, 396), (300, 276), (404, 420)], fill=BLACK)
    pine(draw, 176, 256, 1.10)
    pine(draw, 338, 276, 0.92)


def draw_john_muir(draw):
    jagged_mountains(draw, snow=True)


def draw_joshua_tree(draw):
    # Trunk and limbs, deliberately blocky enough to survive at 128 px.
    draw.line((256, 426, 256, 248), fill=BLACK, width=34)
    draw.line((256, 310, 186, 240), fill=BLACK, width=26)
    draw.line((256, 278, 328, 206), fill=BLACK, width=26)
    draw.line((186, 240, 166, 176), fill=BLACK, width=20)
    draw.line((328, 206, 356, 150), fill=BLACK, width=20)
    draw.line((256, 248, 250, 166), fill=BLACK, width=24)
    for cx, cy, r in ((166, 154, 44), (250, 136, 48), (360, 126, 46), (202, 218, 36), (316, 190, 36)):
        for dx, dy in ((-22, 0), (22, 0), (0, -22), (0, 22), (-14, -14), (14, -14), (-14, 14), (14, 14)):
            draw.polygon([(cx + dx, cy + dy - r), (cx + dx - 10, cy + dy), (cx + dx, cy + dy + r), (cx + dx + 10, cy + dy)], fill=BLACK)
    draw.polygon([(78, 430), (434, 430), (468, 462), (44, 462)], fill=BLACK)


def draw_san_gabriel(draw):
    draw.polygon([(36, 420), (142, 250), (204, 342), (302, 174), (384, 344), (476, 236), (492, 420)], fill=BLACK)
    draw.polygon([(302, 174), (274, 232), (304, 214), (332, 238)], fill=CLEAR)
    draw.polygon([(214, 420), (292, 278), (336, 420)], fill=CLEAR)


def draw_santa_cruz(draw):
    draw.polygon([(48, 428), (156, 292), (250, 402), (346, 268), (464, 428)], fill=BLACK)
    pine(draw, 258, 244, 1.34)


GENERATORS = {
    "sequoia-kings-canyon": draw_sequoia,
    "john-muir-wilderness": draw_john_muir,
    "joshua-tree-national-park": draw_joshua_tree,
    "san-gabriel-mountains": draw_san_gabriel,
    "santa-cruz-mountains": draw_santa_cruz,
}


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output-dir", type=Path, default=Path(__file__).parent / "icons")
    parser.add_argument("--region-id", choices=sorted(GENERATORS))
    args = parser.parse_args()
    region_ids = [args.region_id] if args.region_id else sorted(GENERATORS)
    for region_id in region_ids:
        image, draw = canvas()
        GENERATORS[region_id](draw)
        output = args.output_dir / f"{region_id}.png"
        finish(image, output)
        print(f"wrote {output}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
