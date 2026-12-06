# Chimera modeler scene format (`chimera-sdf`, version 1)

A scene is one JSON file. The server saves them as `scenes/<name>.json`; Export downloads the same thing.
Later the AI co-pilot will write this format too, so every rule is here. The code that enforces it is
`web/js/scene.js` (`sanitizeScene`): anything missing gets a default, and anything invalid is dropped with a warning
instead of crashing the page.

```json
{
 "format": "chimera-sdf",
 "version": 1,
 "name": "demo",
 "settings": { "floor": true, "floorY": 0, "shadows": true, "ao": true, "lightAz": 35, "lightEl": 55, "bg": 1, "res": 1 },
 "camera": { "pos": [2.2, 1.7, 2.9], "target": [0, 0.45, 0] },
 "parts": [
  { "id": "p1a2b3c", "name": "Base", "type": "box", "op": "add",
    "pos": [0, 0.25, 0], "rot": [0, 0, 0], "size": [0.6, 0.25, 0.4], "round": 0.08,
    "blend": 0, "style": "smooth", "color": "#4f6fae", "mirror": [false, false, false], "hidden": false }
 ]
}
```

`camera` may also carry `"fov"`: the vertical field of view in degrees (absent = 40, the app's default; the macOS app
saves it only when it differs). A desktop background for a narrow or very wide monitor uses it to frame exactly.

## Units and axes
- Metres if you like. Nothing depends on the unit, but the floor grid is 1 unit (with quarter lines), and the defaults
  (contact shading reach, light softness) suit things from about 0.1 to 5 units.
- **Y is up.** The floor is the plane y = `settings.floorY`. On the floor grid the X axis is the orange line and the Z axis the blue
  one, and the handles use the same colours (Y is white). No red/green pair anywhere.

## Parts: order matters, inside each object
`parts` is applied top to bottom. Each part works on **everything above it in its own object** (see `group` below):

| op | what it does |
|---|---|
| `add` | adds material, blending into what is already there |
| `subtract` | carves itself out of everything above it; the cut keeps the colour of what it cut into |
| `intersect` | keeps only where it overlaps everything above it |
| `paint` | changes the colour of everything above it where it overlaps; the shape doesn't change |

So a hole must come *after* the thing it cuts, and a part added after a hole is not cut by it.

