"""Tough Trial · Five tiny breaks. Python 3.12 + Pillow 12.2.0. No external art."""
import math
from pathlib import Path
from PIL import Image, ImageDraw

OUT = Path(__file__).resolve().parent / "gifs"
# Index zero is always clear. Shared opaque colours keep highlights steady.
COLORS = """000000 493949 765050 a46b57 d59361 f6bf73 ffe4a0 fff6d7
ffffff 49706b 71977a a5bf82 d7df9b 346269 769ea5 add3ce d9e9d8
64557a 9684ab bdb2d3 dedaf0 ed9069 ce6053 f7b29a 975144 875d70
534663 b28370 f2cf9b eec7af 6f879f fff0bc""".split()
PAL = bytes.fromhex("".join(COLORS)) + bytes(768 - len(COLORS)*3)
W, H, SCALE, N = 64, 48, 5, 24


def box(x, y, w, h, c):
    pen.rectangle((x, y, x+w-1, y+h-1), c)


def oval(x, y, w, h, c):
    pen.ellipse((x, y, x+w-1, y+h-1), c)


def line(c, *xy):
    pen.line(xy, c)


def poly(c, *xy):
    pen.polygon(xy, c)


def wave(offset=0, amplitude=1):
    return round(amplitude*math.sin(math.tau*(tick+offset)/N))


def star(x, y, offset=0, c=5):
    r = (tick+offset) % N
    if r < 19:
        box(x, y, 1, 1, c)
    if r < 12:
        box(x-1, y, 3, 1, c)
        box(x, y-2, 1, 5, c)
    if r < 6:
        box(x-2, y, 5, 1, c)
        box(x, y, 1, 1, 8)


def steam(x, y):
    for k in range(2):
        for j in range(11):
            a = (tick + 2*j + 7*k) % 24
            if a < 16 and j < 10-k:
                box(x+4*k+wave(2*j+6*k), y-j, 1, 1, 8 if a < 10 else 7)


