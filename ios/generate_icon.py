"""Recreate the opaque 1024px app icon. Requires Pillow; no build-time dependency."""
from pathlib import Path
from PIL import Image, ImageDraw, ImageFilter
import math

SIZE = 1024
canvas = Image.new("RGB", (SIZE, SIZE))
pixels = canvas.load()
for y in range(SIZE):
    for x in range(SIZE):
        t = (0.65 * x + y) / (1.65 * SIZE)
        glow = math.exp(-((x - 200) ** 2 + (y - 130) ** 2) / 330000)
        pixels[x, y] = (int(13 + 25 * t + 15 * glow), int(79 + 56 * (1 - t) + 30 * glow), int(189 + 48 * (1 - t)))
shadow = Image.new("RGBA", (SIZE, SIZE))
draw = ImageDraw.Draw(shadow)
draw.ellipse((265, 780, 780, 870), fill=(3, 25, 90, 100))
canvas = Image.alpha_composite(canvas.convert("RGBA"), shadow.filter(ImageFilter.GaussianBlur(28)))
glass = Image.new("RGBA", (SIZE, SIZE))
draw = ImageDraw.Draw(glass)
# A smooth drop whose tip points upward; highlights and arrows are drawn inside it.
points = []
for i in range(361):
    angle = 2 * math.pi * i / 360
    radius = 265 * (1 - 0.27 * math.sin(angle))
    points.append((512 + radius * math.cos(angle), 516 + radius * math.sin(angle)))
draw.polygon(points, fill=(193, 236, 255, 205))
draw.line(points + [points[0]], fill=(239, 252, 255, 230), width=6, joint="curve")
draw.arc((295, 285, 728, 744), 193, 290, fill=(255, 255, 255, 200), width=12)
# Two direction arrows, crisp and legible at small sizes.
for x, top, bottom, upward in [(450, 431, 646, True), (582, 431, 646, False)]:
    draw.line((x, top, x, bottom), fill=(26, 103, 209, 255), width=28)
    yy = top if upward else bottom
    delta = 50 if upward else -50
    draw.line((x - 45, yy + delta, x, yy, x + 45, yy + delta), fill=(26, 103, 209, 255), width=27, joint="curve")
canvas = Image.alpha_composite(canvas, glass).convert("RGB")
output = Path(__file__).parent / "GlassDrop" / "Resources" / "Assets.xcassets" / "AppIcon.appiconset" / "AppIcon-1024.png"
output.parent.mkdir(parents=True, exist_ok=True)
canvas.save(output)
print(output)
