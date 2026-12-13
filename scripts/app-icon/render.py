"""Draws the Wavi app icon: the Great Wave as a dot matrix of glass beads sealed in a liquid-glass crystal.

  python3 scripts/app-icon/render.py appicon          writes mac/WaviMac/Assets.xcassets/AppIcon.appiconset (black)
  python3 scripts/app-icon/render.py black|clear OUT  writes one 1024 px PNG (clear: transparent glass, black beads)

The wave is great-wave.png, a scan of Hokusai's "Under the Wave off Kanagawa" (1831, public domain) supplied by the
author; the crop below keeps the curling wave, its claws and spray. Rendered at 2048 px and scaled down for
antialiasing. Needs Python 3 with numpy, scipy and Pillow. The tile follows the macOS template of build/icon.svg:
824 px rounded square, 100 px margin, corner 186.
"""
import json
import os
import sys

import numpy as np
from PIL import Image
from scipy import ndimage

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))

S = 2048
TILE0, TILE, RAD = 200, 1648, 372
C = S / 2
P = 17                                       # bead pitch @2x
yy, xx = np.mgrid[0:S, 0:S].astype(np.float64) + 0.5


def smoothstep(a, b, x):
    t = np.clip((x - a) / (b - a), 0, 1)
    return t * t * (3 - 2 * t)


def rounded_box_sdf(px, py, cx, cy, half, r):
    qx = np.abs(px - cx) - (half - r)
    qy = np.abs(py - cy) - (half - r)
    return np.hypot(np.maximum(qx, 0), np.maximum(qy, 0)) + np.minimum(np.maximum(qx, qy), 0) - r


def sample(m, sx, sy):
    return ndimage.map_coordinates(m, [sy - 0.5, sx - 0.5], order=1, mode="nearest")


