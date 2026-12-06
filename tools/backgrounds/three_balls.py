#!/usr/bin/env python3
"""Chimera Modeler: a dark desktop background composed like a photograph (see `"Chimera Modeler" --guide`).

Three glass balls (rule of odds), each nestled in its own dent in a deep swell of platinum (tiles or woven strands): the big
blue one on the lower-left thirds point, an amber one up on the upper-right, a small violet one closing the triangle. Three
colours walk the eye around the picture; a light behind them throws each ball's colour forward onto the metal.

  python3 three_balls.py out.json [--variant woven|tiles]
  "Chimera Modeler" --settle out.json --part Blue --at 0.333,0.667 --part Amber --at 0.667,0.333 \\
        --part Violet --at 0.80,0.60 --on Fabric --size 3456x2234
  "Chimera Modeler" --frame out.json --size 3456x2234 --wallpaper          # check it like a photographer
  "Chimera Modeler" --capture out.png --scene out.json --size 3456x2234 --path 256 --denoise
"""
import json
import sys

# Each variant: the sheet, its metal, its surface, and the balls: name, radius, glass colour. Where each ball goes in the
# picture is given to --settle with --at (see the commands above, and LAYOUTS below).
WOVEN_H = dict(pattern="weave", lift=1.2, pitch=0.036, gap=0.667, corner=0, bevel=1.5, hole=0, thick=0.0028)   # sample H, 2026-12-06
VARIANTS = {
    "woven": dict(sheet=WOVEN_H, metal="#d6d1c9", rough=0.21, wave="swell", amp=0.17, length=1.9,
                  balls=[("Blue", 0.42, "#2f6fe0"), ("Amber", 0.27, "#e89a2c"), ("Violet", 0.18, "#b49af2")]),
    "tiles": dict(sheet=dict(pattern="tiles", lift=1.05, pitch=0.045, gap=0.14, corner=0.55, bevel=1.0, hole=0, thick=0.0055),
                  metal="#d6d1c9", rough=0.21, wave="swell", amp=0.17, length=1.9,
                  balls=[("Blue", 0.42, "#2f6fe0"), ("Amber", 0.27, "#e89a2c"), ("Violet", 0.18, "#b49af2")]),
    # the mirror of "woven": titanium, the big amber ball low on the right with ripples spreading from it, two up on the left
    "titanium-ripples": dict(sheet=WOVEN_H, metal="#c2bab2", rough=0.22, wave="ripples", amp=0.09, length=0.95,
                             balls=[("Amber", 0.40, "#e89a2c"), ("Blue", 0.25, "#2f6fe0"), ("Ice", 0.16, "#cfe6f2")]),
}
LAYOUTS = {   # --at for each ball, by variant: the main ball on a thirds point, the others closing a triangle
    "woven": "--part Blue --at 0.333,0.667 --part Amber --at 0.667,0.333 --part Violet --at 0.80,0.60",
    "tiles": "--part Blue --at 0.333,0.667 --part Amber --at 0.667,0.333 --part Violet --at 0.80,0.60",
    "titanium-ripples": "--part Amber --at 0.667,0.667 --part Blue --at 0.333,0.333 --part Ice --at 0.20,0.60",
}


def scene(v):
    sheet = v["sheet"]
    def light(name, pos, rot, size, power, kelvin=6500):
        return dict(id=name.lower(), name=name, type="area", pos=pos, rot=rot, size=size, power=power, kelvin=kelvin, cells=[4, 4], visible=True)
    fab = dict(pitch=sheet["pitch"], gap=sheet["gap"], corner=sheet["corner"], bevel=sheet["bevel"], hole=sheet["hole"],
               pattern=sheet["pattern"], lift=sheet["lift"],
               wave=v["wave"], amp=v["amp"], length=v["length"], angle=24, sag=0, sagRadius=0.5, sagAt=[0, 0])   # dents come with the balls
    parts = [dict(id="fabric", name="Fabric", type="fabric", group="Fabric", pos=[0, 0, 0], size=[5.5, sheet["thick"], 5.5],
                  color=v["metal"], blend=0, mat=dict(rough=v["rough"], metal=1), fabric=fab)]
    for name, r, col in v["balls"]:
        parts.append(dict(id=name.lower(), name=name, type="sphere", group=name, pos=[0, r + 0.3, 0], size=[r] * 3,
                          color=col, blend=0, mat=dict(rough=0, glass=1, ior=1.5)))
    return {
        "format": "chimera-sdf", "version": 1, "name": "three balls",
        "settings": dict(floor=False, env="dark", sunPower=0, skyPower=1, exposure=0.85, bounces=10, grid=False, maxSamples=1024),
        "camera": dict(pos=[0.1, 3.3, 2.7], target=[0.0, 0.0, -0.35]),
        "parts": parts,
        "lights": [light("Key", [-0.3, 2.0, -3.4], [-60, 0, 0], [1.6, 0.9], 140),        # behind the balls: their light falls forward
                   light("Fill", [2.6, 2.8, 1.8], [25, 0, -35], [1.2, 1.2], 5),
                   light("Rim", [-3.8, 0.8, 0.0], [0, 0, 72], [0.5, 2.6], 18)],
    }


if __name__ == "__main__":
    out = sys.argv[1] if len(sys.argv) > 1 else "three-balls.json"
    v = sys.argv[sys.argv.index("--variant") + 1] if "--variant" in sys.argv else "woven"
    with open(out, "w") as f:
        json.dump(scene(VARIANTS[v]), f, indent=2)
    print(LAYOUTS[v])
