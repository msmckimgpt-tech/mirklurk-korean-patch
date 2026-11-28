"""Build the Korean popup frames and the Korean flag frame.

The lettering below is a pixel-grid transcription of an image generated with GPT image
generation (Codex built-in image tool, 2026-11-28). The only manual change is that the
gap inside "!" is transparent so it does not read as the vowel ㅣ.

The popup animation reuses nothing from the game: the blob and scatter frames are
generated here from the lettering mask, so the repository holds no game artwork.

Usage: python -I tools/make_images.py   (writes assets/images/*.png)
"""
import math
import random
from pathlib import Path

from PIL import Image

OUT = Path(__file__).resolve().parent.parent / 'assets' / 'images'
CREAM, TAN = (244, 237, 216, 255), (189, 164, 153, 255)

SYLLABLES = [
    ["T..T.T", "C..C.C", "CCCC.C", "C..C.C", "CCCC.C", "..TT..", "..CC..", ".C..C.", "C....C"],
    ["....T.", "T...C.", "C...C.", "C...CC", "C...C.", "C...C.", "CCC.C.", "....C.", "....C."],
    ["TTTT.T.", "CCCC.C.", "...C.C.", "...C.CC", "..C..C.", ".TTTTT.", ".CCCCC.", ".C...C.", ".CCCCC."],
    ["T", "C", "C", "C", "C", "C", ".", "T", "C"],
]
FRAME_W, FRAME_H, FRAMES = 26, 16, 21
BASE_Y = 4


def word_pixels(bounce=(0, 0, 0, 0)):
    """{(x, y): colour} for the lettering, each syllable shifted vertically by bounce[i]."""
    width = sum(len(s[0]) for s in SYLLABLES) + len(SYLLABLES) - 1
    x0, pixels = (FRAME_W - width) // 2, {}
    for index, glyph in enumerate(SYLLABLES):
        for y, row in enumerate(glyph):
            for x, c in enumerate(row):
                if c != '.':
                    pixels[(x0 + x, BASE_Y + y + bounce[index])] = CREAM if c == 'C' else TAN
        x0 += len(glyph[0]) + 1
    return pixels


def frame(pixels):
    img = Image.new('RGBA', (FRAME_W, FRAME_H), (0, 0, 0, 0))
    for (x, y), colour in pixels.items():
        if 0 <= x < FRAME_W and 0 <= y < FRAME_H:
            img.putpixel((x, y), colour)
    return img


def blob(rx, ry, rng, ragged):
    cx, cy = FRAME_W / 2 - 0.5, BASE_Y + 4
    out = {}
    for y in range(FRAME_H):
        for x in range(FRAME_W):
            d = ((x - cx) / rx) ** 2 + ((y - cy) / ry) ** 2
            if d <= 1 + rng.uniform(-ragged, ragged):
                out[(x, y)] = CREAM
    return out


def scatter(pixels, spread, keep, rng):
    cx, cy = FRAME_W / 2 - 0.5, BASE_Y + 4
    out = {}
    for (x, y), colour in sorted(pixels.items()):
        if rng.random() > keep:
            continue
        angle = math.atan2(y - cy, x - cx) + rng.uniform(-0.5, 0.5)
        r = spread * rng.uniform(0.4, 1.2)
        out[(round(x + math.cos(angle) * r), round(y + math.sin(angle) * r))] = colour
    return out


