#!/usr/bin/env python3
"""Chimera Modeler: a dark desktop background, old-school ray tracing. A polished black and graphite checkerboard running
off into the dark, a chrome ball and a glass ball standing in the pool of one spotlight; outside the pool, black.

  python3 checkerboard.py out.json [--variant chrome-glass]
  "Chimera Modeler" --capture out.png --scene out.json --size 3456x2234 --path 512 --denoise
Keep the board's roughness at 0.21 or more until the path tracer has multiple importance sampling (docs/ROADMAP.md):
below 0.2 a surface counts as a mirror and small lights turn grainy. (The clear coat on top is the mirror, and that is fine.)"""
import json
import sys

VARIANTS = {
    "chrome-glass": dict(
        black="#0b0b0c", graphite="#4e5055", square=0.5, rough=0.24, coat=1.0,
        chrome=dict(pos=[-0.62, 0.5, -0.1], r=0.5),
        glass=dict(pos=[0.62, 0.42, 0.42], r=0.42, color="#f4f7fb"),
        spot=dict(pos=[0.0, 3.6, 0.2], rot=[11, 0, 0], cone=22, softEdge=10, radius=0.12, power=1700, kelvin=5500),
        kick=dict(pos=[-2.8, 1.6, -2.6], rot=[-50, 0, 40], size=[0.6, 1.6], power=6, kelvin=6500),
        box=dict(pos=[0.3, 2.4, 4.2], rot=[62, 0, 0], size=[3.0, 1.4], power=8, kelvin=6500),   # behind the camera: what the chrome mirrors
        camera=dict(pos=[0.35, 1.3, 3.4], target=[0.0, 0.33, 0.0]),
        world="studio", worldLight=0.22, az=215, el=38,   # the studio world: its softboxes, dimmed, are what the balls mirror
        exposure=1.1,
    ),
}


def scene(v):
    board = dict(id="board", name="Board", type="box", group="Board", pos=[0, -0.05, 0], size=[14, 0.05, 14], round=0, blend=0,
                 material="checker", color=v["black"])
    chrome = dict(id="chrome", name="Chrome ball", type="sphere", group="Chrome", pos=v["chrome"]["pos"], size=[v["chrome"]["r"]] * 3,
                  blend=0, color="#e6e8ec", mat=dict(rough=0.03, metal=1))
    glass = dict(id="glass", name="Glass ball", type="sphere", group="Glass", pos=v["glass"]["pos"], size=[v["glass"]["r"]] * 3,
                 blend=0, color=v["glass"]["color"], mat=dict(rough=0, glass=1, ior=1.5))
    s, k, b = v["spot"], v["kick"], v["box"]
    return {
        "format": "chimera-sdf", "version": 1, "name": "checkerboard",
        "settings": dict(floor=False, env=v.get("world", "dark"), sunPower=0, skyPower=v.get("worldLight", 1), lightAz=v.get("az", 35), lightEl=v.get("el", 55), exposure=v["exposure"], bounces=12, grid=False, maxSamples=1024),
        "camera": v["camera"],
        "materials": [dict(id="checker", name="Black and graphite checker", color=v["black"], color2=v["graphite"], pattern="checker",
                           patternScale=v["square"], contrast=1, mat=dict(rough=v["rough"], coat=v["coat"]))],
        "parts": [board, chrome, glass],
        "lights": [dict(id="spot", name="Spot", type="spot", pos=s["pos"], rot=s["rot"], cone=s["cone"], softEdge=s["softEdge"],
                        radius=s["radius"], power=s["power"], kelvin=s["kelvin"], visible=True),
                   dict(id="kick", name="Kick", type="area", pos=k["pos"], rot=k["rot"], size=k["size"], power=k["power"],
                        kelvin=k["kelvin"], cells=[4, 4], visible=False),
                   dict(id="box", name="Softbox", type="area", pos=b["pos"], rot=b["rot"], size=b["size"], power=b["power"],
                        kelvin=b["kelvin"], cells=[4, 4], visible=True)],
    }


if __name__ == "__main__":
    out = sys.argv[1] if len(sys.argv) > 1 else "checkerboard.json"
    name = sys.argv[sys.argv.index("--variant") + 1] if "--variant" in sys.argv else "chrome-glass"
    with open(out, "w") as f:
        json.dump(scene(VARIANTS[name]), f, indent=2)
    print(out)
