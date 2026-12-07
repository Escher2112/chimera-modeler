# Drawings from the model, both ways: the plan (research 2026-12-07, nothing built yet)

**Asked for (the owner, 2026-12-07):** at 07:08, "after you add the fillets and... the blends, can that live update the
drawing too? ... could it create multi views of the drawing? ... populate the three standard views with those fillets
and you could actually do them inside the drawing and modify it and it modifies the blobs accordingly". At 08:10: "I want
to do the drawing module first. That's huge." At 08:11, the ultimate: "pretty much anything we draw or we make, could we
have it then back it into a 2D sketch for the drawing module? So I could just be drawing and doing CSG operations and blob
operations, and then it can back figure out how to do that in the 2D sketcher as three views."

This is a plan for his confirmation. Items marked UNVERIFIED could not be confirmed. Nothing here is built.

## 1. What Chimera already has (read in the code, 2026-12-07)

- **The field, measured anywhere, fast:** `Renderer.sdfProbe(points)` returns the scene's distance at any points on the GPU,
  262,144 a batch (Renderer.swift `sdfProbe`, Shaders.metal `sdfProbeKernel`). The print export already builds sealed meshes
  from it (PrintExport.swift). A section of the model is one grid of these values on a plane.
- **Which part made each spot:** picking already asks the shader which part owns the surface point a ray hits
  (Shaders.metal `pickKernel`, through `mapM`). A batch version of the same call would tell a drawing which part, and so which
  blend, made each piece of an outline.
- **The sketcher:** lines, arcs, circles, splines, constraints, dimensions drawn the way drawings draw them, a solver, and
  sketches that drive extrudes (SketchEditor.swift, Sketch.swift, SketchOps.swift). A drawing view can reuse its dimension
  drawing and its value box; a view's outline can BECOME a sketch (stage 5).

## 2. The fillet maths (Shaders.metal `smin2`, read in full)

The five blend styles, for a blend value k (the Blend number in the inspector):
- **Round** (style 2): `K = k / (1 - sqrt(1/2))`, then `max(K, min(a, b)) - length(max(K - (a, b), 0))`. Where two faces meet
  square, a and b are distances along perpendicular directions, so the surface is (K - a)^2 + (K - b)^2 = K^2: an EXACT
  quarter circle of radius **R = K = k / (1 - sqrt(1/2)) = 3.414 k**. The same holds in any section through the axis of a
  cylinder standing on a face (a boss on a plate). Where faces meet at another angle, the arc is not a circle (a and b are
  then oblique coordinates): a drawing must show the measured shape there, not assume R.
- **Chamfer** (style 3): `min(min(a, b), (a - k + b) / sqrt(2))`: where faces meet square, an exact 45 degree chamfer with
  legs of length k.
- **Smooth** (style 0, the default), **Smoother** (1) and **Goop** (4): not circles. The curvature changes along the blend.
- So: **a drawing can show and edit a true radius only for Round blends** (and a true chamfer for Chamfer). For the others it
  can show the measured shape and its tightest radius, marked as approximate.
- **Exactness also needs exact distance fields.** Boxes, cylinders and sketched extrudes are exact. Ellipsoids (and so the
  blobs) are bounds, not exact distances, so fillets between blobs are approximate in shape. Fine for organic parts, but a
  drawing of blobs gets splines and overall sizes, not radii.
- **To prove before building on it (stage 0):** a plate with a Round-blended cylinder boss, sliced through the axis, a
  circle fitted to the fillet: R must come out k / (1 - sqrt(1/2)) to within the slice's resolution.

## 3. What real drafting does (sources linked)

