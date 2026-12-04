# WHAT THIS IS — Chimera Modeler
**One line:** a browser sculpting modeler built on signed distance fields: ordered parts with smooth blends, drawn live by a
WebGL2 ray marcher. · **Status:** live, v1 (2026-12-03), public (MIT) · Part of a larger render-studio idea (Chimera): this
repo is the modeler only.

This file is for whoever works on the code next (people or AI agents). Users start at README.md.

## How to run it
- `python3 serve.py` (Python 3 standard library only), then http://127.0.0.1:8830. `--host 0.0.0.0` for other machines on a
  trusted network, `--port`, `--scenes DIR`. `run.sh` does the same with HOST / PORT / SCENES from the environment.
- Page options: `?demo` · `?scene=<name>` · `?selftest` · `?bench=20,100,300`. With none it reopens the last autosave.
- The server sends `Cache-Control: no-store` on everything, so a browser never runs a stale copy after an edit.

## Entry points
- `web/js/shader.js`: the whole picture. Primitives, blends, the part loop (`mapD` distance only, `mapC` with colour and the
  owning part), marching, normals, soft shadow, AO, floor, tone curve, and the pick modes.
- `web/js/renderer.js`: `packParts` (parts → float texture), `SDFView` (three.js renderer, the full-screen quad, picking into a
  1×1 float target, quality levels).
- `web/js/scene.js`: the scene document (no three.js): types, ops, styles, defaults, `sanitizeScene`, bounds. Node can import it.
- `web/js/app.js`: state, undo, mouse and keys, handles (three.js TransformControls on a proxy object), panels, files.
- `web/js/selftest.js`: the self-test (rays through the real shader) and the speed test. `serve.py`: files and the scene API.

## What breaks most often
- **The texture layout lives in two places** (`packParts` writes, `shader.js` reads). Change both together, then run
  `node tests/pack-test.mjs` and `?selftest`.
- **WebGPU is not used on purpose:** it needs a secure context (https or localhost), and the modeler is often opened over plain
  http on a home network. WebGL2 works there.
- **Picking order:** the handles' pointer listener is registered before the app's, and the orbit control's after it. If that
  order changes, dragging a part also orbits the camera (or the handles stop taking the drag).
- When a part is selected its handles sit over its middle and take a drag that starts there. Dragging a part directly works
  from anywhere else on it, or from any unselected part.

## The numbers that must not drift
- **Texture rows:** 8 RGBA32F texels per part, row = part, up to 1024 parts. Texel 0 = pos.xyz + mirror bits · 1 = code
  (type | op<<3 | style<<6), zone, bound radius, k · 2-4 = the rows of Rᵀ (world → local), round in 2.w · 5 = size · 6 = linear colour.
- **Rotation:** degrees, three.js Euler order `XYZ`. The shader computes q = Rᵀ(p − pos); Rᵀ's rows are R's columns, which are
  three.js `elements[0..2]`, `[4..6]` and `[8..10]` (column-major). `pack-test` max error 1.8e-7.
- **Blend size k** = the most the surface moves where two parts meet (Quilez's normalisation: quadratic ×4, cubic ×6, circular
  ×1/(1−√½); chamfer moves k/2). Self-test: two r = 0.5 spheres, k = 0.1, seam height 0.33166 (chamfer 0.22913) for all five styles.
- **Skipping far parts is exact:** add skips when lb ≥ max(d, 0) + zone, subtract when lb ≥ max(−d, 0) + zone, with
  zone = k × 4 / 6 / 3.414 / 1 / 12 per style (goop's 12 is approximate, error < k/2800). Intersect is never skipped; paint never
  changes the distance.
- **Colour:** a part's colour changes over 0.6 k at the seam (our choice); a cut keeps the colour of what it cuts into, but
  clicking the cut surface selects the cutter.

## CURRENT STATE
- 2026-12-04: v1 published as this public repo. Self-test 33/33 and interaction test 22/22 in Chrome on an M1 Max (2026-12-03).
  Speed there (1124×834): 20 parts 7 ms moving / 15 ms still; 100 parts 27 / 66 ms; 300 parts 83 / 195 ms.
- IN FLIGHT: the renderer: a path-traced render mode, per-part materials, image-based lighting, finishing; caustics researched next.

## DON'T DO THIS AGAIN
- An ACES curve over strong lights washed every colour toward pastel (orange read as yellow). Keep lights moderate and the
  1 − e^(−x) curve, or judge any new curve against the colour swatch.
- Mixing colours across the whole blend zone (4k) smeared colours far onto the neighbour. Mix over the blend size itself.
- Carved surfaces taking the cutter's colour turned holes grey. Cuts keep the colour of what they cut.
