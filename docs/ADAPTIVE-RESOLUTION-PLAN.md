# Adaptive resolution: Riven's proposal, read against the code (2026-12-07, nothing built yet)

Riven wrote "CHIMERA — Adaptive Implicit Geometry Refinement" and he brought it in on 2026-12-07 at 11:02. Her full
text is kept at the end of this file (Appendix), unedited. She asked for three things: a review of the existing
implementation, the strategies that fit it, and a staged integration that keeps today's behaviour and speed. That is
this document. The code was read on 2026-12-07 (Mesh.swift, Bake.swift, Shaders.metal `meshDist`, Renderer.swift, the
blob fit and carve). Every claim below names the line it came from.

## 1. The short answer

**Her principle is right, but her premise is only half true for Chimera, and that makes the job narrower and cheaper than
the proposal suggests.**

Chimera has no global blob size or sampling resolution for what you model. A box, a cylinder, a sketched extrude, a blob,
a Round fillet: each is a formula the shader evaluates exactly, at whatever point it asks about. Its precision is the
float, not a grid. Her line "analytical and parametric primitives should retain their native precision" describes what
Chimera already is. That is why the drawing module could measure a fillet radius to 0.00002 mm.

Resolution only exists in four places, and adaptivity belongs in exactly those:

1. **Stored fields (bakes).** Imported meshes (Mesh.swift) and frozen groups of many parts (Bake.swift), stored as
   distance values on a grid with one cell size. This is where her proposal lands squarely.
2. **Scan reconstruction** (BlobFit.swift, BlobCarve.swift): fitting blobs to a scan. This is already coarse-to-fine and
   error-driven, but it stops on one global rule.
3. **Export and sections:** one uniform cell (`PrintExport.swift:35`, 0.1 mm by default). Sections use model size / 1000.
4. **Sculpting brushes:** not built yet (docs/ROADMAP.md item 9).

**Her cost arithmetic needs one correction.** Going from 0.5 mm to 0.05 mm is 1,000 times the samples for a dense volume.
Chimera's bakes are not dense. They keep full detail only in a band around the surface (8x8x8-cell bricks, Mesh.swift
header lines 6-10: "Memory then grows with the surface (resolution squared), not the volume"). The measured David bakes
confirm that: 2048 took 213 MB and 4096 took 919 MB, which is 4.3 times for twice the resolution. So 10 times finer costs
about **100 times** the memory, not 1,000. That is still far too much to do everywhere, so her case stands, just at
smaller numbers.

**The structure she lists first (sparse octrees) is already half there.** The 8x8x8 bricks with a coarse grid underneath
are the leaf level of a sparse tree, the same shape OpenVDB uses. The compatible step is one more level of finer bricks
where the error asks for it. It does not need a new octree from scratch.

## 2. What the code does today (read 2026-12-07)

**The stored field** (Mesh.swift 6-10, 427-449; group bakes reuse it, Bake.swift 114-180):
- A grid with `resolution` cells along the longest side, padding included, and one cell size for all axes and the whole
  object (`cell = ext.max() / Float(n - 2 * pad)`).
- Split into 8x8x8-cell bricks. A brick near the surface keeps all 9x9x9 of its points (Float16, in cells, corners shared
  with its neighbours). Every other brick keeps only its corners, in a coarse grid.
- The index is one UInt32 for every brick of the whole box (`indexBuf` length `nB * 4`, Bake.swift). It grows with the
  volume, not the surface.
- **Mesh bakes** keep a brick when its centre is within about 11 cells of the surface (Mesh.swift 731-735).
- **Group bakes** keep it within about 17 cells plus the blend zone, or where the coarse corners change sign
  (Bake.swift 121, 140-153).
- **The shader** (`meshDist`, Shaders.metal) picks the brick from the index, then makes eight manual Float16 reads and a
  trilinear blend. A far brick is read from the coarse grid instead.

**What is resolution-free:** every modelled part, every blend, and the blob groups themselves until they are baked.

