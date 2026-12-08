# WHAT THIS IS — Chimera Modeler
**One line:** a sculpting modeler built on signed distance fields: ordered parts with smooth blends, drawn live by a ray
marcher, in the browser (WebGL2) and as a native macOS app (Metal) that also imports meshes. · **Status:** live, public (MIT) · Part of a larger render-studio idea (Chimera): this
repo is the modeler only.

This file is for whoever works on the code next (people or AI agents). Users start at README.md.

## The macOS app: `macos/` (started 2026-12-04)
A native version (Swift, SwiftUI, Metal) so the modeler is not limited by a browser: the browser shares one GPU queue with
every other tab and app, and a long GPU job there gets the whole browser's graphics reset. The app reads and writes the
same scene files (SCENE-FORMAT.md) and will answer the same agent commands (API.md) itself. The web version stays as the
version for any computer.
- **Same math:** the shader is ported line by line from `web/js/shader.js` to Metal (`macos/Sources/Shaders.metal`), with
  the same 8-float4-per-part layout. Rotations use three.js's exact Euler XYZ formulas (copied from three.core.js
  `makeRotationFromEuler` / `setFromRotationMatrix`) so a scene turns the same in both.
- **Build** (needs Xcode, so on a Mac with it): `cd macos && xcodegen && xcodebuild -project ChimeraModeler.xcodeproj
  -scheme ChimeraModeler -configuration Release -derivedDataPath build build`, then copy
  `build/Build/Products/Release/Chimera Modeler.app` to /Applications.
- **Order:** 1 viewport, parts, studio view, click and drag · 2 panels, handles, undo, files · 3 path tracer and caustics
  with a GPU time budget (a small slice per frame, paused in the background) · 4 agent commands · 5 self-tests.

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

**2026-12-07 21:15: PAUSED UNTIL THE WEEK OF 2026-12-14 (his word: tokens, and another project first).** Last code commit
ed8d264, pushed; working tree clean; installed app = that build, self-test 238/238. Nothing half-done. Pick up from the
open list: carving on clouds is PROVEN (0.040 mm to the cloud); next on his path IGES/STEP in, then A3 adaptive blob sizing,
the rest of the drawings (fillet lines, hidden lines, back to sketches, export), A1/A2. Speed-ups banked: the cloud's coarse
grid on the GPU (4.5 s), fewer GPU round trips in the fit, best-of-3 seeds. Also open: banded stills for huge live scenes,
the drawing saying when it reads a bake, out-of-core bricks, E57/LAS readers, the Armadillo's big-endian PLY.