def popup_frames():
    rng = random.Random(3972980)
    frames = [blob(rx, ry, rng, ragged) for rx, ry, ragged in
              [(1.2, 1.2, 0), (2.2, 2.0, .1), (2.8, 2.6, .1), (3.4, 3.0, .15), (4.6, 3.4, .15),
               (7.0, 3.6, .2), (9.0, 4.0, .35)]]
    word = word_pixels()
    # 7-9: lettering condenses out of the blob
    for keep, spread, grow in [(0.65, 2.0, 0.45), (0.85, 1.0, 0.25), (1.0, 0.0, 0.12)]:
        mix = {k: v for k, v in blob(11, 4.5, rng, .3).items() if rng.random() < grow}
        mix.update(scatter(word, spread, keep, rng))
        frames.append(mix)
    # 10-14: readable, with the same per-letter hop as the English popup
    for bounce in [(0, 0, 0, 0), (-1, 0, 0, 0), (0, -1, 0, 0), (0, 0, -1, 0), (0, 0, 0, -1)]:
        frames.append(word_pixels(bounce))
    # 15-20: breaks apart
    for spread, keep in [(0.8, 0.95), (1.6, 0.85), (3.0, 0.65), (4.5, 0.42), (6.0, 0.22), (7.5, 0.09)]:
        frames.append(scatter(word, spread, keep, rng))
    assert len(frames) == FRAMES
    return [frame(p) for p in frames]


def korean_flag(size=24):
    """Taegukgi drawn on the 24x24 square cell the other language flags use."""
    white, red, blue, black = (255, 255, 255, 255), (205, 46, 58, 255), (0, 71, 160, 255), (20, 20, 20, 255)
    img = Image.new('RGBA', (size, size), white)
    cx = cy = size / 2
    radius = 6.0
    tilt = math.atan2(2, 3)  # the flag's 2:3 diagonal
    for y in range(size):
        for x in range(size):
            votes = {red: 0, blue: 0}
            inside = 0
            for i in range(4):
                for j in range(4):
                    dx, dy = x + (i + 0.5) / 4 - cx, y + (j + 0.5) / 4 - cy
                    if dx * dx + dy * dy > radius * radius:
                        continue
                    inside += 1
                    u = dx * math.cos(tilt) + dy * math.sin(tilt)
                    v = -dx * math.sin(tilt) + dy * math.cos(tilt)
                    upper = v < 0
                    if (u + radius / 2) ** 2 + v * v < (radius / 2) ** 2:
                        upper = True            # left small circle belongs to red
                    elif (u - radius / 2) ** 2 + v * v < (radius / 2) ** 2:
                        upper = False           # right small circle belongs to blue
                    votes[red if upper else blue] += 1
            if inside >= 8:
                img.putpixel((x, y), max(votes, key=votes.get))
    # Trigrams: three bars across each diagonal; False entries are broken bars.
    trigrams = {
        (-1, -1): (True, True, True),     # geon, top left
        (1, -1): (False, True, False),    # gam, top right
        (-1, 1): (True, False, True),     # ri, bottom left
        (1, 1): (False, False, False),    # gon, bottom right
    }
    # Each bar is a 45-degree pixel run on x + y = c (top-left corner coordinates, mirrored
    # into the other corners). Two empty diagonals separate the bars so they stay readable.
    for (sx, sy), bars in trigrams.items():
        for c, solid in zip((11, 8, 5), bars):          # from the flag centre outwards
            xs = list(range((c - 4 + c % 2) // 2, (c + 4 - c % 2) // 2 + 1))
            if not solid:
                mid = len(xs) // 2
                drop = {mid} if len(xs) % 2 else {mid - 1, mid}
                xs = [v for i, v in enumerate(xs) if i not in drop]
            for x in xs:
                y = c - x
                px = x if sx < 0 else size - 1 - x
                py = y if sy < 0 else size - 1 - y
                if 0 <= px < size and 0 <= py < size:
                    img.putpixel((px, py), black)
    return img


def main():
    OUT.mkdir(parents=True, exist_ok=True)
    frames = popup_frames()
    strip = Image.new('RGBA', (FRAME_W * FRAMES, FRAME_H), (0, 0, 0, 0))
    for i, f in enumerate(frames):
        strip.paste(f, (i * FRAME_W, 0))
    strip.save(OUT / 'pop_miss_ko.png', optimize=True)
    korean_flag().save(OUT / 'flag_ko.png', optimize=True)
    print('frame', FRAME_W, FRAME_H, 'count', FRAMES)


if __name__ == '__main__':
    main()
