"""Draws the Wavi app icons: a W-shaped wave between a pale sky and deep water (PRD v1.383).

  python3 scripts/app-icon/render.py appicon   writes the Mac AppIcon.appiconset and the iPhone icon.png
  python3 scripts/app-icon/render.py OUT.png   writes one 1024 px PNG

The picture is three layers, lighter to darker from the top: pale sea mist, a teal band that is the W, near-black
water. On the Mac it lies under one slab of glass seen from above: flat in the middle, a round bevel toward the edge
that bends the picture inward (a little more for blue than for red), a thin bright lip on the lit (upper-left) edge,
a cool glow where light leaves the far edge, and a soft drop shadow. The tile follows the macOS template: 824 px
rounded square, 100 px margin, corner 185. The iPhone icon is the picture alone, cropped to the tile and full bleed:
iOS adds the mask and the glass.

The layers are drawn as SVG and rasterised with rsvg-convert (brew install librsvg); the glass is computed per pixel
at 2048 px and scaled down for antialiasing. Needs Python 3 with numpy and Pillow.
"""
import json
import math
import os
import shutil
import subprocess
import sys
import tempfile

import numpy as np
from PIL import Image, ImageDraw, ImageFilter

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))

S = 2048
K2 = S / 1024                                 # 1024-unit coordinates to render pixels

# The W's centre line, 1024 units: x, y and the length of the level handle at each extreme
W = [(20, 500, 70), (232, 350, 94), (372, 696, 68), (512, 440, 94), (652, 696, 68), (792, 350, 94), (1004, 500, 70)]
HALF = 54                                     # half the width of the W
# (offset from the centre line, gradient top, gradient bottom), back to front; SKY lies behind both
LAYERS = [(-HALF, "#537a8f", "#2f5266"), (HALF, "#181b22", "#0e0f12")]
SKY = ("#dae3e1", "#d3dddc")
BEVEL = 150                                   # glass bevel width (1024 units)
BEND = 70                                     # refraction strength (1024 units)


def centre_line():
    pts = []
    for (x1, y1, h1), (x2, y2, h2) in zip(W, W[1:]):
        for i in range(1 if pts else 0, 161):
            t = i / 160
            u = 1 - t
            pts.append((u**3 * x1 + 3 * u * u * t * (x1 + h1) + 3 * u * t * t * (x2 - h2) + t**3 * x2,
                        (u**3 + 3 * u * u * t) * y1 + (3 * u * t * t + t**3) * y2))
    return pts


def parallel(line, h):
    """The curve h units below `line` (above for h < 0); the loops of tight bends are cut away."""
    pts = np.array(line)
    step = np.gradient(pts, axis=0)
    step /= np.linalg.norm(step, axis=1, keepdims=True)
    moved = pts + h * np.stack([-step[:, 1], step[:, 0]], -1)
    keep = ((moved[:, None, :] - pts[None, :, :]) ** 2).sum(-1).min(axis=1) >= (abs(h) - 0.6) ** 2
    return moved[keep]


def path(pts):
    return "M " + " L ".join(f"{x:.1f} {y:.1f}" for x, y in pts)


def gradient(name, top, bottom):
    return (f'<linearGradient id="{name}" x1="0" y1="200" x2="0" y2="924" gradientUnits="userSpaceOnUse">'
            f'<stop offset="0" stop-color="{top}"/><stop offset="1" stop-color="{bottom}"/></linearGradient>')


