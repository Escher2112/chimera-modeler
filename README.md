# Chimera Modeler

Sculpt with smooth signed-distance shapes in your browser. Drag a part and the fillets flow with it, live.

![An orrery under a glass bell jar, path traced in Chimera Modeler](docs/orrery.png)

*A brass orrery under a glass bell jar: 65 parts, path traced in the macOS app (1600×1000, 1024 samples, about 8 minutes on
an M1 Max). Glass, gold, chrome, lacquer, a glowing core, photon caustics, depth of field. The scene is in
[examples/](examples/).*

<img src="docs/cornell.png" width="49%" alt="A Cornell box lit through a skylight"> <img src="docs/atelier.png" width="49%" alt="A sunlit room">

*Left: a Cornell box lit only by the sun through a skylight; the light bounces, carrying the orange and blue walls onto
everything (1000×1000, 1536 samples). Right: a room lit by sun through a window, every shadow filled by bounced light
(1440×960, 896 samples).*

![The modeler](docs/screenshot.png)

Free and open source (MIT). No build step and nothing to install: one HTML page, plain JavaScript modules, and a small
Python server (standard library only) that keeps your scenes.

## Run it

```
git clone https://github.com/Escher2112/chimera-modeler
cd chimera-modeler
python3 serve.py
```

Then open http://127.0.0.1:8830 in Chrome, or any browser with WebGL2.

To open it from other machines on your network, run `python3 serve.py --host 0.0.0.0`. There is no login, so do this only on
a network you trust.

## What you can do

- **Seven shapes:** sphere, box, cylinder, capsule, torus, cone, ellipsoid.
- **Four operations.** Each part works on everything above it in the list: **add** (blends in), **subtract** (carves out),
  **intersect** (keeps only the overlap), **paint** (recolours without changing the shape).
- **Blends per part:** a blend size and five styles: smooth, smoother, round, chamfer, goop.
- Rounded edges, colours, mirror across X, Y or Z, hide, reorder.
- Click a shape and drag it, or use the move / rotate / size handles. Undo and redo.
- Save and open scenes on the server, autosave, export and import JSON.
- It only draws when something changes: half resolution while you move, full resolution when you stop.

## Controls

| | |
|---|---|
| Click / drag a shape | select / move it (hold Shift to slide it flat) |
| Drag empty space · Shift-drag or right-drag · scroll | orbit · pan · zoom toward the pointer |
| Double-click | orbit around that point |
| W · E · R | move · rotate · size handles |
| Q · S | world or local axes · snap |
| 1 – 7 | add a sphere, box, cylinder, capsule, torus, cone, ellipsoid |
| ⌘D · Delete · H | duplicate · delete · hide |
| [ · ] | move the part earlier · later in the list |
| F · A | focus the selected part · frame everything |
| ⌘Z · ⇧⌘Z · ⌘S | undo · redo · save |

Handle colours: X orange, Y white, Z blue. They are colour-blind safe, with no red/green pair.

## The macOS app

`macos/` is a native version (Swift, SwiftUI, Metal) with the same scene files and the same maths, so it isn't sharing
the GPU with a browser. Build it with Xcode: `cd macos && xcodegen && xcodebuild -project ChimeraModeler.xcodeproj
-scheme ChimeraModeler -configuration Release -derivedDataPath build build`. It has the studio view, the handles, the
panels, the path tracer and caustics (press P), and two things only it can do so far:

- **Meshes.** File > Import Mesh (⌘I) reads STL, OBJ, PLY and GLB. The mesh becomes a distance field and then a part
  like any other: cut it with a slab, blend it into another shape or another mesh, paint it, give it glass or gold.
  Choose the grid when you import, from 256 to 4096 cells along its longest side. Only the 8×8×8-cell bricks near the
  surface keep every point, so a 4096 grid of a 1.2-million-triangle statue is about 0.9 GB and bakes in about 23 s on
  an M1 Max. Inside and outside come from the winding number, so scans with holes still work, and a file's parts (OBJ
  objects, GLB primitives) are each their own solid. A bake is kept on disk and loads in a moment after that.
- **Objects.** Every part belongs to an object. Parts blend only within their own object, so a vase sits on a table
  without melting into it.
- **Plants from L-systems.** Grow a Plant (⇧⌘G): palm, flowering bush, fern, reeds, cypress. A bracketed L-system
  (the symbols of *The Algorithmic Beauty of Plants*) is rewritten, a 3D turtle draws it with gravity bending the
  fronds, and the result is a mesh part. Every seed is a different plant of the same kind.
