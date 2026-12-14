"""Render the three pixel collections with Python 3.12 and Pillow 12.2.

Run from any directory. All coordinates are logical pixels. The first five
scenes are adapted from docs/assets/focus-card-design/generate_pixel_gifs.py.
"""

import json
from collections import Counter
import math
from pathlib import Path
from PIL import Image, ImageDraw, ImageFont

ROOT = Path(__file__).resolve().parents[2]
DOC = ROOT / "docs/assets/focus-card-design"
OUT = ROOT / "Sources/ToughTrialV2App/Resources/PixelCompanions"
# Index zero is always clear. Shared opaque colours keep highlights steady.
COLORS = """000000 493949 765050 a46b57 d59361 f6bf73 ffe4a0 fff6d7
ffffff 49706b 71977a a5bf82 d7df9b 346269 769ea5 add3ce d9e9d8
64557a 9684ab bdb2d3 dedaf0 ed9069 ce6053 f7b29a 975144 875d70
534663 b28370 f2cf9b eec7af 6f879f fff0bc
344463 51658b 83bce0 b4e5ef 5db7ad 9ce1c7 f699ac b94f70
813f59 fbd3bc d88093 e5b1d8 8664a0 513d66 c6a7e8 383348
d7e8f8 e58844 995539 f8d273 548054 98cb7f edceab 67899f""".split()
PAL = bytes.fromhex("".join(COLORS)) + bytes(768 - len(COLORS) * 3)
W, H, N = 64, 48, 24


def box(x, y, w, h, c):
    pen.rectangle((x, y, x + w - 1, y + h - 1), c)


def oval(x, y, w, h, c):
    pen.ellipse((x, y, x + w - 1, y + h - 1), c)


def line(c, *xy):
    pen.line(xy, c)


def poly(c, *xy):
    pen.polygon(xy, c)


def wave(offset=0, amplitude=1):
    return round(amplitude * math.sin(math.tau * (tick + offset) / N))


def star(x, y, offset=0, c=5):
    r = (tick + offset) % N
    if r < 19:
        box(x, y, 1, 1, c)
    if r < 12:
        box(x - 1, y, 3, 1, c)
        box(x, y - 2, 1, 5, c)
    if r < 6:
        box(x - 2, y, 5, 1, c)
        box(x, y, 1, 1, 8)


def steam(x, y):
    for k in range(2):
        for j in range(11):
            a = (tick + 2 * j + 7 * k) % 24
            if a < 16 and j < 10 - k:
                box(x + 4 * k + wave(2 * j + 6 * k), y - j, 1, 1, 8 if a < 10 else 7)


