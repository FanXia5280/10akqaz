"""Create the static, state-free mini-program share thumbnail."""
from pathlib import Path
from PIL import Image, ImageDraw, ImageFont

ROOT = Path(__file__).resolve().parents[1]
OUT = ROOT / 'assets' / 'share-cover.png'
OUT_TIMELINE = ROOT / 'assets' / 'share-cover-timeline.png'
FONT_PATH = Path('C:/Windows/Fonts/msyh.ttc')

if not FONT_PATH.exists():
    raise SystemExit('Set FONT_PATH to a local Chinese font before drawing the cover.')

SCALE = 2
W, H = 750, 600
canvas = Image.new('RGB', (W * SCALE, H * SCALE))
pixels = canvas.load()
for y in range(H * SCALE):
    t = y / max(1, H * SCALE - 1)
    top = (12, 75, 52)
    bottom = (5, 39, 29)
    color = tuple(round(a * (1 - t) + b * t) for a, b in zip(top, bottom))
    for x in range(W * SCALE):
        pixels[x, y] = color

draw = ImageDraw.Draw(canvas)
def p(values):
    return tuple(round(value * SCALE) for value in values)

draw.ellipse(p((490, -160, 850, 200)), fill=(27, 105, 72))
draw.ellipse(p((-160, 380, 190, 730)), fill=(11, 64, 46))
draw.rounded_rectangle(p((28, 28, 722, 572)), radius=36 * SCALE,
                        outline=(203, 172, 94), width=2 * SCALE)

def font(size):
    return ImageFont.truetype(str(FONT_PATH), size * SCALE)

draw.text(p((64, 68)), '扣点点听牌器', font=font(58), fill=(250, 244, 224),
          stroke_width=1 * SCALE, stroke_fill=(250, 244, 224))
draw.text(p((68, 158)), '永济扣点点麻将 · 摸牌出牌助手',
          font=font(27), fill=(229, 207, 150))

# Use the app's own local tile artwork so the thumbnail stays consistent.
codes = [0, 13, 22, 27, 31]
tile_w, tile_h, gap = 76, 102, 25
row_w = len(codes) * tile_w + (len(codes) - 1) * gap
start_x, tile_y = (W - row_w) // 2, 260
for index, code in enumerate(codes):
    x = start_x + index * (tile_w + gap)
    draw.rounded_rectangle(p((x + 5, tile_y + 8, x + tile_w + 5, tile_y + tile_h + 8)),
                           radius=9 * SCALE, fill=(3, 27, 20))
    tile = Image.open(ROOT / 'assets' / 'tiles' / f'{code}.png').convert('RGBA')
    tile = tile.resize((tile_w * SCALE, tile_h * SCALE), Image.Resampling.LANCZOS)
    canvas.paste(tile, p((x, tile_y)), tile)

draw.rounded_rectangle(p((176, 433, 574, 490)), radius=28 * SCALE,
                       fill=(226, 197, 126))
label = '智能查听  ·  摸牌建议'
box = draw.textbbox((0, 0), label, font=font(25))
label_w = box[2] - box[0]
draw.text(((W * SCALE - label_w) // 2, 446 * SCALE - box[1]), label,
          font=font(25), fill=(31, 71, 48))

canvas.resize((500, 400), Image.Resampling.LANCZOS).save(OUT, optimize=True)
# Moments previews are square; letterbox the same state-free artwork rather
# than letting WeChat crop its title or tiles from the horizontal friend card.
friend_cover = Image.open(OUT).convert('RGB')
timeline_cover = Image.new('RGB', (500, 500), (8, 49, 36))
timeline_cover.paste(friend_cover, (0, 50))
timeline_cover.save(OUT_TIMELINE, optimize=True)
print(f'Generated {OUT} and {OUT_TIMELINE}')