- **Architecture designer.** Architecture… (⇧⌘A): columns of the four orders (Tuscan, Doric, Ionic with volutes,
  Corinthian with acanthus leaves), vases turned on a lathe (urn, amphora, krater) and balustrades. Sliders for height,
  radius, taper, flutes, base, plinth; a live 3D preview; Add to Scene makes it a mesh part. `--arch column --order
  corinthian --out c.obj` headless.

  ![The four orders, three vases and a balustrade](docs/architecture.png)
- **3Dconnexion SpaceMouse** (SpacePilot Pro, SpaceMouse Pro / Wireless / Enterprise / Compact, SpaceNavigator,
  SpaceExplorer…): through 3Dconnexion's driver when it is installed, or straight over USB HID without it. The cap flies
  the camera (push to pan, push and pull to zoom, tilt and twist to orbit) or moves and turns the selected part in all
  six axes at once. SpaceMouse… shows the live axes with a flip switch for each, speed, dominant axis, and assigns the
  buttons (frame all, views, render, handles, undo).
- **Caustics on any surface.** Photons that pass through glass or water, or bounce off a mirror, land in a 3D hash grid
  as well as on the floor, so a pool throws rippled light up a wall and onto columns.
- **A denoiser.** An edge-avoiding filter (Dammertz 2010, with SVGF's noise-guided brightness test) cleans the
  path-traced picture: it smooths the light but stops at edges, normals and real changes in brightness, and puts the
  surface colours back after, so 32 samples look like a few hundred. On in the app by default; `--denoise` headless.

  ![32 samples as traced, and denoised](docs/denoise-32-samples.png)
- **Golden hour and clouds.** A sun colour, and in the open-sky world procedural clouds and a sky that warms toward
  the horizon as the sun gets low.

Headless: `"Chimera Modeler" --selftest out.txt` (61 checks), `--capture out.png --scene file.json --size 1600x1000
[--path samples] [--gentle] [--denoise]`, `--bake mesh.stl --res 2048`, `--plant palm --seed 7 --out folder`.

## Driving it from scripts and AI agents

The page takes the same commands as its buttons over HTTP, including renders that come back as PNGs:
`python3 tools/chimera.py add_part '{"type": "sphere", "preset": "glass"}'`. See [API.md](API.md).

## Scene format

Scenes are plain JSON, so scripts and AI models can write them: [SCENE-FORMAT.md](SCENE-FORMAT.md).

## How it works

One fragment shader sphere-traces the distance field. The field is rebuilt from the part list at every step along every
ray, which is why moving a part moves its fillets. The parts live in a float texture, so editing never recompiles the shader.
Parts far from a ray are skipped only when skipping provably changes nothing. The shader writes depth, so ordinary three.js
objects (the handles today, meshes later) share the same 3D space. three.js provides the camera and handles.

## Tests

- `node tests/pack-test.mjs`: the texture packing checked against three.js's own transforms (no browser needed).
- `node tests/browser-check.cjs`: 33 test rays through the real shader on your GPU (sizes, rotations, every blend style,
  subtract, intersect, paint, mirror, picking). Needs `npm i -D playwright` and Google Chrome.
- `node tests/interact-check.cjs`: a scripted mouse-and-keyboard session (select, drag, orbit, handles, undo, save, reload).
- `?selftest` and `?bench=20,100,300` in the page's address run the self-test and the speed test in your own browser.

## Status

December 2026. Tested in Chrome and natively on Apple-silicon Macs. On an M1 Max in Chrome: 20 parts about 7 ms per frame
while moving, 100 parts 27 ms, 300 parts 83 ms. Next: the agent commands inside the macOS app, meshes in the web version,
sculpting a mesh's field directly, and faster path tracing for big scenes.

## Credits

- Inspired by [MagicaCSG](https://ephtracy.github.io/magicacsg.html) by ephtracy (not affiliated; MagicaCSG is free but closed source).
- Smooth-minimum blends and distance functions: Inigo Quilez, [smin](https://iquilezles.org/articles/smin/) and
  [distance functions](https://iquilezles.org/articles/distfunctions/).
- Chamfer blend: [hg_sdf](https://mercury.sexy/hg_sdf/) by Mercury.
- [three.js](https://threejs.org) (MIT), included in `web/vendor/three`.
- Built by Escher2112 with Claude.

## License

MIT. See [LICENSE](LICENSE).