def sprig(x, y, tall=0):
    line(9, x, y, x, y-10-tall)
    for i in range(5):
        s = (-1)**i
        a, b = x+s*(5-i//2), y-5-i*2-tall
        a += wave(i*2) if i > 1 else 0
        poly(9, x, b+4, a, b+3, a-s, b+3, a-s, b, a+2*s, b, a+s, b+3)
        poly(10+i%2, x, b+3, a-s, b+1, a+2*s, b-1, a+s, b+2)
        box(a, b, 2, 1, 12)
    poly(2, x-6,y-2,x+6,y-2,x+4,y+6,x-4,y+6)
    box(x-4,y,8,6,21)
    box(x+2,y,2,6,22)
    box(x-6,y-3,13,4,2)
    box(x-5,y-2,11,2,4)
    box(x-4,y-2,6,1,6)
    box(x-3,y+2,1,2,28)


def desk():
    # Arched sunset window, brass reading light and a pencil on the open page.
    oval(17,3,31,30,2)
    box(17,17,31,19,2)
    oval(19,5,27,27,21)
    box(19,17,27,17,5)
    oval(31,10,9,9,6)
    for i in range(3):
        x=23+wave(3,2)+i*6
        box(x,15+i*2,7,1,31)
        box(x+2,14+i*2,3,1,31)
    poly(25,19,23,24,19,30,24,40,17,45,21,45,34,19,34)
    poly(26,19,27,26,24,34,27,42,23,45,23,45,34,19,34)
    for x,y in [(22,26),(38,27),(41,26),(27,29)]:
        box(x,y,2,1,5)
    box(31,5,2,29,2)
    box(18,19,29,2,2)
    box(13,33,39,3,3)
    box(3,35,58,7,1)
    box(4,36,56,3,4)
    box(5,39,54,2,3)
    for i in (7,13,34,44,52):
        box(i,40,4,1,2)
    for x in (7,53):
        box(x,42,4,4,1)
        box(x+1,42,2,3,3)
    sprig(53,29)
    poly(6,16,23,25,20,35,35,13,35)
    poly(31,18,23,23,22,31,35,16,35)
    for dx,c in [(0,1),(1,4),(2,2)]:
        line(c,10+dx,34,6+dx,21,16+dx,12,20+dx,16)
    oval(4,18,6,6,1)
    oval(5,19,4,4,5)
    box(5,33,14,3,1)
    box(7,32,10,3,2)
    box(8,32,6,1,5)
    oval(18,18,8,7,5)
    oval(19,19,6,5,8)
    poly(1,12,20,14,16,19,13,23,14,29,19,29,21,12,21)
    poly(22,14,20,16,16,20,14,23,15,27,20)
    box(16,18,2,2,21)
    box(13,20,15,1,5)
    poly(1,17,37,21,31,30,31,33,32,37,31,42,31,46,37)
    poly(7,19,36,22,32,30,32,33,33,37,32,41,32,44,36)
    line(4,33,33,32,36)
    box(23,34,6,1,27)
    box(36,34,4,1,27)
    line(22,28,38,39,36)
    box(43,29,6,5,2)
    box(44,30,4,3,6)
    box(41,28,6,7,1)
    box(42,29,4,5,8)
    box(42,29,4,1,3)
    steam(42,27)
    star(28,25,3,4)
    star(8,8,14)
    star(52,10,7)


def tea():
    oval(3,37,57,7,10)
    oval(4,36,55,6,11)
    for x in range(9,56,6):
        box(x,39,3,1,12)
    sprig(15,29,3)
    for x,y in [(9,14),(16,10),(21,16)]:
        oval(x-2,y-2,5,5,8)
        box(x-1,y-1,3,3,5)
    oval(41,21,16,14,1)
    oval(42,22,14,12,7)
    oval(44,24,10,8,1)
    oval(45,25,8,6,12)
    oval(20,32,34,8,2)
    oval(21,32,32,7,7)
    oval(25,34,23,4,4)
    oval(22,15,28,23,1)
    box(22,20,28,7,1)
    oval(23,16,26,21,4)
    box(23,20,26,7,4)
    oval(23,17,24,18,6)
    box(23,20,24,7,6)
    oval(22,16,28,10,1)
    oval(23,17,26,8,8)
    oval(25,18,22,6,3)
    oval(27,19,19,5,10)
    box(29+wave(),20,6,1,12)
    box(37,22,5,1,16)
    steam(34,16)
    for x in (31,40):
        box(x,27,2,3,2)
        box(x,27,1,1,8)
        box(x+(2 if x>35 else -3),30,3,1,21)
    line(2,34,30,35,31,37,31,38,30)
    for x,y in [(51,37),(15,39)]:
        oval(x-4,y-2,9,5,2)
        oval(x-3,y-2,7,4,5)
        for a,b in [(-2,0),(1,-1),(2,1)]:
            box(x+a,y+b,1,1,3)
    star(53,12,1)
    star(26,8,12)
    star(6,27,6,8)


def book():
    # A page rolls across the spine, then settles into the left stack.
    oval(4,37,56,7,18)
    poly(26,3,35,8,20,24,20,32,23,40,20,55,20,61,36,60,39,37,40,34,42,29,42,26,40,4,39)
    poly(13,5,36,10,22,53,22,59,37,36,39,32,41,26,38,5,38)
    for y,c in [(4,2),(3,28),(2,3),(1,6),(0,2),(-1,7)]:
        for s in (-1,1):
            poly(c,32,24+y,32+7*s,20+y,32+15*s,19+y,32+21*s,20+y,
                 32+25*s,34+y,32+12*s,34+y,32+5*s,35+y,32,38+y)
    for s in (-1,1):
        for j in range(4):
            x=32+s*5
            line(27 if j else 22,x,24+j*3,x+5*s,23+j*3,x+(12-j%2*3)*s,23+j*3)
    poly(22,19,32,23,32,22,43,20,41,17,43)
    line(4,32,23,32,37)
    # The next right-hand leaf is already underneath when the cycle restarts.
    for phase in ([0, tick] if tick < 18 else [0]):
        a=math.pi*phase/18
        x=32+round(20*math.cos(a))
        y=19-round(10*math.sin(a))
        bend=round(4*math.sin(a))
        poly(4,32,23,x,y,x+bend,y+14,32,37)
        poly(8,32,24,x,y+1,x+bend,y+13,32,36)
        for h in (4,7,10):
            line(28,32+(x-32)//4,23+h+(y-23)//4,x+(32-x)//5+bend//2,y+h+1)
    star(12,11,0,17)
    star(47,8,7,22)
    star(54,14,16,17)
    star(22,5,12)
    x,y=30+wave(5,3),10+wave(0,2)
    for k,c in [(5,2),(4,5),(2,6)]:
        poly(c,x,y-k-2,x+2,y-2,x+k+1,y,x+2,y+2,x,y+k+2,x-2,y+2,x-k-1,y,x-2,y-2)
    box(x,y-2,1,4,8)


def rest():
    y=wave(6,2)
    for x,a,b in [(6,10,0),(48,19,8),(3,24,15)]:
        x+=wave(b,3)
        oval(x+3,a-2,7,5,8)
        box(x,a+1,14,2,8)
    oval(42,3,15,15,5)
    oval(46,1,13,13,0)
    for x,a,k in [(4,27,13),(11,22,17),(23,23,20),(36,21,19),(48,27,13)]:
        oval(x,a+y,k,k,17)
    box(10,31+y,44,9,17)
    for x,a,k in [(5,28,11),(12,23,15),(24,24,18),(37,22,17),(49,28,11)]:
        oval(x,a+y,k,k,20)
        oval(x,a+y,k,k-3,8)
    box(10,30+y,44,8,20)
    oval(12,27+y,40,10,8)
    oval(19,28+y,29,5,19)
    # Curled tabby, breathing flank, ear tufts and tucked paws.
    a=y+wave(3)
    oval(25,15+a,23,16,1)
    oval(26,16+a,21,14,4)
    oval(27,16+a,18,12,5)
    for x in [34,38,42]:
        line(3,x,17+a,x-1,20+a)
    poly(1,15,24+y,16,12+y,22,16+y,27,16+y,33,12+y,34,25+y)
    poly(5,16,24+y,17,14+y,22,18+y,27,18+y,32,14+y,33,24+y)
    for x in (18,30):
        box(x,16+y,2,4,21)
    oval(15,16+y,20,15,1)
    oval(16,17+y,18,13,5)
    oval(19,24+y,12,6,7)
    for x in (21,24,27):
        box(x,17+y,1,3,3)
    for x in (18,27):
        line(1,x,23+y,x+1,24+y,x+3,24+y,x+4,23+y)
    box(24,25+y,2,1,2)
    for x in (18,27):
        oval(x,28+y,6,4,2)
        oval(x+1,28+y,4,3,7)
    oval(34,25+y,16,7,2)
    oval(35,26+y,14,5,5)
    oval(35,26+y,6,5,7)
    for x in (42,46):
        box(x,26+y,1,4,3)
    star(9,18,5)
    star(38,7,16,8)
    star(54,25,10)
    z=8+wave()
    line(17,26,z,30,z,26,z+4,30,z+4)


def shuffle():
    oval(8,39,48,5,18)
    for s,c in [(-1,10),(1,21)]:
        x=32+s*(12+wave(0,4))
        y=12+wave(6*s,3)
        for inset,color in [(0,1),(1,7),(3,c)]:
            a,b=10-inset,13-inset
            poly(color,x-a-4*s,y-b+3*s,x+a-4*s,y-b-3*s,x+a+4*s,y+b-3*s,x-a+4*s,y+b+3*s)
        for j in range(4):
            box(x-6*s+j*s,y-6+j*4,2,2,6)
    y=8+wave(6,4)
    for pad,c in [(0,1),(1,4),(2,7),(4,17),(5,19)]:
        pen.rounded_rectangle((20+pad,y+pad,44-pad,y+30-pad),max(1,4-pad),c)
    for x,a in [(23,y+3),(40,y+26)]:
        box(x,a,2,2,22)
    for r,c in [(7,2),(6,5),(3,6)]:
        poly(c,32,y+15-r-2,34,y+13,32+r,y+15,34,y+17,32,y+17+r,30,y+17,32-r,y+15,30,y+13)
    box(31,y+12,2,5,8)
    star(11,9,5)
    star(50,6,17,17)
    star(58,32,1,22)


def draw(scene, t):
    global tick, pen
    tick=t % N
    art=Image.new("P",(W,H))
    art.putpalette(PAL)
    pen=ImageDraw.Draw(art)
    scene()
    art.info["transparency"]=0
    return art.resize((W*SCALE,H*SCALE),Image.Resampling.NEAREST)


def generate(name, scene, delay):
    path=OUT/f"pixel-{name}.gif"
    frames=[draw(scene,t) for t in range(N)]
    assert draw(scene,N).tobytes()==frames[0].tobytes()
    # Coalesce identical neighbours ourselves to preserve their full timing.
    images, times = [], []
    for frame in frames:
        if images and images[-1].tobytes()==frame.tobytes():
            times[-1]+=delay
        else:
            images.append(frame)
            times.append(delay)
    images[0].save(path,save_all=True,append_images=images[1:],duration=times,
                   transparency=0,disposal=2,loop=0,optimize=False)
    with Image.open(path) as gif:
        assert path.stat().st_size and gif.is_animated and gif.n_frames==len(images)>=6
        assert gif.info["loop"]==0 and gif.size==(320,240)
        for index, expected in enumerate(images):
            gif.seek(index)
            assert gif.info["duration"]==times[index]
            assert gif.convert("RGBA").tobytes()==expected.convert("RGBA").tobytes()
    print(path.name,len(images),images[0].size,sum(times),"ms")


if __name__=="__main__":
    OUT.mkdir(exist_ok=True)
    for args in [("deep-focus",desk,140),("light-flow",tea,160),("read-spark",book,120),
                 ("rest-cloud",rest,210),("card-shuffle",shuffle,90)]:
        generate(*args)