## Part fields
| field | meaning |
|---|---|
| `id` | unique text; made up if missing or repeated |
| `name` | shown in the parts list |
| `type` | `sphere`, `box`, `cylinder`, `capsule`, `torus`, `cone`, `ellipsoid`, `mesh`, `fabric`, `extrude`, `revolve` (`mesh`, `fabric`, `extrude`, `revolve`, `terrain` and `forest` are macOS app only for now; the web version leaves them out) |
| `parent` | the CSG group it sits in (an `id` in the scene's `groups`). Missing or unknown: the part goes into the top-level group named by its `group` (made if needed), which is how scenes from before the tree open unchanged. `group` is still written: the name of its top-level group (what the web version, which knows only objects, reads) |
| `link` | (2026-12-06 morning only) read once and folded into the tree: a top-level group whose parts all shared one becomes one piece; then dropped |
| `fabric` | for a `fabric` part: its tiles and surface (below, "Fabric"). Other parts have no `fabric` field |
| `mesh` | for a `mesh` part: the `id` of an entry in the scene's `meshes` list |
| `pos` | centre, world units |
| `rot` | degrees about X, then Y, then Z (three.js Euler order `XYZ`) |
| `size` | always three numbers, meaning per type (below) |
| `round` | rounded edges for `box` and `cylinder` (capped at the smallest of its `size` numbers). For a `mesh` it pushes the whole surface out by this much, or in when negative ("Grow" in the panel); ignored for the others |
| `blend` | how far this part's surface flows into what is above it, in world units: the most the surface moves where they meet. For `paint` it is the softness of the paint edge. 0 = a hard edge |
| `style` | blend style: `smooth`, `smoother`, `round`, `chamfer`, `goop` (below) |
| `color` | `#rrggbb` |
| `mirror` | `[x, y, z]`: also draw a copy reflected across the x = 0 (y = 0, z = 0) plane. The world is folded at that plane, so a part that crosses it is cut there and mirrored, which is what you want for a symmetric face or body |
| `hidden` | skipped entirely, as if it were not in the list |
| `group` | the object it belongs to (any name). **Parts blend, cut and paint only within their own object**; different objects meet with a hard, clean edge, so a vase can sit on a table without melting into it. Parts with no group share one object (scenes from before objects existed look the same). Parts of one object need not be next to each other in the list: each object keeps its own order |

## `size` per type (all half-sizes or radii, so the part spans pos ± size)
| type | size[0] | size[1] | size[2] | resting on the floor |
|---|---|---|---|---|
| sphere | radius | (= radius) | (= radius) | pos.y = radius |
| box | half width (x) | half height (y) | half depth (z) | pos.y = size[1] |
| cylinder | radius | half height (along y) | unused | pos.y = size[1] |
| capsule | radius | half length of the straight part (along y) | unused | pos.y = size[1] + size[0] |
| torus | ring radius (centre of the tube, lying flat in x-z) | tube radius | unused | pos.y = size[1] |
| cone | bottom radius (at y = −size[1]) | half height | top radius (at y = +size[1]; 0 = a point) | pos.y = size[1] |
| ellipsoid | radius x | radius y | radius z | pos.y = size[1] |
| mesh | half width (x) | half height (y) | half depth (z) of the mesh's own box, in its own axes | pos.y = size[1] (unturned) |
| fabric | half width of the sheet (x) | half thickness of one tile | half depth of the sheet (z) | the sheet's middle surface is at pos.y, its waves rise and fall around it |
| extrude | stretches the profile's x (points at ±1 land at ±size[0]) | stretches the profile's y | half depth (along z) | the profile's lowest point at y = 0 |
| revolve | stretches the profile's radius (1 lands at size[0]) | stretches its height | unused | the profile's lowest point at y = 0 |
| terrain | half width (x) | half height: the lowest ground to the highest peak | half depth (z) | pos.y = size[1] (its lowest ground on the floor) |
| forest | half width of the field (x) | half height of its box (the ground's span + the trees) | half depth (z) | its box's bottom on the floor (on a terrain: the terrain's box, raised by half a tree) |

Settings for the macOS app's light and sky (the web version ignores them): `sunColor` (`#rrggbb`, default `#fff7ec`; warm
it toward `#ffb46c` for golden hour), and for `env: "sky"` the clouds: `clouds` (cover, 0 to 1), `cloudSize`, `cloudSeed`
(which pattern).

A mesh part's box is stretched onto its `size`, so sizes in the mesh's own proportions keep its shape. Other proportions
stretch it, and then the distance is scaled by the smallest stretch, which keeps rendering safe.

## Groups (the CSG tree)
```json
"groups": [ { "id": "gT", "name": "Table", "parent": "" },
            { "id": "gH", "name": "Cup holes", "parent": "gTop", "op": "subtract", "blend": 0, "style": "smooth", "closed": true } ]
```
Every part sits in a group (its `parent`); groups sit in groups up to 16 deep; the top level holds groups only (the
objects). Inside a group its children, parts and groups, come in order (the order of each one's first part in `parts`), and
each folds into what came before it with its own op, blend and style; a group starts from nothing and, when it ends, joins
its parent the same way with its own `op` (`add`, `subtract`, `intersect`), `blend` and `style`. So (A - B) + (C - D) is
two groups, and D never touches A. Top-level groups join with blend 0: objects never blend into each other.
| field | meaning (default) |
|---|---|
| `id`, `name` | which group; its name in the list |
| `parent` | the group it sits in ("" = the top level) |
| `op`, `blend`, `style` | how it joins what comes before it in its parent ("add", 0, "smooth") |
| `hidden` | hides it and everything inside (false) |
| `closed` | one piece: a click on any part inside selects the whole group (false; Group ⌘G makes one-piece groups) |

## Profiles (`extrude`, `revolve`)
```json
{ "type": "extrude", "size": [0.5, 0.5, 0.12], "round": 0.03,
  "profile": { "points": [[-1,-1], [-0.6,-1], [-0.6,0,1], [0.6,0], [0.6,-1], [1,-1], [1,0,-1], [-1,0]], "smooth": false } }
```
A closed chain of points in the part's own units: x and y from −1 to 1 (a revolve's x is the radius, 0 to 1; 0 is its
axis). A point is `[x, y]` or `[x, y, bulge]`, where the bulge bends the segment from this point to the next into a true
circular arc: 0 straight, ±1 a half circle, + bowing to the LEFT of the way the chain runs (this is the opposite sign
from DXF). So the arch above is two legs, an inner half circle bowing up (+1, running left to right) and an outer one
bowing up (−1, running right to left). Up to 64 points; at least 2 (two points with bulges ±1 make a disk).
- `extrude`: the profile in the x-y plane, pushed out along z by ±size[2]; `round` rounds every edge (front, back and the
  profile's own corners).
- `revolve`: the profile spun round the part's y axis. It runs from the first point to the last and closes down the
  axis; an arc that would bow across the axis is drawn straight.
- `smooth: true`: a smooth curve through the points (Catmull-Rom), laid down as arcs; the bulges are then ignored.
- An arc stays a circle when the part is stretched (size[0] ≠ size[1]): stretch an arch and its legs grow while its
  crown stays a half circle of the stretched width. For an oval, use `smooth` points.
- Distances are exact (lines and arcs, then extruded or revolved): no facets at any size.

## Terrain (`terrain`)
```json
{ "type": "terrain", "pos": [0, 8, 0], "size": [60, 10, 60],
  "terrain": { "seed": 4, "features": 3, "ridges": 0.7, "warp": 0.35, "erosion": 0.65, "scree": 0.35,
               "edge": "island", "look": "alpine", "snow": 0.68 } }
```
A heightfield standing in the part's box (512 x 512 heights), made from the spec and nothing else (the same spec is always
the same land; sizing it is instant). `features` (big shapes across: 1 a massif ... 8 many hills), `ridges` (0 rounded
hills ... 1 sharp ridges), `roughness` (0.2 ... 0.8, fine detail), `warp` (bend the ranges), `erosion` (rain: 0 ... 1 =
350,000 drops carving gullies and laying fans), `scree` (weathering: steep faces slump), `edge` (`island`: a noisy coast
falling into the sea; `fade`: down to the floor at the box's sides; `block`: cut square), `look` (`alpine`, `desert`,
`volcanic`, `arctic`: painted by slope, height, water flow and sediment; `plain`: the part's own colour and material),
`snow` (the snow line, a fraction of the height; 1 = none). Kinds that work: alpine range (above), rolling hills
(features 4, ridges 0.1, scree 0.6, edge fade, snow 1), desert mesas (features 2.5, ridges 0.45, warp 0.5, erosion 0.8,
scree 0.15, look desert), volcanic island (features 1.5, look volcanic), arctic peaks (ridges 0.85, look arctic, snow 0.35).

## Forest (`forest`)
```json
{ "type": "forest", "pos": [0, 9.7, 0], "size": [60, 11.7, 60],
  "forest": { "kind": "mixed", "on": "t1", "spacing": 1.5, "height": 3.4, "variation": 0.4, "density": 0.85,
              "treeline": 0.55, "maxSlope": 34, "moisture": 0.5, "seed": 2 } }
```
Trees over the part's box, one slot every `spacing` metres (jittered), growing on the terrain part whose id is `on` (or,
with `on` empty, the floor at the box's bottom). `kind`: `conifer`, `broadleaf` or `mixed`; `height`: a grown tree
(metres); `variation`: size spread; `density`: the share of good ground that holds a tree; `treeline`: the highest ground
trees grow on, as a share of the terrain's height (they shrink toward it); `maxSlope`: degrees, steeper ground stays bare;
`moisture`: how much they crowd where water runs (the terrain's flow); `seed`. They never stand in open water. The
easiest way: select a terrain and press Plant a forest on it.

## Fabric
A sheet of rounded tiles (or square rings) with gaps between them, every tile lying flat on a smooth surface: one part, any
number of tiles (the renderer looks only at the nine tiles around a point). Tiles sit at whole multiples of `pitch` along
the sheet's own x and z, out to `size[0]` and `size[2]`.
```json
{ "type": "fabric", "size": [4.6, 0.0055, 4.6], "color": "#d6d1c9", "mat": { "rough": 0.17, "metal": 1 },
  "fabric": { "pitch": 0.045, "gap": 0.14, "corner": 0.55, "bevel": 1, "hole": 0, "wave": "swell", "amp": 0.11,
              "length": 1.7, "angle": 28, "sag": 0.07, "sagRadius": 0.55, "sagAt": [-0.35, -0.45] } }
```
| field | meaning (default) |
|---|---|
| `pitch` | from one tile's centre to the next, world units (0.1) |
| `gap` | the gap between tiles as a share of the pitch, 0.02 to 0.9 (0.12) |
| `corner` | the tiles' corners seen from above: 0 square, 1 as round as they go (0.45) |
| `bevel` | the edges: 0 sharp, 1 fully rounded, a pillow (1). A weave's strands go up to 2: past 1 their cross-section turns from a rounded ribbon into a full oval, curved all the way across with no flat face and no edge |
| `hole` | 0 solid tiles; up to 0.85: each tile is a square ring with a hole this share of its size, a see-through mesh (0) |
| `wave` | the surface: `flat`, `swell` (three waves crossing, each a golden angle from the last), `eggcrate`, `ripples` (spreading from `sagAt`, fading over two wavelengths) ("swell") |
| `amp` | how high the waves go, world units (0.08) |
| `length` | wavelength, world units (1.2) |
| `angle` | the waves' direction, degrees (25) |
| `pattern` | `tiles` (rounded tiles, or rings with `hole`) or `weave`: strands going over and under, warp along x and weft along z, laid in the surface's own coordinates so they bend with the waves. Strand width = pitch x (1 - gap), half thickness = `size[1]`, `bevel` rounds their edges ("tiles") |
| `dents`, `sagPart`, `dentParts` | more dents beyond the first, each `[x, z, depth, radius]`, and which part sits in each (the first dent's part is `sagPart`). "Rest a part on it" gives every part its own; up to 8 more |
| `lift` | `weave` only: how far each strand rises and dips as it crosses, in half thicknesses; 1 and they just touch (1.05) |
| `sag`, `sagRadius`, `sagAt` | a dent: depth (negative = a bump), width, and its centre in the sheet's own x, z. "Rest a part on it" in the panel puts it under a part and drops the part onto the tiles (0, 0.35, [0, 0]) |

## Meshes
```json
"meshes": [ { "id": "david", "name": "David", "file": "/Users/me/meshes/David.stl", "resolution": 2048 } ]
```
| field | meaning |
|---|---|
| `id` | what mesh parts point at with their `mesh` field |
| `file` | an STL, OBJ, PLY or GLB file on this computer (a full path) |
| `resolution` | grid cells along the mesh's longest side: 128, 256, 512, 1024, 2048 or 4096 |

The app bakes each mesh once into a distance field and keeps it in `~/Library/Application Support/Chimera Modeler/mesh-cache`,
named from the file's path, size and date and the resolution. A changed file or resolution gets a fresh bake. Files scanned
"Z up" (most 3D-printing scans) stand upright with `rot: [-90, 0, 0]`.

The panel shows friendlier numbers: full width, height and length for boxes, cylinders and capsules (twice these).

## Materials (library)

`materials` (optional) is the scene's library. A part uses one with `"material": "<id>"` (its own `color`/`mat` are then
ignored); `"hardEdge": true` makes its material meet the others in its object in a crisp line even where the shapes blend.

```json
{"id": "paint-worn", "name": "Worn green paint", "color": "#2c6a3c", "mat": {"rough": 0.45},
 "pattern": "none", "color2": "#808080", "patternScale": 0.25, "contrast": 1, "bump": 0,
 "layers": [{"material": "steel-brushed", "mask": "edges", "threshold": 0.25, "softness": 0.1, "scale": 0.03}]}
```

- `pattern`: none, marble, wood, granite, brushed, hammered, rust, concrete, checker, noise: a solid texture in the
  part's own frame (it moves and turns with the part). `color2` is its second colour, `patternScale` the size of one
  feature in metres, `contrast` 0..10, `bump` -5..5 (how much the pattern dents the surface).
- `layers` (up to 4): another library material shown where `mask` says: everywhere, edges (convex, within `scale`
  metres), cavity (occluded, within `scale`), facing up, facing down (threshold -1..1 on the normal's y), height (world y
  in metres), noise (patches `scale` metres across). `softness` 0 = a hard line; `invert`; `amount` 0..1. A layer's
  material shows its own base and pattern, not its own layers.
- `sheen` and `subsurface` are read and kept but not rendered yet.

## Blend styles
All are scaled so `blend` means the same thing: where two surfaces meet at equal distance, the surface moves out by
`blend` (chamfer by `blend / 2`). The self-test checks this for every style.
- `smooth`: Quilez's quadratic smooth-min. The default.
- `smoother`: cubic. A softer start to the fillet.
- `round`: circular. The fillet is an arc.
- `chamfer`: a flat 45° bevel (hg_sdf).
- `goop`: exponential. Everything nearby swells a little, like clay. Not "rigid": parts change shape slightly even away from the seam.

## Settings
`floor` (bool), `floorY`, `shadows` (bool), `ao` (contact shading, bool), `lightAz` (degrees around), `lightEl` (degrees up),
`bg` (background brightness), `res` (canvas pixels per screen pixel: 0.75, 1, 1.5, 2).

### Open water (macOS app; the floor becomes an ocean to the horizon)
`water: true` turns the floor (at `floorY`) into a sea built from a real wave spectrum (Ocean.swift). The sea state:
`waterWind` (m/s at 10 m; default 8: about force 5), `waterWindDir` (degrees from +x toward +z: where the wind and the waves
go; default 30), `waterFetch` (km of open water the wind has crossed; short = young and choppy, long = long rollers;
default 120), `waterSeed` (the wave pattern; any whole number). The look: `waterWaves` (0 = a calm mirror, 1 = as the wind
makes them, up to 3), `waterChop` (sharp crests and wide troughs, 0 to 2, default 0.8), `waterFoam` (0 = none, 1 = the
whitecaps measured for that wind, 2 = four times as many), `waterColor` (the deep water's own colour, `#rrggbb`).
`waterWaveSize` is only read from scenes made before 2026-12-06, to choose their wind.
Guide: a glassy morning: wind 2, fetch 20. A fresh breeze: wind 9. A strong breeze with whitecaps: wind 12, fetch 300. A
gale: wind 20, fetch 600, waves 1, foam 1.2. Swell rolling toward the camera: point `waterWindDir` at it.
