#!/usr/bin/env python3
"""Chimera Modeler: one desktop background per monitor, each composed for its own shape (2026-12-06).

  vertical 1080 x 1920, a vertical 24": Blob David in low-key light, black around him (code sits on top of it)
  above  1920 x 1080, the 24" above the Mac: a stone gate in the sea at sundown, the sun setting through it on the right
         third, the horizon on the lower third, a violet sky with thin cloud
  mac    3456 x 2234, the laptop: the forested island in the last of the sun, the peak on the left third (the desktop
         icons are down the right, the Dock along the bottom)

Writes three scenes from scenes already made in the app (their paths are arguments, so nothing private is in here):
  python3 three_desks.py OUTDIR --david blob-david.json --ocean ocean-golden.json --island terrain-forest.json
then each is rendered at its monitor's own size:
  "Chimera Modeler" --capture vertical.png --scene OUTDIR/desk-vertical.json --size 1080x1920 --path 256 --denoise --gentle
Every number is metres, degrees, watts or kelvin. A light shines along its rotation applied to straight down; aim()
turns a direction into that rotation (X then Z, Y = 0)."""
import copy
import json
import math
import sys


def aim(frm, to):
    d = [to[i] - frm[i] for i in range(3)]
    n = math.sqrt(sum(v * v for v in d))
    dx, dy, dz = (v / n for v in d)
    z = math.asin(max(-1.0, min(1.0, dx)))               # R (0,-1,0) = (sin z, -cos x cos z, -sin x cos z)
    x = math.atan2(-dz, -dy)
    return [round(math.degrees(x), 3), 0, round(math.degrees(z), 3)]


def look(pos, az, el, dist=100.0):
    """a camera target: from pos, toward azimuth az (0 = +z, 90 = +x), el degrees up"""
    a, e = math.radians(az), math.radians(el)
    return [round(pos[0] + dist * math.sin(a) * math.cos(e), 4), round(pos[1] + dist * math.sin(e), 4),
            round(pos[2] + dist * math.cos(a) * math.cos(e), 4)]


def area(name, pos, to, size, power, kelvin, visible=False):
    return dict(id=name.lower(), name=name, type="area", pos=pos, rot=aim(pos, to), size=size, power=power,
                kelvin=kelvin, cells=[4, 4], visible=visible)


def vertical(david):
    s = copy.deepcopy(david)
    s["name"] = "desk vertical: David in low-key light"
    st = s["settings"]
    st.update(env="dark", sunPower=0, skyPower=0, ao=True, shadows=True, floor=True, floorColor="#141416", floorY=0,
              exposure=1.0, bounces=6, haze=0, maxSamples=1024)
    c = [0, 1.15, 0]                                     # the figure's middle (plinth 0 to 0.34, the head at 2.06)
    s["lights"] = [
        area("Key", [-2.4, 3.2, -0.2], [0, 1.45, 0], [0.9, 0.9], 170, 3300),     # warm, high, from the side: half of him lit
        area("Rim", [1.45, 2.2, -1.6], [0, 1.35, 0.05], [0.35, 1.8], 180, 8000),  # cold, behind right: the edge
        area("Fill", [2.2, 1.4, 2.4], [0, 1.1, 0], [1.2, 1.2], 4, 5200),          # barely there: the shadows not quite black
    ]
    # a 1080 x 1920 frame at 30 degrees: the plinth's foot at 0.92 of the height, the head near 0.18
    s["camera"] = dict(pos=[2.55, 1.62, 4.45], target=[0, 1.17, 0], fov=30)
    return s


def above(ocean):
    s = copy.deepcopy(ocean)
    s["name"] = "desk above: a stone gate in the sea at sundown"
    s["parts"] = [p for p in s["parts"] if p["name"] != "rock"]       # the gate: two columns and a lintel
    st = s["settings"]
    st.update(lightAz=250, lightEl=3.5, sunColor="#ffb070", sunSize=0.9, clouds=0.6, cloudSize=1.2, haze=0.0015,
              hazeColor="#e8a880", waterWind=6, waterChop=0.7, waterFoam=0.2, waterColor="#08303c")
    pos = [0, 2.6, 0]
    # 16:9 at 40 degrees: the sun on the right third is 12.2 degrees right of centre (camera azimuth = the sun's + 12.2), and
    # looking 6.9 degrees up puts the horizon on the lower third
    s["camera"] = dict(pos=pos, target=look(pos, 250 + 12.2, 6.9))
    return s


def mac(island):
    s = copy.deepcopy(island)
    s["name"] = "desk mac: the forested island at sundown"
    st = s["settings"]
    # the sun low on the right, sitting on the horizon (its glitter runs down the right half, under the icons)
    st.update(lightAz=205, lightEl=3, sunColor="#ffc890", haze=0.0008, hazeColor="#e6c8a8", clouds=0.3)
    pos = [78, 30, 84]
    to = [0, 6, 0]
    d = [to[i] - pos[i] for i in range(3)]
    az = math.degrees(math.atan2(d[0], d[2]))
    el = math.degrees(math.atan2(d[1], math.hypot(d[0], d[2])))
    # 3456 x 2234 (1.547) at 40 degrees: turned 12 degrees (a higher azimuth is LEFT in the picture: the view's right is
    # its azimuth minus 90; found by test renders after the first try went the wrong way), the island on the left third
    s["camera"] = dict(pos=pos, target=look(pos, az - 12, el - 1, math.dist(pos, to)))
    return s


if __name__ == "__main__":
    out = sys.argv[1]
    arg = lambda k: sys.argv[sys.argv.index(k) + 1]
    load = lambda p: json.load(open(p))
    for name, scene in [("desk-vertical", vertical(load(arg("--david")))), ("desk-above", above(load(arg("--ocean")))),
                        ("desk-mac", mac(load(arg("--island"))))]:
        with open(f"{out}/{name}.json", "w") as f:
            json.dump(scene, f, indent=1)
        print(f"{out}/{name}.json")
