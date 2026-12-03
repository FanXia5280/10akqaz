"""Draw original Chinese mahjong faces, using real Chinese-set photos for layout.
Run: python scripts/generate_tiles.py
Reference/shape notes are recorded in docs/牌面参考.md. No source photo or font is
bundled in the app: only these locally rendered PNGs are used at runtime.
"""
from pathlib import Path
from PIL import Image, ImageDraw, ImageFont
import math

ROOT = Path(__file__).resolve().parents[1]
OUT = ROOT / 'assets' / 'tiles'
OUT.mkdir(parents=True, exist_ok=True)
SCALE = 3
W, H = 180, 240
RED = '#b3232c'
GREEN = '#137044'
BLUE = '#173d75'
BLACK = '#182d2b'
IVORY = '#fbf8ed'
FONT = Path('C:/Windows/Fonts/simkai.ttf')
if not FONT.exists():
    raise SystemExit('Set FONT to a local Chinese font before regenerating the artwork.')


def coords(values):
    return tuple(round(v * SCALE) for v in values)


def centered(draw, text, y, size, color, stroke=0):
    font = ImageFont.truetype(str(FONT), size * SCALE)
    box = draw.textbbox((0, 0), text, font=font, stroke_width=stroke * SCALE)
    draw.text(((W * SCALE - (box[2] - box[0])) / 2 - box[0], y * SCALE - box[1]),
              text, font=font, fill=color, stroke_width=stroke * SCALE, stroke_fill=color)


def disk(draw, x, y, r, color):
    """Traditional engraved 'coin': green outer rim, colored petals and centre."""
    draw.ellipse(coords((x-r, y-r, x+r, y+r)), fill=GREEN)
    draw.ellipse(coords((x-r+2, y-r+2, x+r-2, y+r-2)), fill=IVORY)
    draw.ellipse(coords((x-r+4, y-r+4, x+r-4, y+r-4)), fill=color)
    # Ivory petal cuts in a colored rosette remain clear at hand-tile size.
    for k in range(5):
        a = k * math.tau / 5 - math.pi / 2
        px, py = x+math.cos(a)*r*.39, y+math.sin(a)*r*.39
        rr = r*.13
        draw.ellipse(coords((px-rr, py-rr, px+rr, py+rr)), fill=IVORY)
    draw.ellipse(coords((x-r*.12, y-r*.12, x+r*.12, y+r*.12)), fill=IVORY)


def one_dot(draw):
    for radius, color in ((65,GREEN),(60,IVORY),(57,BLUE),(47,IVORY),(43,BLUE)):
        draw.ellipse(coords((90-radius,120-radius,90+radius,120+radius)), fill=color)
    for k in range(16):
        a = k*math.tau/16
        px,py = 90+math.cos(a)*49,120+math.sin(a)*49
        rr=3.2
        draw.ellipse(coords((px-rr,py-rr,px+rr,py+rr)),fill=IVORY)
    for k in range(12):
        a = k*math.tau/12
        px,py = 90+math.cos(a)*31,120+math.sin(a)*31
        draw.ellipse(coords((px-3,py-3,px+3,py+3)),fill=IVORY)
    draw.ellipse(coords((68,98,112,142)),fill=RED)
    for k in range(5):
        a=k*math.tau/5-math.pi/2
        px,py=90+math.cos(a)*12,120+math.sin(a)*12
        draw.ellipse(coords((px-3,py-3,px+3,py+3)),fill=IVORY)
    draw.ellipse(coords((87,117,93,123)),fill=IVORY)


def bamboo_segment(draw, p1, p2, color=GREEN, width=14):
    """One carved bamboo stick, with rounded nodes and a narrow ivory channel."""
    x1,y1=p1
    x2,y2=p2
    dx,dy=x2-x1,y2-y1
    length=math.hypot(dx,dy)
    ux,uy=dx/length,dy/length
    nx,ny=-uy,ux
    # Alternating waists and raised nodes produce bamboo, not a cross or dash.
    edges=[]
    for side in (1,-1):
        values=[(0,.34),(.07,.50),(.16,.36),(.30,.27),(.45,.30),(.50,.48),(.55,.30),(.70,.27),(.84,.36),(.93,.50),(1,.34)]
        if side<0: values=list(reversed(values))
        edges.extend(coords((x1+ux*length*t+nx*width*half*side,
                             y1+uy*length*t+ny*width*half*side)) for t,half in values)
    draw.polygon(edges,fill=color)
    draw.line(coords((x1+ux*4,y1+uy*4,x2-ux*4,y2-uy*4)),fill=IVORY,width=max(1,round(width*.17*SCALE)))
    for t in (.08,.5,.92):
        xx,yy=x1+dx*t,y1+dy*t
        draw.line(coords((xx-nx*width*.25,yy-ny*width*.25,xx+nx*width*.25,yy+ny*width*.25)),fill=color,width=2*SCALE)