def painting_svg(size, view="0 0 1024 1024"):
    line = centre_line()
    defs, body = [gradient("sky", *SKY)], []
    for i, (h, top, bottom) in enumerate(LAYERS):
        pts = parallel(line, h)
        edge = path(pts)
        area = f"{edge} L 1004 1104 L 20 1104 Z"
        defs.append(gradient(f"v{i}", top, bottom))
        # the layer in front shades the one behind it
        body.append(f'<path d="{area}" fill="#000" opacity=".36" transform="translate(0 -10)" filter="url(#sh)"/>')
        body.append(f'<path d="{area}" fill="url(#v{i})"/>')
        body.append(f'<path d="{edge}" fill="none" stroke="#3146e6" stroke-width="5" opacity=".55" '
                    'transform="translate(-3 -4)" filter="url(#fr)"/>')
        body.append(f'<path d="{edge}" fill="none" stroke="#fff" stroke-width="2.6" opacity="{0.55 + 0.1 * i:.2f}"/>')
    return (f'<svg xmlns="http://www.w3.org/2000/svg" width="{size}" height="{size}" viewBox="{view}"><defs>{"".join(defs)}'
            '<filter id="sh" x="-10%" y="-10%" width="120%" height="120%"><feGaussianBlur stdDeviation="12"/></filter>'
            '<filter id="fr" x="-10%" y="-10%" width="120%" height="120%"><feGaussianBlur stdDeviation="3"/></filter>'
            f'</defs><rect width="1024" height="1024" fill="url(#sky)"/>{"".join(body)}</svg>')


def rasterise(svg_text):
    if not shutil.which("rsvg-convert"):
        sys.exit("rsvg-convert not found: brew install librsvg")
    with tempfile.TemporaryDirectory() as tmp:
        svg, png = os.path.join(tmp, "p.svg"), os.path.join(tmp, "p.png")
        with open(svg, "w") as f:
            f.write(svg_text)
        subprocess.run(["rsvg-convert", svg, "-o", png], check=True)
        return Image.open(png).convert("RGB")


def sample(img, sx, sy):
    sx = np.clip(sx, 0, S - 1.001)
    sy = np.clip(sy, 0, S - 1.001)
    x0, y0 = sx.astype(int), sy.astype(int)
    fx, fy = sx - x0, sy - y0
    return ((img[y0, x0] * (1 - fx) + img[y0, x0 + 1] * fx) * (1 - fy)
            + (img[y0 + 1, x0] * (1 - fx) + img[y0 + 1, x0 + 1] * fx) * fy)


