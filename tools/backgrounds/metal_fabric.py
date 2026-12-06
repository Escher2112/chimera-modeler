#!/usr/bin/env python3
"""Chimera Modeler: a dark desktop background. A sheet of soft platinum tiles riding a slow swell, black between the
tiles, and a blue glass ball sitting in a dent in it, lit by a big soft panel behind the ball (its light comes through
the ball and lands focused on the metal in front of it) and two dim panels for the tiles' shapes.

Writes the scene file; the app does the rest:
  python3 metal_fabric.py out.json [--variant platinum-blue]
  "Chimera Modeler" --settle out.json --part Ball --on Fabric          # the ball comes to rest in its dent
  "Chimera Modeler" --capture out.png --scene out.json --size 3456x2234 --path 512 --denoise
Variants are dictionaries below; every number is in metres, watts of light, or degrees."""
import json
import sys

VARIANTS = {
    "platinum-blue": dict(
        metal="#d6d1c9", rough=0.21,     # 0.21: above the mirror line until MIS (see checkerboard.py)
                   # platinum, its measured colour (sRGB of about 0.67 0.64 0.59 linear)
        glass="#2f6fe0",                               # the ball: blue glass; the thick middle is deep, the rim pale
        ball=(-0.35, -0.45), radius=0.42,
        pitch=0.045, gap=0.14, corner=0.55, bevel=1.0, hole=0.0, thick=0.0055,
        wave="swell", amp=0.11, length=1.7, angle=28, sag=0.07, sagRadius=0.55,
        camera=dict(pos=[0.15, 3.1, 2.35], target=[-0.15, 0.0, -0.45]),
        key=dict(pos=[-0.6, 1.9, -2.9], rot=[-62, 0, 0], size=[1.2, 0.8], power=110),   # behind the ball, low: the caustic
        fill=dict(pos=[2.3, 2.6, 1.4], rot=[25, 0, -35], size=[1.2, 1.2], power=5),
        rim=dict(pos=[-3.4, 0.7, 0.2], rot=[0, 0, 72], size=[0.5, 2.4], power=18),
        exposure=0.85,
    ),
    # woven: flat platinum ribbons over and under (CGMatter's woven-basket idea, as Chimera's weave), on the same swell
    "woven-platinum": dict(
        metal="#d6d1c9", rough=0.21,
        glass="#2f6fe0",
        ball=(-0.35, -0.45), radius=0.42,
        pattern="weave", lift=1.1,
        pitch=0.036, gap=0.26, corner=0, bevel=0.7, hole=0.0, thick=0.0034,
        wave="swell", amp=0.11, length=1.7, angle=28, sag=0.07, sagRadius=0.55,
        camera=dict(pos=[0.15, 3.1, 2.35], target=[-0.15, 0.0, -0.45]),
        key=dict(pos=[-0.6, 1.9, -2.9], rot=[-62, 0, 0], size=[1.2, 0.8], power=110),
        fill=dict(pos=[2.3, 2.6, 1.4], rot=[25, 0, -35], size=[1.2, 1.2], power=5),
        rim=dict(pos=[-3.4, 0.7, 0.2], rot=[0, 0, 72], size=[0.5, 2.4], power=18),
        exposure=0.85,
    ),
    # titanium (measured: about 0.54 0.50 0.45 linear), an amber ball, and ripples spreading from where it sits
    "titanium-amber": dict(
        metal="#c2bab2", rough=0.22,
        glass="#e89a2c",
        ball=(0.45, -0.35), radius=0.38,
        pitch=0.04, gap=0.15, corner=0.6, bevel=1.0, hole=0.0, thick=0.005,
        wave="ripples", amp=0.045, length=0.55, angle=0, sag=0.06, sagRadius=0.45,
        camera=dict(pos=[0.55, 2.9, 2.4], target=[0.3, 0.0, -0.35]),
        key=dict(pos=[0.1, 1.7, -2.9], rot=[-64, 0, 0], size=[1.2, 0.8], power=110),
        fill=dict(pos=[-2.3, 2.6, 1.4], rot=[25, 0, 35], size=[1.2, 1.2], power=4),
        rim=dict(pos=[3.6, 0.7, 0.0], rot=[0, 0, -72], size=[0.5, 2.4], power=18),
        exposure=0.85,
    ),
}


def scene(v):
    def light(name, d):
        return dict(id=name.lower(), name=name, type="area", pos=d["pos"], rot=d["rot"], size=d["size"], power=d["power"],
                    kelvin=6500, cells=[4, 4], visible=True)
    fabric = dict(id="fabric", name="Fabric", type="fabric", group="Fabric", pos=[0, 0, 0], size=[4.6, v["thick"], 4.6],
                  color=v["metal"], blend=0, mat=dict(rough=v["rough"], metal=1),
                  fabric=dict(pitch=v["pitch"], gap=v["gap"], corner=v["corner"], bevel=v["bevel"], hole=v["hole"],
                              wave=v["wave"], amp=v["amp"], length=v["length"], angle=v["angle"], sag=v["sag"],
                              sagRadius=v["sagRadius"], sagAt=list(v["ball"]), pattern=v.get("pattern", "tiles"),
                              lift=v.get("lift", 1.05)))
    ball = dict(id="ball", name="Ball", type="sphere", group="Ball", pos=[v["ball"][0], 1.0, v["ball"][1]],
                size=[v["radius"]] * 3, color=v["glass"], blend=0, mat=dict(rough=0, glass=1, ior=1.5))
    return {
        "format": "chimera-sdf", "version": 1, "name": "metal fabric",
        "settings": dict(floor=False, env="dark", sunPower=0, skyPower=1, exposure=v["exposure"], bounces=10, grid=False,
                         maxSamples=1024),
        "camera": v["camera"],
        "parts": [fabric, ball],
        "lights": [light("Key", v["key"]), light("Fill", v["fill"]), light("Rim", v["rim"])],
    }


if __name__ == "__main__":
    out = sys.argv[1] if len(sys.argv) > 1 else "metal-fabric.json"
    name = sys.argv[sys.argv.index("--variant") + 1] if "--variant" in sys.argv else "platinum-blue"
    with open(out, "w") as f:
        json.dump(scene(VARIANTS[name]), f, indent=2)
    print(out)