def bamboo(draw,x,y,length=58,color=GREEN,width=17):
    bamboo_segment(draw,(x,y-length/2),(x,y+length/2),color,width)


def eight_bamboo(draw):
    # Two sets of four connected sticks: the recognisable upright and inverted
    # chevrons, rather than eight unrelated leaning bars.
    upper=[((37,44),(37,102)),((37,102),(90,56)),((90,56),(143,102)),((143,102),(143,44))]
    lower=[((37,196),(37,138)),((37,138),(90,184)),((90,184),(143,138)),((143,138),(143,196))]
    for row in (upper,lower):
        for start,end in row:
            bamboo_segment(draw,start,end,GREEN,14)


def bird(draw):
    # One bamboo traditionally bears a bird; manufacturers draw different birds.
    for k in range(7):
        a=math.radians(58+k*11)
        start=(83,135)
        end=(83+math.cos(a)*74,135+math.sin(a)*74)
        draw.line(coords(start+end),fill=GREEN,width=8*SCALE)
        draw.line(coords((start[0]+1,start[1],end[0]+1,end[1]-2)),fill='#5b9a66',width=2*SCALE)
        ex,ey=end
        draw.ellipse(coords((ex-4,ey-7,ex+4,ey+4)),fill=BLUE)
        draw.ellipse(coords((ex-1.5,ey-3,ex+1.5,ey+1)),fill=RED)
    draw.ellipse(coords((57,74,119,151)),fill=GREEN)
    draw.polygon([coords(p) for p in ((67,99),(118,112),(87,144),(54,128))],fill=BLUE)
    draw.arc(coords((61,94,113,142)),190,340,fill='#8fae87',width=3*SCALE)
    draw.line(coords((92,90,100,61)),fill=GREEN,width=20*SCALE)
    draw.ellipse(coords((85,38,119,74)),fill=GREEN)
    draw.polygon([coords(p) for p in ((117,50),(140,59),(117,63))],fill=RED)
    draw.ellipse(coords((106,47,113,54)),fill=IVORY)
    draw.ellipse(coords((109,49,112,52)),fill=BLACK)
    for xx in (87,95,102):
        draw.line(coords((100,41,xx,26)),fill=BLUE,width=2*SCALE)
        draw.ellipse(coords((xx-2,24,xx+2,28)),fill=RED)
    draw.line(coords((77,149,70,165,53,165)),fill=RED,width=3*SCALE)
    draw.line(coords((103,150,113,165,129,165)),fill=RED,width=3*SCALE)


# A common Chinese three-colour set. Counts, positions and colour grouping are
# checked against photos linked in docs/牌面参考.md; no arbitrary alternating ink.
DOTS = {
  2: [(90,65,BLUE),(90,175,GREEN)],
  3: [(46,54,BLUE),(90,120,RED),(134,186,BLUE)],
  4: [(49,65,BLUE),(131,65,BLUE),(49,175,BLUE),(131,175,BLUE)],
  5: [(46,55,BLUE),(134,55,BLUE),(90,120,RED),(46,185,BLUE),(134,185,BLUE)],
  6: [(49,51,BLUE),(131,51,BLUE),(49,129,RED),(131,129,RED),(49,184,RED),(131,184,RED)],
  7: [(43,43,BLUE),(90,70,BLUE),(137,97,BLUE),(49,150,RED),(131,150,RED),(49,199,RED),(131,199,RED)],
  8: [(49,y,BLUE) for y in (42,94,146,198)]+[(131,y,BLUE) for y in (42,94,146,198)],
  9: [(x,y,RED if y==120 else BLUE) for y in (51,120,189) for x in (42,90,138)]
}
BAMBOOS = {
  2: [(90,65,GREEN),(90,175,GREEN)],
  3: [(90,65,GREEN),(51,175,GREEN),(129,175,GREEN)],
  4: [(51,65,GREEN),(129,65,GREEN),(51,175,GREEN),(129,175,GREEN)],
  5: [(46,57,GREEN),(134,57,GREEN),(90,120,RED),(46,183,GREEN),(134,183,GREEN)],
  6: [(x,y,GREEN) for y in (65,175) for x in (44,90,136)],
  7: [(90,42,RED)]+[(x,y,BLUE if x==90 else GREEN) for y in (116,185) for x in (44,90,136)],
  9: [(x,y,RED if x==90 else GREEN) for y in (49,120,191) for x in (44,90,136)]
}

