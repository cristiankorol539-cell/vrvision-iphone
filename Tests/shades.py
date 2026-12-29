# Prints pictures of the simulator as a small table of shades, so that a log alone tells what can be seen.
# The picture stands, the app lies: the left eye is the upper half of the picture, turned.
import struct
import sys
import zlib


def load(path):
    data, at, packed = open(path, "rb").read(), 8, b""
    while at < len(data):
        size, kind = struct.unpack(">I4s", data[at:at + 8])
        body = data[at + 8:at + 8 + size]
        at += 12 + size
        if kind == b"IHDR":
            width, height, depth, colours = struct.unpack(">IIBB", body[:10])
        elif kind == b"IDAT":
            packed += body
    each = depth // 8
    step = {2: 3, 6: 4}[colours] * each
    raw, line, before, rows = zlib.decompress(packed), width * step, bytearray(width * step), []
    for y in range(height):
        how, now = raw[y * (line + 1)], bytearray(raw[y * (line + 1) + 1:(y + 1) * (line + 1)])
        for x in range(line):
            a, b, c = (now[x - step] if x >= step else 0), before[x], (before[x - step] if x >= step else 0)
            if how == 1:
                now[x] = (now[x] + a) & 255
            elif how == 2:
                now[x] = (now[x] + b) & 255
            elif how == 3:
                now[x] = (now[x] + (a + b) // 2) & 255
            elif how == 4:
                p = a + b - c
                best = min((abs(p - a), 0, a), (abs(p - b), 1, b), (abs(p - c), 2, c))[2]
                now[x] = (now[x] + best) & 255
        rows.append(now)
        before = now
    # x to the right, y down, as you see it in the goggles; a newer simulator gives the picture already turned
    if width > height:
        return height, width, lambda x, y: tuple(rows[y][x * step + k * each] for k in range(3))
    return width, height, lambda x, y: tuple(rows[x][(width - 1 - y) * step + k * each] for k in range(3))


for path in sys.argv[1:]:
    width, height, dot = load(path)
    print("==", path, height, "x", width)
    for y in range(24):
        print("".join("%x" % (sum(dot(int((x + 0.5) * height / 2 / 64), int((y + 0.5) * width / 24))) // 48) for x in range(64)))
