"""Create the original cabinet finish atlas and Russian warning placard."""

from pathlib import Path
import math
import os
import random
import sys

from PIL import Image, ImageDraw, ImageFont


FINISHES = (
    ("shell", (120, 129, 132)), ("door", (154, 161, 162)),
    ("trim", (54, 63, 64)), ("zinc", (180, 185, 181)),
    ("glass", (28, 47, 55)), ("rubber", (27, 30, 32)),
    ("copper", (153, 83, 48)), ("porcelain", (207, 195, 163)),
    ("umber", (62, 48, 40)), ("safety", (240, 192, 21)),
    ("lens", (31, 58, 49)), ("slate", (86, 96, 101)),
    ("cable_red", (77, 36, 31)), ("painted_mark", (218, 222, 213)),
    ("label", (18, 29, 33)), ("clamp", (106, 111, 106)),
)


def paint_tile(name, color, size, rng):
    tile = Image.new("RGB", (size, size))
    pixels = tile.load()
    streaks = [(rng.uniform(8,size-8),rng.uniform(1.1,4.9),rng.uniform(2,10)) for _ in range(21)]
    for y in range(size):
        top = y / size
        for x in range(size):
            u = x / size
            dirt = max(0, (top - .60) / .40) ** 1.6
            dust = dirt * (10 + 4 * math.sin(x * .048) + 2 * math.sin(y * .11 + x * .17))
            flow = sum(dark * math.exp(-((x - centre) / width) ** 2)
                       for centre, width, dark in streaks) * (.18 + .34 * top)
            handling = math.exp(-((u - .91) / .083) ** 2 - ((top - .47) / .13) ** 2)
            grain = rng.gauss(0, 1.5) + math.sin(x * .063 + y * .041) * 1.7
            shade = grain - flow - dust + handling * (5 if name == "door" else 1)
            pixels[x,y] = tuple(max(0,min(255,round(component + shade + tint * dirt)))
                                for component, tint in zip(color, (5, 0, -4)))
    draw = ImageDraw.Draw(tile)
    for _ in range(174):
        side = rng.choice(("left", "right", "bottom"))
        edge = rng.randint(10, 26)
        x = edge if side == "left" else size - edge if side == "right" else rng.randrange(8, size - 8)
        y = size - edge if side == "bottom" else rng.randrange(10, size - 10)
        length = rng.randint(1, 7)
        shade = rng.choice((-26, -22, 13, 19, 27))
        paint = tuple(max(0,min(255,value + shade)) for value in pixels[x,y])
        draw.line((x,y,x + (length if side == "bottom" else rng.randint(-2,2)),
                   y + (1 if side == "bottom" else length)), fill=paint, width=rng.choice((1,1,2)))
    if name == "door":
        for _ in range(25):
            x, y = rng.randint(208,245), rng.randint(88,153)
            shade = rng.choice((-14, 12, 18, 25))
            paint = tuple(max(0,min(255,value + shade)) for value in pixels[x,y])
            draw.line((x,y,x+rng.randint(-11,-3),y+rng.randint(-3,2)),fill=paint,width=1)
    return tile


def atlas():
    size = 256
    image = Image.new("RGB", (size * 4, size * 4))
    rng = random.Random(14293)
    pixels = image.load()
    for i, (name, color) in enumerate(FINISHES):
        column, row = i % 4, i // 4
        if name in ("shell", "door"):
            image.paste(paint_tile(name, color, size, rng), (column * size, row * size))
            continue
        for y in range(size):
            for x in range(size):
                grain = rng.gauss(0, 1.8)
                if name in ("zinc", "copper", "clamp"):
                    grain += 1.7 * math.sin(.9 * y) + .9 * math.sin(2.7 * y)
                if name == "glass":
                    grain += 9 * math.exp(-((x - .45*y - 40)/9)**2) + 3*(1-y/128)
                if name.startswith("cable") or name == "rubber":
                    grain += .9 * math.sin(.38*x) + .8 * math.sin(.5*y)
                pixels[column*size+x, row*size+y] = tuple(
                    max(0, min(255, round(component + grain))) for component in color
                )
    return image


def placard(font_root):
    image = Image.new("RGB", (1024, 512), "#233238")
    draw = ImageDraw.Draw(image)
    bold = font_root / "arialbd.ttf"
    normal = font_root / "arial.ttf"

    def line(x, y, value, size, color, *, heavy=False):
        draw.text((x, y), value, font=ImageFont.truetype(str(bold if heavy else normal),size),
                  fill=color, anchor="lm")

    draw.rounded_rectangle((5,5,1018,506),radius=22,fill="#e7e6de",outline="#57676a",width=10)
    draw.rounded_rectangle((16,18,1007,238),radius=14,fill="#192a31")
    line(51,61,"АО «Грузинские региональные",47,"#f2f2e9",heavy=True)
    line(51,119,"электросети»",47,"#f2f2e9",heavy=True)
    draw.rectangle((53,161,545,166),fill="#71a49e")
    line(51,202,"АО «ГРЭС»",43,"#b6d5cd",heavy=True)
    draw.polygon(((150,257),(273,473),(27,473)),fill="#202220")
    draw.polygon(((150,280),(253,460),(47,460)),fill="#f9c52a")
    draw.polygon(((169,319),(130,383),(150,383),(130,436),(186,368),(159,368),(185,319)),fill="#1d2423")
    line(294,302,"ОСТОРОЖНО!",61,"#222928",heavy=True)
    line(297,376,"ЭЛЕКТРИЧЕСКОЕ",53,"#222928",heavy=True)
    line(297,443,"НАПРЯЖЕНИЕ",55,"#222928",heavy=True)
    return image


def main():
    directory = Path(sys.argv[1])
    directory.mkdir(parents=True,exist_ok=True)
    fonts = Path(os.environ.get("SystemRoot","C:/Windows")) / "Fonts"
    atlas().save(directory / "atgis_finish.tga")
    placard(fonts).save(directory / "atgis_sign.tga")


if __name__ == "__main__":
    main()