def render():
    lin = (np.asarray(rasterise(painting_svg(S))).astype(np.float32) / 255) ** 2.2
    yy, xx = np.mgrid[0:S, 0:S].astype(np.float32) + 0.5
    c, half, rad = S / 2, 412 * K2, 185 * K2
    qx, qy = np.abs(xx - c) - (half - rad), np.abs(yy - c) - (half - rad)
    d = np.sqrt(np.maximum(qx, 0) ** 2 + np.maximum(qy, 0) ** 2) + np.minimum(np.maximum(qx, qy), 0) - rad
    t = np.clip(-d / (BEVEL * K2), 0, 1)                 # 0 at the edge, 1 where the flat top starts
    h = np.sqrt(1 - (1 - t) ** 2) * (BEVEL * K2)         # circular bevel
    n = np.stack([-np.gradient(h, axis=1), -np.gradient(h, axis=0), np.ones_like(h)], -1)
    n /= np.linalg.norm(n, axis=-1, keepdims=True)

    # refraction: the bevel pulls the picture inward, blue a little more than red
    m0 = 1.04
    out = np.zeros((S, S, 3), np.float32)
    for ch, m in ((0, 0.98), (1, 1.0), (2, 1.03)):
        out[..., ch] = sample(lin[..., ch], c + (xx - c) / m0 - n[..., 0] * BEND * K2 * m,
                              c + (yy - c) / m0 - n[..., 1] * BEND * K2 * m)

    # reflection of a dim room with a strip light at the lower right, weighted by Fresnel
    view = np.array([0, 0, -1.0])
    refl = view - 2 * (n @ view)[..., None] * n
    strip = np.array([0.7, 0.55, 0.45]) / np.linalg.norm([0.7, 0.55, 0.45])
    env = (np.clip(((refl * strip).sum(-1) - 0.97) / 0.02, 0, 1) * 1.4 + 0.03 + 0.06 * np.clip(refl[..., 2], 0, 1))
    env = env[..., None] * np.array([1.0, 0.985, 0.96])
    fres = 0.04 + 0.96 * (1 - np.clip(n[..., 2], 0, 1)) ** 5
    out = out * (1 - fres[..., None]) + env * fres[..., None]

    # thickness: darker on the steep bevel; light from the upper left glows inside the far edge, lips the near one
    light = np.array([-0.55, -0.6, 0.58]) / np.linalg.norm([-0.55, -0.6, 0.58])
    g = -light[:2] / np.linalg.norm(light[:2])
    nxy = np.sqrt(n[..., 0] ** 2 + n[..., 1] ** 2) + 1e-6
    toward = (n[..., 0] * g[0] + n[..., 1] * g[1]) / nxy
    far, near = np.clip(toward, 0, 1), np.clip(-toward, 0, 1)
    out *= (1 - 0.5 * np.clip((1 - n[..., 2]) / 0.6, 0, 1) ** 1.5)[..., None]
    out += (np.exp(-((t - 0.12) / 0.1) ** 2) * far ** 2 * 0.5)[..., None] * np.array([0.72, 0.86, 1.0])
    out += (np.exp(-((t - 0.012) / 0.012) ** 2) * (0.12 + 0.88 * near ** 1.5) * 1.1)[..., None]
    out += (np.exp(-((t - 0.07) / 0.035) ** 2) * near ** 2 * 0.22)[..., None]
    pic = Image.fromarray((np.clip(out, 0, 1) ** (1 / 2.2) * 255).astype(np.uint8))

    # the tile's shape (drawn at 4096 for a smooth edge) and its drop shadow
    mask = Image.new("L", (S * 2, S * 2), 0)
    ImageDraw.Draw(mask).rounded_rectangle([200 * K2, 200 * K2, 1848 * K2, 1848 * K2], radius=370 * K2, fill=255)
    mask = mask.resize((S, S), Image.LANCZOS)
    shadow = Image.new("RGBA", (S, S), (0, 0, 0, 0))
    shadow.putalpha(mask.point(lambda a: int(a * 0.42)))
    shadow = shadow.transform((S, S), Image.AFFINE, (1, 0, 0, 0, 1, -20 * K2)).filter(ImageFilter.GaussianBlur(20 * K2))
    tile = pic.convert("RGBA")
    tile.putalpha(mask)
    icon = Image.alpha_composite(Image.alpha_composite(Image.new("RGBA", (S, S), (0, 0, 0, 0)), shadow), tile)
    return icon.resize((1024, 1024), Image.LANCZOS)


def write_phone_icon():
    file = os.path.join(ROOT, "ios/Wavi/Assets.xcassets/AppIcon.appiconset/icon.png")
    rasterise(painting_svg(1024, "100 100 824 824")).save(file)
    print("wrote", file)


def write_appiconset(icon):
    folder = os.path.join(ROOT, "mac/WaviMac/Assets.xcassets/AppIcon.appiconset")
    os.makedirs(folder, exist_ok=True)
    images = []
    for size in (16, 32, 128, 256, 512):
        for scale in (1, 2):
            name = f"icon_{size}x{size}{'@2x' if scale == 2 else ''}.png"
            icon.resize((size * scale, size * scale), Image.LANCZOS).save(os.path.join(folder, name))
            images.append({"filename": name, "idiom": "mac", "scale": f"{scale}x", "size": f"{size}x{size}"})
    with open(os.path.join(folder, "Contents.json"), "w") as f:
        json.dump({"images": images, "info": {"author": "xcode", "version": 1}}, f, indent=2)
        f.write("\n")
    print("wrote", folder)


if __name__ == "__main__":
    what = sys.argv[1] if len(sys.argv) > 1 else "appicon"
    if what == "appicon":
        write_appiconset(render())
        write_phone_icon()
    elif what.endswith(".png"):
        render().save(what)
        print("wrote", what)
    else:
        sys.exit(__doc__)