def sprig(x, y, tall=0):
    line(9, x, y, x, y - 10 - tall)
    for i in range(5):
        s = (-1) ** i
        a, b = x + s * (5 - i // 2), y - 5 - i * 2 - tall
        a += wave(i * 2) if i > 1 else 0
        poly(9, x, b + 4, a, b + 3, a - s, b + 3, a - s, b, a + 2 * s, b, a + s, b + 3)
        poly(10 + i % 2, x, b + 3, a - s, b + 1, a + 2 * s, b - 1, a + s, b + 2)
        box(a, b, 2, 1, 12)
    poly(2, x - 6, y - 2, x + 6, y - 2, x + 4, y + 6, x - 4, y + 6)
    box(x - 4, y, 8, 6, 21)
    box(x + 2, y, 2, 6, 22)
    box(x - 6, y - 3, 13, 4, 2)
    box(x - 5, y - 2, 11, 2, 4)
    box(x - 4, y - 2, 6, 1, 6)
    box(x - 3, y + 2, 1, 2, 28)


def desk():
    # Arched sunset window, brass reading light and a pencil on the open page.
    oval(17, 3, 31, 30, 2)
    box(17, 17, 31, 19, 2)
    oval(19, 5, 27, 27, 21)
    box(19, 17, 27, 17, 5)
    oval(31, 10, 9, 9, 6)
    for i in range(3):
        x = 23 + wave(3, 2) + i * 6
        box(x, 15 + i * 2, 7, 1, 31)
        box(x + 2, 14 + i * 2, 3, 1, 31)
    poly(25, 19, 23, 24, 19, 30, 24, 40, 17, 45, 21, 45, 34, 19, 34)
    poly(26, 19, 27, 26, 24, 34, 27, 42, 23, 45, 23, 45, 34, 19, 34)
    for x, y in [(22, 26), (38, 27), (41, 26), (27, 29)]:
        box(x, y, 2, 1, 5)
    box(31, 5, 2, 29, 2)
    box(18, 19, 29, 2, 2)
    box(13, 33, 39, 3, 3)
    box(3, 35, 58, 7, 1)
    box(4, 36, 56, 3, 4)
    box(5, 39, 54, 2, 3)
    for i in (7, 13, 34, 44, 52):
        box(i, 40, 4, 1, 2)
    for x in (7, 53):
        box(x, 42, 4, 4, 1)
        box(x + 1, 42, 2, 3, 3)
    sprig(53, 29)
    poly(6, 16, 23, 25, 20, 35, 35, 13, 35)
    poly(31, 18, 23, 23, 22, 31, 35, 16, 35)
    for dx, c in [(0, 1), (1, 4), (2, 2)]:
        line(c, 10 + dx, 34, 6 + dx, 21, 16 + dx, 12, 20 + dx, 16)
    oval(4, 18, 6, 6, 1)
    oval(5, 19, 4, 4, 5)
    box(5, 33, 14, 3, 1)
    box(7, 32, 10, 3, 2)
    box(8, 32, 6, 1, 5)
    oval(18, 18, 8, 7, 5)
    oval(19, 19, 6, 5, 8)
    poly(1, 12, 20, 14, 16, 19, 13, 23, 14, 29, 19, 29, 21, 12, 21)
    poly(22, 14, 20, 16, 16, 20, 14, 23, 15, 27, 20)
    box(16, 18, 2, 2, 21)
    box(13, 20, 15, 1, 5)
    poly(1, 17, 37, 21, 31, 30, 31, 33, 32, 37, 31, 42, 31, 46, 37)
    poly(7, 19, 36, 22, 32, 30, 32, 33, 33, 37, 32, 41, 32, 44, 36)
    line(4, 33, 33, 32, 36)
    box(23, 34, 6, 1, 27)
    box(36, 34, 4, 1, 27)
    line(22, 28, 38, 39, 36)
    box(43, 29, 6, 5, 2)
    box(44, 30, 4, 3, 6)
    box(41, 28, 6, 7, 1)
    box(42, 29, 4, 5, 8)
    box(42, 29, 4, 1, 3)
    steam(42, 27)
    star(28, 25, 3, 4)
    star(8, 8, 14)
    star(52, 10, 7)


def tea():
    oval(3, 37, 57, 7, 10)
    oval(4, 36, 55, 6, 11)
    for x in range(9, 56, 6):
        box(x, 39, 3, 1, 12)
    sprig(15, 29, 3)
    for x, y in [(9, 14), (16, 10), (21, 16)]:
        oval(x - 2, y - 2, 5, 5, 8)
        box(x - 1, y - 1, 3, 3, 5)
    oval(41, 21, 16, 14, 1)
    oval(42, 22, 14, 12, 7)
    oval(44, 24, 10, 8, 1)
    oval(45, 25, 8, 6, 12)
    oval(20, 32, 34, 8, 2)
    oval(21, 32, 32, 7, 7)
    oval(25, 34, 23, 4, 4)
    oval(22, 15, 28, 23, 1)
    box(22, 20, 28, 7, 1)
    oval(23, 16, 26, 21, 4)
    box(23, 20, 26, 7, 4)
    oval(23, 17, 24, 18, 6)
    box(23, 20, 24, 7, 6)
    oval(22, 16, 28, 10, 1)
    oval(23, 17, 26, 8, 8)
    oval(25, 18, 22, 6, 3)
    oval(27, 19, 19, 5, 10)
    box(29 + wave(), 20, 6, 1, 12)
    box(37, 22, 5, 1, 16)
    steam(34, 16)
    for x in (31, 40):
        box(x, 27, 2, 3, 2)
        box(x, 27, 1, 1, 8)
        box(x + (2 if x > 35 else -3), 30, 3, 1, 21)
    line(2, 34, 30, 35, 31, 37, 31, 38, 30)
    for x, y in [(51, 37), (15, 39)]:
        oval(x - 4, y - 2, 9, 5, 2)
        oval(x - 3, y - 2, 7, 4, 5)
        for a, b in [(-2, 0), (1, -1), (2, 1)]:
            box(x + a, y + b, 1, 1, 3)
    star(53, 12, 1)
    star(26, 8, 12)
    star(6, 27, 6, 8)


def book():
    # A page rolls across the spine, then settles into the left stack.
    oval(4, 37, 56, 7, 18)
    poly(
        26,
        3,
        35,
        8,
        20,
        24,
        20,
        32,
        23,
        40,
        20,
        55,
        20,
        61,
        36,
        60,
        39,
        37,
        40,
        34,
        42,
        29,
        42,
        26,
        40,
        4,
        39,
    )
    poly(13, 5, 36, 10, 22, 53, 22, 59, 37, 36, 39, 32, 41, 26, 38, 5, 38)
    for y, c in [(4, 2), (3, 28), (2, 3), (1, 6), (0, 2), (-1, 7)]:
        for s in (-1, 1):
            poly(
                c,
                32,
                24 + y,
                32 + 7 * s,
                20 + y,
                32 + 15 * s,
                19 + y,
                32 + 21 * s,
                20 + y,
                32 + 25 * s,
                34 + y,
                32 + 12 * s,
                34 + y,
                32 + 5 * s,
                35 + y,
                32,
                38 + y,
            )
    for s in (-1, 1):
        for j in range(4):
            x = 32 + s * 5
            line(27 if j else 22, x, 24 + j * 3, x + 5 * s, 23 + j * 3, x + (12 - j % 2 * 3) * s, 23 + j * 3)
    poly(22, 19, 32, 23, 32, 22, 43, 20, 41, 17, 43)
    line(4, 32, 23, 32, 37)
    # The next right-hand leaf is already underneath when the cycle restarts.
    for phase in ([0, tick] if tick < 18 else [0]):
        a = math.pi * phase / 18
        x = 32 + round(20 * math.cos(a))
        y = 19 - round(10 * math.sin(a))
        bend = round(4 * math.sin(a))
        poly(4, 32, 23, x, y, x + bend, y + 14, 32, 37)
        poly(8, 32, 24, x, y + 1, x + bend, y + 13, 32, 36)
        for h in (4, 7, 10):
            line(28, 32 + (x - 32) // 4, 23 + h + (y - 23) // 4, x + (32 - x) // 5 + bend // 2, y + h + 1)
    star(12, 11, 0, 17)
    star(47, 8, 7, 22)
    star(54, 14, 16, 17)
    star(22, 5, 12)
    x, y = 30 + wave(5, 3), 11 + wave(0, 2)
    for k, c in [(5, 2), (4, 5), (2, 6)]:
        poly(
            c,
            x,
            y - k - 2,
            x + 2,
            y - 2,
            x + k + 1,
            y,
            x + 2,
            y + 2,
            x,
            y + k + 2,
            x - 2,
            y + 2,
            x - k - 1,
            y,
            x - 2,
            y - 2,
        )
    box(x, y - 2, 1, 4, 8)


def rest():
    y = wave(6, 2)
    for x, a, b in [(6, 10, 0), (45, 19, 8), (5, 24, 15)]:
        x += wave(b, 3)
        oval(x + 3, a - 2, 7, 5, 8)
        box(x, a + 1, 14, 2, 8)
    oval(42, 3, 15, 15, 5)
    oval(46, 1, 13, 13, 0)
    for x, a, k in [(4, 27, 13), (11, 22, 17), (23, 23, 20), (36, 21, 19), (48, 27, 13)]:
        oval(x, a + y, k, k, 17)
    box(10, 31 + y, 44, 9, 17)
    for x, a, k in [(5, 28, 11), (12, 23, 15), (24, 24, 18), (37, 22, 17), (49, 28, 11)]:
        oval(x, a + y, k, k, 20)
        oval(x, a + y, k, k - 3, 8)
    box(10, 30 + y, 44, 8, 20)
    oval(12, 27 + y, 40, 10, 8)
    oval(19, 28 + y, 29, 5, 19)
    # Curled tabby, breathing flank, ear tufts and tucked paws.
    a = y + wave(3)
    oval(25, 15 + a, 23, 16, 1)
    oval(26, 16 + a, 21, 14, 4)
    oval(27, 16 + a, 18, 12, 5)
    for x in [34, 38, 42]:
        line(3, x, 17 + a, x - 1, 20 + a)
    poly(1, 15, 24 + y, 16, 12 + y, 22, 16 + y, 27, 16 + y, 33, 12 + y, 34, 25 + y)
    poly(5, 16, 24 + y, 17, 14 + y, 22, 18 + y, 27, 18 + y, 32, 14 + y, 33, 24 + y)
    for x in (18, 30):
        box(x, 16 + y, 2, 4, 21)
    oval(15, 16 + y, 20, 15, 1)
    oval(16, 17 + y, 18, 13, 5)
    oval(19, 24 + y, 12, 6, 7)
    for x in (21, 24, 27):
        box(x, 17 + y, 1, 3, 3)
    for x in (18, 27):
        line(1, x, 23 + y, x + 1, 24 + y, x + 3, 24 + y, x + 4, 23 + y)
    box(24, 25 + y, 2, 1, 2)
    for x in (18, 27):
        oval(x, 28 + y, 6, 4, 2)
        oval(x + 1, 28 + y, 4, 3, 7)
    oval(34, 25 + y, 16, 7, 2)
    oval(35, 26 + y, 14, 5, 5)
    oval(35, 26 + y, 6, 5, 7)
    for x in (42, 46):
        box(x, 26 + y, 1, 4, 3)
    star(9, 18, 5)
    star(38, 7, 16, 8)
    star(54, 25, 10)
    z = 8 + wave()
    line(17, 26, z, 30, z, 26, z + 4, 30, z + 4)


def shuffle():
    oval(8, 39, 48, 5, 18)
    for s, c in [(-1, 10), (1, 21)]:
        x = 32 + s * (12 + wave(0, 4))
        y = 21 + wave(6 * s, 3)  # 16 px to the far corner + 3 px travel + 2 px air
        for inset, color in [(0, 1), (1, 7), (3, c)]:
            a, b = 10 - inset, 13 - inset
            poly(
                color,
                x - a - 4 * s,
                y - b + 3 * s,
                x + a - 4 * s,
                y - b - 3 * s,
                x + a + 4 * s,
                y + b - 3 * s,
                x - a + 4 * s,
                y + b + 3 * s,
            )
        for j in range(4):
            box(x - 6 * s + j * s, y - 6 + j * 4, 2, 2, 6)
    y = 8 + wave(6, 4)
    for pad, c in [(0, 1), (1, 4), (2, 7), (4, 17), (5, 19)]:
        pen.rounded_rectangle((20 + pad, y + pad, 44 - pad, y + 30 - pad), max(1, 4 - pad), c)
    for x, a in [(23, y + 3), (40, y + 26)]:
        box(x, a, 2, 2, 22)
    for r, c in [(7, 2), (6, 5), (3, 6)]:
        poly(
            c,
            32,
            y + 15 - r - 2,
            34,
            y + 13,
            32 + r,
            y + 15,
            34,
            y + 17,
            32,
            y + 17 + r,
            30,
            y + 17,
            32 - r,
            y + 15,
            30,
            y + 13,
        )
    box(31, y + 12, 2, 5, 8)
    star(11, 9, 5)
    star(50, 6, 17, 17)
    star(58, 32, 1, 22)


# Stable order follows the handoff. Names in the last collection are
# catalogue references. The puppets have independent costume designs.
COZY = """deep-focus 窗边书桌 deep
light-flow 热茶盆栽 light
read-spark 翻页星火 read
rest-cloud 云上睡猫 rest
card-shuffle 轻巧洗牌 shuffle
pour-over 手冲咖啡 deep
rainy-window 窗边听雨 read
cat-stretch 黑猫伸懒腰 rest
typing-shiba 柴犬敲键盘 deep
wind-bell 玻璃风铃 read
vinyl 复古黑胶 rest
hearth-cocoa 壁炉热可可 rest
handheld 复古掌机 light
seedling 发芽小盆栽 deep
yarn 毛线球与猫爪 deep
telescope 观星望远镜 rest
supper 宵夜小砂锅 light
toast 焦糖吐司 light
hourglass 书桌流沙漏 shuffle
paper-crane 折纸鹤 read
fan 摇头小电扇 deep
pillow 云朵抱枕 rest
mushroom 蘑菇小夜灯 read
journal 手账贴纸本 read
puzzle 桌面拼图 deep
succulents 阳台多肉晒太阳 deep
oranges 藤编橘子篮 light
terrarium 苔藓玻璃瓶 read
music-box 发条音乐盒 read
tent 星空小帐篷 rest"""

MON = """aviator 护目镜红围巾电鼠 deep
marshmallow 厨师帽烤棉花糖火尾龙 light
sailor 水手帽泡茶水龟 light
sprout 小书包草芽蛙 deep
song 头戴耳机粉圆歌姬 rest
puff 巫师帽紫幽灵球 shuffle
painter 画家贝雷帽绒耳狐 read
duvet 盖星云被瞌睡大熊 rest
spa 墨镜温泉黄鸭 rest
courier 邮差帽送信小飞龙 deep
frost 格纹围巾冰晶小狐 read
barista 围裙咖啡师小猴 light
scholar 学士帽博学树枭 read
petal 蝴蝶结花叶精灵 light
float 泳圈晒太阳海豹 rest
baker 烘焙帽小岩蟹 light
wool 小领结蓬蓬电羊 rest
knit 毛线帽小蓝企鹅 deep
lotus 草帽荷叶跳蛙 light
reader 圆眼镜啃书小绿虫 read
cape 红披风甲壳小士 deep
runner 运动头带火焰小鸡 deep
earmuffs 耳罩雪球小兔 rest
moon 条纹睡衣月影狐 rest
sun 太阳镜暖阳狐 deep
custard 厨师巾奶油小犬 light
koi 渔夫帽锦鲤小灯 shuffle
boxer 发带拳击小袋鼠 deep
dream 小领带发呆梦貘 rest
berry 围兜吃果子胖龙 light
pearl 贝壳发夹气泡水灵 light
porcelain 瓷茶壶小幽灵 read
firefly 提灯萤火小虫 read
snow 围巾堆雪小精灵 rest
bluebird 邮差包信使蓝鸟 shuffle
fawn 花环森林小鹿 rest
nightcap 睡帽星云绒羊 rest
melody 耳机音符彩鸟 light
drizzle 小雨衣透明水母 rest
ember 抱暖手宝火尾狐 light"""

MORIMENS = """orbit 卡斯托尔 超维 星轨提灯 deep
twins 波吕克斯 超维 双子星匣 deep
dynamo 艾瑞卡 超维 电光机械 deep
winter 艾继丝 血肉 冬夜围巾 light
bubbles 诞妄·墨菲 深海 梦境气泡 rest
cradle 墨菲 深海 贝壳摇篮 rest
comet 茉夏 混沌 星刃笔记 deep
alchemy 熔毁·朵尔 混沌 发条炼金 deep
tea 朵尔 混沌 暖心红茶 light
midnight 「24」 混沌 午夜怀表 shuffle
zodiac 塔薇 混沌 星盘占卜 read
tendrils 莫丝 深海 触腕魔典 read
rewind 环行·拉蒙娜 混沌 溯洄沙漏 shuffle
thread 阿拉克涅 超维 金丝织梦 deep
shelter 奥吉尔 混沌 铁盾小憩 light
beast 萝坦 混沌 星兽毛帽 deep
meteor 蚀灭·萝坦 混沌 陨星火苗 deep
coral 珊 深海 画板珊瑚 light
chime 旺达 超维 银链风铃 shuffle
blossom 奥尔拉 超维 留白花枝 read
lantern 泰旖丝 血肉 暖光提灯 rest
wish 弥利亚姆 深海 祈愿烛火 read
tide 图鲁 深海 海潮权杖 deep
bonbon 克莱门汀 超维 糖果星灯 light
flute 哈姆林 混沌 长笛乐谱 rest
surf 凯刻斯 深海 浪花茶杯 light
beacon 法洛思 深海 雾海灯塔 read
anvil 戈利亚 深海 小铁砧 light
pastry 莉莉 混沌 瓷杯点心 rest
codex 萨尔瓦多 血肉 古旧秘典 read
plume 雷娅 血肉 绯羽书签 read
rose 杜勒赛因 血肉 玫瑰茶壶 light
easel 皮克曼 血肉 油画小架 light
gear 温柯尔 超维 齿轮发条 shuffle
mouse 詹金 超维 礼帽鼠偶 shuffle"""


# New drawings run on a 16-beat clock. Most curved forms have a one-pixel
# ink edge, a crescent of shade and a small reflection towards the window.
def sway(phase=0, radius=1):
    return round(radius * math.sin(math.tau * (beat + phase) / 16))


def dot(x, y, c):
    pen.point((x, y), c)


def stroke(c, *points, w=1):
    pen.line(points, c, width=w, joint="curve")


def shape(c, *points, edge=1):
    pen.polygon(points, c, edge)


def disc(x, y, r, h, c, edge=1):
    pen.ellipse((x - r, y - h, x + r, y + h), c, edge)


def bead(x, y, r, h, c, shadow, edge=1):
    disc(x, y, r, h, shadow, edge)
    disc(x - 1, y - 1, r - 2, h - 2, c, c)
    box(x - r // 2, y - h + 2, max(1, r // 3), 1, 7)


def tile(x, y, w, h, c, r=2, edge=1):
    pen.rounded_rectangle((x, y, x + w - 1, y + h - 1), r, c, edge)


def glint(x, y, c=5, phase=0):
    k = (phase + beat) % 16
    dot(x, y, c)
    if k < 10:
        box(x - 1, y, 3, 1, c)
        box(x, y - 1, 1, 3, c)
    if k < 5:
        box(x - 2, y, 5, 1, c)
        box(x, y - 2, 1, 5, c)
        dot(x, y, 8)


def sparkle(x, y, c=5):
    # A drifting mote traverses a closed ellipse, including the loop seam.
    glint(x + sway(0, 3), y + sway(4, 3), c)
    glint(63 - x + sway(4, 2), 22 + sway(0, 4), 4 if c == 5 else 5, 7)


def curl(x, y, c=27):
    for j in range(9):
        if (beat + j * 2) % 16 < 11:
            dot(x + sway(j), y - j, c if j < 5 else 28)


def heart(x, y, c=22):
    shape(
        c,
        x - 4,
        y - 1,
        x - 3,
        y - 3,
        x - 1,
        y - 3,
        x,
        y - 2,
        x + 2,
        y - 3,
        x + 4,
        y - 2,
        x + 4,
        y,
        x,
        y + 4,
        x - 4,
        y,
        edge=40,
    )
    box(x - 2, y - 2, 2, 1, 7)


def flower(x, y, c=38):
    for dx, dy in ((2, 0), (0, 2), (-2, 0), (0, -2)):
        disc(x + dx, y + dy, 2, 2, c, 39 if c == 38 else 4)
    disc(x, y, 1, 1, 6, 5)


def leaf(x, y, s, c=11):
    shape(c, x, y, x + 2 * s, y - 5, x + 8 * s, y - 7, x + 7 * s, y - 2, x + 3 * s, y, edge=9)
    line(52, x, y, x + 5 * s, y - 4)


def note(x, y, c=17):
    box(x, y - 5, 1, 6, c)
    box(x + 1, y - 5, 3, 2, c)
    disc(x - 1, y, 2, 1, c, c)


def bubbles(x, y):
    for j in range(3):
        a = (beat + j * 5) % 16
        if a < 14:
            u = x + sway(j * 4, 2)
            r = 1 + (j == 1)
            disc(u, y - a, r, r, 35, 14)
            dot(u - r + 1, y - a - r + 1, 8)


def flame(x, y):
    a = sway(0, 2)
    shape(
        21,
        x - 4,
        y,
        x - 4,
        y - 5,
        x - 2,
        y - 4,
        x + a,
        y - 11,
        x + 3,
        y - 6,
        x + 4,
        y - 2,
        x + 2,
        y + 1,
        x - 2,
        y + 1,
        edge=24,
    )
    shape(5, x - 2, y, x, y - 6 + sway(3), x + 2, y, x, y + 1, edge=5)
    box(x - 1, y - 2, 2, 3, 7)


def cup(x, y, c=7):
    disc(x + 5, y, 3, 3, c)
    disc(x + 5, y, 1, 1, 4, 2)
    tile(x - 5, y - 4, 11, 9, c, 3)
    box(x - 4, y - 3, 9, 2, 3)
    box(x - 3, y - 3, 4, 1, 5)
    box(x - 4, y + 2, 8, 1, 28)
    box(x - 7, y + 4, 15, 1, 2)
    curl(x, y - 5)


def mini_book(x, y, c=17):
    shape(c, x - 10, y - 6, x, y - 4, x + 10, y - 6, x + 9, y + 4, x, y + 6, x - 9, y + 4)
    for s in (-1, 1):
        shape(7, x, y - 4, x + s * 8, y - 7, x + s * 8, y + 2, x, y + 4, edge=3)
        for j in (-2, 0, 2):
            line(27, x + s * 2, y + j, x + s * 6, y + j - 1)
    box(x + 4, y + 1, 2, 5, 22)


def dial(x, y, r, c=7):
    disc(x, y, r, r, 5)
    disc(x, y, r - 2, r - 2, c, 2)
    for j in range(0, 16, 2):
        dot(x + sway(j, r - 3), y + sway(j + 4, r - 3), 3)
    line(1, x - 2, y - 2, x, y, x + sway(0, r - 3), y - sway(4, r - 3))
    dot(x, y, 22)


def lantern(x, y, c=5):
    disc(x, y - 6, 3, 4, None)
    tile(x - 5, y - 6, 11, 13, 3)
    tile(x - 4, y - 4, 9, 9, c, 1, 2)
    box(x - 2, y - 3, 2, 7, 6)
    glint(x, y, 8)
    box(x - 6, y + 5, 13, 2, 1)
    box(x - 5, y + 5, 9, 1, 5)


def sand(x, y, r):
    for s in (-1, 1):
        box(x + s * r, y - r - 1, 2, 2 * r + 3, 2)
        shape(16, x, y, x - r + 2, y + s * (r + 1), x + r - 2, y + s * (r + 1), edge=13)
        level = round((1 - s * math.cos(math.tau * beat / 16)) * (r - 2) / 2)
        for j in range(level):
            w = (r - j) * (r - 2) // (r + 1)
            box(x - w, y + s * (r - j), 2 * w + 1, 1, 5)
        tile(x - r - 3, y + s * (r + 2) - 1, 2 * r + 7, 4, 4, 1)
        box(x - r, y + s * (r + 2), r, 1, 6)
    dot(x, y + (1 if beat < 8 else -1) * (beat % 4), 3)


def face(x, y, d=5, closed=False):
    for s in (-1, 1):
        a = x + s * d
        if closed or beat == 12:
            line(1, a - 2, y, a - 1, y + 1, a + 1, y + 1, a + 2, y)
        else:
            box(a - 1, y - 1, 3, 4, 1)
            dot(a - 1, y - 1, 8)
        box(a + s * 2 - 1, y + 3, 3, 1, 42)
    line(2, x - 1, y + 2, x, y + 3, x + 1, y + 2)


def cozy(i):
    a, b = sway(), sway(4, 2)
    disc(32, 41, 23, 3, 20, 20)
    if i == 6:  # Pour-over stand
        tile(12, 37, 40, 5, 3)
        tile(16, 8, 5, 31, 4)
        tile(14, 16, 33, 4, 2)
        disc(42, 30, 8, 6, 7)
        disc(42, 30, 5, 4, 20)
        shape(16, 26, 22, 39, 22, 44, 36, 40, 39, 25, 39, 21, 36)
        shape(3, 25, 30, 40, 30, 42, 36, 24, 36, edge=2)
        box(26, 31, 12, 1, 4)
        box(25, 33, 2, 3, 7)
        tile(23, 21, 19, 4, 4)
        shape(7, 19, 7, 47, 7, 38, 20, 28, 20)
        for x in range(24, 43, 4):
            line(28, x, 10, 33 + (x - 33) // 2, 17)
        disc(33, 8, 14, 3, 7)
        disc(33, 8, 11, 1, 3, 3)
        box(32, 25 + beat % 4, 2, 2, 2)
        curl(50, 28)
    elif i == 7:
        tile(11, 5, 42, 35, 3, 4)
        tile(14, 8, 36, 29, 33)
        disc(41, 16, 6, 6, 6, 5)
        shape(13, 14, 27, 23, 20, 31, 26, 38, 23, 49, 28, 49, 36, 14, 36, edge=32)
        for j in range(14):
            x = 16 + (j * 11) % 33
            y = 9 + (beat * 3 + 7 * j) % 24
            line(35, x, y, x - 1, y + 3)
        box(30, 7, 3, 31, 2)
        box(14, 21, 36, 2, 2)
        tile(6, 37, 52, 5, 4)
        sprig(13, 31)
        cup(40, 34, 6)
    elif i == 8:
        stroke(1, 43, 24, 51, 17, 52 + a, 9, 49 + b, 7, w=5)
        stroke(17, 43, 24, 51, 17, 52 + a, 9, 49 + b, 7, w=3)
        bead(40, 25 + a, 10, 11, 26, 47)
        tile(41, 30, 7, 11, 26)
        shape(26, 18, 28, 35, 18 + a, 43, 30, 29, 39, 11, 39)
        for x in (11, 21):
            tile(x + b, 36, 14, 5, 7)
        y = 27 + a
        for x in (13, 28):
            shape(26, x - 4, y, x - 3, y - 12, x + 5, y - 5)
            shape(38, x - 2, y - 4, x - 2, y - 9, x + 2, y - 5, edge=38)
        bead(20, y, 12, 9, 26, 47)
        for x in (13, 23):
            line(6, x, y, x + 1, y + 1, x + 4, y + 1, x + 5, y)
        box(19, y + 2, 3, 2, 38)
        for s in (-1, 1):
            line(18, 20 + 8 * s, y + 3, 20 + 16 * s, y + 2)
        tile(29, 31, 9, 4, 22)
        disc(32, 35, 2, 2, 5)
    elif i == 9:
        bead(31, 31, 14, 10, 5, 3)
        for x in (21, 40):
            shape(4, x - 7, 19, x - 4, 5, x + 7, 15)
            shape(23, x - 5, 16, x - 3, 9, x + 3, 15, edge=3)
        bead(31, 20 + a, 16, 12, 5, 4)
        disc(31, 25 + a, 12, 6, 7, 7)
        face(31, 21 + a, 7)
        tile(29, 22 + a, 5, 3, 1)
        tile(11, 34, 42, 9, 30)
        for row in range(2):
            for x in range(14, 50, 4):
                box(x, 36 + 3 * row, 3, 2, 7)
        for s in (-1, 1):
            bead(31 + 8 * s, 33 + a * s, 5, 4, 7, 28)
    elif i == 10:
        x = 32 + b
        line(2, 32, 3, x, 11)
        bead(x, 19, 13, 12, 35, 14)
        box(x - 11, 20, 23, 6, 35)
        disc(x, 26, 12, 3, 15, 13)
        disc(x, 26, 8, 1, 13, 13)
        flower(x + 4, 18, 38)
        line(8, x - 9, 18, x - 7, 14, x - 4, 12)
        line(2, x, 23, x + b, 34)
        disc(x + b, 29, 2, 2, 5)
        shape(21, x + b - 3, 32, x + b + 3, 32, x + 3 * b + 3, 42, x + 3 * b - 3, 43)
        line(6, x + b, 34, x + 3 * b, 40)
    elif i == 11:
        tile(8, 9, 47, 32, 2, 4)
        tile(9, 9, 45, 29, 4, 4)
        box(12, 35, 39, 1, 5)
        for r, c in ((13, 1), (11, 26), (9, 1), (7, 26), (5, 22), (2, 6)):
            disc(26, 22, r, r, c, c)
        for r in (8, 10, 12):
            line(30, 26 + sway(0, r), 22 + sway(4, r), 26 + sway(1, r), 22 + sway(5, r))
        stroke(1, 47, 14, 46, 27, 39, 32, w=4)
        stroke(7, 47, 14, 46, 27, 39, 32, w=2)
        disc(47, 14, 3, 3, 5)
        note(56, 11 + a)
    elif i == 12:
        tile(10, 9, 40, 32, 22)
        for y in range(12, 40, 6):
            box(11, y, 38, 1, 28)
            for x in range(13 + y % 4 * 3, 49, 11):
                box(x, y, 1, 6, 28)
        tile(16, 15, 28, 25, 1, 9)
        tile(6, 7, 48, 6, 3)
        box(9, 8, 40, 1, 5)
        for x in (23, 36, 29):
            flame(x, 35 - (x == 29) * 4)
        tile(19, 35, 21, 5, 3)
        cup(48, 36, 36)
        box(46, 32, 3, 2, 8)
    elif i == 13:
        tile(16, 5, 32, 38, 17, 6)
        tile(16, 4, 31, 37, 19, 5)
        tile(19, 7, 25, 19, 26)
        tile(21, 9, 21, 13, 11, 1)
        for x in range(22, 41, 3):
            box(x, 19, 2, 2, 9)
        heart(31, 14 + a, 52)
        box(21, 31, 10, 3, 1)
        box(24, 28, 3, 9, 1)
        for x, y in ((36, 34), (42, 31)):
            disc(x, y, 2, 2, 22)
        box(30, 38, 5, 1, 17)
    elif i == 14:
        tile(21, 27, 23, 15, 21, 5)
        tile(18, 24, 29, 6, 4)
        box(20, 25, 18, 1, 6)
        disc(32, 24, 13, 2, 3)
        stroke(9, 32, 24, 31 + a, 15, 32 + b, 10, w=3)
        for s in (-1, 1):
            x = 32 + b
            shape(
                11, x, 16, x + s * 6, 7 + s * a, x + s * 17, 6 + s * a, x + s * 14, 14, x + s * 7, 18, edge=9
            )
            line(52, x, 16, x + 12 * s, 10)
            box(x + 8 * s, 9, 3, 1, 12)
        face(32, 33)
    elif i == 15:
        x = 25 + b
        stroke(39, 9, 40, 14, 37, x, 40, 39, 38, 49, 41, 56, 38, w=2)
        bead(x, 28, 13, 12, 38, 39)
        for j in range(-7, 8, 4):
            line(39, x - 9, 25 + j // 2, x + j, 19, x + 9, 25 + j // 2)
            line(43, x - 8, 31 + j // 2, x + 4, 35 + j // 2, x + 10, 30 + j // 2)
        tile(41, 8, 12, 19 + a, 5, 5)
        bead(45 + b, 22 + a, 9, 8, 7, 28)
        disc(45 + b, 21 + a, 4, 3, 38, 42)
        for k in (-5, 0, 5):
            disc(45 + b + k, 26 + a - abs(k) // 4, 1, 1, 42, 42)
    elif i == 16:
        for x in (17, 33, 47):
            stroke(1, 32, 23, x, 41, w=3)
            line(4, 32, 23, x, 41)
        for width, c in ((13, 1), (11, 33), (7, 34)):
            stroke(c, 17, 27, 47, 11, w=width)
        for x, y in ((21, 25), (40, 15), (46, 12)):
            stroke(5, x - 3, y - 6, x + 3, y + 6, w=3)
        disc(48, 11, 4, 7, 35)
        disc(32, 26, 4, 4, 5)
        glint(19 + b, 10 + a, 17)

    elif i == 17:
        tile(8, 25, 48, 7, 2)
        tile(16, 31, 32, 11, 1)
        for x in range(19, 47, 5):
            box(x, 36 + a, 3, 3, 5)
        bead(32, 27, 19, 12, 3, 2)
        disc(32, 22, 19, 6, 5)
        for x, y, c in ((23, 22, 10), (31, 24, 7), (39, 20, 21), (36, 24, 11)):
            disc(x, y + a, 4, 2, c, 3)
        tile(14, 13 + b, 37, 5, 4)
        disc(32, 13 + b, 13, 4, 21, 2)
        tile(27, 6 + b, 10, 5, 2)
        curl(13, 21)
        curl(50, 19)
    elif i == 18:
        disc(32, 37, 23, 6, 15, 13)
        disc(32, 36, 20, 4, 7, 14)
        for pad, c in ((0, 2), (1, 49), (3, 5), (5, 6)):
            tile(18 + pad, 12 + pad, 28 - 2 * pad, 27 - 2 * pad, c, 4, c)
            tile(14 + pad, 7 + pad, 36 - 2 * pad, 17 - 2 * pad, c, 7, c)
        tile(21, 12, 22, 10, 4, 4, 4)
        tile(27, 13 + a, 10, 7, 31, 1, 5)
        box(29, 14 + a, 6, 1, 8)
        face(32, 27, 7)
        curl(53, 28)
    elif i == 19:
        sand(32, 23, 15)
        tile(11, 39, 42, 4, 3)
        line(8, 22, 12, 26, 18)
        glint(43, 34, 8)
    elif i == 20:
        y = 25 + b
        shape(19, 11, y + 7, 8, y - 8, 30, y + 4, 54, y - 7, 43, y + 9, 26, y + 11)
        shape(7, 23, y + 6, 19, y - 17 + a, 40, y + 4, 30, y + 10)
        shape(23, 23, y + 6, 19, y - 17 + a, 30, y + 10, edge=3)
        shape(8, 27, y + 8, 48, y - 19 - a, 40, y + 6, 30, y + 10)
        shape(20, 30, y + 10, 48, y - 19 - a, 40, y + 6)
        shape(7, 38, y + 7, 49, y - 8, 57, y - 3, 50, y - 4, 43, y + 8)
        dot(50, y - 6, 1)
    elif i == 21:
        x = 32 + sway(0, 4)
        tile(18, 37, 28, 6, 14)
        tile(28, 27, 8, 12, 15)
        disc(x, 20, 16, 16, 16, 13)
        for j in range(3):
            t = math.tau * (beat / 16 + j / 3)
            u, v = round(10 * math.cos(t)), round(10 * math.sin(t))
            disc(x + u, 20 + v, 5, 5, 36, 9)
            shape(36, x, 20, x + u - v // 2, 20 + v + u // 2, x + u + v // 2, 20 + v - u // 2, edge=36)
        for j in range(0, 16, 2):
            line(14, x, 20, x + sway(j - beat, 15), 20 + sway(j + 4 - beat, 15))
        disc(x, 20, 4, 4, 5)
        box(33, 38, 6, 2, 22)
    elif i == 22:
        y = 23 + b
        for edge, c in ((1, 18), (0, 20)):
            for x, z, r in ((18, 4, 10), (28, -3, 13), (40, 0, 11), (47, 6, 9)):
                disc(x, y + z, r + edge, r + edge, c, c)
        tile(13, y, 39, 14, 20, 6, 20)
        disc(31, y, 16, 10, 8, 8)
        face(31, y, 8, True)
        heart(32, y + 10, 38)
        for x in (18, 45):
            disc(x, y + 8, 4, 3, 8, 19)
        line(17, 45, 6 + a, 50, 6 + a, 45, 11 + a, 50, 11 + a)
    elif i == 23:
        disc(32, 39, 21, 4, 3)
        tile(22, 17, 20, 22, 6, 8)
        face(32, 30, 5)
        shape(22, 11, 21, 15, 13, 24, 6, 36, 5, 47, 11, 53, 20, 50, 24, 14, 24)
        tile(13, 20, 39, 4, 21, 2, 21)
        for x, y, r in ((21, 15, 3), (31, 10, 3), (41, 16, 4), (31, 19, 2)):
            disc(x, y, r, r, 7, 28)
        glint(31, 10, 8)
        leaf(18, 39, -1)
        leaf(47, 38, 1)
    elif i == 24:
        tile(12, 6, 40, 36, 39, 4)
        tile(15, 8, 35, 31, 7)
        box(20, 9, 1, 29, 28)
        for y in range(10, 38, 5):
            tile(9, y, 9, 3, 5, 1)
            box(25, y + 2, 20, 1, 28)
        flower(29, 17)
        heart(40, 29 + b)
        box(38, 9, 7, 5, 15)
        stroke(2, 24, 36, 44, 16, w=5)
        stroke(5, 25, 35, 44, 16, w=3)
    elif i == 25:
        for x, y, c in ((14, 7, 14), (14, 24, 5), (31, 24, 21), (32 + b, 6 + a, 11)):
            tile(x, y, 18, 18, c, 2)
            if y >= 24:
                disc(x + 9, y, 4, 4, c)
                box(x + 6, y, 7, 3, c)
            if x < 20:
                disc(x + 17, y + 9, 4, 4, c)
                box(x + 15, y + 6, 4, 7, c)
            box(x + 3, y + 3, 4, 1, 7)
        glint(40 + b, 15 + a, 7)
    elif i == 26:
        disc(43, 12, 8, 8, 6, 5)
        tile(6, 35, 52, 6, 3)
        for x, y, c in ((16, 28, 11), (46, 28, 36), (31, 24, 10)):
            for j in range(-2, 3):
                u = x + j * 4
                v = y - 10 + abs(j) * 3 + a
                shape(c, x, y, u - 3, v + 3, u, v - 2, u + 3, v + 3, x + 2, y, edge=9)
                box(u, v, 1, 3, 12)
            tile(x - 7, y, 15, 36 - y, 21, 3)
            tile(x - 9, y - 1, 19, 4, 5)
            box(x - 4, y + 4, 2, 2, 7)
    elif i == 27:
        disc(32, 24, 16, 18, None, 2)
        disc(32, 24, 14, 16, None, 4)
        for x, y in ((21, 23), (31, 17), (43, 22), (32, 25)):
            bead(x, y, 8, 8, 5, 49)
            leaf(x, y - 7, 1 if x < 40 else -1)
        shape(4, 10, 25, 54, 25, 48, 40, 17, 40)
        for y in range(28, 40, 3):
            for x in range(14 + (y - 27) // 2, 50 - (y - 27) // 2, 5):
                box(x, y, 4, 2, 5 if (x + y) % 2 else 3)
        tile(9, 24, 46, 5, 5)
        leaf(18, 18 + a, -1)
    elif i == 28:
        tile(15, 12, 34, 31, 15, 10, 13)
        tile(17, 14, 30, 26, 16, 9, 35)
        tile(23, 6, 18, 10, 4)
        tile(20, 10, 24, 5, 15)
        disc(32, 36, 14, 5, 3)
        for x, y in ((24, 34), (40, 34), (31, 36)):
            disc(x, y, 7, 4, 11, 9)
        leaf(28, 33, -1)
        leaf(37, 32, 1)
        box(31, 24, 4, 10, 7)
        tile(26, 20, 14, 7, 22, 3)
        box(29, 22, 3, 2, 8)
        line(8, 19, 26, 19, 21, 22, 18)
        glint(40 + b, 18 + a, 5)
    elif i == 29:
        tile(12, 6, 38, 24, 3, 5)
        tile(15, 9, 32, 18, 19)
        tile(12, 28, 39, 14, 4, 3)
        tile(15, 32, 33, 7, 2)
        box(29, 33, 5, 4, 5)
        disc(31, 28, 14, 3, 6)
        x = 31 + b
        disc(x, 14, 4, 4, 28)
        stroke(7, x, 18, 31, 27, w=3)
        stroke(7, x - 8, 14 + a, x, 20, x + 8, 14 - a, w=2)
        shape(38, x, 18, x - 8, 25, x + 8, 25, edge=39)
        note(54, 18 + b)
        for z in (53, 58):
            disc(z, 33, 2, 3 + a, 5)
    else:
        disc(32, 39, 27, 5, 10)
        disc(42, 11, 8, 8, 5, 4)
        disc(45, 9, 6, 6, 0, 0)
        shape(4, 7, 38, 24, 12, 40, 12, 56, 38)
        shape(6, 7, 38, 24, 12, 41, 38)
        shape(2, 15, 38, 24, 21, 33, 38)
        tile(19, 33, 11, 5, 21)
        for x in (11, 52):
            line(2, x, 40, 24 if x < 30 else 40, 10)
        lantern(45, 32)
        glint(30, 7, 17)
    sparkle(8, 11, 5 if i % 2 else 18)


# The little animals share a stitch scale. Ears, tails, gait and costume
# follow the species. The face anchor moves independently of planted feet.
def bow(x, y, c):
    for s in (-1, 1):
        shape(c, x, y, x + 6 * s, y - 4, x + 6 * s, y + 4)
        line(7, x + 2 * s, y, x + 4 * s, y - 1)
    disc(x, y, 2, 2, 5)


def scarf(x, y, c):
    a = sway(2, 2)
    shape(
        c,
        x + 4,
        y,
        x + 15,
        y + 3,
        x + 23,
        y + a,
        x + 20,
        y + 6 + a,
        x + 23,
        y + 8 + a,
        x + 12,
        y + 8,
        x + 4,
        y + 4,
    )
    tile(x - 11, y - 2, 23, 6, c)
    box(x - 8, y, 13, 1, 6)
    tile(x + 4, y - 1, 6, 6, c)


def brim(x, y, c, band):
    tile(x - 10, y - 8, 21, 10, c, 5)
    box(x - 9, y - 3, 19, 3, band)
    tile(x - 15, y - 1, 31, 4, c)
    box(x - 12, y, 12, 1, 7)


def cap(x, y, c):
    tile(x - 11, y - 7, 23, 11, c, 5)
    tile(x - 12, y, 25, 5, c)
    for j in range(-9, 10, 3):
        box(x + j, y + 1, 1, 3, 7)
    bead(x + 3, y - 8, 4, 3, 7, 28)


def glasses(x, y, c):
    line(1, x - 13, y - 2, x + 13, y - 2)
    for s in (-1, 1):
        u = x + s * 6
        disc(u, y, 5, 4, c)
        line(8, u - 3, y, u - 1, y - 2)
        dot(u + 1, y - 2, 7)


def mail(x, y):
    tile(x - 8, y - 5, 17, 11, 7, 1)
    line(3, x - 7, y - 4, x, y + 1, x + 7, y - 4)
    disc(x, y + 1, 2, 2, 22, 24)


def shell(x, y, c):
    for j in range(-2, 3):
        disc(x + 3 * j, y + abs(j), 3, 5 - abs(j), c, 25)
    for j in range(-2, 3):
        line(8, x, y + 6, x + 3 * j, y)
    disc(x, y + 5, 2, 2, 7, 4)


def wing(x, y, s, c):
    shape(
        c,
        x,
        y,
        x + 13 * s,
        y - 9,
        x + 11 * s,
        y - 3,
        x + 14 * s,
        y - 4,
        x + 10 * s,
        y + 3,
        x + 5 * s,
        y + 6,
        x,
        y + 6,
    )
    for j in (0, 3):
        line(7, x + 4 * s, y + j, x + 9 * s, y + j - 3)


def animal(i):
    c, d, r, h = (
        (54, 4, 12, 10),
        (21, 22, 12, 10),
        (37, 36, 12, 10),
        (53, 52, 15, 9),
        (38, 42, 15, 14),
        (46, 44, 14, 12),
        (4, 3, 13, 10),
        (27, 2, 16, 12),
        (51, 49, 13, 11),
        (34, 33, 12, 10),
        (35, 34, 12, 10),
        (4, 3, 12, 11),
        (27, 2, 14, 11),
        (37, 10, 11, 10),
        (48, 15, 14, 11),
        (21, 24, 15, 9),
        (7, 28, 14, 11),
        (34, 32, 11, 11),
        (11, 9, 14, 9),
        (12, 10, 11, 10),
        (36, 13, 12, 11),
        (51, 49, 11, 10),
        (8, 19, 11, 10),
        (33, 32, 12, 11),
        (5, 49, 13, 11),
        (31, 4, 13, 10),
        (7, 21, 13, 10),
        (4, 3, 11, 10),
        (19, 17, 13, 11),
        (53, 9, 14, 10),
        (35, 36, 12, 11),
        (20, 18, 10, 9),
        (36, 13, 11, 10),
        (8, 15, 12, 11),
        (34, 33, 11, 10),
        (4, 50, 11, 10),
        (20, 18, 14, 11),
        (21, 39, 11, 10),
        (35, 14, 16, 12),
        (21, 24, 12, 10),
    )[i - 1]
    a, b = sway(i), sway(i + 4, 2)
    airy = i in (5, 6, 10, 14, 27, 31, 32, 33, 35, 38, 39)
    x = 30 + (a if airy else 0)
    y = (23 if i in (4, 5, 6, 8, 9, 15, 16, 19, 27, 32) else 21) + (b if airy else a)
    disc(32, 42, 20 if not airy else 14, 2, 20, 20)
    sparkle(8, 11, c if c not in (7, 8, 31, 48) else 5)

    if i in (1, 12):
        stroke(1, 37, 37, 49, 35, 55, 27 + b, 51, 22 + b, 47, 25 + b, 49, 28 + b, w=4)
        stroke(38 if i == 1 else 4, 37, 37, 49, 35, 55, 27 + b, 51, 22 + b, 47, 25 + b, 49, 28 + b, w=2)
    if i in (2, 7, 11, 24, 25, 28, 30, 36, 40):
        shape(c, 36, 39, 45, 29, 55, 19 + b, 56, 29 + b, 51, 37, 44, 40)
        shape(7, 48, 27 + b, 55, 20 + b, 55, 29 + b, 52, 28 + b, 50, 32 + b, edge=7)
        if i in (2, 40):
            flame(54, 24 + b)
    if i in (2, 10, 30, 33, 35, 38):
        for s in (-1, 1):
            wing(x + 9 * s, y + 8 + a, s, 35 if i in (10, 33) else 6 if i == 2 else c)
    if i == 3:
        bead(40, 31, 11, 11, 11, 9)
        line(9, 45, 24, 42, 30, 47, 36, 50, 35)
    if i == 4:
        for u in (16, 43):
            tile(u - 5, 23, 12, 17, 4, 4)
            tile(u - 5, 28, 12, 7, 5)
            box(u - 1, 31, 3, 3, 2)
        leaf(x, 10 + a, -1)
        leaf(x, 10 + a, 1, 53)
        box(x - 1, 9 + a, 3, 7, 9)
    if i == 21:
        shape(22, 23, 27, 35, 26, 48, 35 + b, 57, 36 + b, 51, 41, 34, 42)
        line(5, 40, 39, 52, 39 + b)
    if i in (17, 37):
        for j in range(-2, 3):
            bead(x + 6 * j, y + 10, 7, 8, c, d)
    if i in (14, 31):
        for s in (-1, 1):
            for v in (0, 9):
                bead(x + 14 * s, y + v, 6, 8, 43 if i == 14 else 35, 42 if i == 14 else 34)
    if i == 20:
        for j in range(3):
            bead(49 - j * 7, 34 + sway(j * 3, 2), 7, 7, 53, 52)
            disc(50 - j * 7, 41, 3, 2, 5)
        x = 23
    if i == 16:
        for s in (-1, 1):
            for j in range(3):
                stroke(
                    2, x + 11 * s, 30 + j * 3, x + (18 + j) * s, 32 + j * 3, x + (20 + j) * s, 37 + j * 3, w=2
                )
            u = x + s * 21
            v = 20 + a * s * 2
            stroke(1, x + 14 * s, 31, u, v, w=4)
            bead(u, v, 6, 7, c, d)
            shape(0, u - 2, v - 6, u, v - 2, u + 3, v - 6, u + 3, v - 8, u - 2, v - 8, edge=0)
    if i == 27:
        shape(21, 39, y, 54, y - 10 + a, 52, y, 56, y + 8 + a, 41, y + 7)
        line(7, 43, y + 3, 51, y + 5)
    if i == 39:
        for j in range(-2, 3):
            u = x + j * 5
            stroke(13, u, y + 5, u + sway(j, 2), y + 13, u + sway(j + 4, 3), y + 18 - abs(j), w=4)
            stroke(35, u, y + 5, u + sway(j, 2), y + 13, u + sway(j + 4, 3), y + 18 - abs(j), w=2)
    if i not in (5, 6, 27, 32, 39):
        width = 14 if i in (8, 9, 15, 16, 30) else 10
        bottom = 38 + b if airy else 41
        bead(x, bottom - 8, width, 9, c, d)
        disc(x, bottom - 7, 7, 6, 7, 7)
        if not airy:
            for s in (-1, 1):
                bead(x + 8 * s, 40, 5, 3, 5 if i in (13, 18, 22) else c, d)
    if i in (5, 6, 32):
        for s in (-1, 1):
            bead(x + 13 * s, y + 4 + a * s, 4, 4, c, d)
        if i == 6:
            shape(
                c,
                x - 11,
                y + 4,
                x + 11,
                y + 4,
                x + 16,
                y + 14,
                x + 6,
                y + 10,
                x,
                y + 15,
                x - 7,
                y + 9,
                x - 14,
                y + 13,
            )
    if i in (7, 11, 23, 24, 25, 28, 36, 40):
        for s in (-1, 1):
            u = x + s * (12 if i in (23, 28) else 17)
            v = 4 + (1 + a * s if i != 23 else 0)
            shape(c, x + s * 4, y - 8, u, v, u - 2 * s, y - 4, x + s * 9, y + 1)
            shape(38 if i != 24 else 19, x + 7 * s, y - 7, u - 2 * s, v + 4, u - 4 * s, y - 5, edge=d)
    if i in (1, 8, 12, 29):
        for s in (-1, 1):
            u = x + s * (r - 1)
            v = y - (4 if i == 12 else 9)
            disc(u, v, 7, 7, c)
            disc(u, v, 4, 4, 23 if i != 29 else 46, d)
    if i in (2, 10, 30):
        for s in (-1, 1):
            shape(6, x + s * 6, y - 7, x + s * 13, y - 15, x + s * 12, y - 4)
            for j in (0, 4):
                shape(d, x + s * 9, y - 5 + j, x + s * 17, y - 7 + j, x + s * 11, y + j)
    if i in (20, 21, 33):
        for s in (-1, 1):
            u = x + s * (8 + a)
            stroke(1, x + s * 4, y - 7, u, y - 15, w=2)
            disc(u, y - 15, 2, 2, 5)
    if i in (17, 37):
        for s in (-1, 1):
            bead(x + 14 * s, y, 6, 6, 5, 3)
            line(2, x + 11 * s, y + 2, x + 14 * s, y - 2, x + 16 * s, y, x + 14 * s, y + 3)
    if i == 26:
        for s in (-1, 1):
            bead(x + s * 13, y + 1 + s * a, 6, 11, 5, 4)
    if i in (4, 19):
        for s in (-1, 1):
            disc(x + s * 9, y - 6, 6, 6, c)
    if i == 22:
        flame(x, y - 7)
    if i == 29:
        bead(22, 30, 12, 11, 26, 47)
    if i == 39:
        tile(x - 19, y - 13, 39, 25, 5, 12)
    bead(x, y, r, h, c, d)
    if i in (7, 11, 24, 25, 36, 40):
        shape(
            7,
            x - 12,
            y,
            x - 5,
            y + 3,
            x,
            y + 1,
            x + 5,
            y + 3,
            x + 12,
            y,
            x + 7,
            y + 6,
            x,
            y + 9,
            x - 7,
            y + 6,
            edge=7,
        )
    if i in (1, 8, 12, 15, 17, 18, 26, 28, 37):
        disc(x, y + 3, 8, 5, 7, 7)
    if i in (13, 18, 35, 38):
        for s in (-1, 1):
            disc(x + s * 5, y + 1, 5, 6, 7, 2 if i == 13 else 7)
    if i in (17, 37):
        for j in range(-2, 3):
            disc(x + 5 * j, y - 8 + abs(j), 4, 4, c, d)
    if i in (4, 19):
        for s in (-1, 1):
            disc(x + s * 9, y - 6, 5, 5, c, c)
            disc(x + s * 9, y - 6, 3, 4, 7, 7)
            disc(x + s * 9, y - 6, 1, 2 if beat != 12 else 0, 1, 1)
        line(2, x - 5, y + 2, x - 2, y + 4, x + 2, y + 4, x + 5, y + 2)
        box(x - 10, y, 3, 1, 42)
        box(x + 8, y, 3, 1, 42)
    elif i in (9, 25):
        glasses(x, y, 32)
    else:
        if i == 20:
            glasses(x, y, 7)
        face(x, y, 6 if r >= 12 or i == 20 else 5, i in (8, 24, 37))
    if i in (9, 13, 18, 22, 35, 38):
        shape(5, x - 4, y + 2, x, y + 1, x + 4, y + 2, x, y + 5, edge=2)
    if i in (1, 7, 8, 11, 15, 24, 25, 26, 28, 36, 40):
        tile(x - 2, y + 1, 5, 2, 2, 1, 2)
    if i in (2, 10, 30):
        for u in (-2, 2):
            dot(x + u, y + 1, 2)
        for u in (-8, 8):
            box(x + u, y - 5, 3, 2, 6)
    costume(i, x, y, a, b, c, d)


def costume(i, x, y, a, b, c, d):
    if i == 1:
        scarf(x, y + 9, 22)
        glasses(x, y - 7, 14)
        line(5, 9, 19, 6, 23, 11, 22, 8, 27)
    elif i in (2, 16):
        for j in (-1, 0, 1):
            disc(x + j * 6, y - 12 + abs(j) * 2, 5, 5, 8, 2)
        tile(x - 9, y - 11, 19, 6, 7)
        for u in range(x - 6, x + 8, 4):
            box(u, y - 10, 1, 3, 28)
        if i == 2:
            stroke(2, 25, 37, 9, 20 + b, w=2)
            tile(6, 16 + b, 9, 9, 7)
            box(7, 22 + b, 7, 2, 5)
            disc(22, 35, 4, 3, c)
            bow(32, 32, 36)
        else:
            bead(x, 36, 10, 5, 5, 4)
            for u in (-5, 0, 5):
                line(7, x + u - 1, 33, x + u + 1, 36)
    elif i == 3:
        shape(7, 17, y - 16, 30, y - 13, 43, y - 16, 39, y - 7, 21, y - 7)
        box(21, y - 10, 19, 2, 33)
        disc(x, y - 11, 2, 2, 5)
        bow(x, y + 10, 33)
        cup(44, 35 + a)
    elif i == 4:
        for u in (18, 39):
            tile(u, y + 6, 4, 10, 4)
            box(u + 1, y + 9, 2, 2, 6)
        tile(24, 32, 13, 8, 5)
        box(26, 34, 9, 1, 2)
    elif i in (5, 23, 38):
        col = {5: 44, 23: 21, 38: 36}[i]
        r = 15 if i == 5 else 11
        pen.arc((x - r, y - r - 2, x + r, y + 8), 180, 360, 1, 4)
        pen.arc((x - r + 1, y - r - 1, x + r - 1, y + 7), 180, 360, col, 2)
        for s in (-1, 1):
            bead(x + s * r, y, 4, 6, col, 26)
        if i == 23:
            for s in (-1, 1):
                bead(x + s * 8, y - 11, 4, 7, 8, 19)
                disc(x + s * 8, y - 11, 1, 4, 38, 38)
            scarf(x, y + 9, 36)
            bead(18, 36 + b, 6, 6, 8, 15)
        else:
            note(53, 12 + b, 39)
            note(9, 27 - b, 33)
            if i == 5:
                heart(x, y + 9, 39)
            else:
                for j in range(3):
                    box(x - 4, y + 8 + j * 2, 9, 2, (5, 11, 34)[j])
                shape(5, x - 4, y - 10, x - 9, y - 15, x + 1, y - 13, x + 6, y - 16, x + 4, y - 10)
    elif i == 6:
        shape(
            26,
            x - 15,
            y - 7,
            x - 9,
            y - 10,
            x - 5,
            y - 18,
            x + 8,
            y - 19,
            x + 4,
            y - 15,
            x + 10,
            y - 8,
            x + 15,
            y - 5,
            x - 13,
            y - 4,
        )
        box(x - 9, y - 10, 18, 3, 39)
        glint(x + 3, y - 9, 6)
        bead(x + 16, y + 7, 5, 5, 35, 34)
    elif i == 7:
        disc(x - 2, y - 10, 12, 5, 22)
        box(x - 5, y - 16, 3, 3, 2)
        tile(x - 10, y - 8, 19, 3, 24)
        bow(x, 31, 36)
        bead(37, 36, 9, 5, 28, 4)
        for u, v, k in ((32, 35, 22), (37, 34, 9), (42, 36, 33)):
            disc(u, v, 1, 1, k, k)
        stroke(2, 21, 39, 12 + b, 23, w=2)
        disc(12 + b, 23, 2, 3, 22)
    elif i == 8:
        tile(10, 29 + a, 44, 14, 33, 6)
        tile(11, 28 + a, 42, 5, 19)
        for j in range(5):
            glint(16 + j * 7, 35 + j % 2 * 3, 6, j * 3)
        line(17, 49, 9 + b, 54, 9 + b, 49, 14 + b, 54, 14 + b)
    elif i == 9:
        disc(31, 37, 24, 7, 14, 13)
        disc(31, 36, 23, 6, 15, 13)
        for z in range(3):
            box(13 + z * 13 + b, 36 + z % 2 * 3, 9, 1, 8)
        tile(23, y + 4, 15, 5, 49)
        line(2, 26, y + 6, 34, y + 6)
        curl(52, 27)
        tile(24, y - 13, 13, 5, 7)
    elif i in (10, 35):
        if i == 10:
            disc(x, y - 10, 11, 5, 33)
            tile(x - 11, y - 8, 21, 4, 32)
            disc(x, y - 10, 2, 2, 5)
            mail(x, y + 12)
        else:
            stroke(2, x - 9, y + 6, x + 9, y + 16, w=3)
            tile(x + 3, y + 8, 16, 13, 4)
            tile(x + 3, y + 8, 16, 7, 5)
            box(x + 9, y + 13, 3, 4, 2)
            mail(x - 9, y + 12)
    elif i in (11, 34):
        scarf(x, y + 9, 33 if i == 11 else 22)
        if i == 11:
            for u in range(21, 40, 4):
                box(u, y + 8, 1, 4, 35)
            for u in (-5, 0, 5):
                shape(35, x + u, y - 6, x + u - 3, y - 10, x + u, y - 15 + abs(u), x + u + 3, y - 10, edge=14)
        else:
            tile(21, y - 13, 18, 5, 9)
            for j in range(3):
                bead(12 + j * 4, 39 - j * 5, 5 - j, 5 - j, 8, 15)
            box(28, y + 1, 5, 2, 49)
    elif i == 12:
        tile(22, 29, 17, 13, 9)
        for u in (23, 35):
            box(u, y + 6, 2, 9, 11)
        box(26, 36, 9, 4, 11)
        cup(43, 35 + b, 7)
    elif i == 13:
        shape(32, 13, y - 11, 29, y - 17, 47, y - 11, 30, y - 6)
        line(5, 30, y - 12, 44, y - 10, 44, y - 3 + b)
        box(43, y - 4 + b, 3, 4, 5)
        mini_book(x, 36 + a)
    elif i == 14:
        for u in (-1, 1):
            leaf(x + u * 3, y - 7, u)
            leaf(x + u * 8, y + 17, u)
        flower(x, y - 10)
        bow(x, y + 9, 39)
    elif i == 15:
        for s in (-1, 1):
            for j in (1, 4):
                line(2, x + s * 4, y + j, x + s * 11, y + j + 1)
        disc(x, 36 + a, 21, 7, 21)
        disc(x, 34 + a, 14, 3, 7)
        for u in (12, 21, 37, 46):
            box(u, 35 + a, 3, 5, 7)
        disc(50, 11, 5, 5, 6, 5)
    elif i == 17:
        bow(x, 32 + a, 39)
        for u in (10, 47):
            line(4, u, 9 + b, u - 2, 14 + b, u + 2, 13 + b, u, 19 + b)
    elif i == 18:
        cap(x, y - 7, 22)
        scarf(x, 31, 5)
    elif i == 19:
        brim(x, y - 10, 5, 10)
        flower(39, y - 10, 7)
        disc(x, 40, 23, 4, 11, 9)
        line(9, 8, 40, 29, 40, 40, 37)
    elif i == 20:
        mini_book(25, 36 + a, 22)
        box(30, 31 + a, 3, 3, 7)
    elif i == 21:
        shape(13, 18, y - 2, 19, y - 10, 29, y - 14, 40, y - 10, 42, y - 2, 30, y - 6)
        shape(5, 26, y - 7, 30, y - 18, 34, y - 7, 30, y - 4)
        tile(20, 29, 21, 5, 22)
        disc(30, 32, 3, 3, 5)
    elif i in (22, 28):
        tile(18, y - 7, 25, 5, 22)
        box(20, y - 6, 20, 1, 7)
        shape(22, 40, y - 5, 51, y - 9 + b, 48, y - 5 + b, 53, y - 2 + b, 41, y - 3)
        if i == 28:
            for s in (-1, 1):
                bead(x + s * 11, 32 + s * b, 6, 6, 22, 24)
                tile(x + s * 11 - 4, 36 + s * b, 9, 4, 7)
        else:
            for s in (-1, 1):
                wing(x + s * 8, 32 + s * b, s, 5)
            tile(26, 31, 9, 7, 7)
            box(30, 33, 1, 3, 22)
    elif i == 24:
        tile(19, 29, 23, 12, 19, 4)
        for v in (31, 35, 39):
            box(21, v, 19, 2, 17)
        for u in (x - 6, x + 6):
            line(7, u - 2, y - 1, u - 1, y, u + 1, y, u + 2, y - 1)
        disc(x, y - 6, 4, 4, 6, 5)
        disc(x + 2, y - 7, 3, 3, c, c)
        bow(x, 31, 34)
    elif i == 25:
        for j in range(5):
            u = 16 + j * 7
            line(49, u, 10 - abs(2 - j), u + j - 2, 6 - abs(2 - j) + a)
        scarf(x, y + 10, 36)
    elif i == 26:
        shape(21, 17, y - 5, 21, y - 12, 34, y - 14, 43, y - 6, 31, y - 8)
        bow(40, y - 9, 22)
        tile(22, 30, 17, 11, 7)
        heart(30, 35, 21)
    elif i == 27:
        brim(x, y - 9, 10, 6)
        disc(x + 5, y - 5, 4, 2, 21, 21)
        wing(x - 8, y + 5, -1, 21)
        lantern(x + 12, y + 10, 5)
        bubbles(54, 23)
    elif i == 29:
        stroke(1, 30, y + 2, 30, y + 10, 25, y + 12, w=7)
        stroke(19, 30, y + 2, 30, y + 10, 25, y + 12, w=5)
        line(17, 28, y + 6, 32, y + 6)
        shape(22, 33, 30, 38, 30, 37, 33, 39, 38, 36, 41, 33, 38, 35, 33)
    elif i == 30:
        tile(19, 29, 23, 12, 6, 5)
        bead(32, 33 + b, 7, 6, 22, 24)
        leaf(32, 28 + b, 1)
        for u in (22, 42):
            disc(u, 35, 4, 3, c)
    elif i == 31:
        shell(x + 8, y - 9, 43)
        for j in (-2, -1, 0, 1, 2):
            disc(x + 4 * j, y + 10 - abs(j), 2, 2, 7, 14)
        bubbles(52, 29)
    elif i == 32:
        shape(7, x - 8, y + 5, x - 20, y, x - 16, y + 10, x - 7, y + 13)
        disc(x + 13, y + 9, 7, 6, None)
        disc(x + 13, y + 9, 5, 4, None)
        bead(x, y + 11, 13, 7, 7, 15)
        tile(x - 10, y + 4, 21, 4, 34)
        flower(x, y + 12)
        tile(x - 8, y - 10, 17, 4, 7)
        disc(x, y - 12, 3, 2, 34)
        curl(x - 17, y - 2)
    elif i == 33:
        scarf(x, y + 9, 5)
        lantern(x - 12, y + 12)
        glint(50, 34 + b, 5)
    elif i == 36:
        for s in (-1, 1):
            stroke(3, x + 8 * s, y - 8, x + 10 * s, 6, x + 14 * s, 4, w=3)
            stroke(3, x + 10 * s, 9, x + 6 * s, 5, w=2)
        for j in range(-2, 3):
            flower(x + 5 * j, y - 10 + abs(j), 38 if j % 2 else 7)
        tile(23, 30, 15, 4, 22)
        disc(x, 35, 3, 3, 5)
    elif i == 37:
        shape(17, 16, y - 7, 22, y - 15, 34, y - 17, 46, y - 12, 51, y - 4 + b, 39, y - 8)
        tile(17, y - 10, 26, 5, 19)
        bead(51, y - 4 + b, 4, 4, 7, 28)
        glint(30, y - 13, 6)
        bow(x, 33, 17)
    elif i == 39:
        shape(5, x - 14, y + 4, x, y + 9, x + 14, y + 4, x + 19, y + 14, x - 19, y + 14)
        bow(x, y + 10, 21)
        tile(x - 16, y - 9, 33, 5, 6)
        for u in (7, 54):
            line(14, u, 19 + b, u - 2, 24 + b)
    elif i == 40:
        tile(19, 29, 23, 6, 39)
        tile(21, 31 + b, 19, 10, 22, 4)
        heart(30, 35 + b, 6)
        for u in (20, 41):
            disc(u, 35 + b, 4, 3, c)


# The doll theatre: realm fabrics, hair, millinery and a small moving
# vignette for each entry. Order doubles as a stable catalogue number.
REALMS = {
    "超维": (44, 45, 46, 6),
    "血肉": (39, 40, 38, 5),
    "深海": (13, 32, 36, 35),
    "混沌": (26, 47, 25, 5),
}


def gear(x, y, r, c):
    for j in range(0, 16, 2):
        u = x + round(r * math.cos(math.tau * (j + beat / 4) / 16))
        v = y + round(r * math.sin(math.tau * (j + beat / 4) / 16))
        tile(u - 1, v - 1, 4, 4, c, 1, 2)
    disc(x, y, r - 1, r - 1, c)
    disc(x, y, r - 3, r - 3, 26, 2)
    disc(x, y, 2, 2, 5, 2)


def coral(x, y, s):
    for w, c in ((4, 40), (2, 21)):
        stroke(c, x, y, x, y - 8, x + 4 * s, y - 12, x + 4 * s, y - 18, w=w)
        stroke(c, x, y - 5, x - 5 * s, y - 8, x - 5 * s, y - 13, w=w)
        stroke(c, x + 4 * s, y - 13, x + 8 * s, y - 14, x + 8 * s, y - 17, w=w)


def orbit(x, y, r, c):
    pen.ellipse((x - r, y - r // 2, x + r, y + r // 2), outline=c)
    disc(x + sway(0, r), y + sway(4, r // 2), 2, 2, 6, 4)


def crescent(x, y, c):
    disc(x, y, 5, 5, c, 4)
    disc(x + 2, y - 2, 4, 4, 0, 0)


def puppet(i):
    realm = MORIMENS.splitlines()[i - 1].split()[2]
    coat, velvet, trim, gold = REALMS[realm]
    hair, shade, style = (
        (48, 18, "bob"),
        (46, 44, "twins"),
        (5, 3, "pony"),
        (7, 27, "braid"),
        (35, 34, "waves"),
        (43, 18, "long"),
        (32, 47, "pony"),
        (21, 40, "twins"),
        (5, 4, "curls"),
        (17, 47, "crop"),
        (46, 17, "waves"),
        (36, 13, "braid"),
        (28, 3, "bob"),
        (26, 47, "long"),
        (30, 32, "crop"),
        (7, 27, "curls"),
        (22, 40, "pony"),
        (38, 39, "twins"),
        (20, 18, "braid"),
        (7, 19, "long"),
        (39, 40, "waves"),
        (15, 14, "long"),
        (35, 33, "curls"),
        (43, 42, "twins"),
        (4, 2, "crop"),
        (34, 13, "bob"),
        (48, 30, "pony"),
        (36, 32, "crop"),
        (28, 4, "twins"),
        (19, 26, "curls"),
        (22, 40, "braid"),
        (47, 40, "long"),
        (5, 24, "bob"),
        (27, 2, "waves"),
        (46, 25, "crop"),
    )[i - 1]
    a, b = sway(i), sway(i + 4, 2)
    x = 26 if i not in (6, 12, 25, 29) else 30
    y = 20 + a
    disc(32, 43, 23, 2, 20, 20)
    sparkle(55, 10, trim)
    # Props that pass behind the silhouette.
    if i in (1, 2, 11, 13, 19, 24):
        orbit(x, 18, 19, gold)
    if i in (5, 6, 12, 23, 26):
        bubbles(10, 30)
    if i == 6:
        for j in range(-3, 4):
            bead(30 + j * 6, 26 + abs(j) * 2, 7, 13 - abs(j), 43, 18)
    if i == 12:
        for s in (-1, 1):
            u = x + 20 * s
            stroke(32, x, 39, u, 38, u + 2 * s, 25 + b, u - 3 * s, 22 + b, u - 5 * s, 28 + b, w=6)
            stroke(36, x, 39, u, 38, u + 2 * s, 25 + b, u - 3 * s, 22 + b, u - 5 * s, 28 + b, w=3)
            for j in range(3):
                dot(u + s, 29 + j * 3 + b, 7)
    if i == 14:
        for j in range(3):
            line(5, 6 + j * 4, 35, 11, 14 + j * 4, 24, 26)
            line(4, 11, 14 + j * 4, 6, 11 + j * 4)
    if i == 17:
        for j in range(3):
            line(21, 8 + j * 3, 24 + b, 14 + j * 3, 13 + b)
    if i == 18:
        coral(11, 37, -1)
    if i in (22, 31):
        wing(x - 9, 30 + b, -1, 7 if i == 22 else 22)
    if i == 34:
        gear(13, 30 + b, 9, 4)

    # Back hair and ribbons
    if style in ("long", "waves", "braid"):
        shape(
            shade,
            x - 11,
            y - 4,
            x + 11,
            y - 4,
            x + 14,
            y + 8,
            x + 18,
            y + 17,
            x + 8,
            y + 19,
            x - 13,
            y + 18,
            x - 16,
            y + 12,
        )
        for s in (-1, 1):
            line(hair, x + s * 10, y, x + s * 12, y + 9, x + s * 14, y + 13)
            if style == "waves":
                for j in range(3):
                    bead(x + s * (12 + j % 2 * 3), y + 4 + j * 6, 5, 5, hair, shade)
    if style in ("twins", "pony", "curls"):
        for s in ((-1,) if style == "pony" else (-1, 1)):
            u = x + 12 * s
            if style == "pony":
                shape(
                    shade,
                    u,
                    y - 9,
                    u - 6,
                    y - 7,
                    u - 9,
                    y + 6,
                    u - 13,
                    y + 9 + b,
                    u - 5,
                    y + 12 + b,
                    u,
                    y + 6,
                )
                bead(u - 4, y - 2, 5, 9, hair, shade)
                bow(u, y - 8, trim)
            else:
                for j in range(3 if style == "curls" else 2):
                    bead(u + s * (2 - j) + a, y - 2 + j * 7, 5, 6, hair, shade)
                if style == "twins":
                    bow(u, y - 6, coat)
    # Boots, cape, pin-tucked shirt or scalloped dress
    for s in (-1, 1):
        tile(x + 5 * s - 3, 36, 6, 8, velvet)
        box(x + 5 * s - 2, 39, 4, 1, gold)
    flare = 13 if i in (2, 4, 5, 9, 11, 14, 18, 20, 22, 24, 29, 31, 32) else 9
    shape(velvet, x - 8, 26, x + 7, 26, x + flare + 4, 39, x + 5, 41, x, 37, x - 7, 41, x - flare - 4, 40)
    shape(coat, x - 6, 26, x + 6, 26, x + flare, 39, x, 41, x - flare, 39)
    if flare == 13:
        for j in range(-2, 3):
            u = x + j * 5
            line(trim, x + j * 2, 32, u, 38)
            disc(u, 39 - abs(j) // 2, 2, 1, 7, 27)
    else:
        shape(7, x - 5, 28, x + 5, 28, x, 38, edge=2)
        for j in (34, 37):
            box(x + 2, j, 2, 1, gold)
    for s in (-1, 1):
        u = x + s * 10
        v = 33 + s * a
        bead(u, v, 4, 5, coat, velvet)
        tile(u - 3, v + 1, 7, 3, trim)
        disc(u, v + 4, 2, 2, 41, 2)

    # Hairline and porcelain face
    bead(x, y - 2, 13, 12, hair, shade)
    tile(x - 10, y - 5, 21, 14, 41, 6, 2)
    disc(x, y + 1, 9, 6, 7, 7)
    for s in (-1, 1):
        u = x + s * 5
        if i in (4, 9, 20, 24, 25, 33) and beat not in (10, 11, 12):
            line(1, u - 2, y + 2, u - 1, y, u + 1, y, u + 2, y + 2)
        elif beat == (i * 3) % 16 or i in (5, 15, 21, 29):
            line(1, u - 2, y + 1, u - 1, y + 2, u + 1, y + 2, u + 2, y + 1)
        else:
            box(u - 1, y, 3, 5, 1)
            box(u - 1, y + 3, 3, 1, coat)
            dot(u - 1, y, 8)
            box(u - 2, y - 1, 5, 1, 1)
        box(u + s * 2 - 1, y + 4, 3, 1, 38)
        length = {"crop": 2, "bob": 8, "long": 10, "waves": 8}.get(style, 5)
        shape(
            hair,
            x + s * 11,
            y - 7,
            x + s * 13,
            y + length - 2,
            x + s * 9,
            y + length,
            x + s * 9,
            y - 5,
            edge=shade,
        )
    if i in (9, 24, 25, 33):
        box(x - 1, y + 4, 3, 2, 39)
        dot(x, y + 5, 38)
    elif i in (7, 10, 15, 17, 28, 30):
        box(x - 1, y + 5, 3, 1, 25)
    else:
        line(25, x - 1, y + 4, x, y + 5, x + 1, y + 4)
    if style == "braid":
        for j in range(4):
            bead(x - 12 + j % 2 * 2, y + 5 + j * 4, 3, 3, hair, shade)
        bow(x - 10, y + 18, 39)
    if style in ("crop", "pony", "long"):
        shape(
            hair,
            x - 11,
            y - 6,
            x - 6,
            y - 11,
            x + 8,
            y - 10,
            x + 10,
            y - 3,
            x + 5,
            y - 5,
            x + 1,
            y - 1,
            x + 1,
            y - 5,
            x - 8,
            y - 1,
            edge=shade,
        )
    elif style in ("twins", "bob"):
        shape(
            hair,
            x - 10,
            y - 8,
            x + 10,
            y - 8,
            x + 9,
            y - 2,
            x + 2,
            y - 2,
            x,
            y - 5,
            x - 1,
            y - 2,
            x - 10,
            y - 2,
            edge=shade,
        )
    else:
        for j in range(-2, 3):
            disc(x + j * 4, y - 6 + abs(j) % 2, 3, 4, hair, shade)
    box(x - 7, y - 7, 4, 1, 7)
    box(x - 2, y - 8, 2, 1, 7)
    if i % 3 == 1:
        bow(x, 30 + a, trim)
    elif i % 3 == 2:
        for j in (-2, -1, 0, 1, 2):
            disc(x + j * 3, 30 + a - abs(j), 2, 2, 7, 27)
        disc(x, 31 + a, 2, 3, trim, 2)
    else:
        tile(x - 7, y + 8, 15, 4, velvet)
        disc(x, y + 10, 2, 2, gold, 3)
    millinery(i, x, y, coat, velvet, trim)
    vignette(i, x, a, b, trim)


def millinery(i, x, y, c, d, t):
    v = y - 10
    if i in (1, 10, 34, 35):
        w = 9 if i == 35 else 7
        tile(x - w, v - 6, 2 * w + 1, 9, d, 1)
        box(x - w + 1, v - 2, 2 * w - 1, 3, t)
        tile(x - w - 4, v + 1, w * 2 + 9, 4, c)
        if i == 34:
            gear(x + 6, v, 4, 5)
        elif i == 10:
            box(x - 4, v - 4, 1, 4, 7)
            box(x, v - 4, 1, 4, 7)
            box(x + 4, v - 4, 1, 4, 7)
        elif i == 35:
            bow(x - 7, v + 1, 39)
        else:
            glint(x + 4, v, 6)
    elif i in (2, 8, 19, 23):
        for s in (-1, 1):
            u = x + 9 * s
            shape(t, u - 4, v + 3, u, v - 6, u + 4, v + 3, edge=1)
            disc(u, v + 3, 2, 2, 5)
            if i == 19:
                line(30, u, v + 3, u + 3 * s, v + 11)
                disc(u + 3 * s, v + 11, 2, 2, 48)
        if i == 8:
            gear(x, v, 5, 5)
        if i == 23:
            shell(x, v, 36)
        if i == 2:
            line(5, x - 8, v + 3, x, v + 6, x + 8, v + 3)
            glint(x, v + 5, 6)
    elif i in (3, 15, 28):
        if i == 3:
            glasses(x, v + 1, 14)
        elif i == 15:
            shape(30, x - 13, v + 5, x - 9, v - 3, x, v - 6, x + 9, v - 3, x + 13, v + 5, x, v + 2)
            box(x - 1, v - 5, 3, 9, 5)
        else:
            tile(x - 12, v - 3, 25, 7, 32)
            for u in range(x - 10, x + 11, 5):
                disc(u, v, 1, 1, 5, 3)
    elif i in (4, 16):
        cap(x, v + 4, c)
        if i == 16:
            for s in (-1, 1):
                u = x + s * 10
                shape(27, u - 4, v + 2, u + s * 3, v - 6, u + 4, v + 2)
            glint(x, v, 6)
    elif i in (5, 6, 12, 26):
        shell(x + 7, v + 2, 43 if i in (5, 12) else 35)
        for j in range(4):
            disc(x - 9 + j * 3, v + 2 + j % 2, 1, 1, 7, 14)
        if i == 26:
            tile(x - 11, v - 3, 18, 5, 7)
            box(x - 9, v, 14, 1, 33)
    elif i in (7, 11, 25, 30):
        shape(
            d,
            x - 15,
            v + 3,
            x - 9,
            v,
            x - 3,
            v - 6,
            x + 8,
            v - 5,
            x + 5,
            v - 2,
            x + 10,
            v + 1,
            x + 15,
            v + 4,
            x,
            v + 5,
        )
        line(5, x - 8, v + 1, x + 8, v + 2)
        if i == 11:
            glint(x, v, 6)
        else:
            shape(22 if i == 7 else 11, x + 6, v + 2, x + 10, v - 4, x + 16, v - 6, x + 13, v - 1)
    elif i in (9, 20, 29, 32):
        for j in range(-2, 3):
            u = x + j * 5
            disc(u, v + abs(j) * 2, 3, 3, 7, 27)
        flower(x + (8 if i == 29 else -8), v + 3, 38 if i != 20 else 7)
        if i == 32:
            flower(x - 3, v, 22)
    elif i in (13, 14, 17, 21, 22, 31):
        for s in (-1, 1):
            u = x + s * 9
            shape(t, u, v + 5, u + s * 7, v - 5, u + s * 7, v, u + s * 10, v - 1, u + s * 6, v + 5)
        if i in (17, 21, 31):
            flower(x + 8, v + 2, 22)
        elif i == 14:
            for j in (-1, 0, 1):
                line(5, x - 8, v, x + j * 4, v + 5, x + 8, v)
        else:
            disc(x, v + 2, 3, 3, 5, 4)
            dot(x, v + 2, 7)
    elif i in (18, 27, 33):
        disc(x - 2, v, 12, 5, 22 if i != 27 else 32)
        tile(x - 10, v + 2, 21, 3, d)
        box(x - 4, v - 6, 3, 3, 2)
        if i == 18:
            flower(x + 8, v + 1, 21)
        if i == 27:
            box(x - 2, v - 2, 4, 4, 6)
    elif i == 24:
        bow(x, v, 38)
        disc(x, v, 3, 3, 35)


def vignette(i, x, a, b, t):
    u, v = 47, 31 + b
    if i == 1:
        lantern(u, v)
        orbit(u, v, 10, 4)
    elif i == 2:
        tile(39, v - 6, 18, 14, 17)
        tile(38, v - 7, 20, 6, 44)
        box(46, v - 3, 4, 5, 5)
        for j in (0, 1):
            glint(43 + j * 9, v - 11 + j * 2, 5, 8 * j)
    elif i == 3:
        gear(46, 33, 9, 5)
        shape(6, 49, 15 + a, 42, 25, 47, 25, 44, 31 + a, 53, 21, 48, 21, edge=4)
    elif i == 4:
        scarf(x, 30 + a, 22)
        for j in range(4):
            glint(42 + j * 5, 12 + (beat + j * 4) % 16, 14, j * 3)
    elif i == 5:
        for j in range(3):
            r = 7 - 2 * j
            k = 48 + j * 3
            h = 33 - j * 8 + sway(j * 4, 2)
            disc(k, h, r, r, 35, 14)
            line(8, k - r + 2, h, k - 1, h - r + 2)
        crescent(10, 10 + a, 6)
    elif i == 6:
        disc(30, 38, 22, 6, 43, 25)
        for j in range(-4, 5):
            line(7, 30 + j * 5, 37, 30 + j * 3, 42)
        disc(30, 38 + b, 4, 4, 8, 18)
    elif i == 7:
        mini_book(38, 35 + a, 32)
        stroke(1, 43, 36, 52 + b, 17, w=3)
        line(5, 43, 36, 52 + b, 17)
        glint(52 + b, 17, 5)
    elif i == 8:
        tile(44, 20, 7, 12, 15)
        shape(35, 44, 25, 38, 37, 41, 41, 54, 41, 57, 37, 50, 25, edge=13)
        shape(21, 41, 33 + a, 54, 33 - a, 55, 37, 53, 39, 42, 39, 40, 37, edge=22)
        box(43, 19, 9, 3, 4)
        bubbles(47, 18)
    elif i in (9, 26, 29):
        if i == 26:
            disc(u, 39, 12, 4, 35, 14)
            bubbles(53, 25)
        if i == 29:
            bead(19, 36, 8, 5, 5, 4)
            tile(13, 32, 13, 4, 7)
            disc(20, 31, 2, 2, 22)
        cup(44, 34 + a, 7 if i != 26 else 35)
        if i == 9:
            tile(37, 39, 21, 3, 4)
            box(48, 32 + a, 2, 4, 22)
    elif i == 10:
        line(4, 35, 29, 39, 33, 42, 19, 48, 21)
        tile(45, 17, 5, 6, 4)
        dial(47, 31, 10, 19)
    elif i == 11:
        dial(47, 31, 11, 32)
        orbit(47, 31, 13, 5)
        glint(47, 31, 7)
    elif i in (12, 30, 31):
        mini_book(33, 36 + a, 39 if i == 30 else 17)
        if i == 30:
            for u in (x - 5, x + 5):
                disc(u, 21 + a, 4, 4, None, 2)
            box(x - 1, 20 + a, 3, 1, 2)
            box(32, 32 + a, 3, 9, 22)
            glint(34, 34 + a, 5)
        if i == 31:
            shape(22, 40, 35, 43, 23, 53 + b, 14, 52 + b, 24, 47, 26, 49, 27)
            line(5, 37, 39, 50 + b, 20)
    elif i == 13:
        sand(48, 31, 7)
        pen.arc((36, 19, 60, 43), beat * 22, beat * 22 + 210, 5, 2)
    elif i == 14:
        tile(42, 25, 12, 15, 5)
        for j in (24, 39):
            tile(39, j, 18, 4, 3)
        for j in range(5):
            line(7, 43, 28 + j * 2, 52, 26 + j * 2)
        line(4, 14, 34, 29, 38 + b, 44, 32)
        glint(30, 38 + b, 5)
    elif i == 15:
        shape(30, 38, v - 7, 47, v - 11, 56, v - 7, 55, v + 3, 47, v + 10, 39, v + 3)
        shape(33, 40, v - 6, 47, v - 9, 54, v - 6, 53, v + 2, 47, v + 7, 41, v + 2, edge=5)
        heart(47, v, 6)
    elif i == 16:
        for s in (-1, 1):
            shape(27, 47 + s * 3, v - 3, 47 + s * 8, v - 11, 47 + s * 8, v)
        bead(47, v, 9, 8, 28, 27)
        face(47, v, 4, True)
        glint(47, v - 5, 7)
    elif i == 17:
        for j in range(3):
            line(4, 56 + j * 2, 13 + b, 47 + j * 2, 30 + b)
        bead(48, v + 2, 7, 7, 24, 40)
        flame(48, v + 2)
    elif i in (18, 33):
        for end in (37, 57):
            stroke(2, 47, 20, end, 42, w=2)
        tile(37, 21, 20, 17, 4, 1)
        box(39, 23, 16, 12, 7)
        disc(50, 26, 2, 2, 5, 5)
        if i == 18:
            box(39, 30, 16, 5, 34)
            line(8, 40, 31, 45, 31, 50, 30, 54, 31)
            line(22, 50, 34, 50, 30, 47, 28)
            line(22, 50, 32, 53, 30, 53, 28)
        else:
            shape(10, 39, 33, 44, 28, 49, 32, 54, 29, 54, 34, 39, 34, edge=9)
        stroke(2, 34, 38, 46 + b, 27 + a, w=2)
        disc(46 + b, 27 + a, 1, 2, 21, 24)
        if i == 33:
            bead(14, 35, 8, 5, 28, 4)
            for j in range(3):
                disc(10 + 4 * j, 34 + j % 2, 1, 1, (22, 14, 9)[j])
    elif i == 19:
        for j in range(3):
            k = 41 + j * 6
            h = 30 + j % 2 * 6
            line(30, 44, 16, k + b, h)
            for z in range(4):
                disc(44 + (k + b - 44) * z // 4, 16 + (h - 16) * z // 4, 1, 1, 48, 30)
            shape(48, k + b, h - 6, k + b - 4, h + 1, k + b + 4, h + 1)
            disc(k + b, h + 2, 1, 1, 5, 4)
        note(55, 18 + b)
    elif i == 20:
        for j in range(4):
            k = 45 + j * 4 - 5 + b
            h = 23 - 4 * (j % 2) + j
            line(9, 38, 39, k, h)
            flower(k, h, 7 if j != 3 else 38)
        bow(41, 34, 36)
    elif i == 21:
        stroke(2, 37, 35, 42, 17, 50, 17, 50, 21, w=2)
        lantern(50 + a, 31, 21)
        glint(50 + a, 31, 6)
    elif i == 22:
        disc(47, 39, 10, 3, 5)
        tile(42, 24, 11, 15, 7)
        box(44, 27, 2, 6, 28)
        box(46, 21, 2, 5, 2)
        flame(47, 23)
    elif i == 23:
        stroke(2, 42, 42, 50 + a, 15, w=4)
        stroke(5, 42, 42, 50 + a, 15, w=2)
        disc(50 + a, 18, 7, 7, 36)
        disc(52 + a, 16, 4, 4, 35, 14)
        glint(52 + a, 16, 8)
        bubbles(54, 37)
    elif i == 24:
        stroke(3, 40, 41, 48, 26, w=3)
        for s in (-1, 1):
            shape(38, 48 + s * 4, v - 6, 48 + s * 11, v - 11, 48 + s * 10, v - 1)
        bead(48, v - 6, 7, 7, 6, 5)
        glint(48, v - 6, 39)
    elif i == 25:
        stroke(1, 30, 26 + a, 55, 33 + b, w=4)
        stroke(5, 30, 26 + a, 55, 33 + b, w=2)
        for j in range(4):
            dot(37 + j * 4, 28 + j + b // 2, 1)
        note(48, 17 + a, 17)
        note(55, 22 - a, 22)
        mini_book(18, 37, 3)
    elif i == 27:
        shape(7, 40, 41, 45, 22, 51, 22, 56, 41)
        for j in range(2):
            box(44 - j * 2, 27 + j * 7, 9 + j * 3, 3, 22)
        tile(42, 17, 13, 8, 5)
        shape(22, 40, 18, 48, 12, 56, 18)
        glint(48, 21, 8)
        box(46 + b, 38, 13, 2, 35)
    elif i == 28:
        shape(30, 35, 28, 58, 28, 56, 33, 51, 35, 51, 38, 55, 41, 39, 41, 42, 37, 42, 34, 37, 33)
        box(38, 29, 18, 2, 48)
        gear(47, 22 + b, 4, 5)
        glint(54, 26, 5)
    elif i == 32:
        disc(53, 33, 6, 6, None)
        disc(53, 33, 4, 4, None)
        shape(7, 42, 33, 32, 26, 36, 35, 43, 39)
        bead(46, 34, 9, 7, 7, 28)
        tile(39, 25 + a, 15, 5, 39)
        disc(46, 24 + a, 2, 2, 5)
        flower(46, 34, 22)
        curl(37, 24)
    elif i == 34:
        gear(47, 32, 9, 5)
        for u in (44, 51):
            disc(u, 19 + a, 4, 3, 6, 2)
            disc(u, 19 + a, 2, 1, 26, 2)
        box(46, 21 + a, 3, 4, 3)
    elif i == 35:
        stroke(25, 51, 38, 57, 39, 60, 34 + b, 57, 32 + b, w=2)
        for u in (41, 53):
            disc(u, v - 5, 4, 4, 38)
        bead(47, v + 1, 8, 7, 19, 18)
        face(47, v + 1, 4)
        tile(42, v - 13, 11, 9, 26)
        tile(39, v - 7, 17, 3, 1)
        box(43, v - 9, 9, 2, 22)
        bow(47, v + 8, 22)


CLASSICS = (desk, tea, book, rest, shuffle)
LABELS = {"cozy": "治愈日常", "mon": "衣帽小兽", "morimens": "星海人偶"}
COZY_CAPTIONS = """暖光台灯陪你推进眼前这一步
茶汤还热，慢慢来
翻过这一页，捡到一颗星
小猫替你把云朵睡软了
洗好牌，看看下一张
等最后一滴咖啡落下
把雨声夹进书里
跟着黑猫伸个懒腰
小爪子敲出今天的第一行
风把玻璃铃轻轻拨响
让唱针再走一圈
壁炉旁留了一杯热可可
按一下，收集一颗心
新叶又长高了一点
把一团乱线慢慢理开
把镜头对准最亮的星
汤快好了，记得关小火
黄油在热吐司上慢慢化开
一粒一粒，时间有了形状
纸鹤带着思绪飞过书页
小风扇送来一阵凉意
把脸埋进柔软的云
蘑菇灯照着下一行字
给喜欢的一页贴颗心
试试右上角的那一块
小叶子排队晒太阳
剥一颗橘子，手心留着香
瓶子里藏着一片小森林
拧一圈发条，舞曲响起来
今晚住在月亮下面""".splitlines()


def render(series, i, t):
    global pen, tick, beat
    beat = t % 16
    # Sample the original clock, skipping the duplicate book pose at 22.
    tick = 23 if beat == 15 else beat * 24 // 16
    art = Image.new("P", (W, H))
    art.putpalette(PAL)
    art.info["transparency"] = 0
    pen = ImageDraw.Draw(art)
    if series == "cozy":
        if i <= 5:
            CLASSICS[i - 1]()
        else:
            cozy(i)
    elif series == "mon":
        animal(i)
    else:
        puppet(i)
    return art


def save_gif(path, frames, delays):
    # Supply one global colour table. Do not let the encoder assign a
    # different transparent index to a cropped frame.
    frames[0].save(
        path,
        save_all=True,
        append_images=frames[1:],
        duration=delays,
        palette=PAL[: 3 * len(COLORS)],
        transparency=0,
        disposal=2,
        loop=0,
        optimize=False,
    )
    elapsed = 0
    with Image.open(path) as gif:
        assert gif.is_animated and gif.n_frames == len(frames) == 16, (path, gif.n_frames)
        assert gif.info["loop"] == 0 and gif.size == frames[0].size
        assert gif.info["transparency"] == 0
        for j, expected in enumerate(frames):
            gif.seek(j)
            actual = gif.convert("RGBA")
            assert actual.tobytes() == expected.convert("RGBA").tobytes(), (path, j)
            assert gif.info["duration"] == delays[j] and gif.disposal_method == 2, (path, j)
            elapsed += gif.info["duration"]
            x, y, right, bottom = actual.getbbox()
            assert x > 0 and y >= 2 and right < gif.width and bottom < gif.height, (path, j, actual.getbbox())
    return elapsed


def generate(series, i, row):
    slug, name, *fields, scene = row.split()
    uid = f"{series}-{slug}"
    tag = LABELS[series]
    if series == "cozy":
        caption = COZY_CAPTIONS[i - 1]
        if i <= 5:
            tag = "经典"
    elif series == "mon":
        caption = (
            name
            + {
                "rest": "陪你歇一会儿",
                "deep": "陪你专心做一件事",
                "read": "陪你读下一页",
                "light": "陪你慢慢热身",
                "shuffle": "来送一张新卡",
            }[scene]
        )
    else:
        tag, motif = fields
        caption = f"{name} · {motif}"
    frames = [render(series, i, t) for t in range(16)]
    assert len({f.tobytes() for f in frames}) == 16, uid
    assert render(series, i, 16).tobytes() == frames[0].tobytes()
    delay = {"deep": 130, "light": 120, "read": 140, "rest": 160, "shuffle": 100}[scene]
    delays = [delay] * 16
    if tag == "经典":
        delay = (140, 160, 120, 210, 90)[i - 1]
        delays = [delay * (1 + j % 2) for j in range(14)] + [2 * delay, delay]
        previews = [f.resize((320, 240), Image.Resampling.NEAREST) for f in frames]
        save_gif(DOC / "gifs" / f"pixel-{slug}.gif", previews, delays)
    path = OUT / f"{uid}.gif"
    duration = save_gif(path, frames, delays)
    return dict(
        id=uid,
        title=name,
        series=series,
        seriesLabel=LABELS[series],
        scene=scene,
        caption=caption,
        filename=path.name,
        frames=len(frames),
        durationMs=duration,
        tag=tag,
    )


def sheet(items, number):
    font_path = Path("/System/Library/Fonts/Hiragino Sans GB.ttc")
    font = ImageFont.truetype(str(font_path), 19) if font_path.exists() else None
    small = ImageFont.load_default(size=16)
    page = Image.new("RGB", (1500, 64 + ((len(items) + 4) // 5) * 245), "#fff9ef")
    draw = ImageDraw.Draw(page)
    draw.text(
        (30, 22),
        f"TOUGH TRIAL     /     {items[0]['series'].upper()}     /     {number:02}",
        font=ImageFont.load_default(size=22),
        fill="#493949",
    )
    for j, item in enumerate(items):
        x, y = j % 5 * 300, 64 + j // 5 * 245
        with Image.open(OUT / item["filename"]) as gif:
            gif.seek(j % 10)
            art = gif.convert("RGBA").resize((256, 192), Image.Resampling.NEAREST)
        page.paste(art, (x + 22, y), art)
        title = item["caption"] if item["series"] == "morimens" else item["title"]
        draw.text(
            (x + 150, y + 207), title if font else item["id"], font=font or small, anchor="mm", fill="#493949"
        )
        draw.text((x + 150, y + 231), item["scene"].upper(), font=small, anchor="mm", fill="#946859")
    page.save(DOC / "sheets" / f"sheet-{number:02}-{items[0]['series']}.png")


def main():
    for folder in (OUT, DOC / "gifs", DOC / "sheets"):
        folder.mkdir(parents=True, exist_ok=True)
    items = []
    for series, rows in (("cozy", COZY), ("mon", MON), ("morimens", MORIMENS)):
        for i, row in enumerate(rows.splitlines(), 1):
            items.append(generate(series, i, row))
    counts = Counter(item["series"] for item in items)
    scenes = Counter(item["scene"] for item in items)
    assert counts == dict(cozy=30, mon=40, morimens=35)
    assert scenes["shuffle"] == 10 and all(scenes[k] >= 20 for k in ("light", "deep", "read", "rest"))
    assert len({item["id"] for item in items}) == 105
    assert {p.name for p in OUT.glob("*.gif")} == {item["filename"] for item in items}
    data = dict(version=1, pixelWidth=W, pixelHeight=H, items=items)
    (OUT / "manifest.json").write_text(
        json.dumps(data, ensure_ascii=False, indent=2) + "\n", encoding="utf-8"
    )
    total = sum(p.stat().st_size for p in OUT.iterdir() if p.is_file())
    assert total < 2_000_000, total
    for n, (start, end) in enumerate(((0, 30), (30, 50), (50, 70), (70, 90), (90, 105)), 1):
        sheet(items[start:end], n)
    print(counts, scenes, total, "bytes including manifest")


if __name__ == "__main__":
    main()