def wave_cells():
    """Brightness of the wave per bead cell (ncol x ncol) and the grid origin."""
    rgb = np.asarray(Image.open(os.path.join(HERE, "great-wave.png")).convert("RGB").crop((0, 70, 385, 394)))
    rgb = rgb.astype(np.float64) / 255
    lum = 0.30 * rgb[..., 0] + 0.55 * rgb[..., 1] + 0.15 * rgb[..., 2]
    g = np.clip((lum - 0.10) / 0.82, 0, 1) ** 1.15
    h, w = g.shape
    gy, gx = np.mgrid[0:h, 0:w]
    # the print is cut off on the left and at the bottom: fade those edges into the dark
    g *= np.clip((h - 1 - gy) / 95, 0, 1) ** 1.3 * np.clip(gx / 75, 0, 1) ** 1.2 * np.clip((w - 1 - gx) / 45, 0, 1)
    ys, xs = np.where(g > 0.05)                      # fit what is visible, not the faded margins
    g = g[max(ys.min() - 4, 0):ys.max() + 5, max(xs.min() - 4, 0):xs.max() + 5]
    h, w = g.shape
    scale = min(TILE * 0.84 / w, TILE * 0.80 / h)
    cw, ch = int(round(w * scale)), int(round(h * scale))
    big = Image.fromarray((g * 255).astype(np.uint8)).resize((cw, ch), Image.LANCZOS)
    full = np.zeros((S, S))
    x0, y0 = int(C - cw / 2 + TILE * 0.005), int(C - ch / 2 + TILE * 0.015)
    full[y0:y0 + ch, x0:x0 + cw] = np.asarray(big) / 255.0
    g0 = C - P * np.floor((C - TILE0) / P) - P / 2   # grid aligned to the tile centre
    ncol = int((TILE0 + TILE - g0) // P) + 1
    cells = np.zeros((ncol, ncol))
    for j in range(ncol):
        ya, yb = int(g0 + j * P - P / 2), int(g0 + j * P + P / 2)
        for i in range(ncol):
            xa, xb = int(g0 + i * P - P / 2), int(g0 + i * P + P / 2)
            if ya >= 0 and xa >= 0 and yb <= S and xb <= S:
                cells[j, i] = full[ya:yb, xa:xb].mean()
    return cells, g0, ncol


def render(variant):
    """One 1024 px RGBA image of the icon; variant is 'black' (black crystal) or 'clear' (clear glass)."""
    d = rounded_box_sdf(xx, yy, C, C, TILE / 2, RAD)
    inside = np.clip(0.5 - d, 0, 1)
    cells, g0, ncol = wave_cells()

    # coverage keeps the outline, local detail keeps the claws and the flow lines
    cov = np.clip((cells - 0.06) / 0.5, 0, 1)
    detail = np.clip((cells - ndimage.gaussian_filter(cells, 2.2)) * 3.2 + 0.5, 0, 1)
    tone = np.clip((cells - 0.35) / 0.65, 0, 1) ** 2.0
    if variant == "black":
        b, k = cov * (0.10 + 0.62 * tone + 0.28 * detail), 1.02
    else:
        b, k = cov * (0.30 + 0.45 * tone + 0.25 * detail), 1.10
    radius = 0.5 * P * k * np.sqrt(np.clip(b, 0, 1))
    radius[radius < 1.8] = 0

    L = np.array([-0.42, -0.62, 0.66]); L /= np.linalg.norm(L)
    H = L + np.array([0, 0, 1.0]); H /= np.linalg.norm(H)

    def beads(sx, sy):
        """Glass beads at sample positions: white pearls in the black crystal, black pearls in clear glass."""
        gi = np.floor((sx - g0 + P / 2) / P).astype(int)
        gj = np.floor((sy - g0 + P / 2) / P).astype(int)
        ok = (gi >= 0) & (gi < ncol) & (gj >= 0) & (gj < ncol)
        r = np.where(ok, radius[np.clip(gj, 0, ncol - 1), np.clip(gi, 0, ncol - 1)], 0)
        u, v = sx - (g0 + gi * P), sy - (g0 + gj * P)
        rs = np.maximum(r, 1e-6)
        a = np.clip(r - np.hypot(u, v) + 0.5, 0, 1) * (r > 0)
        nu, nv = u / rs, v / rs
        nz = np.sqrt(np.clip(1 - nu * nu - nv * nv, 0, 1))
        diff = np.clip(nu * L[0] + nv * L[1] + nz * L[2], 0, 1)
        nh = np.clip(nu * H[0] + nv * H[1] + nz * H[2], 0, 1)
        rim = (1 - nz) ** 3
        if variant == "black":
            rgb = (np.stack([0.94, 0.97, 1.0])[:, None, None] * (0.50 + 0.62 * diff) + 1.1 * nh ** 48
                   + 0.25 * rim * np.stack([0.6, 0.8, 1.0])[:, None, None])
        else:
            rgb = (0.025 + 0.07 * diff + 0.10 * rim) * np.ones((3,) + nz.shape) + 1.25 * nh ** 90 + 0.12 * nh ** 48
        return rgb, a

    def interior(sx, sy):
        """What is inside the glass, and how opaque it is (below 1 only for clear glass)."""
        ty = np.clip((sy - TILE0) / TILE, 0, 1)
        rgb, a = beads(sx, sy)
        if variant == "black":
            top, bot = np.array([0.050, 0.050, 0.056]), np.array([0.004, 0.004, 0.005])
            bg = top[:, None, None] * (1 - ty) + bot[:, None, None] * ty
            haze = np.exp(-(((sx - C * 0.95) / (TILE * 0.45)) ** 2 + ((sy - C * 0.92) / (TILE * 0.38)) ** 2))
            bg = bg + haze * np.array([0.045, 0.047, 0.055])[:, None, None]
            return bg * (1 - a) + rgb * a, np.ones_like(sx)
        frost = 0.10 + 0.10 * (1 - ty)               # a faint white frost
        cov_ = frost * (1 - a) + a
        return (frost * (1 - a) + rgb * a) / np.maximum(cov_, 1e-6), cov_

    # the rim: a wide, gently curved bezel that refracts the inside and reflects a studio
    W = TILE * 0.12
    gy_, gx_ = np.gradient(d)
    gn = np.hypot(gx_, gy_) + 1e-9
    ox, oy = gx_ / gn, gy_ / gn
    t = np.clip(-d / W, 0, 1)
    slope = 4.0 * (1 - t) ** 2.2                     # height 1-(1-t)^3.2: no crease where it meets the face
    nn = np.sqrt(1 + slope * slope)
    nx, ny, nz = ox * slope / nn, oy * slope / nn, 1 / nn
    lam = [(1.00, 0.00, 0.00), (1.00, 0.50, 0.00), (0.90, 0.95, 0.00), (0.00, 1.00, 0.15),
           (0.00, 0.80, 1.00), (0.10, 0.10, 1.00), (0.60, 0.00, 1.00)]
    wsum = np.sum(lam, axis=0)
    n_l = len(lam)

    A = TILE * 0.055                                 # refraction, split slightly by wavelength
    refr, refr_a = np.zeros((3, S, S)), np.zeros((S, S))
    for i, w in enumerate(lam):
        kk = 0.94 + 0.12 * i / (n_l - 1)
        col, cv = interior(xx - nx * A * kk, yy - ny * A * kk)
        for c in range(3):
            refr[c] += w[c] / wsum[c] * col[c]
        refr_a += cv / n_l
    if variant == "clear":                           # thicker glass where the rim curves away
        refr_a = 1 - (1 - refr_a) * np.exp(-(1 / nz - 1) * 0.35)

    amb = 0.03 if variant == "black" else 0.25
    key_d = np.array([-0.62, -0.58, 0.52]); key_d /= np.linalg.norm(key_d)

    def env(rx, ry, rz):
        az = np.arctan2(ry, rx)
        up_left = np.clip(np.cos(az - np.arctan2(-0.78, -0.62)), 0, 1)
        down_right = np.clip(-np.cos(az - np.arctan2(-0.78, -0.62)), 0, 1)
        box = np.exp(-((ry + 0.86) / 0.05) ** 2) * smoothstep(0.55, 0.40, np.abs(rx + 0.12)) * 1.6
        ring = np.exp(-((rz + 0.55) / 0.07) ** 2) * (0.35 + 2.6 * up_left ** 2 + 1.6 * down_right ** 2)
        key = np.clip(rx * key_d[0] + ry * key_d[1] + rz * key_d[2], 0, 1) ** 90 * 5.0
        return amb + box + ring + key

    refl = np.zeros((3, S, S))                       # reflections, dispersed into thin spectral fringes
    for i, w in enumerate(lam):
        sl = slope * (0.80 + 0.40 * i / (n_l - 1))
        m = np.sqrt(1 + sl * sl)
        mx, my, mz = ox * sl / m, oy * sl / m, 1 / m
        e = env(2 * mz * mx, 2 * mz * my, 2 * mz * mz - 1)
        for c in range(3):
            refl[c] += w[c] / wsum[c] * e
    F = 0.06 + 0.94 * (1 - nz) ** 3
    lip = np.exp(-((-d - 1.6) / 1.6) ** 2)           # the very edge catches light everywhere
    facing = -(ox * 0.62 + oy * 0.78)
    lipw = 0.25 + 0.75 * np.clip(facing, 0, 1) ** 2 + 0.45 * np.clip(-facing, 0, 1) ** 2

    if variant == "clear":
        prem = refr * refr_a[None] * (1 - F[None]) + refl * F[None] + lip * lipw * 0.9
        alpha = np.clip(refr_a * (1 - F) + np.clip(refl.max(0) * F, 0, 1) + lip * lipw * 0.9, 0, 1)
        img = prem / np.maximum(alpha[None], 1e-6)
    else:
        img = refr * (1 - F[None]) + refl * F[None] + lip * lipw * 0.9
        alpha = np.ones((S, S))
    img = np.clip(img, 0, None)
    img = np.where(img < 0.8, img, 0.8 + 0.2 * (1 - np.exp(-(img - 0.8) / 0.2)))   # soft shoulder above 0.8
    out = np.concatenate([np.transpose(np.clip(img, 0, 1), (1, 2, 0)), (alpha * inside)[..., None]], axis=-1)
    return Image.fromarray((out * 255).astype(np.uint8), "RGBA").resize((1024, 1024), Image.LANCZOS)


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
        write_appiconset(render("black"))
    elif what in ("black", "clear") and len(sys.argv) > 2:
        render(what).save(sys.argv[2])
        print("wrote", sys.argv[2])
    else:
        sys.exit(__doc__)