for code in range(34):
    image=Image.new('RGBA',(W*SCALE,H*SCALE))
    face=Image.new('RGBA',image.size)
    fd=ImageDraw.Draw(face)
    for yy in range(H*SCALE):
        ratio=yy/(H*SCALE-1)
        fd.line((0,yy,W*SCALE,yy),fill=(round(255-13*ratio),round(253-16*ratio),round(245-25*ratio),255))
    mask=Image.new('L',image.size)
    ImageDraw.Draw(mask).rounded_rectangle(coords((1,1,W-1,H-1)),radius=13*SCALE,fill=255)
    image.paste(face,(0,0),mask)
    d=ImageDraw.Draw(image)
    d.rounded_rectangle(coords((2,2,W-2,H-2)),radius=12*SCALE,outline='#dfdbc8',width=SCALE)
    d.rounded_rectangle(coords((5,5,W-5,H-5)),radius=10*SCALE,outline='#fffdf5',width=2*SCALE)
    if code<9:
        centered(d,'一二三四五六七八九'[code],25,85,BLACK,1)
        centered(d,'萬',113,91,RED,1)
    elif code<18:
        n=code-8
        if n==1: bird(d)
        elif n==8: eight_bamboo(d)
        else:
            for x,y,color in BAMBOOS[n]:
                bamboo(d,x,y,48 if n>=7 else 62,color,22 if n<6 else 20)
    elif code<27:
        n=code-17
        if n==1: one_dot(d)
        else:
            for x,y,color in DOTS[n]:
                disk(d,x,y,19 if n>=7 else 23,color)
    elif code<=30:
        centered(d,'東南西北'[code-27],65,115,BLACK,1)
    elif code==31:
        centered(d,'中',59,126,RED,2)
    elif code==32:
        centered(d,'發',59,123,GREEN,1)
    else:
        d.rounded_rectangle(coords((37,43,143,196)),radius=4*SCALE,outline=BLUE,width=7*SCALE)
        d.rounded_rectangle(coords((47,53,133,186)),radius=2*SCALE,outline=BLUE,width=2*SCALE)
        for yy in range(59,187,14):
            d.line(coords((37,yy,43,yy+7)),fill='#597a95',width=SCALE)
            d.line(coords((137,yy,143,yy+7)),fill='#597a95',width=SCALE)
    image.resize((W,H),Image.Resampling.LANCZOS).save(OUT/f'{code}.png',optimize=True)

preview=Image.new('RGB',(1000,630),'#0d3e30')
pd=ImageDraw.Draw(preview)
for code in range(34):
    row,col=(code//9,code%9) if code<27 else (3,code-27)
    x,y=22+col*108,18+row*152
    pd.rounded_rectangle((x+3,y+5,x+89,y+136),radius=9,fill='#062a20')
    pd.rounded_rectangle((x+1,y+3,x+87,y+133),radius=7,fill='#d4cdb2')
    tile=Image.open(OUT/f'{code}.png').resize((84,112),Image.Resampling.LANCZOS)
    preview.paste(tile,(x,y),tile)
preview_path=ROOT/'docs'/'tiles-preview.png'
preview_path.parent.mkdir(parents=True,exist_ok=True)
preview.save(preview_path,optimize=True)
print(f'Generated 34 Chinese tile faces in {OUT}; contact sheet: {preview_path}')
