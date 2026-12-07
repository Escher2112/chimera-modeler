# Chimera Modeler: where it stands as a modeling application, and what comes next

Written 2026-12-04 after a full pass over the macOS app, as if it were a production modeler. Sources for the
materials research are listed at the end; anything not checked against a source is marked as a judgement.

## What it already does well

- **Modeling core:** ordered parts with add / subtract / intersect / paint, five blend styles, objects that never blend
  into each other, mirror. Live fillets while dragging. Undo, autosave, scene files.
- **Meshes as first-class parts:** STL / OBJ / PLY / GLB baked to a sparse distance field (up to 4096 cells); a file's
  parts are separate solids; cut, blend and paint meshes like any shape.
- **Generators:** L-system plants (palm, bush, fern, reeds, cypress) and an architecture designer (four column orders,
  vases, balustrades), each with a live preview.
- **Rendering:** a studio view for modeling, and a path tracer (GGX, Fresnel, glass with absorption, clear coat, photon
  caustics on the floor and on any surface, golden-hour sky with clouds), plus a denoiser that makes 32 samples look clean.
- **Input:** mouse and trackpad, move / rotate / size handles, 3Dconnexion SpaceMouse (camera or part, six axes).

## Materials: how they work today

Each part carries its own flat material (colour, roughness, metal, glass and IOR, clear coat, glow, water ripples).
Where parts blend, materials mix linearly across the blend. A paint part recolours what it overlaps, with a softness (0 =
a hard edge). A cut keeps the material of what it cuts. Different objects meet with a hard edge. There are no textures,
no shared materials, no layers.

## Materials: the design

### 1. A material library (shared, named)
- The scene gets a `materials` list; a part points at one by id. Edit "Polished brass" once and every part using it
  changes. Old scenes keep working: an inline material becomes a library entry when the scene is opened.
- A library panel with path-traced thumbnails (a small sphere each), drag a material onto a part to assign it.
- Presets from measured values (physicallybased.info): brass, aluminium, chromium, gold, silver, copper, cast iron,
  brick, marble, water, quartz, diamond, sapphire, and more as the database is read through. Note: its metals are listed
  perfectly smooth; roughness is ours to choose.
- A user library kept between scenes (`~/Documents/Chimera Modeler/materials.json`), so a good material is made once.

### 2. Hard or soft boundaries, wherever two materials meet
The rule that answers "one texture here, another there, and they must not bleed":
- **Between objects:** already hard.
- **Between parts of one object:** a per-part switch, *material edge: blend / hard*. The shapes can still flow into each
  other with a fillet while the materials meet in a crisp line: take the material of whichever part is nearer, with no
  mixing. Inigo Quilez's smooth-minimum returns a blend factor alongside the distance; "hard" just thresholds it.
- **Paint regions:** softness 0 is already a hard edge. Paint becomes "assign a library material to this region".
- **Layer masks** (below): each has a softness; 0 = hard.

### 3. Layered ("nested") materials
A material is a stack, following OpenPBR's model: a base, then optional coat, then optional fuzz/sheen, with layers
stacked (`layer`) or mixed side by side (`mix`, a weighted blend). On top of that, Substance-style masked layers: another
material shown only where a mask says so. Masks that a distance field gives us almost for free (a judgement, not from a
source):
- **Edges / curvature:** convex edges wear through the paint to the metal underneath; concave corners collect dirt.
  Curvature comes from the field's second derivative at the hit point.
- **Cavity (ambient occlusion):** grime in the crevices, from a few field samples along the normal.
- **Facing up / facing down:** moss on the tops, snow on the ledges, from the normal.
- **Height:** water stains near the ground, from position.
- **Noise:** 3D fractal noise with scale, threshold and softness, for patchy weathering.
- **Near another object:** a ring of rust where a pot stands, from the distance to the other object.
- **Painted:** a paint part used as a mask, so you can place a region by hand.
Each layer mask has threshold, softness (0 = hard) and invert; layers can nest (a mask on a mask).

### 4. Textures without UVs
A distance field has no UVs, so textures are defined in space, in each part's own frame so they move and turn with it:
- **Solid procedural textures:** marble veins, wood rings and grain, granite, brushed metal, hammered metal, rust,
  concrete. They have no seams at all. Their detail is limited to what the pixel can show (fewer noise octaves when far
  away), which keeps them from shimmering.
- **Image textures and normal maps:** biplanar mapping (Quilez): two texture reads instead of triplanar's three, blended by
  the normal, with gradients taken before the axis choice so filtering stays correct. Remaining seams sit near the
  diagonal directions.
- **Bump:** procedural or image heights perturb the normal (the water ripples already work this way).

### 5. In the path tracer
- Layer stacks evaluated stochastically, the way the clear coat already is (pick a layer by its weight, then its lobe).
- New lobes: sheen (dust, velvet, fabric).
- **Subsurface scattering:** a random walk inside the field. That is what real marble, wax, jade and skin need. The marble
  today looks like painted plaster for lack of it.

