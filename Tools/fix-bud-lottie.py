#!/usr/bin/env python3
"""Corrige les animations BUD du kit Lottie (Art/bud_*.json), une fois.

Deux défauts du kit, constatés au rendu :
  1. L'ordre des calques est inversé. En Lottie, le premier calque du
     tableau est au-dessus ; le kit les range du fond vers l'avant. Le
     corps recouvrait donc les yeux, la bouche et les joues : BUD
     apparaissait sans visage, dans n'importe quel lecteur Lottie.
     → ordre retourné, l'ombre au sol restant tout au fond.
  2. Dans bud_idle.json, le tracé du sourire est en coordonnées
     absolues (x de 282 à 318) alors que son calque est déjà placé en
     x = 300 : le sourire était dessiné hors du personnage.
     → tracé ramené en coordonnées locales (−18 à 18), comme les autres.

Le script ne touche qu'à des fichiers dans l'état d'origine du kit : un
fichier déjà corrigé (ombre au sol en dernier) est laissé tel quel.
"""
import json, glob, os, sys

art = sys.argv[1] if len(sys.argv) > 1 else os.path.join(os.path.dirname(__file__), "..", "Art")
for path in sorted(glob.glob(os.path.join(art, "bud_*.json"))):
    d = json.load(open(path))
    layers = d["layers"]
    if layers[-1].get("nm") == "Ground shadow" and layers[0].get("nm") != "Foot":
        print("déjà corrigé :", os.path.basename(path)); continue
    shadow = [l for l in layers if l.get("nm") == "Ground shadow"]
    others = [l for l in layers if l.get("nm") != "Ground shadow"]
    d["layers"] = list(reversed(others)) + shadow
    for l in d["layers"]:
        if l.get("nm") == "Smile":
            for s in l.get("shapes", []):
                if s.get("ty") == "sh" and s["ks"].get("a") == 0:
                    v = s["ks"]["k"]["v"]
                    px = l["ks"]["p"]["k"][0]
                    if max(abs(p[0]) for p in v) > 100:
                        s["ks"]["k"]["v"] = [[p[0] - px, p[1]] for p in v]
    json.dump(d, open(path, "w"), separators=(",", ":"))
    print("corrigé :", os.path.basename(path), [l["nm"] for l in d["layers"]][:3], "…")
