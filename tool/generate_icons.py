import io
import sys
from pathlib import Path

import cairosvg
from PIL import Image

ROOT = Path(__file__).resolve().parent.parent

TEAL_LIGHT = "#2EC4B0"
TEAL_DARK = "#0B5F58"
RECORD = "#FF5A4F"


def rounded_rect(x, y, w, h, r):
    return (
        f"M {x + r} {y} H {x + w - r} A {r} {r} 0 0 1 {x + w} {y + r} V {y + h - r} "
        f"A {r} {r} 0 0 1 {x + w - r} {y + h} H {x + r} A {r} {r} 0 0 1 {x} {y + h - r} "
        f"V {y + r} A {r} {r} 0 0 1 {x + r} {y} Z"
    )


def glyph(fill, dot=True, scale=1.0):
    t = f'translate(512 512) scale({scale}) translate(-512 -506)'
    capsule = rounded_rect(392, 196, 240, 368, 120)
    for cx, h in ((424, 70), (468, 150), (512, 230), (556, 150), (600, 70)):
        capsule += " " + rounded_rect(cx - 14, 380 - h / 2, 28, h, 14)
    dot_svg = (
        f'<circle cx="704" cy="246" r="44" fill="{RECORD}"/>'
        if dot
        else ""
    )
    return f'''
  <g transform="{t}">
    <path d="{capsule}" fill="{fill}" fill-rule="evenodd"/>
    <path d="M 306 452 A 206 206 0 0 0 718 452" fill="none" stroke="{fill}" stroke-width="46" stroke-linecap="round"/>
    <line x1="512" y1="660" x2="512" y2="786" stroke="{fill}" stroke-width="46" stroke-linecap="round"/>
    <line x1="420" y1="800" x2="604" y2="800" stroke="{fill}" stroke-width="46" stroke-linecap="round"/>
    {dot_svg}
  </g>'''


def background(shape):
    grad = f'''
  <linearGradient id="bg" x1="0" y1="0" x2="1" y2="1">
    <stop offset="0" stop-color="{TEAL_LIGHT}"/>
    <stop offset="1" stop-color="{TEAL_DARK}"/>
  </linearGradient>'''
    if shape == "square":
        body = '<rect width="1024" height="1024" fill="url(#bg)"/>'
    else:
        body = '<rect x="64" y="64" width="896" height="896" rx="200" fill="url(#bg)"/>'
    return grad, body


def svg(shape="rounded", glyph_fill="white", dot=True, scale=0.86, bg=True):
    defs, body = background(shape) if bg else ("", "")
    return f'''<svg xmlns="http://www.w3.org/2000/svg" width="1024" height="1024" viewBox="0 0 1024 1024">
  <defs>{defs}</defs>
  {body}
  {glyph(glyph_fill, dot, scale)}
</svg>
'''


def render(source, size):
    png = cairosvg.svg2png(bytestring=source.encode(), output_width=size, output_height=size)
    return Image.open(io.BytesIO(png)).convert("RGBA")


def save(image, path):
    path.parent.mkdir(parents=True, exist_ok=True)
    image.save(path, optimize=True)


def main():
    logo = svg()
    full_square = svg(shape="square")
    foreground = svg(bg=False, scale=0.72)
    monochrome = svg(bg=False, scale=0.72, dot=False)

    (ROOT / "assets/branding/revoice_logo.svg").write_text(logo)
    save(render(logo, 512), ROOT / "assets/branding/revoice_logo.png")
    save(render(logo, 1024), ROOT / "assets/branding/revoice_logo_1024.png")
    save(render(full_square, 512), ROOT / "assets/branding/revoice_play_store_512.png")

    res = ROOT / "android/app/src/main/res"
    for density, factor in (("mdpi", 1), ("hdpi", 1.5), ("xhdpi", 2), ("xxhdpi", 3), ("xxxhdpi", 4)):
        save(render(svg(scale=0.9), int(48 * factor)), res / f"mipmap-{density}/ic_launcher.png")
        save(render(foreground, int(108 * factor)), res / f"mipmap-{density}/ic_launcher_foreground.png")
        save(render(monochrome, int(108 * factor)), res / f"mipmap-{density}/ic_launcher_monochrome.png")

    save(render(logo, 256), ROOT / "linux/runner/resources/revoice.png")

    ico_sizes = [16, 24, 32, 48, 64, 128, 256]
    base = render(logo, 256)
    base.save(ROOT / "windows/runner/resources/app_icon.ico", sizes=[(s, s) for s in ico_sizes])
    return 0


if __name__ == "__main__":
    sys.exit(main())
