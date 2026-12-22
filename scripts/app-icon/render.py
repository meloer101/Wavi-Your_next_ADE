"""Draws the Wavi app icons: a W-shaped wave between a sky and deep water, in four colour schemes (PRD v1.386).

  python3 scripts/app-icon/render.py appicon          writes every icon the Mac and the iPhone apps carry
  python3 scripts/app-icon/render.py OUT.png [scheme] writes one 1024 px Mac PNG

The picture is three layers from the top: the sky, a band that is the W, the water. The water's three upward points are
domes, so it reads as water. On the Mac the picture lies under one slab of glass seen from above: flat in the middle, a
round bevel toward the edge that bends the picture inward (a little more for blue than for red), a thin bright lip on
the lit (upper-left) edge, a cool glow where light leaves the far edge, and a soft drop shadow. The tile follows the
macOS template: 824 px rounded square, 100 px margin, corner 185. The iPhone icon is the picture alone, cropped to the
tile and full bleed: iOS adds the mask and the glass.

The layers are drawn as SVG and rasterised with rsvg-convert (brew install librsvg); the glass is computed per pixel
at 2048 px and scaled down for antialiasing. Needs Python 3 with numpy and Pillow.
"""
import json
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
DOME = 46                                     # half width of the domes at the water's upward points
# scheme: sky, W and water (gradient top, gradient bottom) and the colour that fringes their edges. The first is the
# icon the bundles carry; the names are the apps' raw values (AppIconStyle on the Mac, AppIconChoice on the iPhone).
SCHEMES = {
    "sunset": (("#ff4f7b", "#ff9a3c"), ("#fff8e6", "#ffdf9e"), ("#5a22a8", "#220c52"), "#ffb36b"),
    "aurora": (("#3a17b8", "#8a3dff"), ("#8dffd2", "#22cfff"), ("#101a5c", "#060a2b"), "#7de8ff"),
    "lagoon": (("#27b9ff", "#8ff0ff"), ("#ffffff", "#f1fbff"), ("#1e55ff", "#0a1d9e"), "#5ad8ff"),
    "neon": (("#ff1f8f", "#b315c9"), ("#fff23d", "#ffa92b"), ("#2b1ee6", "#12086b"), "#ff7ae0"),
}
DEFAULT = "sunset"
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


def domed(pts, half=DOME, step=0.5):
    """Turns each upward point of a layer's top edge into a dome of half width `half`, at the same height."""
    x = np.arange(pts[0, 0], pts[-1, 0], step)
    f = np.interp(x, pts[:, 0], pts[:, 1])
    reach = int(40 / step)
    tips = [i for i in range(2, len(x) - 2)
            if f[i] < f[i - 2] and f[i] <= f[i + 2] and f[i] == f[max(i - reach, 0):i + reach].min()]
    tips = [t for k, t in enumerate(tips) if not k or x[t] - x[tips[k - 1]] > 100]
    out = np.stack([x, f], -1)
    t = np.linspace(0, 1, 80)[:, None]
    bezier = lambda p: (1 - t)**3 * p[0] + 3 * (1 - t)**2 * t * p[1] + 3 * (1 - t) * t**2 * p[2] + t**3 * p[3]
    for i in reversed(tips):
        apex = out[np.abs(out[:, 0] - x[i]).argmin()].copy()
        sides = []
        for sign in (-1, 1):
            j = np.abs(out[:, 0] - (apex[0] + sign * half)).argmin()
            tangent = out[j + 6 * sign] - out[j]            # pointing away from the tip
            tangent /= np.linalg.norm(tangent)
            start = out[j].copy()
            sides.append((j, bezier([start, start - tangent * (start[1] - apex[1]) * 0.55,
                                     apex + (sign * half * 0.62, 0), apex])))
        (left_at, left), (right_at, right) = sides
        out = np.concatenate([out[:left_at], left, right[::-1][1:], out[right_at + 1:]])
    return out


