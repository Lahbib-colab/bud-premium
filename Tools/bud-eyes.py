#!/usr/bin/env python3
"""Repère les yeux ouverts de chaque expression (Art/budx-*.png) pour le
clignement de l'habillage Animé : Art/budx-eyes.json.

Un œil ouvert est une tache sombre, ronde ou ovale, dans la zone du visage,
par paire, à la même hauteur. Les yeux fermés en arc (rire, endormi…), les
spirales, les cœurs et les lunettes n'en donnent pas : ces poses ne clignent
pas, ce qui est juste. Pour chaque œil : son ellipse (pixels de la toile
240 × 240, Y vers le bas) et la couleur de la peau autour, pour la paupière.
"""
import json, glob, os, sys
import numpy as np
from PIL import Image
from scipy import ndimage

art = sys.argv[1] if len(sys.argv) > 1 else os.path.join(os.path.dirname(__file__), "..", "Art")
out = {}
for path in sorted(glob.glob(os.path.join(art, "budx-*.png"))):
    name = os.path.basename(path)[5:-4]
    a = np.asarray(Image.open(path).convert("RGBA")).astype(float)
    rgb, al = a[..., :3], a[..., 3]
    lum = rgb @ [0.3, 0.59, 0.11]
    dark = (lum < 70) & (al > 200)
    dark[:, :60] = False; dark[:, 180:] = False; dark[:70, :] = False; dark[150:, :] = False
    lab, n = ndimage.label(dark)
    blobs = []
    for i in range(1, n + 1):
        ys, xs = np.where(lab == i)
        area = len(ys)
        if area < 30 or area > 500: continue
        w, h = xs.max() - xs.min() + 1, ys.max() - ys.min() + 1
        fill = area / (w * h)
        if h < w * 1.05 or fill < 0.5: continue      # arcs, traits, spirales : non
        blobs.append(dict(cx=float(xs.mean()), cy=float(ys.mean()), w=float(w), h=float(h), area=area))
    # Une paire : même hauteur, écart plausible.
    pair = None
    for i in range(len(blobs)):
        for j in range(i + 1, len(blobs)):
            p, q = blobs[i], blobs[j]
            if abs(p["cy"] - q["cy"]) < 8 and 18 < abs(p["cx"] - q["cx"]) < 70 and abs(p["area"] - q["area"]) < 0.6 * max(p["area"], q["area"]):
                if pair is None or p["area"] + q["area"] > sum(b["area"] for b in pair): pair = (p, q)
    if not pair: continue
    eyes = []
    for b in sorted(pair, key=lambda b: b["cx"]):
        rx, ry = b["w"] / 2 + 1.5, b["h"] / 2 + 1.5
        # La peau : un anneau juste au-dessus de l'œil.
        yy, xx = np.mgrid[0:240, 0:240]
        d = ((xx - b["cx"]) / rx) ** 2 + ((yy - b["cy"]) / ry) ** 2
        ring = (d > 2.2) & (d < 4.5) & (yy < b["cy"]) & (al > 240) & (lum > 150)
        col = rgb[ring].mean(axis=0) / 255 if ring.any() else np.array([0.93, 0.93, 0.95])
        eyes.append(dict(x=round(b["cx"], 1), y=round(b["cy"], 1), rx=round(rx, 1), ry=round(ry, 1),
                         skin=[round(float(c), 3) for c in col]))
    out[name] = eyes
json.dump(out, open(os.path.join(art, "budx-eyes.json"), "w"), ensure_ascii=False, indent=1)
print(len(out), "poses qui clignent :", ", ".join(sorted(out)))