- **Editing on the drawing, the model follows:** SolidWorks does exactly this. Dimensions brought in from the model ("model
  items") are associative both ways: editing one on the drawing changes the part. Dimensions ADDED on the drawing are
  reference dimensions: they measure and never drive
  ([SolidWorks: Dimensions in Drawings](https://help.solidworks.com/2024/English/SolidWorks/Sldworks/c_Dimensions_in_Drawings.htm),
  [Modifying Dimensions tutorial](https://help.solidworks.com/2025/English/swconntutorial/t_tut_lesson3_modifyingdims.htm)).
  Chimera can follow the same split: a dimension that matches a model number drives it; anything else is a reference.
- **The standard views:** ASME Y14.3 defines the arrangement of the principal views; third-angle projection is the US
  arrangement ([Y14.3-2012 preview](https://webstore.ansi.org/preview-pages/ASME/preview_Y14-3_2012_R2018.pdf)). Which one
  he wants is his call (question 1).
- **Tangent edges** (where a fillet meets a flat face): normally left off orthographic views
  ([SolidWorks: Tangent Edge Display](https://help.solidworks.com/2025/English/SolidWorks/Sldworks/c_tangent_edge_display_overview.htm);
  drafters on [Eng-Tips](https://eng-tips.com/threads/tangent-lines-permissable-on-a-2-d-drawings.285645)). The standard's own
  wording: UNVERIFIED (the text is paid).
- **Automatic dimensioning from a 3D model** is studied: feature recognition, then a dimensioning scheme per view (Chen, Feng
  and Lu 2001, Computer-Aided Design, [HKU record](https://hub.hku.hk/handle/10722/156606); a 2016 follow-on by Raffaeli,
  Cicconi and Germani). Those work on boundary-rep models; none found on distance fields.
- **Implicit-modelling CAD and drawings:** no sign found that nTop makes dimensioned drawings itself; its documentation sends
  curves to NX for CAD reconstruction ([nTop support](https://support.ntop.com/hc/en-us/articles/53668810987667-How-to-Export-Curves-from-nTop-to-NX-for-CAD-reconstruction)).
  UNVERIFIED beyond that one page. If it holds, drawings straight from a distance-field model would be unusual.

## 3a. Stage 0 results (2026-12-07 09:00, measured: `--fillet-study`, Drawing.swift)

A plate with a cylinder boss, joined with blend k = 1 mm, cut through the boss's axis, a circle fitted to the fillet's
outline (0.01 mm grid). "Off" is the worst outline point's distance from the fitted circle.

| corner | Round | Smooth | Smoother | Goop | Chamfer |
|---|---|---|---|---|---|
| 90 degrees (square) | R 3.4142 (want 3.4142), off 0.00002 mm: EXACT | R 3.37, off 0.054 mm | R 3.84, off 0.22 mm | R 5.25, off 0.56 mm | straight 45, legs 1.000 |
| 75 degrees | R 2.52, off 0.021 mm | R 2.56, off 0.091 mm | off 0.29 mm | off 0.66 mm | straight |
| 60 degrees | R 1.96, off 0.060 mm | R 2.08, off 0.154 mm | | | straight |
| 45 degrees | R 1.64, off 0.138 mm | R 1.83, off 0.275 mm | | | straight |

- **Round is a true radius only where faces meet square**, R = 3.4142 k, measured two independent ways (the fitted circle,
  and how far the outline pulls in from the sharp corner, K (sqrt 2 - 1) = 1.4142 mm). Self-test (228/228) holds both.
- **His rule (radii always true, a machinist makes the part) needs one new thing for leaning corners: a true-radius blend.**
  For two faces at an angle, a circle of radius R tangent to both has its centre R from each face; in the faces' own
  distances (a, b) that circle is (R - a)^2 + (R - b)^2 - 2 (R - a)(R - b) cos(phi) = R^2 sin^2(phi), phi the angle between
  the faces' normals, which the shader would measure from the two fields' gradients at the point. Stage 4b; until then a
  drawing flags a Round fillet at a leaning corner with its measured out-of-round.
- A 413,000-point section is measured in 0.01 s on the GPU: live sections are cheap.

## 3b. The drawing standards (researched 2026-12-07 09:20 at his ask: "look up the drawing standards that pretty much every
engineer has to learn... basic geometric dimensioning and tolerancing, all of that should be in there too")

The ASME texts are sold, not free; what follows is from their public preview pages and from teaching sources that summarise
them. Each rule says where it came from. Where sources disagree it says so.
- **ASME Y14.5 (2018): dimensioning and tolerancing, and GD&T.** Its fundamental rules (Section 4, per the
  [preview](https://webstore.ansi.org/preview-pages/asme/preview_y14-5_2018.pdf); wording per
  [Wikipedia's summary](https://en.wikipedia.org/wiki/ASME_Y14.5) and an [Eng-Tips quote of 4.1](https://eng-tips.com/viewthread.cfm?qid=521411),
  UNVERIFIED against the text): every dimension has a tolerance (stated, or a general tolerance in a note or the title
  block); every feature fully dimensioned and toleranced, so nothing is scaled off the drawing; each necessary dimension
  shown once, and no more than are necessary (extras only as reference dimensions, in parentheses); dimensions on the
  finished part.
- **Good practice the teaching sources agree on** ([McGill: Principles of Dimensioning](https://www.mcgill.ca/engineeringdesign/node/639)):
  dimension a feature in the view that shows its true shape; not to hidden lines; holes by diameter (Ø) and located by
  their centres; radii by R; repeated features once with a count (2X Ø8); dimensions from datum features (baseline), not
  chained, so tolerances don't stack.
- **GD&T basics** ([University of Arkansas: Introduction to GD&T](https://uark.pressbooks.pub/mechanicaldesign/chapter/introduction-to-geometric-dimensions-and-tolerances/),
  [Quality Magazine: GD&T fundamentals](https://www.qualitymag.com/articles/88499-gd-t-workshop-the-fundamentals-of-gd-t)):
  datum features A, B, C (primary, secondary, tertiary: the three planes that hold the part; letters I, O and Q unused);
  a feature control frame (the symbol, the tolerance, the datums it refers to); basic dimensions (boxed: the exact place,
  their tolerance in the frame); position for holes (a cylindrical zone, often at maximum material condition, to A B C);
  form controls with no datum (flatness, straightness, circularity, cylindricity); orientation to a datum
  (perpendicularity, parallelism); profile of a surface, which is how a free-form (blob) surface is toleranced.
- **ASME Y14.2: lines and lettering** ([ASME page](https://www.asme.org/codes-standards/find-codes-standards/line-conventions-and-lettering);
  weights per [McGill](https://www.mcgill.ca/engineeringdesign/node/639) and others): visible lines thick (0.6 mm), hidden
  lines thin dashed (0.3 mm), centre lines thin long-short chains, section lining thin, cutting-plane lines thick chains with
  arrows; visible lines win over hidden, hidden over centre lines. The chain line's weight: sources disagree, UNVERIFIED.
- **ASME Y14.3: views and sections** ([preview](https://webstore.ansi.org/preview-pages/ASME/preview_Y14-3_2012_R2018.pdf)):
  third-angle arrangement; section views named by their cutting-plane line (A-A), as he said (09:18 earlier): "you start
  with the three main views and then you do section views to detail anything... the center of holes, anything internal".

**What this means for Chimera ("Dimensions on", his 09:18 ask: "gives you every major criteria and thing you would need to
build that as if... a machinist was trying to build it using good drawing standards"):** Chimera knows how the part was
BUILT (a box, a cylinder subtracted, a sketch with its dimensions), so it need not recognise features from pictures: a
subtracted cylinder is a hole (its diameter, its axis, its depth or THRU), an added one a boss, a sketch's dimensions are the
designer's own. Auto-dimensioning: overall sizes; every hole's Ø and location from datum edges (baseline), repeated holes as
2X; boss sizes; fillets as R (TYP when repeated); chamfers; a general tolerance note; then GD&T: datum A the largest flat
face (the plate's bottom), B and C two edges at right angles, holes by position to A B C with basic locations, flatness on A.
Blob (free-form) surfaces: overall sizes and a profile-of-a-surface note, no radii.

## 4. The module, in stages (each shipped and tested before the next)

0. **Spike, about an hour:** prove the Round fillet radius on a section (above); measure the Smooth blend's shape; time a
   2048 x 2048 section on the GPU.
1. **Section views, live.** A Drawing workspace (like the sketcher's): the part's section on a chosen plane, outlined
   (marching squares on the field slice), hatched, re-made whenever the model changes. Exact, fillets included.
2. **The standard views** (front, top, side, plus an iso): visible outlines from an orthographic picture of depth, normal and
   owning part: silhouettes, steps and sharp edges; tangent edges off (or thin, his call). Hidden (dashed) lines later.
3. **"Dimensions on": the auto-dimension mode (3b above), then measured dimensions added by hand.** Hole and boss
   callouts, baseline locations, R and chamfer callouts, a general tolerance note; then the GD&T layer (datums, position,
   flatness). Previously: snap to view geometry (lines and arcs fitted to the outlines), reference dimensions,
   fillets found as arcs and labelled R.
4b. **A true-radius blend for any corner angle** (see 3a), so every R on a drawing is a real circle.
4. **Driving dimensions, his "both ways":** a dimension that matches a model number becomes driving. A size from a sketch
   (the plate's 100) edits that sketch dimension; a fillet's R edits the blend of the part that made it (the owner probe;
   Round style: k = R (1 - sqrt(1/2))); a cylinder's diameter or height edits the part. Change it on the drawing, the model
   changes, the views re-make themselves. A second-family review here (silent maths).
   **BUILT 2026-12-07 11:20 (his "stage 4 for sure!!", 11:02), self-test 231/231:** click a dimension's value on the
   sheet, type, Return: the model follows, one undo step. The datums stay where they are (the way a machinist reads it):
   width keeps the left face (B), depth the front face (C), thickness the bottom (A), and parts standing on a thickened
   plate ride up with it; the overall height moves the topmost part's top; a hole callout sets every hole in its group;
   a basic location moves the parts centred on that line (a boss and its bore together); a fillet R sets the Round blend
   (k = R (1 - sqrt 1/2)); R TYP sets the box's round. Base-box sizes are now its exact numbers, not measured ones. NOT YET:
   sketched parts' own dimensions (the plate's 100 when the plate is a sketch extrude), tilted features, a mirrored copy's
   location (refused: moving the part would move its mirror image the other way), the second-family review of the maths.
5. **The ultimate: back to sketches.** Each view's outline becomes a real sketch: lines and arcs fitted, joined with
   coincident and tangent constraints, horizontal and vertical where they are, auto-dimensioned by rules (overall sizes,
   holes located from edges, radii), editable in the sketcher. Blob and organic outlines become splines with overall sizes.
   Whether editing those sketches should also push back into the CSG and blobs is a later question (it means rebuilding
   parts from sketches, which is a much bigger step).
6. **Export the sheet:** PDF, SVG and DXF.

## 5. His answers (2026-12-07 08:33)

1. **Projection:** standard US practice (third-angle).
2. **Sheet:** plain views first. The title block comes later as part of OUTPUT ("this isn't necessarily meant for
   engineering drawings, but it can output them... when you're doing your output, you can actually add the title block").
3. **Lines at fillets:** dotted, maybe thin, and toggleable; he calls them "construction lines for the fillets". Two kinds
   exist and both get the same treatment: the extension lines to the theoretical sharp corner (the virtual sharp, which the
   sketcher already keeps when it fillets) and the tangent edge where a fillet meets a flat face. Both drawn as thin dotted
   construction lines, each with its own on/off.
4. **A radius is always true:** "at the end of the day, the goal is that a machinist should be able to make this part." A
   radius put on a blend in a drawing makes that blend Round. Where faces meet at other than a right angle, Round is not yet
   a true circle: stage 0 measures how far off it is, and the drawing must flag it until a true blend exists for those.
5. **Sections or outline views first:** explained to him; sections first unless he says otherwise.
6. **Level:** x-high, he sets it.

## 5a. The questions as asked (kept for the record)

1. Projection: third-angle (US practice) by default, first-angle as an option?
2. A sheet with a title block from the start (which size: ANSI B, 11 x 17?), or views on a plain page first?
3. Tangent edges: off (the usual rule) or thin lines?
4. When he puts a radius on a Smooth blend in a drawing, should Chimera switch that blend to Round (a true radius), or keep
   Smooth and label the radius as approximate?
5. Start with sections (exact, the fastest win) or with the three outline views?

**Level (recommended; his call):** x-high (radii measured off slices, and dimensions that drive the model, fail quietly),
working directly. Stages 0 to 2 about 5-8% of his week; 3 to 5 more again.
