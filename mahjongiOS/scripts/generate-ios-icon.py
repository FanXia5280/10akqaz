from pathlib import Path
from PIL import Image, ImageDraw, ImageFont, ImageFilter

ROOT = Path(__file__).resolve().parents[1]
ICON_SET = ROOT / "ios" / "KouDianDian" / "Resources" / "Assets.xcassets" / "AppIcon.appiconset"
ICON_SET.mkdir(parents=True, exist_ok=True)
SIZE = 1024
image = Image.new("RGB", (SIZE, SIZE), "#0b3023")
pixels = image.load()
for y in range(SIZE):
    for x in range(SIZE):
        glow = max(0.0, 1.0 - (((x - 180) / 1050) ** 2 + ((y - 70) / 950) ** 2) ** 0.5)
        base = (11, 48, 35)
        tint = (35, 91, 57)
        amount = glow * 0.64
        pixels[x, y] = tuple(int(base[i] * (1 - amount) + tint[i] * amount) for i in range(3))

draw = ImageDraw.Draw(image)
# A warm ivory mahjong tile with a restrained jade/gold double edge.
draw.rounded_rectangle((208, 128, 816, 896), radius=112, fill="#f5f0df", outline="#f0d38b", width=8)
draw.rounded_rectangle((229, 149, 795, 875), radius=94, outline="#d8d2bd", width=4)
draw.rounded_rectangle((251, 171, 773, 853), radius=78, outline="#ffffff", width=3)
font_paths = [
    Path("C:/Windows/Fonts/msyhbd.ttc"),
    Path("C:/Windows/Fonts/msyh.ttc"),
    Path("/System/Library/Fonts/PingFang.ttc"),
    Path("/System/Library/Fonts/STHeiti Medium.ttc"),
]
font = next((ImageFont.truetype(str(path), 358) for path in font_paths if path.exists()), ImageFont.load_default())
text = "扣"
bounds = draw.textbbox((0, 0), text, font=font, stroke_width=0)
x = (SIZE - (bounds[2] - bounds[0])) / 2 - bounds[0]
y = (SIZE - (bounds[3] - bounds[1])) / 2 - bounds[1] + 8
draw.text((x, y), text, font=font, fill="#287047", stroke_width=1, stroke_fill="#1e5c39")
# A small warm-gold point accent.
draw.ellipse((465, 790, 559, 884), fill="#dfc06b", outline="#b4934e", width=5)
draw.ellipse((491, 816, 533, 858), fill="#0d3928")
image.save(ICON_SET / "AppIcon.png", optimize=True)
(ICON_SET / "Contents.json").write_text('''{\n  "images" : [\n    {\n      "filename" : "AppIcon.png",\n      "idiom" : "universal",\n      "platform" : "ios",\n      "size" : "1024x1024"\n    }\n  ],\n  "info" : {\n    "author" : "xcode",\n    "version" : 1\n  }\n}\n''', encoding="utf-8")
print(ICON_SET / "AppIcon.png")