### 6. The editor
A Materials window: the library with thumbnails; the selected material's layer stack (add, reorder, nest); each layer's
material and mask with live preview in the scene and on a sphere; assign by drag. Same live-preview pattern as the
plant and architecture designers.

### Build order
1. Library + hard/soft material edges + measured presets + the library panel.
2. Solid procedural textures in part space (marble, wood, granite, brushed, hammered, rust, concrete) with bump.
3. Layer stacks with the field-based masks, and the Materials window.
4. Image textures (biplanar) and normal maps; sheen; subsurface scattering.

## Beyond materials: what a real modeler still needs (most important first)

1. **Objects as things you move.** Today an object is a blending group, not a transform: move the urn and the palm stays
   behind. Objects need a transform (move / turn / scale the whole object), parenting (the palm belongs to the urn),
   multi-select, and the outliner as a tree.
2. **Export to a mesh.** Marching cubes or dual contouring from the field to OBJ / STL / GLB: for 3D printing, Blender,
   games. A modeler you can't get models out of is a viewer.
3. **Instancing and arrays.** (First piece built 2026-12-06: the fabric, a grid of tiles drawn as one part by looking
   only at the nine tiles around a point; the same trick will do arrays of any part.) Linear, grid and radial arrays, and the distance field's own trick, domain repetition: a
   colonnade of 40 columns costs about the same to draw as one.
4. **DONE 2026-12-06 (see WHAT-THIS-IS.md, 11:45): multiple importance sampling in the path tracer.** Today a surface smoother than roughness 0.2
   (GGX alpha < 0.04) counts as a mirror: no light sampling, so it finds lights only by a reflected ray hitting them,
   which is grainy for small lights (dark specks the denoiser leaves behind; seen on the first background at 0.17).
   Fix: sample the lights AND the reflection everywhere and weight each by the balance heuristic (light pdf per area,
   point, spot and the sun; GGX VNDF pdf), so there is no mirror line. Check against the physics checks in the self-test.
   About an hour. Then re-render the keepers.
5. **Lights.** Area lights, point and spot lights sampled directly (glow parts light the scene today, but noisily), and
   HDR environment maps for image-based lighting.
6. **Camera.** Focal length, saved views, orthographic front / top / side, a turntable.
7. **Placement.** Drop a part onto the surface under the cursor (put the urn on the ledge), snap to surfaces, align and
   distribute, measure.
8. **Animation.** Keyframes on parts and the camera, and rendering an image sequence: the David and Athene morph as a
   film.
9. **Sculpting.** Brushes that edit a mesh's field directly (add, carve, smooth, grab): "moving the little blobbies".
10. **Speed for mesh-heavy scenes.** Mesh bricks in a 3D texture (one filtered read instead of eight) and adaptive sampling.
    Adaptive resolution (Riven's proposal, 2026-12-07): docs/ADAPTIVE-RESOLUTION-PLAN.md, stages A0 to A5.
11. **Agents in the native app.** The same commands as the web version's API, so an AI can build scenes in the app.
12. **Assets and portability.** A browser for meshes, plants, architecture and materials; scenes that keep working when
    moved to another Mac (relative paths, relinking missing meshes).
13. **Web parity**, or a decision that the web version stays the light one.
14. **The SpaceMouse shared with Mina Home** (asked for 2026-12-05, parked for later): both apps want his SpacePilot and Mina
    Home's cap-helper holds it exclusively. The cap should follow whichever app is in front, with no key press. Touches Mina
    Home (another project): ask first.

## The next big pieces (asked for 2026-12-06; researched the same day)

**1. A real CSG tree. DONE 2026-12-06 12:31 (see WHAT-THIS-IS.md).** Today a scene is a flat list: each part belongs to an object, and inside an object each part's
add / subtract / intersect works on everything above it (a left fold). One level of objects, plus groups (`link`) that only
move together. So (A - B) + (C - D) in one object can't be said: D also cuts A. The fix is the Blobtree idea (leaves are
shapes, inner nodes are operations): groups inside groups to any depth (8 or more), each group combining its children and
then joining its parent with its own op, blend and style; the outliner as a tree with drag and drop, indent / outdent
("pull it out a level"), and a revolved or extruded part keeping its place wherever it is dropped. On the GPU the tree
becomes a small stack program (push a group, combine, pop) with per-group bounds to skip work.

**2. Profiles: extrude and revolve, natively. DONE 2026-12-06 13:05 (true arcs too; see WHAT-THIS-IS.md; the lathe builder moving onto it is left).** A 2D profile editor (points, rounded corners, curves), then two part types:
extrude (the profile pushed along its axis, with rounded or bevelled edges) and revolve (spun round an axis), both as exact
distance functions of the 2D shape (iquilezles.org distfunctions2d: 3D from 2D by extrusion and revolution), so they stay
live and editable instead of baked meshes. The lathe in the architecture designer would move onto this.

