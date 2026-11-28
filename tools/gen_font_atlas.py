"""Galmuri11.bdf -> atlas PNG + glyph TSV with the glyphs fnt_gui lacks. Contains no game data.

Usage: python -I tools/gen_font_atlas.py Galmuri11.bdf assets/font/hangul.png assets/font/hangul.tsv
TSV columns: codepoint, x, y, width, height, advance, offset.
The top TOP rows stay empty so the installer can composite the original fnt_gui region there.
"""
import re
import sys

from PIL import Image

src, outpng, outtsv = sys.argv[1:4]
BASE, CH, W, TOP, PAD = 14, 17, 2048, 130, 2
# Punctuation used by the Korean text that the original font does not have.
EXTRA = {0x2014, 0x2018, 0x2019, 0x201C, 0x201D, 0x2026, 0x2009, 0x00B7, 0x00D7, 0x2192}

glyphs = {}
for block in open(src, encoding='utf-8').read().split('STARTCHAR')[1:]:
    code = int(re.search(r'ENCODING (-?\d+)', block)[1])
    if not (0xAC00 <= code <= 0xD7A3 or 0x3131 <= code <= 0x318E or code in EXTRA):
        continue
    advance = int(re.search(r'DWIDTH (\d+)', block)[1])
    w, h, ox, oy = map(int, re.search(r'BBX (\d+) (\d+) (-?\d+) (-?\d+)', block).groups())
    glyphs[code] = (advance, w, h, ox, oy, block.split('BITMAP')[1].split('ENDCHAR')[0].split())

img = Image.new('RGBA', (W, 2048), (0, 0, 0, 0))
px = img.load()
x, y, rows, clipped = PAD, TOP, [], set()
for code in sorted(glyphs):
    advance, w, h, ox, oy, bitmap = glyphs[code]
    cell = max(w, 1)
    if x + cell + PAD > W:
        x, y = PAD, y + CH + PAD
    assert y + CH <= 2048
    for j, row in enumerate(bitmap):
        value, bits = int(row, 16), len(row) * 4
        for i in range(w):
            if value >> (bits - 1 - i) & 1:
                yy = BASE - oy - h + j
                if 0 <= yy < CH:
                    px[x + i, y + yy] = (255, 255, 255, 255)
                else:
                    clipped.add(code)
    rows.append((code, x, y, cell, CH, advance, ox))
    x += cell + PAD
img.save(outpng, optimize=True)
with open(outtsv, 'w', newline='\n') as out:
    out.write(''.join('\t'.join(map(str, r)) + '\n' for r in rows))
missing = sorted(EXTRA - set(glyphs))
print('glyphs', len(rows), 'bottom', y + CH, 'clipped', sorted(clipped), 'extra missing', [hex(c) for c in missing])