**What is already adaptive:**
- Bricks exist only near the surface. That saves memory, but every kept brick has the same cell size.
- Print export runs a coarse pass, then fills the bricks it keeps (PrintExport.swift 8-9, 58-67).
- The blob carve runs scale rounds from coarse to fine (4, 2.8, 2, 1.5, 1.1, 0.8 mm; SelfTest.swift 648). It places blobs
  only where the error exceeds tau (12% of the round's scale, at least 0.1 mm; BlobCarve.swift 185). Each round
  re-samples the scan around its own seeds (BlobCarve.swift 222-231).
- The fit samples more densely in one region hard-coded for the David statue (SelfTest.swift 591).

**Measured costs** (WHAT-THIS-IS.md):
- David mesh bake: 2048 in 9.3 s, 213 MB. 4096 in 22.6 s, 919 MB, with 545,888 bricks kept.
- 47,796-blob David group bake at 2048 (about 1 mm cells): 283 MB, 23 s.
- Live, the same group took 174 s to render a shot. From the bake it took 5.7 s. Speed is why bakes exist.

**A finding that is her last point exactly.** Every renderer, the drawing's measuring one included, swaps a baked group
for its stored field (`Renderer.swift:233`, `GroupBaker.renderParts`). So a sculpted group baked at 2048 is drawn,
sectioned and dimensioned from about 1 mm cells, not from its exact blobs. Her rule says viewport speed must never cost
manufacturing accuracy, and today it can. Nothing on the sheet says so. It does not touch machined parts (nobody bakes
a bracket), but it is real.

**One seam to keep in mind.** In a group bake, the coarse grid comes from one measuring pass (`farProbe`) and the brick
points from another (`probe`), with different far-distance caps (Bake.swift 122-123). Both are exact near the surface,
so the surface itself does not move. Far from it, a kept brick and a coarse neighbour can disagree. That is harmless
today, but any finer level needs an explicit rule for its borders (stage A1).

## 3. Her points, one by one

| Her point | In Chimera | Verdict |
|---|---|---|
| Resolution tiers 0.5 / 0.25 / 0.1 / 0.05 mm | Bakes have one cell per object (1 mm on a 2 m David at 2048, 0.05 mm on a 100 mm part at 2048). Modelled parts have no cell. | Yes, for bakes: a tolerance instead of 512/1024/2048, with tiers chosen per brick. |
| Curvature, feature density, Boolean intersections, approximation error | At bake time the exact field is available at any point, so the error can be measured directly: exact value against the brick's interpolation at test points between the samples. Curvature, crowding and intersections all show up as that error. | Yes, as **one** measured criterion, not four guessed ones. A better position than a CAE mesher, which has to estimate. |
| Thin walls, narrow gaps | A feature thinner than the test spacing can hide between samples. Chimera knows every part it was built from, with its size. | Yes. Refine every brick a part smaller than 2 cells touches (known from the model, not guessed), plus sign-change tests. |
| Sculpting activity | No brushes yet. A bake is keyed on its whole group, so any change re-bakes all of it. | Yes, but the enabler is **local re-baking** (only the bricks the change touched). That is the big win for sculpting on large groups. |
| Octrees, narrow band, caches, refine and coarsen | The narrow band and brick leaves exist. Missing: a second brick level, and a sparse index (the dense index grows with the volume: about 537 MB for a cube-shaped box at 4096, about 4.3 GB at 8192). | One finer brick level first, then a two-level sparse index when it is needed past 4096. |
| Continuity across levels | Bricks share corner points, so two kept neighbours agree exactly. A fine level needs the same guarantee at its borders. | A fine brick next to a coarse one takes its border values from the coarse interpolation (hanging-node rule, as in adaptive FEA). The test is to measure the jump across every border. |
| Analytic primitives keep native precision | Already true. | Keep it. Never bake what can be evaluated. |
| Tolerance-driven mode | The carve already has tau and stops at "parity" (mean under 0.04 mm and 95th percentile under 0.12 mm). It is global. | Yes. Each region stops when it is within tolerance, and the finest scale is chosen per region. |
| Refinement brush or region | No brushes yet. | With the sculpting tools. |
| Visualization overlay | None today. | **Yes, first.** A colour overlay of the deviation and the cell size: a CAE contour plot on the model. This is the measuring tool for everything else. |
| Measured vs nominal reconstruction | The carve fits measured shape. Nominal means fitting planes, cylinders and fillets to the scan. | Nominal links straight into the drawings work: scan, then nominal features, then a dimensioned drawing (DRAWINGS-PLAN stage 5). Later, and large. |
| Don't refine below the scan's noise | Nothing estimates scan noise today. | Yes. Estimate it from local plane-fit residuals, and never set the tolerance below it unless nominal mode is on. |
| Benchmarks | Bake time and MB, render ms, mean / p95 / worst deviation and blob counts are recorded already (WHAT-THIS-IS.md). | Add: deviation by region, thin-feature survival, the jump across level borders, watertight export, and drawing accuracy from a bake. |
| Viewport speed must not cost final accuracy | Broken for baked groups today (section 2). | Fix in stage A0. |

## 4. The staged integration (each stage shipped and tested before the next)

Rough costs in his terms (share of a week, xhigh). These are estimates, not measured.

**A0. Measure first, and close the honesty gap (about 1-2%).** BUILT 2026-12-07 13:10: the overlay, the numbers and their
self-test; plus a memory governor (Memory.swift) after a bake hung the M32 (the blend zone measured in cells is what made
small goop groups huge: the same lesson A1 must design for). Not yet: the drawing saying when it reads a bake.
- A deviation overlay: colour the surface by how far a bake sits from the exact field, or a fit from its scan, as a
  contour plot with a legend in mm.
- The same numbers as a table per bake: mean, 95th percentile and worst error, error by region, and the jump across
  brick and coarse borders.
- Measuring renderers (drawing, sections, export) say on the sheet when they read a bake and at what cell size. They use
  the exact parts when the group is small enough to evaluate in time. Where that line falls gets measured, not guessed.
- Self-test: a known shape baked, its error checked against the analytic one.
- Tells us **where** the bakes actually lose detail, before anything is built to fix it.

**A1. Tolerance-driven bakes with one finer level (about 3-5%).** BUILT DIFFERENTLY 2026-12-07 14:30 (Adaptive.swift): instead
of a FINER level, every kept brick is stored COARSER where its own values allow (3 levels), and full detail lives only in the
skin (the blend zone from the coarse grid). Statue at 2048: 328 MB, was 781 MB. A finer-than-base level is still open.
- The Bake picker gains "to a tolerance (mm)" beside 512 / 1024 / 2048.
- Bake at the base resolution. Measure each kept brick's interpolation error at test points between its samples. Refine
  the bricks over tolerance into 2x2x2 or 4x4x4 finer bricks in a second pool, plus every brick a sub-2-cell part touches.
- The index marks a refined brick. The shader adds one branch.
- Border rule: hanging values from the coarse level, neighbours balanced 2:1.
- Self-test:
  - the border jump is zero to Float16;
  - thin parts survive;
  - error is under tolerance everywhere;
  - memory and time are compared with a uniform bake of the same worst-case accuracy.
- **Estimate to be checked:** David at 0.25 mm uniform is about 16 times its 283 MB at 1 mm, about 4.5 GB. With a tenth
  of the skin refined (0.9 x 283 MB + 0.1 x 16 x 283 MB) it is about 0.7 GB.

**A2. A sparse top index (about 2%), only when bakes need more than 4096.**
- The dense per-brick index is replaced by tiles: a root grid of 64-cell blocks pointing to brick tables.
- This removes the volume-sized index, the wall past 4096.

**A3. Tolerance-driven reconstruction (about 3%).**
- The carve takes a tolerance. Regions within it stop getting blobs, and each region's finest scale is its own.
- Scan noise is estimated so it is not fitted (measured mode).
- The deviation overlay shows scan against model, which is the deviation map she asked for.
- The David-specific focus region becomes this general rule.

**A4. Local re-bake and the sculpting brushes (5% or more; with ROADMAP item 9).**
- An edit inside a baked group re-bakes only the bricks its old and new bounds touch, so a brush stroke on a 50,000-blob
  group costs milliseconds, not 23 s.
- A brush that raises resolution locally is A1's refinement applied to a region you paint.

**A5. Adaptive export (about 3-4%, later).**
- Watertight meshes straight from mixed-level bricks (transvoxel or dual contouring).
- Until then, export stays uniform, with its cell set from the tolerance. It is already watertight.

## 5. What I would not do

- **Bake modelled geometry to make it adaptive.** It is exact now. Every bake is a step away from exact.
- **Four separate refinement heuristics.** At bake time the true error is measurable, so measure it. Heuristics are what
  you use when you can't.
- **A new octree format from scratch.** Extend the brick leaves Chimera already has, and keep the shared-corner property
  that makes them seamless.

## 6. Decisions for him

1. Order: A0 first (cheap, it gives the contour overlay, and it shows where the problem really is), or straight to A1?
2. Drawings of a baked group: read the exact blobs (slow for big groups), read the bake and say so on the sheet, or ask
   each time?
3. Does this go before or after the remaining drawing stages (construction lines at fillets, hidden lines, stage 5 back to
   sketches, stage 6 export)?

## Appendix: Riven's proposal, as he brought it in (2026-12-07 11:02)

CHIMERA — Adaptive Implicit Geometry Refinement

Objective

Implement adaptive spatial resolution for Chimera's implicit geometry and blob-based reconstruction system, allowing
extremely fine geometric detail without globally increasing computational and memory requirements.

Rather than treating blob size or sampling resolution as a uniform global parameter, dynamically allocate resolution
based on local geometric complexity and approximation error.

Proposed resolution hierarchy

| Resolution | Intended application |
|---|---|
| 0.5 mm | Bulk geometry and simple surfaces |
| 0.25 mm | General surface refinement |
| 0.1 mm | Precision geometry and sculpting |
| 0.05 mm | Ultra-fine details and tight tolerances |

A uniform reduction from 0.5 mm to 0.05 mm could increase dense volumetric sample counts by 1,000×. Adaptive refinement
should avoid this expense wherever possible.

Automatic refinement criteria

- Local curvature: Refine tight radii, fillets and complex contours.
- Feature density: Refine regions containing multiple interacting geometric features.
- Surface proximity: Preserve thin walls, narrow gaps and closely spaced surfaces.
- Boolean intersections: Refine additive and subtractive transition regions where necessary.
- Geometric approximation error: Subdivide wherever the reconstructed surface exceeds the specified deviation tolerance.
- Sculpting activity: Dynamically increase resolution within the active sculpting region.

Architecture considerations

Investigate compatibility with the existing geometry kernel before selecting an implementation.

Potential approaches include:

- Sparse hierarchical octrees.
- Adaptive signed distance field sampling.
- Narrow-band surface evaluation.
- Spatial indexing and localized geometry updates.
- Cached multiresolution representations.
- Dynamic refinement and coarsening.

Maintain continuity across resolution boundaries. Avoid cracks, discontinuities, artificial faceting and lost thin
features.

Analytical and parametric primitives should retain their native precision rather than unnecessarily being converted into
discrete samples.

User-facing controls

Provide two complementary refinement modes:

Automatic tolerance-driven refinement

The user or AI specifies a target geometric deviation tolerance rather than manually managing blob sizes. Chimera
determines the necessary local resolution.

Localized precision sculpting

Allow the artist to selectively increase resolution using a refinement brush or region selection without affecting the
entire object.

Provide a refinement visualization overlay showing local resolution, computational density and approximation error.

Mesh and future point-cloud reconstruction

Apply adaptive refinement during imported mesh reconstruction and eventual raw point-cloud processing.

Distinguish between:

- Faithful reproduction of measured geometry.
- Reconstruction of intended, nominal geometry.

Allow deviation mapping between the original reference data and reconstructed solid.

Do not refine beyond the meaningful accuracy of noisy scan data unless explicitly reconstructing nominal features.

Performance and validation

Benchmark:

- Primitive and sample counts.
- Memory consumption.
- Interactive rendering performance.
- Local editing latency.
- Surface deviation.
- Thin-feature preservation.
- Watertightness of exported geometry.
- Drawing, sectioning and slicing accuracy.

Ensure that viewport performance optimizations do not compromise final geometry or manufacturing accuracy.

Governing principle

Spend computational resources only where they purchase meaningful geometric accuracy.

Essentially, apply the philosophy of adaptive CAE mesh refinement to Chimera's implicit modeling and reconstruction
architecture.

Review the existing implementation, identify compatible strategies, and propose a staged integration that preserves
current functionality and performance.