**3. Water that is water. DONE 2026-12-06 13:36 (FFT ocean, measured whitecaps; see WHAT-THIS-IS.md; animation, foam texture and clear shallow water left).** What the open water does today: ten fixed sine waves bend the normals of a perfectly flat plane;
every crest the same shape and steepness; the regular interference reads as a grid. Best practice (Tessendorf's FFT ocean
and its successors in games and film): thousands of waves drawn from an ocean spectrum (JONSWAP; Phillips is the classic)
with random phases, made by an inverse FFT into a tiling patch of heights and slopes; two or three cascades of different
sizes, turned against each other, to hide the tiling; choppy horizontal displacement; foam where the surface folds over
(the Jacobian of the displacement <= 0); light through thin crests (subsurface tint); the surface's real height marched
near the camera, normals only far away, and roughness rising with distance so the far sea stays right.

**4. Terrain. DONE 2026-12-06 13:59 (eroded, painted terrain; see WHAT-THIS-IS.md).** Ryan Bliss's landscapes: Vue (Vue d'Esprit) for scenes, Plant Factory for trees, Gaea and World Machine for
terrain. Their recipe: a fractal height field (fBm, ridged multifractal), then erosion (hydraulic: water carves gullies and
deposits sediment; thermal: slopes slump), staged and recomputed when an upstream number changes. Here: a terrain part (a
height field computed on the CPU, marched like the fabric's slab bound), materials by slope and height (layer masks exist).

**5. Forests. DONE 2026-12-06 14:13 (ecosystem-placed instanced forests; see WHAT-THIS-IS.md; speed and close-up leaves left).** Plant generators (Plant Factory, SpeedTree; our L-systems) and ecosystem scattering: density from masks
(slope, altitude, moisture), Poisson-disk spacing, varied size and turn per plant; drawn as instances (one shape, many
placements), not thousands of parts.

## Drawings from the model, both ways (asked for 2026-12-07; NEXT by his word 08:10; the plan: docs/DRAWINGS-PLAN.md)

(08:11, the ultimate: anything modelled with CSG and blobs turned back into 2D sketches, three views, by Chimera itself:
stage 5 of the plan.)

**His words, 07:08, after seeing the sketcher in the tutorial:** "after you add the fillets and... the blends, can that live
update the drawing too? ... could it create multi views of the drawing? ... as you add the blobs, they actually end up
creating a fillet between it in 3D as it smooths. So then in a side view, you would actually see that fillet in the side
view. So could it populate the three standard views with those fillets and you could actually do them inside the drawing and
modify it and it modifies the blobs accordingly to match what's in the drawing?"

**The shape of it (an engineering drawing sheet, NX-style, tied to the model):**
- Views generated from the model: front, top, side (and an iso), each re-made whenever the model changes.
- SECTION views are the natural fit here: a section is one slice through the distance field, exact, fillets and blends
  included, no mesh. Marching squares on the slice gives the outline (the GPU field probe already exists: PrintExport).
- Outline views: silhouettes plus creases. A blend has no hard edge, so a fillet's start is a tangent edge: drafting draws
  those thin or leaves them out (pick one, say so on the sheet).
- Dimensions on views: measured from the slices (a fillet's radius by fitting a circle to its arc), and DRIVING: a radius
  on a blend's fillet is tied to the part whose blend made it (the renderer already knows which part owns each point:
  picking), so typing R5 over R3 sets that part's blend; a length on a view that comes from a sketch dimension edits that
  sketch dimension (the sketch already drives the extrude).
- The catch to prove first: the Smooth blend is not a circle. The Round style (circular blend, zone 1/(1-sqrt(1/2)))
  should be an exact quarter circle of radius k where two faces meet square; check that with a section before building on
  it. Where faces meet at other angles the arc's radius differs from k: the drawing must show the MEASURED radius and map an
  edit back through the measured relation, not assume R = k.
- Level (my recommendation, his call): x-high (radii measured off slices fail quietly), about 5-8% of his week.

## Sources
- OpenPBR 1.1.2 (layer and mix, coat, fuzz): https://academysoftwarefoundation.github.io/OpenPBR/ and
  https://arxiv.org/abs/2512.23696
- Substance 3D Painter, dynamic material layering:
  https://experienceleague.adobe.com/en/docs/substance-3d-painter/using/features/dynamic-material-layering
- Biplanar mapping: http://iquilezles.org/articles/biplanar/ · Filtering procedural patterns:
  http://iquilezles.org/articles/filtering/ · Smooth minimum with a blend factor: http://iquilezles.org/articles/smin/
- Unbound (per-model material, colour-only edits): https://docs.unbound.io/interface/sculpt-tab/
- Dreams (SDF edits with soft blends): https://advances.realtimerendering.com/s2015/AlexEvans_SIGGRAPH-2015-sml.pdf
- Womp (materials mix across blends): https://www.womp.com/blogs/500-photorealistic-3d-materials-instantly-apply-professional-textures-to-your-models
- Measured material values: https://api.physicallybased.info/v2/materials
- Not yet checked against a source: how MagicaCSG, Clayxels and Substance 3D Modeler store materials; the MaterialX
  layer definitions; Blender's mix shader docs.