**2026-12-07 18:30: CLOUDS AND THE BLOB FIT ON THE GPU (his 18:00 "anything you can move to GPU and make it fast, let's go").**
- THE CLOUD BAKE (Shaders.metal cloudBakeKernel, CloudBaker.gpuBricks): the field at every point of every kept brick on the
  GPU, the CPU's maths exactly (IMLS + mean plane within 3h; else the nearest point signed by its normal, found ring by ring
  of cells, stopping once nothing unseen can be nearer). The points sit in a spatial hash, cells 1.02 x 3h (so a point within
  3h of q is always in q's cell or a neighbour, even when a cell edge rounds differently on the GPU); a bucket two cells share
  is read once (else its points would be summed twice). NaN where the nearest lies past the 6 rings searched: the CPU fills
  those. CloudBaker.useGPU (default on); bake(gpu:compact:) for the check. Also the k-d tree's nearest point now prunes by
  each range's whole box (Arya & Mount; was one plane: far queries walked the whole tree), with a row hint. THE BUNNY CLOUD
  AT 1024: 75 s -> 6.5 s (bricks 1.3 s on the GPU; the coarse grid, still the CPU's nearest point, 4.7 s), peak 0.71 GB.
  Self-test: GPU vs CPU over all 7.7 million values of the sphere bake: 9 outside half's rounding (allowed 76: a point on the
  3h edge to float rounding, summed on one side only), worst 0.041 cells; the tree's nearest = brute force at 2,000 places
  (out to 3x the cloud's size; with and without a hint).
- THE BLOB FIT (BlobFitGPU.swift + blobFitKernel / blobSumKernel; BlobFit.fit(engine:), BlobFit.engine default .gpu):
  refinement in BATCHES of blobs whose reach (one sample-grid cell wider all round) shares no cell, so no blob reads a point
  another changes: together = one after another. Each blob takes the CPU's own Levenberg-Marquardt steps (the GPU makes the
  rest of the blend, J^T J / J^T r / cost by the same finite steps, trial costs, the sum updates; the CPU solves the 9 x 9s
  and accepts / rejects with the same lambdas); sums rebuilt per point in blob order (deterministic; no atomics). Updates go
  in rounds whose old-or-new reaches share no cell. FAILS CLOSED: every GPU fit checks its sums and its first blob's step
  against the CPU in double (allowed: 0.001 mm in the model's distance for the sums and the rest; 2% for J^T J, J^T r;
  0.1% the cost) and hands the fit to the CPU if not; a GPU error mid-pass redoes that pass on the CPU. Self-test (a small
  figure, 30 blobs): CPU 0.368 / 1.829 mm, GPU one-by-one 0.371 / 1.850, GPU batches 0.371 / 1.850 (mean / 95%).
  The first version of the rest check measured the error against the rest alone and failed a good fit (deep in a blob the
  rest is a sliver of a 2^60 sum): it now measures against the whole sum, which is what moves the surface.
  THE BUNNY CLOUD, 800 asked (--blob-david bunny-cloud.json out.json 800 [--fit-engine cpu|gpu|one]): 1,009 s -> 71 s
  (batches; 117,694 GPU jobs: the time is now mostly round trips, the next lever is more work per job), peak 0.92 GB, 346
  blobs; against the cloud mean 0.72 / 95% 2.00 mm (CPU 0.68 / 1.88); against the ORIGINAL mesh scan mean |d| 0.79 / 95%
  2.05 mm (CPU fit 0.76 / 1.93). GPU one blob at a time in the CPU's own order: 190 s, 0.73 / 2.09: so batching costs
  nothing; the fit is chaotic (float vs double flips early accept / reject calls; after the first pass the GPU stood at a
  mean of 1.6 mm, the CPU at 6.4, and the CPU still finished lower). One CPU sample can't say whether its 5% edge is luck.
  NOT YET: the cloud's coarse grid (4 s, CPU nearest point); more work per GPU job; the carving rounds on a cloud.
  20:55 HOW MUCH THE FIT MOVES RUN TO RUN (his question: is GPU 2.05 vs CPU 1.93 rounding?). New: `--fit-seed N` on
  --blob-david (BlobFit.fit's `seed:`, default 0xDA71D as before; it changes the samples, the seeds and the order). Bunny cloud,
  800 asked, GPU, measured against the original scan (mean |d| / 95%): default seed 0.79 / 2.05 (346 blobs); seed 1 0.74 / 1.90
  (387); seed 2 0.66 / 1.64 (450); seed 3 0.63 / 1.58 (411). The CPU's one run, 0.76 / 1.93 (327), sits inside that spread:
  the gap was the luck of the draw, not the GPU. More surviving blobs = closer. Each run 92-106 s, peak 0.94-1.05 GB.
  Files: scratchpad tour3/blob-bunny-seed{1,2,3}*.json/png, fitseed*.log, devseed*.log. Not committed yet.
  21:08 CARVING ON A CLOUD WORKS AS IT IS (no code change: a cloud is a mesh part whose file is .xyz, and the carve probes
  whatever the scan part bakes to). `--blob-carve blob-bunny-seed3.json bunny-cloud.json carved-bunny-cloud.json`, default
  schedule: parity after 5 rounds (4, 2.8, 2, 1.5, 1.1 mm), 21,490 blobs, 106 s, peak 5.2 GB (estimated 4; guard at 7).
  `--blob-compare` against the CLOUD: mean 0.040 mm, 95% under 0.098 mm (the head 0.038 / 0.093). Against the ORIGINAL MESH:
  the scan's surface to the model mean 0.129 mm, 95% under 0.365 mm; the other way mean 0.462 mm with a tail to 44 mm, because
  bun_zipper.ply is open at the bottom (223 open edges, 207 of them in the bottom 15%) and the cloud's surface closes it.
  The bunny cloud IS that mesh's 35,947 vertices, so the 0.13 mm left is not scanner noise: it is two guesses (flat triangles
  vs the smooth cloud surface, h 1.5 mm) at the surface between points 1 mm apart. Floor = the cloud's spacing, not the carve.
  Self-test 238/238 (installed copy too).
**2026-12-07 15:20: POINT CLOUDS (PointCloud.swift; self-test 235/235).** His path, step 2: clouds to blobby blobbies with no
mesh in between. Import Mesh... takes points too: PLY with points only (text or binary LE; normals kept when present), and
.xyz .txt .csv .pts (x y z [nx ny nz]). Cleaning: strays out by the 8-nearest mean distance against a ROBUST cut (median + 6
median deviations, or 2.5 x the median: a mean + 2.5 sigma cut let 81 of 1,200 strays through, the strays inflating sigma);
then "flying pixels" (a point farther from the plane through its 12 nearest than 3x their spread + half the spacing: a stray
hovering 5 mm over the surface had neighbours and made a 5.6 mm bump); normals by PCA (12 x (smoothing/1.5)^2 neighbours, at
most 64: noisy normals carried over a wide smoothing reach spread the surface), oriented by a minimum spanning tree (Hoppe).
The field (CloudBaker): the mean of IMLS (sum w (q-p).n / sum w) and the distance to the weighted mean plane, whose curvature
biases cancel (-k<r2>/2 and +k<r2>/2: IMLS alone put the bunny's surface outside on bulges and inside in creases), Gaussian
h = 1.5 x the spacing (CloudBaker.smoothing: faithful at 1.5, noise ironed out at 3), farther out the nearest point's distance
signed by its normal; then adaptive bricks. Cache key carries cloud version + smoothing. MeshBaker.bakeFile routes clouds.
Self-test, a 250 mm sphere of 60,000 points with 0.3 mm noise + 1,200 strays: 1,199 strays out, normals 100% outward, the
surface within 0.340 mm (95%) where noise alone leaves 0.326 (smoothed: 0.176 vs 0.163), mean offset -0.001 mm; a 20 mm
sphere within +0.0013 mm on average. THE BUNNY AS A BARE CLOUD (its 35,947 points), baked at 1024 (167 MB, 65 s: the CPU
IMLS is the slow part, a GPU kernel is the next speed-up) against its own mesh scan: mean |d| 0.225 mm, 95% within 0.44 mm
(world units; before the bias fix 0.45 / 1.11). Blobs fitted straight to the cloud (--blob-david, 800 asked): 327 kept after pruning, 18 min, peak 0.96 GB; against the
cloud mean 0.68 mm / 95% 1.88 mm; against the ORIGINAL mesh scan mean |d| 0.76 mm, 95% within 1.93 mm (a first pass, body
blobs only: the carving rounds that took scan fits to ~0.04 mm are next to run on a cloud). The fit is slow on a cloud
because every round re-probes the field; nothing new needed for it.
**2026-12-07 14:30: LEVER 3, ADAPTIVE BRICKS (Adaptive.swift; bake format 3; self-test 234/234).** His "pull every lever".
After a bake, each kept brick is stored as coarsely as its own values allow: level 0 = 9^3 points (1,458 B), 1 = 5^3 every 2nd
cell (270 B), 2 = 3^3 every 4th (54 B), only if ALL 729 fine values come back within 0.02 cells + 0.01 x |value| (far out the
field only sets the step). Index entry = level << 30 | (offset in 27-value units + 1); meshDist decodes it; MeshVolume.sample is
the CPU's copy and the self-test holds the GPU to it (0.0001 cells). Both bakers (mesh and group) compact; the file header
gains the brick units (format 3: every old cache rebuilds once). Also: a group bake's kept bricks are now measured uncapped out
to their farthest point (capped at 1 cm they stepped against the coarse grid by several cells far out). Self-test (24 goop
blobs at 256): 1,707 full / 4,258 half / 4,449 quarter = 4 MB instead of 15; the field moves at most 0.84 of its allowance;
where kept bricks meet, the jump is at most 0.92 of it; the one big seam left (7.1 cells) is between a kept brick and the
coarse grid at -17 cells, deep inside the solid (inside/outside still 100%). THE BUNNY AT 2048: the statue 328 MB (was 781;
this morning ~45 GB over 20 groups), its scan 379 MB (was 647), run peak 4.64 GB, deviation numbers unchanged (mean |d|
0.1215 vs 0.1217 mm). Two old checks assumed 729 values per brick and crashed (the mesh-bake check, the cache round trip):
both now go through the real lookup / real lengths. My process watchdog (pgrep -f) never matched the process: the peak
numbers are from time -l.
**2026-12-07 14:00: BAKES: FULL DETAIL IN THE SKIN ONLY + NO BAKE INSIDE A BAKE (self-test 233/233).** His idea ("you only
need the fine mesh on the very surface... do you really need 360 cells deep?"). (1) A group bake keeps whole bricks only in
the skin (~17 cells); its blend zone is read from the coarse grid (8 cells apart), measured uncapped out to the whole zone
(farProbe), since a distance field is smooth away from its surface. Accuracy unchanged: the box + goop-blob check differs from
live by 0.017 mm near the surface (99%), inside/outside 100%; that blob group 13 MB vs 27 MB the old way (at 256; the saving
grows with resolution), and the governor's goop blobs at 1024 need 123 MB, not 1.81 GB. (2) A group inside a group that is
itself baked is not baked (the outermost is what's drawn): the 20-group bunny bakes once. THE SAME BUNNY THAT HUNG THE MAC:
one bake, Blob David at 2048, 483,346 bricks, 781 MB, 35.8 s; whole run peak 4.49 GB (time -l; was ~45 GB); the deviation
picture complete in 0.3 s; numbers equal the live ones (mean |d| 0.1217 vs 0.1219 mm). Group cache key "group-bake-2".
**2026-12-07 13:10: A0 THE DEVIATION OVERLAY + THE MEMORY GOVERNOR (self-test 233/233).**
- Deviation overlay (Deviation.swift; File > Deviation from the Selected Part, opt-cmd-D): the reference part is packed alone
  after the scene's rows (Renderer.repackIfNeeded; U.dev = on, full scale, its row); the studio shader snaps each hit onto the
  surface (two Newton steps: the march stops up to half a pixel short, a few mm on a small picture) and colours it by the
  reference's signed distance: 11 bands over -full..+full, white in the middle, blue below, orange above (red-green safe),
  darker past the scale. Legend top right: scale picker, bands with mm edges, Measure (rays along +-x/y/z over the model's
  box, no minimum step: it overshot glancing surfaces by 0.13 mm; snapped onto the surface; devProbeKernel): mean, mean |d|,
  95%, worst both ways. Tested exact: a 50.5 mm sphere against a 50 mm one reads +0.5000 everywhere, shifted 1 mm reads
  +-1.0000, and the GPU's pixel equals the legend's colour (241,175,114). On the blob bunny vs its scan: mean |d| 0.12 mm,
  95% within 0.14 mm. --capture --deviation NAME [--deviation-mm X] prints the numbers; tour: deviation NAME [mm] | off | measure.
- **THE 45 GB HANG (12:2x).** A demo --capture of the 35,000-blob bunny with all 20 groups set to bake at 2048 hung the 32 GB
  M32 at ~45 GB. Cause, worked out on paper (no re-run): a group's kept bricks reach out through its blend zone, and goop's
  zone is 12 x blend (36 mm for 3 mm) = 120-360 cells at 2048 (0.1-0.4 mm cells): 7-22 GB per group (Neck, 2 blobs, up to
  19 GB), each finished one held while the next was made; files over the 4 GB cache cap were deleted at once (luck).
  Also every group's measuring scene loaded every mesh in the file (the 647 MB scan, per group): now only the meshes it uses.
- **Memory governor (Memory.swift):** job budget = min(free+inactive+purgeable - 25% of the machine, half the machine). A
  group bake checks its coarse arrays, then its kept bricks (known before anything big is made), against it; over it, it is
  made at half the resolution until it fits (GroupBaker.bakeWithin, logged with both numbers); during the brick fill it
  stops cleanly if free memory falls under the floor. A mesh bake over budget is refused with both numbers. A cache file
  that would leave under 10 GB on the disk is not written. Self-test: goop blobs asked at 1024 under a 60 MB test budget
  ("needs 1.81 GB: the blend zone is 524 cells deep") came out at 256, 29 MB.
- NOT YET: stills of huge LIVE scenes in one GPU job run past the GPU's time limit (the 35k-blob bunny's plain still came out
  black: there before today); fix = draw stills in 32-row bands (was being written when stopped). Streaming bricks to disk
  (out-of-core) for truly huge fields. The drawing saying when it reads a bake.
**2026-12-07 12:00: THE PATH, HIS YES ("start walking that path"; effort now high).** In order: (1) A0 the deviation overlay
(colour by distance from the scan or from exact, a contour plot with a legend in mm); (2) point clouds in (PLY points, XYZ/TXT,
then E57/LAS), cleaned (outliers, thinning, normals) and fitted STRAIGHT to blobs (the carve needs distances near the surface,
which a cloud with normals gives; no mesh in between); (3) A3 adaptive blob sizing (each region refines to his tolerance, then
stops); (4) IGES and STEP in (through OpenCASCADE to triangles, then baked); (5) the rest of the drawings (fillet construction
lines, hidden lines, stage 5 back to sketches, stage 6 export) and A1/A2 adaptive stored grids. Formats today: in STL, OBJ,
PLY (faces only: a points-only PLY comes in empty), GLB; sketches DXF, SVG; out STL (command line), JSON, PNG. His name for
the blobs: "blobby blobbies". Also his 12:00: a letter to the artist he wants to give Chimera to first (see 2026-12-06), and a
Patreon "like Blender" to offset AI costs, the tool staying free (MIT).
**2026-12-07 11:35: RIVEN'S ADAPTIVE-RESOLUTION PROPOSAL, REVIEWED (docs/ADAPTIVE-RESOLUTION-PLAN.md; nothing built).**
He brought it in at 11:02. Read against the code: modelled parts are exact (no resolution), so adaptivity belongs only in
bakes, scan reconstruction, export and the coming brushes; the bricks are already a sparse tree's leaves (add a finer level,
don't start an octree); memory grows with the surface, so 10x finer = ~100x, not her 1,000x. FOUND: every renderer, the
drawing's included, reads a baked group from its stored field (Renderer.swift:233), so a baked group is drawn from ~1 mm cells
without saying so (stage A0). Stages A0 (measure: deviation overlay) to A5; three decisions for him at the end of the plan.
**2026-12-07 11:20: DRAWINGS, STAGE 4 DONE: A DIMENSION DRIVES THE MODEL (self-test 231/231).** His 11:02 "stage 4 for
sure!!". On the sheet with Dimensions on, a dimension that drives something shows a hand; click its value, a white box opens
on it with the number selected, type, Return: the parts change (one undo step) and the sheet re-makes itself. Each Dim
carries a Driver (DrawingDims.swift): diameter (every cylinder in the callout's group), fromLeft / fromFront (the parts
centred on that line move together), filletR (k = R (1 - sqrt 1/2), style set to Round), round (R TYP), boxWidth / Depth /
Height (the datum face stays put; a thicker plate lifts what stands on it), topOf (the topmost part's top; its bottom
stays). The base box's sizes are now its own exact numbers, measured ones only where no part owns the edge. Self-test drives
the bracket through Ø8 -> 10, 100 -> 120, 14 -> 20, 10 -> 12, 24 -> 30, R3.41 -> 5 and an undo, checking every part's numbers.
Tour: clickDim (a real click into the canvas), setDim, snapSheet (the sheet drawn to a picture by itself: works with the
screen locked). Not yet: sketched parts' own dimensions, tilted features, mirrored copies (refused), the second-family review.
**2026-12-07 10:45: DRAWINGS, STAGE 3 DONE: "DIMENSIONS ON" WITH GD&T (DrawingDims.swift; self-test 230/230).** His 09:18
ask. Chimera dimensions from how the part was BUILT: every cylinder is a round feature (subtracted: a hole, THRU when its
cutter passes clean through the material, probed along the axis; added: a boss); a Round blend's fillet R = k/(1-sqrt 1/2)
placed by probing the base under its foot; a rounded box's R noted once TYP; overall sizes and steps measured off the views
(to 0.1 mm). Rules (docs/DRAWINGS-PLAN.md 3b): each size once, in the view that shows it true; holes n X, located from the
left and front edges (baseline); callouts in a column right of the top view on leaders; rows 10 mm out then every 7, the
shortest nearest; text unidirectional in a break; extension lines 1.5 mm off, 2 mm past; 3.5 mm lettering, 3 mm arrows;
a general tolerance note (X +-0.5, X.X +-0.2, X.XX +-0.05, angles +-0.5: HIS TO SET, defaults only). GD&T: datums A bottom, B
left, C front; hole locations basic (boxed); position frames (Ø0.2 at MMC to A B C) under the hole callouts; flatness 0.1
on A. A blend not set to Round gets a note that it is not a true radius (his rule: radii always true). Toolbar: Dimensions;
Show menu: GD&T, centre lines, hatching. Tour calls: dimensions on|off, gdt on|off. Only cylinders standing up (axis y) and
unrotated boxes are dimensioned so far; sketched extrudes' own dimensions, other axes, blind-hole depths: next.
**2026-12-07 09:55: DRAWINGS, STAGE 2 DONE: THE THREE VIEWS (Drawing.outlineView, viewKernel; self-test 229/229).** His
09:18: "stage two... keep going"; "Dimensions on" (auto-dimensioning to drafting standards, GD&T) is the next stage, the
standards researched into docs/DRAWINGS-PLAN.md 3b. The sheet now: FRONT, TOP above it, RIGHT SIDE to its right (outlines,
no titles, as drafting does), SECTION A-A right of the top view, its cutting-plane line (thick chain, arrows, A) across the
top view; centre marks and centre lines from the model's own cylinders (exact; a line's length found by probing the material
along the axis, 3 mm past). Outline views: one orthographic ray per grid point (viewKernel: its own march, hit within 0.1 um,
no floor or sea; normals across 1 um; the smallest local minimum of the distance on the way = how close it skimmed past a
surface), an edge between neighbours where: hit/miss differs; the depth jumps more than the slopes explain; the surface
turns more than 25 degrees (kept only where the turn is largest, and not beside an outline or step); the deeper ray skimmed
within a grid step of a surface (a contour: a rounded edge's top seen edge-on). Dual-grid pieces chained, Douglas-Peucker
within 0.6 of a step. 100 mm part: rays 0.05 mm apart, about 3 M rays.
**2026-12-07 09:00: DRAWINGS, STAGE 1 DONE: THE DRAWING WORKSPACE, LIVE SECTIONS (DrawingView.swift; installed, self-test
229/229).** The toolbar's Drawing button or File > Drawing (shift-cmd-D): the sheet on the left (white paper, grey round it),
the 3D view (380 pt) and the inspector stay on the right, so a blend changed there re-cuts the sheet (a timer watches
docVersion every 0.15 s; the camera never moves it). Three sections through the selected part's middle (or the model's),
laid out third-angle: SECTION A-A front (xy), B-B top above it (xz, seen from above: -z up), C-C right side to its right
(zy, -z to the right), lined up with the front, 25 mm apart; each view sized by its outline (the parts' reach box is far
bigger: cutters reach past the part). Cut faces hatched at 45 degrees, 3 mm apart; titles in 3.5 mm lettering; a 10 mm
scale bar; pan, pinch, wheel, F to fit. Measured by the drawing's own renderer (small grid margin, many cells), never the
3D view's. Cells a thousandth of the model's size (100 mm: 0.1 mm, 3 M points, about 60 ms), coarser while dragging.
Tours: calls `drawing on|off`, `drawingFit`. Next: stage 2, the outline views (front, top, side), then sections as details.
**2026-12-07 09:00: DRAWINGS, STAGE 0 DONE (Drawing.swift: sections; docs/DRAWINGS-PLAN.md 3a).** His answers in the plan
(US projection, plain views first, dotted construction lines at fillets, radii always true, x-high). A section is the field
on a plane grid (sdfProbe) traced by marching squares (crossings keyed by grid edge, joined into polylines); circles fitted
by Kasa then Gauss-Newton. `--section scene.json out.svg --plane front|top|side --at m --cell-mm c`, `--fillet-study`.
MEASURED: Round is an exact circle R = 3.4142 k where faces meet square (self-test, two independent ways); at 75/60/45
degrees it is 0.02/0.06/0.14 mm out of round, Smooth worse everywhere; Chamfer always straight. Self-test 228/228.
**Earlier 08:10-08:40: THE DRAWINGS MODULE IS NEXT (his word); research pass done, plan written.** The print module is pinned for later (his word). Found reading Shaders.metal `smin2`: the
Round blend is an exact circle of radius k / (1 - sqrt(1/2)) where faces meet square (so a drawing can show and edit a true
R); Smooth, Smoother and Goop are not circles; blobs (ellipsoids) are not exact distances. Still to prove by measurement
(stage 0). The app's bake cache was deleted at his OK (it rebuilds on use: Mesh.swift creates the folder again).

**2026-12-07 morning (pushed, tree clean; installed 07:56, self-test 226/226 on the installed app): TUTORIAL V3, THE REAL WINDOW DRIVEN; A SKETCH SOLVER FIX.**
- **Asked for** (05:15, after watching v2): don't speak every name in the thank-yous (keep them on screen); about 5
  minutes; "show the actual modeler in action... a 2D... with the dimensions... then a quick 3D... and then rendering it.
  The big thing is we need to see the interface."
- **Tour recorder v2 (Tour.swift, rewritten; its header is the manual).** The window is now PHOTOGRAPHED by macOS's own
  `screencapture -l <this window>` each frame (faithful: SwiftUI, toolbar, 3D view), so the binary must run from a shell
  (the terminal's screen-recording access), never with `open`. The window hangs off the bottom-right corner of the
  Retina screen, overlapping it by 3 pt of its own transparent rounded corner, no shadow, mouse-transparent, the app
  never active: nothing shows, it still draws at 2x (v1's "parked" window had a 40 pt strip on his vertical monitor:
  AppKit pulls titled windows back; the tour replaces constrainFrameRect for that window's class). A drawn pointer eases to
  each control and ripples on the click. Sketch clicks are real mouse events into the sketcher's canvas, typing is real
  key events (into the dimension box), "call"s do what a SwiftUI control does while the pointer clicks it (in-process
  accessibility sees no SwiftUI controls: already in DON'T DO THIS AGAIN, relearned because this doc wasn't read first).
  Control positions are MEASURED from the tour's own window pictures (`{"snap": "file.png"}`) for a 1280x720 window.
  Also: zoom onto part of the window, tweens of a part's blend / position / size / extrude and the scene's light,
  scrolling a list, a corner badge ("render sped up": virtual time runs the path tracer faster than life).
- **Tutorial v3.1 = the second cut** (the video kept locally, not in this repo; its six showcase steps
  re-recorded alone and spliced in frame-exactly, 4058-6061 of 9115, after a panel-scroll fix: a panel keeps its scroll
  across selections, so tours scroll "to" exact positions, measured from the list's top, which under the toolbar sits at
  -contentInsets.top, 52 pt, not 0).
- **Tutorial v3, second cut (5 min 3 s, 30 steps; his 07:08: "give samples in the modeler of how you did... the pillars
  and the waves and the sun... same thing with Michelangelo's David... rotating the scene around a little bit"):** the Sea
  Gate in the window (the Wind and Foam sliders dragged, the sea following; the two columns and the beam selected in the
  list; then the path-traced picture) and David in the window (turning live, ~30 ms a frame from his 2048 bake; an add
  group and a carving group selected, their blobs outlined; the tree of groups; Bake 2048). Tours can now move the Scene
  panel's light and sea sliders. ⚠ A scene's NAME shows in the window title: the Sea Gate's saved name carried his
  monitor's nickname, so the tour opens a renamed copy (tour3/seagate.json). Check titles before recording a scene.
  His drawing-views idea (fillets in standard views, edited both ways) is banked in docs/ROADMAP.md, parked for his level.
- **Tutorial v3, first cut** (4 min 34 s, 27 steps): the hands-on part builds a bracket in the real window: sketch on the floor, a
  rough rectangle and circle, five dimensions typed (80 x 50, hole 20, centred by 40 and 25), a corner pinned ("Fully
  defined"), two dimensions changed (100 wide, hole at 50), corners filleted, extruded 10 mm, Finish; in 3D a cylinder
  boss blended in (0.003), a second cylinder set to Subtract bores the hole, the parts list walked, the light swept,
  glossy blue paint, Render to 96 samples. The thank-yous: one spoken line, the names on two cards. The desktops still has
  the top monitor's nickname replaced by "Top". Narration NOVA, 1,639 new characters. Scripts: scratchpad tour3/
  (handson.py the actions, build_v3.py the steps, mux_v3.py the sound).
- **FIXED, found by the recording (Sketch.swift `jacobian` and the damping in `solve`):** dimensioning a hole 40 mm from a
  plate's left edge flung the hole 22 mm DOWN, which no constraint asked for. The numeric Jacobian's rounding noise read
  as a ~6e-10 slope for a coordinate nothing holds, and the damping it was divided by was 1e-14, so the free coordinate
  took a 20 mm step. Now entries under 1e-7 of their row's largest are zero, and the damping has a floor of 1e-9 of the
  stiffest coordinate's. Self-test `sketch: a hole dimensioned 40 mm from the left edge moves only across` (before:
  22.18 mm; after: 0.00009 mm) and `then 25 mm from the bottom edge`. **Self-test 226/226**; the 50 Fusion 360 designs
  still 0.9945 (the Fusion import doesn't use the solver).
- **Also fixed, also found by the recording (SketchEditor.swift `dimensionClick`):** a new dimension's value box opened in
  the middle of the canvas, because its label had not been drawn yet; the canvas draws first now, so the box opens on the
  label. `labelRect(id)` tells a tour where a dimension's value sits (`{"dim": 40}`).

**2026-12-06 overnight (commit time below): THE PRINT PLAN, A PRINT SELF-TEST, TUTORIAL V2.**
- **His word, 23:03-23:06:** the print module waits ("we could just hand this off as an STL"); the printer will be
  FILAMENT; borrow slicing and supports from the big open slicers ("no reason to reinvent the wheel"); the goal is one app,
  model to print. docs/PRINT-PLAN.md: the research (sources linked, UNVERIFIED marked): every major slicer is AGPL-3.0, so
  Chimera (MIT) RUNS one as a separate program and never links or copies it; OrcaSlicer first (headless CLI, supports
  by setting keys, printer profiles for Bambu / Creality / Prusa / QIDI, universal macOS build); sending: Klipper's
  Moonraker is one HTTP call, PrusaLink one PUT, Bambu only in Developer Mode (LAN only) and in dispute. Stages and a spike
  before stage 2. Nothing downloaded or built.
- **Self-test 224/224** (8969167): a sphere and a bored sphere (a napkin ring) exported at 1 mm: sealed, Euler 2 and 0,
  volumes 0.01% and 0.07% off the closed forms. The export reports the Euler number. Installed in /Applications 23:11
  (the old copy kept aside; Chimera was not open, only a leftover test copy of mine, stopped).
- **Tutorial v2** (3 min 33 s, 16 steps; the desktops still has its folder path covered): two new narrated
  lines (Stanford models; sealed meshes ready to print, the Bunny from below), and the two live steps as the 3D view alone,
  full frame (`{"full3d": true}` in Tour.swift). **Why not the window:** drawing the views (cacheDisplay) laid the last
  scene's text over this one's; the layer tree is clean only for AppKit views, every pure-SwiftUI view (tools, inspector)
  comes out black (SwiftUI draws them on the GPU). A tour can now size its window apart from the video (`"window"`).
- **Found:** a tour launched with `open` is its own app to macOS privacy, so a fresh build reading ~/Documents waits on a
  permission prompt; at 23:30, with nobody to answer, the recording froze opening a picture there (the main thread in
  open()). Tour inputs now live outside Documents and the tour ran from a shell (which carries the terminal's access).

**2026-12-06 23:00: EXPORT FOR PRINTING: SEALED MESHES FROM THE FIELD.**
- **Asked for** (22:46-22:48): print organic things from this, not faceted; "a built-in slicer and all the build supports...
  a whole module... from the get". This is its first piece.
- `--export-print scene.json out.stl --height-mm H [--cell-mm c] [--hollow-mm t] [--baked N]` (PrintExport.swift): the field
  measured on the GPU in 8x8x8 bricks near the surface (a coarse pass with an uncapped probe decides which), marching
  tetrahedra (6 per cube round the main diagonal: every tet edge is a unit step, so a crossing vertex is keyed exactly by
  its lower grid point and one of 7 directions, shared by every triangle on that edge), binary STL in millimetres, Z up,
  scaled by the extracted surface's own height. Checks: in the app (edge uses) and tools/check_stl.py, which reads the
  WRITTEN file, welds by exact position and counts edge uses, degenerate triangles, pieces and the Euler number.
- **Found by the checks on the way:** dropping zero-area slivers opened 20 holes (never drop a triangle); slivers whose
  corners welded into one point left 14 zero-length edges (a value within 1/1000 of a cell of zero is moved that far out);
  heights came out 15% short (scaled by the parts' reach box, not the surface).
- **Results:** the 35,459-blob Dragon at 60 mm, 0.2 mm cells: 2,010,520 triangles in 3.6 s, sealed, 1 piece, Euler -8 (a
  closed surface with 5 handles: tail and legs loop into the body), 34.3 cm3. The 35,045-blob Bunny at 80 mm, 0.15 mm cells:
  4,527,768 triangles, sealed, 1 piece, Euler 2 (a closed sphere-like surface) from a scan with 5 holes (223 open edges at
  its base); seen from below, the scan's field shows ragged rims at the holes, the blobs a clean sealed base.
- Next (the module): superseded at 23:06 by his word (filament, borrow the slicers): see docs/PRINT-PLAN.md.

**2026-12-06 22:37: THE STANFORD TEST MODELS, AND THE PRIOR ART.**
- The standard scanned test models (Stanford 3D Scanning Repository: free for research with credit; not commercial, not
  in a product; kept local, never in this repo) at 0.8 m, each through the same process: a quick BlobFit body (detail 1,
  about 300 blobs), carving with flat pads (rounds 4, 2.8, 2 mm, tau 0.04 mm; parity reached by itself each time), the
  clean-up, a 2048 bake, renders beside the scan, `--blob-compare --baked 2048`:
  Dragon 35,459 blobs, mean 0.033 / 0.041 mm both ways, 0 inside/outside disagreements in 4.5 million points;
  Happy Buddha 35,356, 0.045 / 0.056 mm, 5 in 4.3 million; Armadillo 35,513, 0.045 mm, 0 in 4.5 million. By eye, each
  matches its scan (scales, teeth, claws, the Buddha's thin drapery and holes). The Armadillo PLY is big-endian, which
  Chimera's PLY reader does not take; it was converted to OBJ (345,944 faces, every byte used). Bakes at 0.8 m have
  0.4 mm cells and run to 700 MB at 2048 (the cache keeps itself under 4 GB).
- docs/PRIOR-ART.md: the established building blocks (Muraki 1991 fitted blobs to range data; SIF summed Gaussians;
  learned CSG with difference; log-sum-exp smooth booleans; Gaussian splatting) and what the search did not find (this
  combination, subtractive groups fitted per primitive to a real scan, this accuracy, flat pad seeds). Not a novelty claim.

**2026-12-06 21:52: THE FIRST TUTORIAL VIDEO, RECORDED BY THE APP.**
- 3 min 14 s at 1920x1080, 30 fps, made with Tour.swift: 14 steps timed to a narration (ElevenLabs, a designed voice), two
  live segments (the demo scene orbiting; the baked 47,796-blob David), stills with a slow push-in, title and credit cards;
  subtitles drawn on and a switchable mov_text track. Narration muxed by ffmpeg, each line padded to its step's exact
  frame count (video 193.77 s, narration 193.73 s). Checked by frames and by level (mean -20 dB, peak -4.9 dB, no silence
  over 2.5 s). The tour script and the narration live with the user's files (they hold local paths), not in this repo.
- Known: the live app frames show the side panels small (the window is recorded at 1920x1080; record it smaller and scale
  up next time).

**2026-12-06 21:45: FLAT PADS: DAVID AT PARITY WITH HALF THE BLOBS.**
- **What was wrong** (seen on Athene's faceted face as cobblestones, and on David's smooth skin as dimples): every carving
  seed was a ball. Where the model is off by a tenth of a millimetre over a patch, the fix is a thin even layer; a ball
  added is a bump, a ball carved is a pit, and from a ball the fit settled for the compromise.
- **Ruled out first, by measurement:** the bake (the baked head measured as true as the live blobs: `--blob-compare
  --baked N`); then too-sparse samples (a fine skin round each round's seeds, a third of s apart, with layers in
  proportion to s: kept, it does no harm, but the face stayed pocked).
- **The fix** (BlobCarve seed, padRotation): each seed is a flat pad along the surface, 3:1, its short axis on the normal,
  its flat side where the surface should be. Checked in the self-test on 1,000 normals (worst 0.0066 degrees).
- **David** from the 778-blob body with pads (rounds 4, 2.8, 2, 1.5 mm, tau 0.04 mm): parity reached at 47,926 blobs, mean
  0.036 mm (the balls needed 90,695 for 0.037). After the clean-up, 47,796; baked at 2048 (283 MB, 23 s): 0.046 / 0.051 mm
  both ways, 99% under 0.22 mm, 1 inside/outside disagreement in 1.5 million points; the head close-up matches the scan
  by eye (a close-up render of the scan, 90,695 balls and 47,796 pads side by side).
- **Athene** with pads: mean 0.073 mm (balls 0.096), the head 0.043; the face smooth again, some bumps left at the hair band.
  Her scan's base is hollow at the back and the blob body filled it (5 cm of material the scan lacks, out of sight).
- **The clean-up** (`--blob-despeck`) also removes FLOATERS (a body blob wholly outside the scan) and reports where the worst
  extra material is; `--blob-compare` prints the head on its own.
- Self-test 223/223.

**2026-12-06 21:06: CARVING TO PARITY, THE TOUR RECORDER, A HOUSEKEPT CACHE.**
- **Asked for** (19:39, 19:51): "much smaller blobs... like 10,000"; "keep evaluating and keep subdividing... until we're at
  parity almost with the actual original". Don't stop to ask.
- **Carving** (BlobCarve.swift; `--blob-carve body.json scan.json out.json [budget]`, schedule in CHIMERA_CARVE="4,2.8" or
  "2,1.5,1.1/0.05" for a fixed tau in mm; resumes on its own output): rounds at a falling scale s on top of a BlobFit body;
  each adds a "Detail r" group (goop blobs where the model is too thin) and a "Carving r" group (goop blobs SUBTRACTED where
  it is too fat). Exact: U = -kd log2(2^(-B/kd) + SD), M = kc log2(2^(U/kc) + SC), B measured by the GPU on the scene as
  written; after every round the GPU re-measures and the stage check compares (David: mean 0.0000-0.0009 mm). Samples: a
  skin of 2.09 million points stepped onto the scan (1.8 mm, 0.9 mm at head/hands/base) with 9 offsets along each normal.
  Seeds: one per 2s cube off by more than tau, the worst first (capped per round); blobs bounded (move s, radius 0.25-1.5 s,
  8:1), blend s/4; refined in parallel (cells wider than twice the reach, 8 colours, disjoint points); speck removal (an
  adding blob outside the scan). First try placed 47,000 blobs in round one with a 3 cm reach: hours; now 1-2 min a round.
- **David** (from the 778-blob body, mean 0.62 mm): 18,778 blobs (4 + 2.8 mm) mean 0.097 mm; 54,768 blobs (+ 2, 1.5,
  1.1 mm at tau 0.05 mm) mean 0.049 mm, 95% under 0.165, the head 0.039 mm. Measured the other way too
  (`--blob-compare model.json scan.json`: the model's own surface to the scan, and inside/outside disagreements):
  0.082 mm mean, 6 of 4.5 million points disagree. Baked at 2048: 278 MB, 24 s, renders the 540x960 shot in 5.1 s.
  Seen: the face and curls match the scan; left: one speck at the shoulder (from before speck removal) and faint dimples.
- **Bake fixes:** (1) the measuring renderer's part grid caps far distances (exit + margin): with a 1 cm margin every brick
  looked near the surface (1.7 GB); (2) a group blended into its surroundings has its field READ out to its blend zone, and
  the cap clipped it there (the self-test's blob group came out 6.7 mm wrong where it meets the box). Now the bake measures
  the surface with margin max(1 cm, zone + 2 cells), the corners and the near test with a margin past the reach, and keeps
  whole bricks out to the blend zone (GroupBaker.joinZone). Self-test 222/222 (baked vs live 0.015 mm).
- **Program limit:** 8,192 rows silently cut the scene (parts past it vanished, from bakes too); now 262,144, and past it
  whole top-level groups are left off and the renderer says so (droppedRows). The part grid's margin is 3 cm past 8,192 rows.
- **The tour recorder** (Tour.swift; `open -n -g -a "Chimera Modeler.app" --args --tour tour.json --tour-out out.mp4`):
  the app plays a script of itself into an H.264 file (its own window with the 3D view rendered in, title cards, stills
  with a slow zoom, subtitles drawn on, an .srt beside it); virtual time; the window parked beyond every display, no Dock
  icon, never active; the user's autosave never read or written. Every value after its own flag: a loose word on the
  command line is taken by AppKit for a file to open, and then SwiftUI opens no window (cost an hour on 2026-12-06).
- **Cache housekeeping** (Mesh.swift tidyCache): meshes in temporary folders are never cached; files of another format go
  at launch; the folder stays under 4 GB, least recently used first. It had grown to 7.5 GB: 341 bakes of test meshes and 8
  of an old format (6.8 GB deleted at his word, 19:51).

**2026-12-06 19:31: BAKED GROUPS, AND A FINER BLOB DAVID.**
- **Why** (measured 19:0x, 540x960, 96 samples, denoised, M1 Max, against Blender 5.1 Cycles on the same GPU with the same
  scan, camera and lights): Cycles 3.5 s (127 s on its first run, compiling its GPU code); Chimera drawing the scan (a baked
  field) 5.7 s; Chimera drawing 309 live goop blobs 174 s. Every step of every ray blends every blob near it.
- **Bake** (Bake.swift; a group's "Bake" picker: Off, 512, 1024, 2048): the group alone is measured by the GPU (the
  renderer's own mapD, through sdfProbe) at every point of the mesh bake's layout (8x8x8-cell bricks, 9x9x9 points kept
  near the surface, one value per brick corner elsewhere, distances in cells, Float16; layouts read from Shaders.metal
  meshDist and meshBakeKernel: coarse x fastest, brick b = x + Bx (y + By z), point l = x + 9 (y + 9 z)). A brick is kept
  when its centre is within 1.5x the mesh reach or the field changes sign among its corners (a blob field is not an exact
  distance). The renderer swaps the group's parts for one stand-in mesh part inside the group (sized to the field's box:
  one unit is one metre), so the group keeps its op, blend, style and place; picking maps the stand-in back to the group's
  first part. Only while the field's key matches the parts (FNV over every shape-making number, resolution, format): an
  edit draws live at once and re-bakes 0.8 s after the editing stops. One cache file per baked group (older ones deleted:
  the disk is nearly full). Headless captures bake first (`state.bakes.bakeAllNow`). The stand-in takes the first part's
  colour and material; paint parts inside are not baked.
- **Checks:** self-test 222/222, new "baked groups": a blob group and a cut group baked at 256 (cell 1.75 mm): the baked
  field differs from the live one by 0.017 mm at 99% of 1,197 near-surface points; inside/outside agree at 100% of 38,952
  points; 3 parts drawn instead of 37. Blob David (778 blobs) baked at 1024: 1.9 s to bake, 60 MB, cell 1.97 mm, 5.1 s to
  render the same shot; at 2048: 21 s, 258 MB, cell 0.99 mm.
- **Finer Blob David** (BlobFit detail 2: a thin shell of extra samples, doubled at the head, hands and base; blobs to 1 mm;
  k 2 mm): 778 blobs, the scan's surface to the model mean 0.51 mm (95% under 1.83 mm), the model's to the scan 0.95 mm;
  was 309 blobs, 1.11 mm. The new stage check: the written scene drawn back by the renderer matches the fit at 20,000
  surface points to 0.002 mm mean (the writer used to clamp every blob to 2 mm whatever the fit allowed).

**2026-12-06 18:06: DESKTOP BACKGROUNDS, ONE PER MONITOR.**
- **Asked for** (17:31, three monitors now: a vertical 24" for code, a 24" above the Mac, the Mac): a different background
  for each, and a program to assign them; "one is a vertical and one is a different setup".
- **The window** (Desktops.swift; Chimera menu "Desktop Backgrounds…", shift-command-B): the monitors drawn the way macOS
  arranges them, each showing its picture now; the library (`~/Documents/Chimera Modeler/Desktop Pictures`); click a
  monitor, then click a picture (or drag a picture onto a monitor); Fill or Fit per monitor; a name per monitor; "Put Them
  All Back" sets every remembered picture again. Pictures are set with NSWorkspace (as System Settings does: the Space
  showing on that monitor now). Monitors are known by display UUID (a name and a picture stay with the physical monitor);
  their own pixels come from the mode macOS marks native (kDisplayModeNativeFlag): 3456x2234, 1920x1080, 1080x1920 here.
- **Render for a monitor:** "Render the Open Scene at WxH" runs the app itself headless (`--capture ... --gentle`) as a child
  process the app owns (stopped when the app quits), into the library. "Compose for it in the 3D view" draws the monitor's
  frame over the view (the largest rectangle of its shape that fits; the outside hatched; its own menu bar, Dock and icons'
  column inside), and the render narrows the field of view to match: hs = 1 if the monitor is narrower than the view,
  else viewAspect / monitorAspect; fov' = 2 atan(hs tan(fov / 2)). Checked in the self-test against the frame worked out on
  its own, both ways.
- **The camera's field of view is now saved** (`camera.fov`, SCENE-FORMAT.md; absent = 40, so old files are unchanged).
- **Three backgrounds** (tools/backgrounds/three_desks.py, from scenes already made; renders in the library): Sea Gate at
  Sundown 1920x1080 (the ruin's gate on the right third, the sun setting through it, the horizon on the lower third); David
  in Low-Key Light 1080x1920 (Blob David, a warm key from high at the side, a cold rim; local only, CC BY-SA); Forested Island
  at Sundown 3456x2234 (the island on the left third, the sun on the horizon at the right). The first island camera turned
  the wrong way: a HIGHER azimuth is LEFT in the picture (the view's right is its azimuth minus 90).
- **Checks:** self-test 221/221 (new: desktops: the frame and field rule, the saved field of view both ways, every monitor
  found with its native pixels the way it is turned and a UUID of its own); the window drawn by the app itself
  (`--desktops-snapshot out.png`, a real window parked beyond every display, never active, so it never shows or takes the
  keyboard). NOT tested by me: setting a picture on a monitor (that changes his desktop: his first click is the first test).

**2026-12-06 17:12: BLOB DAVID, AND THE FUSION 360 GALLERY TEST.**
- BLOB DAVID (BlobFit.swift; `--blob-david in.json out.json [blobs] [blend]`): the scan rebuilt from the modeler's own
  ellipsoids, blended "goop" (base-2 log-sum-exp: exactly associative, so the fit optimises exactly what renders, however
  the blobs are grouped). The GPU measures the scan's distance at ~470,000 points (new sdfProbeKernel / Renderer.sdfProbe);
  seeds from k-means of the inside (a solid ellipsoid's axis variance is r^2/5); each blob refined by Levenberg-Marquardt on
  its 9 numbers with the others' blend cached; growth where the inside is missed (head and hands weighted 4x); strays and
  spikes removed (a tip probed more than 4 mm outside the scan); grouped by anatomy (head, neck, torso, pelvis, arms, hands,
  legs, feet, base: height bands and sides, approximate: the raised hand counts as torso). Bounds found by looking: a
  blob's radii 2 mm to 25 cm, at most 12:1, its centre in the statue's box (the solver had grown 2 mm sheets hundreds of
  metres wide that swallowed the camera; the error near the statue never saw them).
  Result (k 3 mm, 500 grown, 309 kept, 8 min on the M32): the scan's surface to the model mean 1.11 mm, 95% under 3.77 mm;
  the model's to the scan mean 1.27 mm, 95% under 3.47 mm (at the 1.7 m scene scale; x3 for the real 5.17 m statue).
  The scene is derived from a CC BY-SA scan: kept local (Documents/Chimera Modeler/blob-david*.json), never in this repo.
- FUSION 360 GALLERY TEST (FusionImport.swift; `--fusion-test JSONDIR OBJDIR N out.txt`): Autodesk's 8,625 real
  sketch+extrude designs (non-commercial licence; data local only). 200 designs' JSON and finished OBJ read by byte ranges
  from the 2.1 GB archive (24 MB kept; tools/zip_range_fetch.py, outside the repo). Each rebuilt as extrude parts (profiles
  of lines, arcs, circles, NURBS and ellipses as polylines; one side / symmetric with is_full_length / two sides with either
  side negative; cut, join, intersect) and scored by overlap (IoU) with Autodesk's own solid, tested exactly by ray
  crossings against its triangles (a baked distance field lost a 0.15 mm sliver). RESULT, 200 designs: mean IoU 0.9939,
  median 0.9982; 91% at 0.99 or better, 98% at 0.95, 99% at 0.90. The self-test runs the first 50 when the data is present
  (0.9945). Found and fixed by it: a taper must grow from the sketch's plane either way (it grew from the range's start,
  wrong for downward extrudes; Fusion's + widens, settled by the score), two-sided spans with both ends on one side.
  Left: offset starts (1 in 391 extrudes), drafted corners rounding slightly (an offset outline, not a true draft).

**2026-12-06 15:50: NX-CLASS: SKETCH PLANES, SKETCH ON A FACE, SWEEP, LOFT.**
- Sketch on the floor, facing front, from the side, or ON A FACE: Sketch > On a face, then click any part; the GPU's
  pick now returns the surface normal, the new sketch is placed on that plane (rotation built from the normal: the part's
  z lands on it within 0.00012 from any direction), in the same group right after the part, so Cut cuts into it.
- SWEEP (type "sweep", GPU-coded as an extrude with mode 1): a profile (across u, up v) carried along a path drawn in
  the part's plane; open ends capped flat; sharp path corners turn with a round join (a corner is an arc of zero
  radius: the first version ran the profile on past corners, seen in the render). Closed paths: frames, rings, gaskets.
- LOFT (mode 2): a bottom sketch blending into a top one over the height (their distances mixed by height, step
  factor for the lean). The sketcher shows Profile | Path (sweep) or Bottom | Top (loft).
- Sketched parts now start SHARP (no blend, no rounding): a smooth blend reaches 4x its value and the room-scale default
  (8 cm) swallowed a 10 cm part whole when cut (found by the self-test's face cut).
- Checks: self-test 219/219 (13 new: rotations from normals, the box top's normal, a hole sketched on a face and cut
  5 mm, a pipe's top / side / capped end, a square frame's edge / top / empty middle / no run-on / round corner, a loft
  square to circle exact at half height (35 mm), its top and foot). Scenarios 30/862/0 incl. "NX-class: planes, faces,
  sweeps, lofts". Not yet: sweeps along 3D (non-planar) paths, mitred corners, a history tree you edit in order.

**2026-12-06 15:22: THE SKETCHER, PARTS 2 AND 3: THE EDITING KIT AND THE SKETCHER WINDOW.**
- SketchOps.swift (part 2): intersections; trim; extend; fillet and chamfer that keep a VIRTUAL SHARP (the corner stays
  as a point on both lines, lengths given to the lines become distances to it, so rounding never moves the part's
  sizes, as NX / Fusion do); offset of line/arc chains and circles (lines held parallel at the distance); mirror (held
  symmetric); linear and circular patterns; rectangle, slot and polygon builders; DXF and SVG import.
- SketchEditor.swift (part 3): the sketcher takes the window while you sketch (the 3D view stays beside it, live). An
  NX-style palette: Draw (select, line chains, rectangle, centre rectangle, circle, 3-point arc, tangent arc, slot,
  polygon, spline, point), Modify (trim, extend, fillet, chamfer, mirror; More: offset, patterns, construction, delete),
  Measure (smart dimension: click, place, type), Constrain (12, applied to the selection; a constraint that would
  over-define the sketch is refused and says so). Snaps that become constraints as you draw (endpoint, midpoint, on a
  curve, H/V with the last point, alignment guides, grid). Type a number mid-line for an exact length. Colours: blue
  free, white decided, orange dashed construction, red conflicting; the status bar counts degrees of freedom ("Fully
  defined"). Drawing-style dimensions; constraint badges; units mm / cm / m / in / ft (4' 6" understood); Insert a DXF /
  SVG or a picture to trace (scaled, faded). Wheel zooms at the pointer, two fingers pan, right/middle drag pans, F fits.
  Add panel: Sketch (on the floor, extruded up) and Sketch turn (revolve); every extrude/revolve has Edit the sketch.
- Solver fix found on the way: tangency at a shared end is now "radius square to the line" (first-order exact); the
  distance form meets at a double root, so the freedom count saw a fillet's ends as free.
- Fixed: a sketched part read back with the type's starting profile added (decoding started from defaults).
- Checks: self-test 206/206 (8 new: trim, fillet, fillet keeps sizes, offset, mirror, patterns, DXF, SVG). Scenarios
  29/856/0 incl. "sketcher: draw, constrain, dimension, extrude" (a refused conflict, typed "120" and "3 in", undo/redo).
  `--sketch-demo out.json` writes a fully defined bracket plate (32 constraints, 0 freedom); `--sketch NAME` opens the
  sketcher on a part at launch.
- NEXT (NX-class, agreed): sketch on a part's face or any plane, sweep along a path, loft between sketches; and the
  Fusion 360 Gallery test set (8,625 sketch+extrude designs; licence: non-commercial research; needs his OK to download).

**2026-12-06 14:54: THE SKETCHER, PART 1 OF 3: ITS CORE (level agreed: Full Sketcher, built so NX-class can follow).**
- Sketch.swift: points, curves (line, arc, circle, spline; any as construction) and constraints named as Fusion 360
  names them (coincident, horizontal, vertical, parallel, perpendicular, tangent, equal, midpoint, symmetric, concentric,
  collinear, point on curve; dimensions: distance, length, dx, dy, radius, diameter, angle). A Levenberg-Marquardt
  solver over every free coordinate and radius (moves things as little as it must; a dragged point pulls softly);
  degrees of freedom from the Jacobian's rank; which points are fully decided; which constraints can't be met. Units mm
  / cm / m / in / ft, lengths typed like 4' 6" or 3.5 cm.
- The shape: every closed curve's segments (open strokes pruned), filled even-odd, so a loop inside a loop is a hole.
  The GPU profile block is now explicit segments (any number of loops), with extrude extents (one side, symmetric, two
  sides), taper (draft) and a revolve's angle (cut faces closed). A tie rule for points exactly on a shared chord (a
  circle's two halves) found by the self-test.
- Checks: self-test 198/198 (16 new: a rectangle's freedom 1 then 0, a dimension change, a conflict caught, a drag that
  keeps it square, a tangent slot exact, a 30 degree angle, feet and inches, a plate with a hole, a 20 degree taper, a
  half-turn revolve). NEXT: part 2, the editing kit (trim, extend, offset, fillet, chamfer, mirror, pattern, DXF/SVG
  import); part 3, the sketcher window (the NX/CATIA-style 2D view).

**2026-12-06 14:13: FORESTS (the second half of "mountains and procedurally generated trees and forests"; models:
Vue's EcoSystems, Plant Factory).**
- A `forest` part (Forest.swift; Shaders.metal treeConifer / treeBroadleaf / forestDist / forestPaint; type 12): one tree
  slot per grid cell (jittered), filled by ecosystem rules on the CPU when the scene is packed: not steeper than the
  slope limit, under a ragged tree line (and stunted toward it), never in open water, more often where the terrain's
  flow map says water runs; seeded. On the GPU, instancing by the grid: a point reads only its 3x3 slots, so thousands of
  trees cost what nine do; steps never pass half a slot unseen, and above every crown they drop straight to the
  tallest. Trees: a five-tier conifer with notched branch tips, a broadleaf of five clumped balls broken by two noises;
  trunks and crowns coloured apart, crowns varied tree to tree.
- Panel: Trees (conifers / broadleaf / mixed), Shuffle, Grows on (a terrain or the floor), Spacing, Tree height,
  Variation, Density, Tree line, Steepest, Likes water. The terrain panel has Plant a forest on it (sized to the land).
- Checks: self-test 182/182 (2 new: 3,403 trees placed, none above the tree line or on ground too steep; on open ground
  every slot filled and the GPU meets each conifer's tip where its slot says, within 4.5 cm). Scenarios 28/845/0.
- Cost: a forested island path-traces in about 225 s at 1500x1000 / 96 samples (40 s bare): the next thing to speed up
  (a coarse canopy height grid would let rays skip the empty air between crowns). Crowns are still a little soft and
  round close up; leaves as cards or a canopy micro-noise would be the next step.

**2026-12-06 13:59: TERRAIN (asked for: Ryan Bliss's tools, "mountains and procedurally generated trees and forests...
get all that baked into this"; researched: Vue, Gaea, World Machine).**
- A `terrain` part (Terrain.swift; Shaders.metal terrainDist / terrainPaint; type 11): a 512x512 heightfield in its box,
  made the way Gaea and World Machine make one: ridged multifractal (Musgrave) + fBm, domain-warped; an edge mask (a
  noise-warped island coast, a fade, or a cut block); HYDRAULIC EROSION by raindrops (Beyer 2015 droplet method: up to
  350,000 drops with inertia, capacity, erosion brush, deposition; speed grows downhill, the sign Lague's popular port
  has backwards), keeping FLOW and DEPOSIT maps; a light smoothing that removes the droplets' pockmarks; THERMAL
  EROSION (talus slumping). Then painted on the GPU by slope, height, flow and deposit (rock, ground, channel soil,
  sediment fans, a ragged snow line lower in gullies and on shaded faces, sand by open water), in 4 looks or plain.
- The GPU surface is a Catmull-Rom patch through the heights (smooth up close); the distance is the height gap over a
  per-tile slope bound (16x16 texel tiles with their neighbours), never a step past a tile: safe and fast.
- Made in the background (TerrainLibrary: newest wish per terrain wins, so dragging a slider erodes only where it stops;
  the old land shows meanwhile); headless runs make it on the spot. About 5 s per terrain on the M32.
- Panel: Kind (Alpine range, Rolling hills, Desert mesas, Volcanic island, Arctic peaks), Pattern + Shuffle, Features,
  Ridges, Roughness, Warp, Erosion, Scree, Edge, Look, Snow line. Add panel: Terrain button.
- Checks: self-test 180/180 (5 new: the same spec makes the same land; rain moved earth and never laid down more than it
  took; water gathers low; scree cuts too-steep faces 34% -> 10%; GPU hits land on the CPU's own reading of the ground
  within 0.4 mm, every miss checked as a true miss). Scenarios 28/839/0 incl. "terrain: an island range, eroded and
  painted". Bugs caught: re-stretching heights after erosion undid the weathering (the self-test showed it).
- Not yet: forests on it (next: item 5), close-up detail below a texel (a micro-noise layer), terrains in the web version.

**2026-12-06 13:36: OCEAN V2 (asked for: "that water... seems very matrixy... go look at best practice for water
generation in both game engines and current rendering engines").**
- **Why the old water looked like a grid:** ten fixed sine trains bending a flat plane's normal. Replaced entirely.
- **Now** (Ocean.swift; Shaders.metal ocean*): the film/game method (Tessendorf FFT ocean). A JONSWAP spectrum (wind,
  fetch) with Hasselmann directional spreading, constants checked against the Aeolus Ocean paper (arXiv 2307.06688,
  following Horvath 2015); random amplitudes per wave, seeded; three FFT cascades 256x256 (the biggest 12 peak wavelengths
  across, each next 7.3x smaller, so no tiling); per cascade height, sideways "choppy" displacement (points move toward
  crests: sharp crests, wide troughs), slopes and the displacement's derivatives, with mip chains, in one GPU buffer.
- **On the GPU:** the true wave surface is marched (heightfield, halved down to 0.3 mm) out to 150x the crest height, the
  flat sea beyond; the chop is undone with Newton steps (plain repeats wandered on steep crests and left seams); waves a
  pixel can't show become roughness (their slope variance, exact per mip level, plus the spectrum's tail past the grids),
  so far water turns into the soft glitter band under the sun with no shimmer; the surface is a dielectric skin (F0 0.02)
  over a matte body in the path tracer (sun glitter by MIS like every other glossy surface); whitecaps where the surface
  folds (the Jacobian), at the coverage MEASURED for the wind (Monahan and O'Muircheartaigh 1980: 0.5% at 8 m/s, 1.8% at
  12); light through thin crests toward a low sun. Objects stand in it with true waterlines.
- **Panel:** Wind (with its Beaufort name), Wind toward, Fetch, Waves, Choppiness, Foam, Wave pattern + Shuffle.
- **Checks (self-test 175/175, 14 new for the ocean, every one against an outside number or a second derivation):** the
  FFT's axes/scale/sign on single known waves; Parseval; the grids hold the spectrum (0.2082 vs 0.2071 m^2 by
  quadrature); waves run with the wind (29.9 vs 30 degrees); Hs 1.82 m vs the growth law's 1.42 (the fits differ, known);
  maps vs finite differences (correlation 0.9998); whitecaps on crests; the analytic normal vs finite differences of the
  surface (0.83 degrees on 8.2); GPU = CPU (0.2 mm); slanting rays land on the waves; roughness exactly = the tail (sharp)
  and tail + all waves (averaged); total slope variance 0.038 vs Cox and Munk's measured 0.044; whitecap coverage 1.80% vs
  the law's 1.84%. Scenarios 27/820/0.
- **Bugs found on the way (all fixed, each by looking first):** a march step could jump the whole wave band (1 m off; the
  self-test caught it); bright lines along folded crests (chop: Newton fixed the undo, lower default chop 0.8 and a
  bigger first patch made crests short and varied); dark olive lines on crest backs (the shading normal faced away from
  the eye and paths went under the sea: bent toward the eye, as engines do).
- **Renders:** golden hour through a ruin, and a force-6 day with whitecaps (kept outside the repo; where: the private
  open-issues sheet).
- Not yet: animation (time) is built into the method but not wired; foam is a flat white (a foam texture would help close
  up); no refraction into clear shallow water (the body is opaque deep sea).

**2026-12-06 13:05: PROFILES: EXTRUDE AND REVOLVE (asked for: "you can design a profile in 2D and then rotate it
around... You need an extrude command").**
- Two new part types (Profiles.swift; Shaders.metal sdProfile / profileDist, types 9 and 10): `extrude` (a 2D profile
  pushed out along the part's depth, every edge rounded by Rounding) and `revolve` (spun round the part's y axis).
- **Arcs, not facets:** each segment is straight or a true circular arc (a bulge, as in CAD polylines). The GPU measures
  the exact distance to lines and arcs (Quilez's sdPolygon plus arcs: crossings of the chords, flipped in each arc's
  sliver), so an arch, a disk, a ball or a rounded corner is perfectly round at any size. "Smooth" lays a Catmull-Rom curve
  through the points down as arcs (4 a span), after the part's stretch. The first try was straight segments only: the
  round arch came out faceted (8-sided at 14 points), which is why arcs went in.
- **The editor** (inspector, when an extrude or revolve is selected): the profile at the part's true proportions on a grid
  of tenths; drag points; drag a segment's diamond to bend it into an arc (orange = bent; back onto the line snaps
  straight); double-click to add a point (on an arc, both halves keep the curve); option-click to remove. Shape presets:
  Square, Arch, Disk, Rounded square, Star, L, Blob / Vase, Bowl, Ball, Bead, Column base, Cylinder. Add panel: Extrude
  and Revolve buttons. The wireframe draws the profile front and back (extrude) or four ways round plus rings (revolve).
- **Checks:** self-test 161/161 (22 new: a square extrude is a box on all 3 axes, rounding leaves faces in place, a
  triangle's apex and slant, a two-arc disk at 45 degrees, the arch's crown, opening and 45-degree crown, a one-arc ball,
  a rounded square's corner arc, a smooth bead's top and waist, a revolve inside a group with a cut). Scenarios 27 / 818
  / 0, incl. "profiles: extrude and revolve" (every preset, move, bend, smooth, a hollow, size by handles, group + turn).
- Not yet: the goblet/lathe builder in Architecture.swift still builds from stacked parts; moving it onto `revolve` is a
  follow-up. The web version doesn't draw these two types.

**2026-12-06 12:31: THE CSG TREE (asked for: "make sure everything is additive and subtractive and that things don't get
messy... how many levels of depth... pull things out and move them up a level").**
- **Before:** a flat list; each part in an object; inside an object each part's op worked on everything above it (a left
  fold): one level, and (A - B) + (C - D) couldn't be said (D cut A too). Groups (`link`, this morning) only moved together.
- **Now** (Model.swift CSGGroup / csgTree / csgProgram / packParts / buildPartGrid / normalizeTree; Shaders.metal
  mapDAll / mapD / mapM): groups inside groups, 16 deep. A group starts from nothing, its children fold in (each with its
  own op), and it joins its parent with its own op, blend and style. Order among siblings = where each one's first part is
  in `parts`. On the GPU the tree is a program (part rows + a group's opening row 15 and closing row 14) run as a stack
  machine; an add or subtract group whose bounding sphere is too far is skipped whole; the part grid lists, per cell, the
  parts that reach it, every group they sit in, and every intersecting child of a present group (an empty one comes out
  right). Old scenes: parts with no parent go into a top-level group named by their `group`: identical results.
- **Editing** (Grouping.swift, Panels.swift Outliner / GroupInspector): the parts list is the tree (groups with op, lock
  for one piece, blend; parts indented), drag a row onto a group to put it in, onto a part to put it just before; Group ⌘G
  (a one-piece group where the first selected thing was), Ungroup ⌥⌘G, Out a level, Into the one above, Earlier / Later
  ([ / ]), duplicate and repeat copy whole branches; a click on a part in a one-piece group selects the group, the list
  reaches the part itself. Inspector: a part's "In group" picker (by path); a group's op, blend, style, one piece, hidden,
  "level n of 16". Fixtures are one-piece groups; the morning's `link` folds into the tree and goes.
- **Checks:** self-test 139/139: every older check unchanged (old scenes through the tree), plus (A - B) + (C - D) (D
  leaves A whole, cuts C), a subtracted group, an intersected group, two groups blending, a part 16 deep, a hidden group,
  grid vs plain walk on a nested scene (0 of 40 disagree). Scenarios 26 / 789 / 0, incl. "the CSG tree: nest, unnest,
  reorder, drop in" (a knob before or after a cut in its group; out a level and back; a designer urn dropped into a group
  and out again; 16 levels by grouping 20 times; ungroup all the way back; undo/redo).
- **New flags for looking at the panels:** `--open scene.json --select NAME --window-snapshot out.png` (autosave off; the
  app draws its own window into a picture, light mode, and quits).

**2026-12-06 11:50: HAZE AND THE OCEAN (scene builders from the 2026-12-05 list).**
- **Haze** (settings haze, hazeHeight, hazeColor; Shaders.metal hazeDepth / applyHaze): thickness sigma0 e^(-y/H) along
  the camera's first stretch, integrated exactly; what reaches the eye is the scene x e^(-depth) plus the haze's colour
  for the rest. Level and downward rays to the sky are swallowed (the horizon fades), upward ones cross a finite depth (the
  zenith stays clear). Both views. Self-test: level ray = the haze colour, straight up = e^-0.3639 world + rest haze, exact.
- **Open water** (settings water, waterColor, waterWaves, waterWaveSize; the floor becomes an ocean to the horizon): with
  chance F (Fresnel, IOR 1.33, on the wave normal) a ray bounces off the surface (kept going up), else it enters a purely
  matte body of the water's colour (no shine of its own: the surface is the shine). Ten wind-driven wave trains, 4x to a
  tenth of the wave size, short ones fading where they'd be under a few pixels. Studio view: sky by Fresnel over the
  body. Self-test: calm water from above in a world glowing 1 = F + (1-F) colour, 0.2308 vs 0.2316.
- Uniforms grew two float4 each (haze, hazeCol, water, waterCol): 3 x 64 + 22 x 16 bytes.
- Scenario "an ocean at golden hour, in haze" (12 steps); all scenarios 25 / 758 / 0; self-test 129/129.
- **Tiles and mosaic** (material patterns 10 and 11; Shaders.metal surfaceDetail): laid on the face the surface turns
  toward (the part's two axes across it), so floors and walls both tile; tile size = the pattern scale; grout 6% of a tile,
  darker and rougher; tiles vary 8% in tone; a mosaic's rows are staggered and its tesserae take colours between the two.
  Self-test: white tiles, black grout in a glowing world: a tile 0.937, a grout line 0.013. In the ocean scenario: a tiled
  platform and a mosaic column.
- **Goblets** (Architecture.swift, vase shape "goblet"): a hollow cup turned on the lathe: up the outside (foot, stem with a
  knob, bowl), over the rim, back down the inside to the bowl's floor; walls 6% of the bowl (at least 2.5 mm); real size
  by default (20 cm). The designer's materials gain Glass, Gold and Silver. Checked in the architecture scenario: a ray
  down a glass goblet's middle stops at its bowl's floor (it is hollow).
- Not yet: foam on the water, a sun glitter path check.

**2026-12-06 11:55: REPETITION.** A part or a selection (inspector: REPEAT) repeats as a grid (rows x across, every N feet
or metres, from where it is) or as a ring of N round the upright line through the view's centre (double-click to centre
there), each copy turned to face the centre the same way. Each copy is its own object (neighbours never melt together)
and its own group; lights on the parts come along (Grouping.swift repeatGrid / repeatRing). Checked in the grouping
scenario: 4 across every 3 feet lands 0.9144 m apart in 4 objects; a ring of 6 puts every column 2 m from the centre.

**2026-12-06 11:40: DESIGNED LIGHT FIXTURES (asked for 2026-12-05: softbox panels with cells, a ceiling of them every 3
feet, a chandelier, a wall sconce, "lights that are easy to use").**
- The Light button's menu (and Insert > Add Light > Light Fixture, ⇧⌘L) opens the designer (FixtureView.swift): ceiling
  panel (softbox: width, length, depth, bezel, egg-crate cells across and along, cell depth), recessed can (opening, beam),
  pendant (shade radius, drop), wall sconce (cup radius), chandelier (arms, tiers, spread, drop); finish (white, black,
  brass, chrome, bronze); light in watts and colour by temperature; the ceiling's height; Repeat as a grid every N feet or
  metres. Fixtures.swift builds each from the modeler's own shapes plus its lights, attached to its housing (they move
  with it); each fixture is one object and one group (a click selects it whole).
- A panel's glowing face is its area light, set into the housing behind the egg-crate (its cells are also the light's
  sampling cells); a sconce has an open metal cup. Frosted glass in front of a light would block the path tracer's aiming
  at it (glass is solid to shadow rays) and the room would be lit only by chance: noise.
- Lights now go with their parts: deleting a part deletes the lights attached to it; duplicating copies them onto the copy.
- Checks: scenario "a room with designed light fixtures" (15 steps: a 2 x 3 grid of panels every 3 feet brings 6 attached
  panel lights, a can, a pendant whose bulb moves with it, a two-tier chandelier duplicated (12 flames come) and deleted
  (they go), a sconce; 21 fixture lights in all); all scenarios 24 / 737 / 0; self-test 127/127.
- Known: the fast studio view draws blotchy shadows from a chandelier's arms (its quick soft-shadow estimate with many small
  lights); the path-traced view is right.

**2026-12-06 11:32: GROUPING (asked for 2026-12-05: "shift select multiple objects and group them together").**
- Shift-click a part in the view (or shift/command-click in the list) to add it to the selection or take it out; Group
  (⌘G) gives the selected parts one `link`, and a click on any of them then selects them all; Ungroup is ⌥⌘G (⇧⌘G was
  already Grow a Plant). Select All Parts in the Part menu.
- Several selected: their outlines show; the handles sit at their middle and move, turn and size them all (positions about
  the middle, each part's own turn and size with them; a group sizes evenly). Dragging any selected part drags them all.
  Option-drag moves along the floor (it was shift, which now selects). Duplicate and Delete act on everything selected; a
  duplicated group is a new group. The inspector shows the selection with Group / Ungroup / Duplicate / Focus / Delete.
- A group is not an object: objects (`group`) decide what blends; a group (`link`) decides what moves together.
- Code: Grouping.swift (selection, click, group / ungroup, applyToParts, duplicateSelection), Viewport.swift (shift-click,
  dragging several, the shared handles: dragSelection), Panels.swift (SelectionInspector, the list), App.swift (menus).
- Checks: scenario "grouping: three objects moved, turned and sized as one" (23 steps: shift-click, group, a click selects
  the group, move / turn / size keep the distances between parts and leave the fourth alone, undo/redo, duplicate a group,
  ungroup, delete); all scenarios 23 / 722 / 0; self-test 127/127. Not yet: box select (drag a rectangle).

**2026-12-06 11:45: MULTIPLE IMPORTANCE SAMPLING in the path tracer (the pinned fix).**
- **Why:** everything smoother than roughness 0.2 counted as a mirror: no aiming at lights, so small lights reached it only
  by luck. Grain, and dark specks the denoiser left (the first fabric background at roughness 0.17).
- **Now** (Shaders.metal misW, lightPdfHit, sampleLights, bsdfPdf, trace): every surface but a perfect mirror (roughness
  under about 0.045), glass and clear coat is lit both ways, aiming at a light and following its own reflection, each
  weighted by the power heuristic (Veach 1997). Lights met by any ray now stop it (a panel is opaque from the front).
  Bulbs with a radius are sampled by the cone they fill (exact for a ball of even radiance); a spot's bulb dims outside
  its beam when seen too. Radius-0 bulbs and lights hidden from view stay light sampling only. The sun is weighted the same
  way; sunlight onto a smooth metal that a photon-mapped surface already got by that mirror is not counted twice.
- **Checks** (self-test 127/127): a visible panel on matte 2.2961 vs hidden 2.2964; a 10 cm bulb = a point bulb (I / d^2);
  metal at 0.12 and 0.30 mirroring a panel, weighted vs light sampling alone, 1.1% and 0.5%; the sun on matte 0.8545 vs
  0.8549; furnace, caustic and earlier light checks unchanged. Scenarios 22 / 699 / 0.
- **Seen:** the roughness-0.17 scene at 64 samples, no denoising: the old tracer's highlights are grainy with dark specks,
  the new one's smooth. About 1.8x the time per sample there (more light sampling; measured while another render ran).
  The roadmap's item 4 is done; backgrounds no longer need to stay at roughness 0.21 or above.

**2026-12-06 10:20: COMPOSING LIKE A PHOTOGRAPHER; DENTS FOR EVERY BALL; GUIDES IN THE VIEW.**
- **Asked for:** think like a photographer on every render (the first background was barely off centre), and bake the
  rules into the app so an agent is told them; toggles in the view for the rule of thirds, eye line, vanishing points.
- **The rendering guide** (Composition.swift renderingGuide; `--guide`; docs/RENDERING-GUIDE.md is generated from it):
  how to render from the command line, then the rules: thirds, odds, triangles, leading lines, visual weight and balance,
  negative space, edges and mergers, depth; three-point and low-key light, glass and caustics, metal; colour; desktop
  backgrounds (menu bar, Dock, icons); how to work (preview, one change at a time, `--frame` before a final).
- **The framing check** (`--frame scene.json --size WxH [--wallpaper]`): where every subject lands (thirds lines and
  points, sizes in frame heights), balance, edges, mergers, even counts, equal sizes, the horizon; plain warnings.
- **Placing by the picture** (`--settle ... --part NAME --at 0.333,0.667 ... --size WxH`): moves a part to where it shows at
  that spot of the picture and rests it on the fabric; lands within 0.001 frame heights.
- **Dents for every ball** (FabricSpec `dents` + `sagPart` / `dentParts`): each part rested on a fabric gets its own dent
  (the first dent, then up to 8 more); resting it again moves its own dent. GPU block = 5 rows + one per extra dent.
- **Guides over the view** (toolbar grid button, G for thirds): rule of thirds, golden ratio, diagonals, centre, horizon
  (eye level), vanishing points of the world's axes with a fan of perspective lines, the desktop's menu bar, Dock and
  icon column. Drawn as lines one unit in front of the camera; never in an exported or rendered picture.
- **Checks:** self-test 116/116 (three dents: shader vs CPU tile tops), scenarios 22 scenes, 699 steps, 0 problems.
- **Background:** tools/backgrounds/three_balls.py: blue on the lower-left thirds point, amber on the upper-right, a small
  violet one closing the triangle, each in its own dent, on a deeper swell of woven platinum (or tiles).

**2026-12-06 09:55: THE WEAVE.** The fabric can be `pattern: "weave"`: strands over and under (plain weave), the same idea
as CGMatter's woven-basket method in Blender (the Tissue add-on puts one woven square on every face of a surface). Here a
point is moved into the surface's own coordinates (its foot on the surface, and its height along the normal, one
refinement) and measured against the six nearest strands there (rounded ribbons, upright on their own slope); a 0.8
step factor covers that the map is not exactly distance-keeping. Self-test 113/113 (strand tops at crossings and
halfway on a flat sheet, on a swell down the normal, rays through the openings, CPU weaveTop and resting); scenarios
22 scenes, 694 steps, 0 problems. Not yet: weaving onto other shapes (spheres, cylinders, meshes), twill, anisotropic
metal along the strands.

**2026-12-06 09:05: THE FABRIC (a new part type) and the first dark desktop background made with it.**
- **Asked for:** a dark background, old-school ray-traced: a wavy mathematical surface made of a platinum mesh of soft,
  rounded tiles with black between them, a translucent blue ball sitting on it, caustics; the whole screen covered.
- **The fabric** (Model.swift FabricSpec / fabricHeight / fabricShape / fabricGPU / fabricRestHeight, Shaders.metal
  fabricH / tileDist / fabricDist, FabricUI.swift, the toolbox's Fabric button): a grid of rounded tiles (or square rings
  with `hole`, a see-through mesh) lying flat on a surface: flat, swell (three crossing waves), egg crate, ripples, plus a
  dent. One part, any number of tiles: far from the sheet a safe bound (every tile lies within `slab` of the surface,
  which climbs at most L = sqrt(1 + G^2) per unit), near it the exact distance to the nine tiles around the point. G and
  K (steepest slope, sharpest bend) are derived per wave in fabricShape and checked against the CPU maths in the
  self-test. "Rest a part on it" drops a part onto the tiles' tops with the dent under it (also `--settle` headless).
- **The part code grew a bit:** type is 4 bits now (type | op << 4 | style << 7 | 1024 new object | mesh slot << 11),
  since types 0-7 were all taken. A fabric's row 7 .x is its 4-row block (after the layers).
- **Headless runs** (`AppState(fresh: true)`) now switch autosave off outright; before, they only relied on exiting
  before the 1.5 s autosave timer fired.
- **Checks:** self-test 105/105 (fabric: slope maths vs finite differences, G and K bounds, shader vs CPU tile tops to
  0.1 mm on six tiles, rays through gaps and holes, resting a ball, the file, undo snapshot with a fabric); scenario
  "a metal fabric with a glass ball", 18 steps, 0 problems.
- **The background:** tools/backgrounds/metal_fabric.py writes the scene (variant platinum-blue); the app settles the ball
  and renders it. Look: platinum tiles (measured colour, roughness 0.17) on a swell, blue glass ball in a dent, a compact
  key panel BEHIND the ball (its light comes through the ball and focuses on the metal in front: the caustic), a dim fill
  and a low rim strip, black world. 64-128 samples at 864x558 take 12-14 s; full size at 256 samples, gently, ~15 min.

**2026-12-05 10:00: THE SPACEMOUSE WAS "DEAD" TO THE APP BECAUSE ANOTHER APP HOLDS IT. TO DO LATER (his word): A HAND-OFF.**
- **Cause, read on the machine 08:4x:** a companion app on the same Mac takes the SpacePilot EXCLUSIVELY by design (the cap
  belongs to one app at a time; a button on the SpacePilot gives it back to the Mac). While it holds the cap no other
  program can read it; Chimera's open is refused (0xe00002c5). Google Chrome also opens it, shared.
- **Fixed in Chimera (d9faf5a):** every reopen builds a fresh HID manager (a toggle or a replug no longer kills it); when the
  grab is refused the SpaceMouse panel names who holds it (ioreg IOUserClientCreator on "SpacePilot HP") and says how to
  free it; it retries every 3 s and takes the cap the moment it is free. Still NOT seen: values reaching Chimera on his desk.
- **TO DO, asked for 2026-12-05 10:00 ("make the note... handing off the space mouse between the two apps"; parked for
  now): THE CAP FOLLOWS THE APP IN FRONT.** Chimera and the other app both want it; neither should need a key press. Needs
  a small change in the other app (another project: his OK first). Also: while Chimera runs with the grab on it takes the
  cap whenever the other app lets go, so "give it to the Mac" hands it to Chimera instead.

**2026-12-05 08:30: LIGHTS (core) + an undo bug that was there all along.**
- **Lights** (Model.swift Light/appendLights, LightsUI.swift, Shaders.metal lightAt/lightFrom/sampleLights/emitterHit/
  studioLights/shadowTo): point (bulb radius = soft shadows), spot (beam + soft edge), area (width x depth, cells). Power
  is LIGHT watts (a ceiling panel ~30, a household bulb ~10-15); colour by temperature (Tanner Helland fit) or custom.
  Path tracer: light sampling at every diffuse/glossy bounce (one light picked at random, weighted by the count; area
  lights sampled per cell), emitters seen by the camera and mirrors only (no double count). Studio: every light, shadows
  for the first eight. Attached lights (`part`) follow their part. Repeat as a grid (rows x cols, feet or metres).
  Physics checks: bulb E = P/(4 pi d^2) and an integrated 1 m panel, both within 1.2%; spot cone; visible panel radiance.
  GPU: 5 rows per light after the layers in the parts buffer; Uniforms gained `lights` (x first row, y count).
- **Undo bug (real, older than tonight):** macOS's JSONEncoder does not promise a key order; the undo snapshot compared
  unsorted encodings, so now and then undo saw a phantom edit and seemed to do nothing. Sorted keys now (also the
  architecture designer's cache key, which re-baked identical designs). Self-test checks 20 encodings are identical.
- **Studio light shadows:** the min(k h / t) penumbra drew rings and scallops for lights mounted against a surface; it
  now runs over the first 60% of the way only, with a true hit test by the fixture (isolated by toggling shadows).
- Self-test 89/89; scenarios 21 scenes, 671 steps, 0 problems (CHIMERA_SCENARIO="a,b" runs a subset).
- Next: grouping (multi-select, group, move as one), then designed fixtures, then ocean/haze/tiles/goblets, blob David.

**2026-12-05 07:35: the app was "dead" for him; fixed.** (1) His autosave held a camera 4e74 m away (flown off by the held
SpaceMouse value the night before), so every launch showed only the studio strip light in a black void. The camera is now
checked on load and on every SpaceMouse frame (OrbitCamera.isSane; absurd -> frame the scene). (2) The "listen to one
listing" filter dropped every value (motion came through the other listing): removed. (3) The device matched by two rules
was listed twice and the grab tried to take it twice (0xe00002c5): one rule now, grab 0x0, one listing. Grab is held from
launch while the switch is on. Self-test 84/84 (two camera regression checks).

**2026-12-05 00:50: TWO TEST HARNESSES (asked for at midnight: "push every button, move every knob... a virtual run").**
- **Scenario harness:** `"Chimera Modeler" --scenarios OUTDIR` (macos/Sources/Scenarios.swift). Twenty scenes modelled through the
  same calls the buttons, menus and sliders make; after EVERY step: save+open byte-identical, undo+redo identical, a small
  render with no error magenta and not blank. Writes NN-name.json, -studio.png, -path.png and contact-sheet.png. Last run:
  20 scenes, 651 steps, 0 problems, ~30-90 s. Scenes copied to ~/Documents/Chimera Modeler/test-scenes/.
- **SpaceMouse harness:** in the self-test (macos/Sources/SpaceMouseTests.swift): a virtual SpacePilot driven through the real
  code on a stepped clock, 20 checks over four raw conventions. Self-test now 82/82.
- **Bugs they found and fixed:** (1) the material library was not in the undo snapshot: material edits could not be undone;
  (2) undo with an edit not yet committed dropped it AND went one step further back; it now commits it first; (3) after a
  restore the "last committed" bytes were not re-read, so any difference read as a phantom edit; (4) the SpaceMouse held the
  last value forever when a relative-axis device goes silent on release (stale guard, 0.25 s).
- **Known, small, not fixed:** undo of an add then redo brings the part back unselected.
- **UI monkey (experimental):** `open -n -a "<app>" --args --ui-monkey 400` works random REAL controls (sliders, pickers through
  their menu items, segments, AppKit buttons) in the running app with autosave OFF and the SpaceMouse panel never opened; live
  log ~/Library/Logs/Chimera Modeler/ui-monkey-live.log. Runs of 80-220 actions: 0 problems, ~45% of actions change the
  scene. OPEN: a run stalls after a SwiftUI pop-up item is chosen (watchdog samples the stack and quits). Launching the app
  from a shell or `open -g` gives NO WINDOW (no first open event): not a bug a person meets, but every harness must use open -a.
- **Parked (design only, no code in the tree):** mesh export: GPU field sampling on a padded grid + surface nets (watertight by
  construction) + a GPU pass pulling each vertex onto the surface and reading its colour; OBJ with vertex colours, STL in mm.

**2026-12-05 00:05: materials (stage 1 + patterns + layers) and the SpaceMouse rework.**
- **Material library** (macos/Sources/MaterialsUI.swift, Model.swift `MaterialDef`/`MaterialLayer`/`packScene`, Shaders.metal
  `matAt`/`patternT`/`surfaceDetail`): a scene has `materials`; a part points at one with `material` (or keeps its own).
  Patterns (marble, wood, granite, brushed, hammered, rust, concrete, checker, noise) are solid textures in the part's own
  frame, with second colour, feature size, contrast and bump. Up to 4 masked layers per material (everywhere, edges,
  cavity, facing up/down, height, noise; threshold, softness 0 = hard line, reach, invert, amount). `hardEdge` on a part:
  its material meets the others in its object in a crisp line while the shapes still fillet. Inspector: Uses / Add
  (17 starters, chosen by eye, NOT measured values; My Materials in ~/Documents/Chimera Modeler/materials.json) / Make it a
  shared material / Hard material edge / the editor inline. Test scene: ~/Documents/Chimera Modeler/materials-test.json;
  render docs/materials.png. Self-test 62/62 (new: the material table's absolute row indices).
- **GPU layout:** the material table rides at the END of the parts buffer (no new bindings): 6 float4 per material, 2 per
  layer; part row 6 .x = its material's absolute first row. The buffer now grows past 1024 parts' worth when needed.
  Layers and bump use the material of the part that owns the surface (mapM's idx); in a soft blend zone they switch at
  the halfway line. Sheen and subsurface are stored in the file but NOT rendered yet.
- **SpaceMouse (his SpacePilot HP, USB 046d:c625):** it declares its six axes RELATIVE (logical -500..500), so macOS drives
  the cursor with it: no app setting stops that except grabbing the device (opt-in toggle, logs its result; asks for
  Input Monitoring if refused for permission) or 3Dconnexion's driver. macOS lists it twice; the app now listens to one
  copy. Calibration takes the strongest axis not yet taken (>100 of ~350, 0.4 s) and shows what it hears. Every open,
  calibration step and moving value goes to ~/Library/Logs/Chimera Modeler/spacemouse.log. NOT yet verified with his
  hands: the 23:59 report was "push right, the cursor goes left", calibration not finishing.
- Next: verify the SpaceMouse with him (grab toggle, calibrate, read the log); then objects as movable groups, mesh
  export, arrays (docs/ROADMAP.md).
- 2026-12-04: v1 published as this public repo. Self-test 33/33 and interaction test 22/22 in Chrome on an M1 Max (2026-12-03).
  Speed there (1124×834): 20 parts 7 ms moving / 15 ms still; 100 parts 27 / 66 ms; 300 parts 83 / 195 ms.
- 2026-12-04: path tracer, materials, studio/sky worlds, photon caustics, ripples, floor colour, the agent API (API.md),
  and the GPU-watchdog fix (banded passes) are all in the web version. Self-test 39/39 in Chrome on an M1 Max.
- 2026-12-04 ~15:00: **the macOS app, steps 1-2 done** (`macos/`): Metal port of the studio view and picking, SwiftUI
  tools / inspector / parts list, move-rotate-size handles drawn as thick lines, drag on the surface, orbit / pan / zoom
  (trackpad: two fingers orbit, shift pans, pinch zooms), undo, open / save / export PNG, autosave in
  ~/Library/Application Support/Chimera Modeler. Headless checks: `"Chimera Modeler" --selftest out.txt` = 34/34 (the same
  ray checks as the web version, same hit points to 4 decimals, plus a scene-file decode check);
  `--capture out.png --scene demo|pool|file.json --size WxH` renders without a window. Installed in /Applications.
- 2026-12-04 ~15:10: **macOS step 3 done**: Metal path tracer (compute, a band of rows per frame sized to an 8 ms GPU budget,
  40 ms with "Render flat out", paused in the background), caustic photons with atomic adds (each splat normalised by its own
  weights), Render toggle (P), headless `--capture ... --path N`. Panels no longer redraw on every drag event (the scene isn't
  @Published; they refresh at most 10x a second during a drag); `perf.log` in Application Support records frame timings.
  Self-test 40/40 (furnace: diffuse 0.985, mirror 1.000, glass 1.000, rough metal 0.83, glow 2.005; caustic energy 2.97 vs 3.00).
- 2026-12-04 15:20-16:10: **examples/** (orrery 65 parts, Cornell box 12, atelier 55), rendered headless in the app:
  orrery 1600x1000 1024 spp 500 s; Cornell 1000x1000 1536 spp 942 s. The orrery is on the README.
- 2026-12-04 19:15-19:35: **objects** (part field `group`): parts blend, cut and paint only inside their own object; objects
  meet with a hard min. Both versions. Fixes three reported problems (Bird into its plinth, planets into their rings, the
  Cornell sculpture into its block).
- 2026-12-04 19:40-21:00: **meshes (macOS)**, up to 4096 cells a side. `Mesh.swift`
  reads STL/OBJ/PLY/GLB, builds a BVH, bakes a sparse brick distance field on the GPU (`meshBakeKernel`), caches it on disk.
  Part type 7 = mesh (code >> 10 = its slot in the mesh table, which is buffer 4 of every pass, read through GPU addresses,
  so every encoder must `useResources` the mesh buffers). Michelangelo's David (Wikimedia Commons, Scan the World, CC BY-SA
  4.0, 1,199,948 triangles; kept OUT of this repo): 1024 = 2.1 s / 50 MB, 2048 = 9.3 s / 213 MB, 4096 = 22.6 s / 919 MB
  (545,888 of 20.4 M bricks kept), peak 1.5 GB. Self-test 56/56.
- 2026-12-04 20:30: **the path tracer's job size**: a time budget alone shrank jobs to 4 rows (each pixel is a long chain of
  steps, so tiny jobs leave the GPU idle and cost 7x per row; the budget then shrank them further). Jobs are now at least
  65,536 pixels; `--gentle` = 30 ms jobs with an equal rest (2.2x slower than flat out, was 10x). The app's own path tracer
  had the same spiral at its 8 ms budget (now 16 ms, never below 65,536 pixels).
- 2026-12-04 21:45: **mesh parts, and a safe step past the grid's edge.** (1) A file's parts (OBJ objects or groups, GLB
  primitives) are baked as separate solids and the field is the minimum of their signed distances (their union): one
  winding number summed over every part goes wrong where an open part meets another, and inner surfaces where parts pass
  through each other would show on cut faces. Bake format 2 (old caches rebuild). (2) The real cause of a missing spear on a
  2000-era statue: past the grid's edge the shader used (edge value + way to the edge), an UPPER bound, so rays entering the
  grid near a thin part jumped over it. Now max(distance to the mesh's own box, edge value - way to the edge), both lower
  bounds, continuous at the edge. Self-test 58/58 (new: a rod through an inside-out open box stays solid).
- 2026-12-04 22:00-23:00: **caustics on any surface, sun colour, clouds, L-system plants** (macOS). Photons that hit a
  diffuse surface other than the floor after glass, water or a smooth metal add their power to a 3D hash grid (2^21 slots,
  keyed, linear probing up to 16); the path tracer and the studio view read it back. Photons are aimed only at the parts
  that focus light, and both the grid's cell (their radius / 400) and the floor map's patch are sized by those parts.
  Self-test 60/60, including caustics landing on a block (2.965 vs a true 3.0) and on a 45-degree face (within 25%, the
  grid's area estimate). `Plant.swift`: presets palm, bush (ABOP fig. 1.25), fern, reeds, cypress; leaves and blossoms are
  thin closed slabs so they bake cleanly. Roman Daydream remake: a fluted Ionic column and a brass urn generated as meshes
  (examples/roman/architecture.py), 34 parts, 12 meshes.
- 2026-12-04 23:00-23:20: **the speed-ups.** (1) The part grid (Model.swift `buildPartGrid`, Shaders.metal `mapD`): each
  cell lists the parts that reach it; mapD visits only those and caps its answer at (way out of the cell + margin), which
  is exact. 61/61, grid on vs off agree to 0.00007. Measured: orrery 17% faster, atelier and Roman Daydream no change
  (their cost is the mesh lookups, not the part loop). (2) The denoiser (`denoisePrep` / `denoiseStep` x5 /
  `denoiseFinish`): Roman Daydream at 32 samples denoised looks clean (docs/denoise-32-samples.png); that frame took 93 s
  at 960x720 flat out. Next real speed-up for mesh scenes: bricks in a 3D texture (one filtered fetch instead of eight reads).
- 2026-12-04 23:20-23:30: **architecture designer** (Architecture.swift generators, ArchitectureView.swift SwiftUI +
  SceneKit preview): column orders with their own defaults (Doric: sharp flutes, no base; Tuscan: smooth; Ionic: volutes;
  Corinthian: a bell, rows of acanthus made with the plant leaf shape, corner volutes), vases (urn / amphora / krater, each
  with its own proportions), balustrades. Same design = same file name = same bake. `--show-architecture` opens it at
  launch (for screenshots).
- 2026-12-04 23:30-23:40: **SpaceMouse** (SpaceMouse.swift). Driver path: dlopen 3DconnexionClient.framework,
  SetConnexionHandlers + RegisterConnexionClient('CHIM', take over, mask 0x3FFF) + SetConnexionClientButtonMask(all 32);
  ConnexionDeviceState is #pragma pack(2): command at byte 4, axis[6] at 30, buttons at 44 (header: ConnexionClient.h).
  HID path: IOHIDManager on multi-axis controllers and vendors 0x046D / 0x256F; generic desktop X..Rz and the button page;
  known models get spacenavd's swap-y/z + invert-y/z. NOT YET TRIED ON A REAL DEVICE (none was plugged in): the panel's
  live bars and per-axis flips are there to set the signs in seconds. Camera: object mode. Part mode: one undo step per motion.
- Known risk, not yet seen: inside the grid, bricks far from the surface use the coarse corner values, which can overstate
  the distance by up to about 7 cells; a part thinner than that, seen edge-on, could be stepped over. Fix if it shows:
  keep more bricks, or step by the coarse value minus its error bound.
- IN FLIGHT: agent commands inside the app (same as API.md); per-ray part lists for big scenes; meshes in the web version;
  sculpting a mesh's field directly (moving its blobs by hand).

## Meshes: the numbers that must not drift (`Mesh.swift`, `meshDist` and `meshBakeKernel` in Shaders.metal)
- Grid: `resolution` cells along the mesh's longest side INCLUDING padding of max(8, resolution/32) cells per side; every
  axis rounded up to a multiple of 8. Lattice point (i, j, k) = gridMin + (i, j, k) · cell. All stored values are in cells.
- Bricks: 8×8×8 cells, 9×9×9 points each (corners shared, so a brick interpolates alone), Float16. A brick is kept when the
  unsigned distance at its centre ≤ 4√3 + 4 + 0.5 cells, which guarantees every point within 4 cells of the surface is
  stored exactly. Elsewhere the coarse grid (one Float16 per brick corner, bricks + 1 per axis) is interpolated.
- Sign: inside when |winding number| > 0.5 (abs, so a mesh with every triangle facing in still works). Far nodes use the
  first-order dipole when farther than 2 × their radius.
- `MeshInfoGPU` (Swift) = `MeshInfo` (Metal) = 112 bytes, checked by a precondition. Code bits: type 0-2, op 3-5, style 6-8,
  new object 512, mesh slot from bit 10.

## Caustics everywhere: the numbers that must not drift (Shaders.metal `cellKey` / `cellSlot` / `causticHashAt`, Renderer.swift)
- `HASH_N` (Metal) = `Renderer.hashSlots` = 2^21. Keys and slots: lowbias32 chained over x, y, z, two different ways; the
  CPU copies in Renderer.swift must match bit for bit (the self-test reads the grid on the CPU).
- Irradiance = cell power x (1 / photon passes) / (cell^2 / (|nx| + |ny| + |nz|)); lookups snap the hit onto the surface
  first (p - n d) and jitter across it by up to half a cell.
- Photons march with a 1e-4 hit tolerance (`res.z = 1e-5`), not a pixel's width: the cells are smaller than a pixel.
- A path whose last diffuse bounce read a photon map must not also count the sun through the same glass (`covered`).

## DON'T DO THIS AGAIN
- **Never launch a heavy headless run without a memory estimate and the free RAM, both stated first** (2026-12-07: a demo
  capture with 20 groups baking at 2048 hung the M32 at ~45 GB). Small groups with goop blends are the dangerous ones at high
  resolution: the blend zone in cells, not the part count, sets the size. The governor now catches it; still estimate first.
- Recording the app's window in a tour (2026-12-06): cacheDisplay draws stale SwiftUI text over new; the layer tree misses
  every pure-SwiftUI view. (Since 2026-12-07 the tour photographs the window with `screencapture -l`: see Tour.swift.)
- "Parking" a tour's window off-screen by setting its origin (2026-12-06): AppKit pulled it back until 40 pt showed on his
  monitor, unnoticed for whole recordings. And a window wholly off every screen can't be photographed at all, while an
  alpha of 0 photographs empty. Check where a window really is with the window list, never by the origin you set.
- A solver step divided by an absolute damping as small as 1e-14 (2026-12-07): a coordinate no constraint touches gets
  only rounding noise for a gradient, and noise / 1e-14 flung a hole 22 mm. Damping floors are relative to the problem.
- Drawing views, four ways a line broke (2026-12-07; each found by counting how many pieces meet at a corner, which must
  be 2 on a clean line): rays sitting exactly on a model's round-number edge (offset the grid by an awkward fraction);
  normals measured across a quarter step (every ray near a rim saw both faces: measure across a fiftieth); a crease found
  beside an outline (let it give way, checking all four neighbours); and, the real one, rays alongside a wall creeping in
  micron steps until they ran out and read as misses (a minimum step of a quarter of the spacing).
- Giving a tour action a key another action already uses (2026-12-07): the window zoom was called "zoom", which every
  still step carries ("image" + "zoom"), so the stills were queued as timed zooms and never shown. One namespace: the
  window zoom is "viewTo" now.
- Writing code in a project before reading its WHAT-THIS-IS.md (2026-12-07): the in-process accessibility dead end
  below was already written here and was walked again.
- Launching a tour with `open` while it reads ~/Documents (2026-12-06 23:30): a fresh build waits on macOS's privacy prompt
  and the recording freezes with nobody to answer. Keep tour inputs out of Documents, or run the binary from a shell.

- **Walking SwiftUI through the accessibility tree in-process (2026-12-05):** NSWindow.accessibilityChildren() gave no usable
  SwiftUI controls and got slower each step. Removed. And `sendAction` on a SwiftUI pop-up never reaches its binding: choose
  the item with `menu.performActionForItem(at:)`.
- **A render inside a per-step check:** `Renderer.capture` fills the caustics first (24 photon passes) when anything is glassy;
  in a loop it looks like a hang.

- **Undo that only knows some of the scene:** every field of the document that a person can edit must be in the undo
  snapshot (`Snap` in AppState.swift). The material library was added to the document and forgotten there. A generic
  "undo then redo gives the same scene" check cannot see this (the field is ignored on both sides): test undo per feature.

- **SpaceMouse grab, 2026-12-04:** closing and reopening the HID manager with seize on every activation, and on refusal
  reopening WITHOUT closing first, lost the device entirely (the app saw nothing). Close before every open, and re-scan
  devices yourself after a reopen; never rely on the matching callback firing again.
- **Reading a HID axis range:** the SpacePilot HP has a *collection* with usage X as well as the X axis; the first match
  had logical max 0. Take the max over the matches (or filter by element type).
- **Assuming a 6dof device's convention:** his SpacePilot HP is relative-axis and +-500; spacenavd's swap/invert table did
  not give him the right directions. Calibrate from the hands, and log raw values before guessing again.
- **Shipping half a change:** a build carried the model half of the material table (row 6 repacked) before the shader half
  existed; colours would have been wrong. Install only builds where both halves are in.
- An ACES curve over strong lights washed every colour toward pastel (orange read as yellow). Keep lights moderate and the
  1 − e^(−x) curve, or judge any new curve against the colour swatch.
- Mixing colours across the whole blend zone (4k) smeared colours far onto the neighbour. Mix over the blend size itself.
- Carved surfaces taking the cutter's colour turned holes grey. Cuts keep the colour of what they cut.
- Sizing path-tracer jobs by time alone (see CURRENT STATE 2026-12-04 20:30): measure per-row cost only on jobs that fill
  the GPU, and keep photons out of the timed jobs.
- Past a distance field's edge, never step by "edge value + distance to the edge": it is an upper bound and rays skip thin
  parts near the edge. Use lower bounds (see CURRENT STATE 21:45).
- When a thin part goes missing, read the baked numbers first (sample the cache along the part): the first guess
  (winding numbers) was wrong; the numbers said the bake was right and the renderer was stepping over it.
- XOR-ed products as a hash key (x*A ^ y*B ^ z*C) collided on a flat patch of cells: 16% of cells shared a key and the
  caustics read 30% bright. Use a real avalanche mix, and check a hash with a cell-by-cell scan, not only a total.
- Photons that stop a pixel's width off the surface land in the wrong cells of a fine grid: march them to the surface.
- A Z-up mesh turned with rot (-90, twist, 0) tips over: in XYZ order the Y turn happens first, about the mesh's own Y.
  Turn a Z-up mesh about its own vertical with rot (-90, 0, twist).
