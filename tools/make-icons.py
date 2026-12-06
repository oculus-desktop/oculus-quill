#!/usr/bin/env python3
"""Writes the hand-tuned small app icons (data/icons/{16,24,32,48,64}.svg).

The 128px master (data/icons/128.svg) is drawn by hand. Scaling it down makes mush, so each
small size drops detail, snaps to the pixel grid and trades the soft shadow for a hairline edge,
as the elementary icon guidelines ask. Colours are the Blueberry family.
"""
import os

OUT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "data", "icons")

DEFS = """  <defs>
    <linearGradient id="paper" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="#ffffff"/><stop offset="1" stop-color="#e4eaf4"/></linearGradient>
    <linearGradient id="blue" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="#4a7bd0"/><stop offset="1" stop-color="#185abd"/></linearGradient>
    <linearGradient id="quill" x1="0" y1="0" x2="1" y2="1"><stop offset="0" stop-color="#6c9bd6"/><stop offset="1" stop-color="#2b579a"/></linearGradient>
%s  </defs>
"""
SHADOW = """    <filter id="shadow" x="-20%" y="-10%" width="140%" height="130%"><feGaussianBlur in="SourceAlpha" stdDeviation="{blur}"/><feOffset dy="{dy}"/><feComponentTransfer><feFuncA type="linear" slope=".35"/></feComponentTransfer><feMerge><feMergeNode/><feMergeNode in="SourceGraphic"/></feMerge></filter>
"""

def feather(x, y, rot, s, nib=True):
    parts = [
        f'  <g transform="translate({x} {y}) rotate({rot}) scale({s})">',
        '    <path d="M0-52C20-40 26-14 14 10 8 18 3 22 0 24-3 22-9 18-13 12-22-6-16-36 0-52z" fill="url(#quill)"/>',
        '    <path d="M0-52C-4-30-4-6 0 24" fill="none" stroke="#fff" stroke-opacity=".75" stroke-width="%s"/>' % (2 if s < .5 else 2),
    ]
    if nib:
        parts.append('    <path d="M-1 24h2l1 22-2 12-2-12z" fill="#185abd"/>')
    parts.append("  </g>")
    return "\n".join(parts)

def svg(size, body, shadow=None):
    extra = SHADOW.format(blur=shadow[0], dy=shadow[1]) if shadow else ""
    defs = DEFS % extra
    return (f'<?xml version="1.0" encoding="UTF-8"?>\n<svg xmlns="http://www.w3.org/2000/svg" width="{size}" height="{size}" viewBox="0 0 {size} {size}">\n'
            f'{defs}{body}\n</svg>\n')

def paper(x, y, w, h, r, fold, edge):
    """Sheet with a folded top-right corner; `edge` is a hairline outline."""
    x2, y2 = x + w, y + h
    d = f"M{x+r} {y}h{w-r-fold}l{fold} {fold}v{h-fold-r}a{r} {r} 0 0 1-{r} {r}H{x+r}a{r} {r} 0 0 1-{r}-{r}V{y+r}a{r} {r} 0 0 1 {r}-{r}z"
    return (f'  <path d="{d}" fill="url(#paper)" stroke="#000" stroke-opacity="{edge}" stroke-width="1" paint-order="stroke"/>\n'
            f'  <path d="M{x+w-fold} {y}v{fold-1}a1 1 0 0 0 1 1h{fold-1}z" fill="#c3d2ea"/>')

def rect(x, y, w, h, rx, fill):
    return f'  <rect x="{x}" y="{y}" width="{w}" height="{h}" rx="{rx}" fill="{fill}"/>'

ICONS = {}

# 64: the master's shape with fewer, bolder lines.
ICONS[64] = svg(64,
    '  <g filter="url(#shadow)">\n' + paper(11, 5, 41, 54, 3, 13, 0) + '\n  </g>\n'
    + rect(17, 24, 20, 5, 2, "url(#blue)") + '\n'
    + '  <g fill="#9fb2d3">\n' + rect(17, 33, 29, 3, 1.5, "#9fb2d3") + "\n" + rect(17, 39, 25, 3, 1.5, "#9fb2d3") + "\n" + rect(17, 45, 16, 3, 1.5, "#9fb2d3") + "\n  </g>\n"
    + feather(44, 39, 40, .42),
    shadow=(1.5, 1.5))

ICONS[48] = svg(48,
    '  <g filter="url(#shadow)">\n' + paper(8, 4, 31, 40, 2.5, 10, 0) + '\n  </g>\n'
    + rect(12, 18, 15, 4, 1.5, "url(#blue)") + '\n'
    + rect(12, 25, 22, 2.5, 1.25, "#9fb2d3") + "\n" + rect(12, 30, 18, 2.5, 1.25, "#9fb2d3") + "\n"
    + feather(33, 30, 40, .32),
    shadow=(1, 1))

ICONS[32] = svg(32,
    paper(6, 2.5, 20, 27, 2, 7, 0.28) + "\n"
    + rect(9, 11, 9, 3, 1, "url(#blue)") + "\n"
    + rect(9, 16.5, 14, 2, 1, "#9fb2d3") + "\n" + rect(9, 20.5, 10, 2, 1, "#9fb2d3") + "\n"
    + feather(22, 20.5, 40, .21, nib=True))

ICONS[24] = svg(24,
    paper(4.5, 1.5, 15, 21, 1.5, 5, 0.3) + "\n"
    + rect(7, 8, 7, 2.5, .75, "url(#blue)") + "\n"
    + rect(7, 12.5, 9, 1.5, .75, "#9fb2d3") + "\n"
    + feather(16.5, 16, 40, .17, nib=True))

ICONS[16] = svg(16,
    paper(3.5, 1.5, 9, 13, 1, 3, 0.35) + "\n"
    + rect(5, 5, 4, 2, .5, "url(#blue)") + "\n"
    + rect(5, 8.5, 5, 1, .5, "#9fb2d3") + "\n"
    + feather(11, 10.5, 40, .12, nib=True))

for size, text in ICONS.items():
    with open(os.path.join(OUT, f"{size}.svg"), "w") as f:
        f.write(text)
    print("wrote", size)