def path(pts):
    return "M " + " L ".join(f"{x:.1f} {y:.1f}" for x, y in pts)


def gradient(name, top, bottom):
    return (f'<linearGradient id="{name}" x1="0" y1="200" x2="0" y2="924" gradientUnits="userSpaceOnUse">'
            f'<stop offset="0" stop-color="{top}"/><stop offset="1" stop-color="{bottom}"/></linearGradient>')


def painting_svg(size, scheme, view="0 0 1024 1024"):
    sky, band, water, fringe = SCHEMES[scheme]
    line = centre_line()
    defs, body = [gradient("sky", *sky)], []
    layers = ((parallel(line, -HALF), band), (domed(parallel(line, HALF)), water))
    for i, (pts, (top, bottom)) in enumerate(layers):
        edge = path(pts)
        area = f"{edge} L 1004 1104 L 20 1104 Z"
        defs.append(gradient(f"v{i}", top, bottom))
        # the layer in front shades the one behind it
        body.append(f'<path d="{area}" fill="#000" opacity=".2" transform="translate(0 -10)" filter="url(#sh)"/>')
        body.append(f'<path d="{area}" fill="url(#v{i})"/>')
        body.append(f'<path d="{edge}" fill="none" stroke="{fringe}" stroke-width="5" opacity=".55" '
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


def render(scheme):
    lin = (np.asarray(rasterise(painting_svg(S, scheme))).astype(np.float32) / 255) ** 2.2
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


def write_set(catalog, folder, files, images):
    """One asset catalog entry: its PNGs ({name: image}) and its Contents.json."""
    path = os.path.join(ROOT, catalog, folder)
    os.makedirs(path, exist_ok=True)
    for name, image in files.items():
        image.save(os.path.join(path, name))
    with open(os.path.join(path, "Contents.json"), "w") as f:
        json.dump({"images": images, "info": {"author": "xcode", "version": 1}}, f, indent=2)
        f.write("\n")


def write_icons():
    mac, phone = "mac/WaviMac/Assets.xcassets", "ios/Wavi/Assets.xcassets"
    sized = lambda image, px: image.resize((px, px), Image.LANCZOS)
    for scheme in SCHEMES:
        name = scheme.capitalize()
        icon = render(scheme)
        flat = rasterise(painting_svg(1024, scheme, "100 100 824 824"))
        # The Dock draws this one while the app runs, and 设置 · 外观 shows it small.
        write_set(mac, f"AppIcon{name}.imageset", {"icon.png": sized(icon, 512)},
                  [{"filename": "icon.png", "idiom": "universal"}])
        write_set(phone, f"AppIconThumb{name}.imageset", {"icon.png": sized(flat, 180)},
                  [{"filename": "icon.png", "idiom": "universal"}])
        write_set(phone, "AppIcon.appiconset" if scheme == DEFAULT else f"AppIcon{name}.appiconset", {"icon.png": flat},
                  [{"filename": "icon.png", "idiom": "universal", "platform": "ios", "size": "1024x1024"}])
        if scheme == DEFAULT:
            files, images = {}, []
            for size in (16, 32, 128, 256, 512):
                for scale in (1, 2):
                    file = f"icon_{size}x{size}{'@2x' if scale == 2 else ''}.png"
                    files[file] = sized(icon, size * scale)
                    images.append({"filename": file, "idiom": "mac", "scale": f"{scale}x", "size": f"{size}x{size}"})
            write_set(mac, "AppIcon.appiconset", files, images)
        print("wrote", scheme)


if __name__ == "__main__":
    what = sys.argv[1] if len(sys.argv) > 1 else "appicon"
    if what == "appicon":
        write_icons()
    elif what.endswith(".png"):
        render(sys.argv[2] if len(sys.argv) > 2 else DEFAULT).save(what)
        print("wrote", what)
    else:
        sys.exit(__doc__)
