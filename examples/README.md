# Example scenes

Open any `.json` here in the modeler (web: Import; macOS app: File > Open). The `.py` files are the scripts that wrote
them: scenes are plain JSON (SCENE-FORMAT.md), so a few lines of Python can place dozens of parts exactly.

- **orrery**: a brass orrery under a glass bell jar on a lacquered plinth, a crystal ball, a gold pocket watch and chain,
  a chrome sphere. Backlit, so the shadows and caustics fall toward the camera. 65 parts.
- **cornell**: a Cornell box lit by the sun through a skylight: the light lands in a patch and bounces, carrying the orange
  and blue of the walls onto everything (colour bleeding, the thing radiosity was invented for). Glass ball in the sunbeam.
- **atelier**: a room with sun through two windows onto a purple rug, terracotta and teal walls, a reclining sculpture with a
  hole through it, a table with a glass vase and a brass bowl.

Render them headless with the macOS app:
`"Chimera Modeler.app/Contents/MacOS/Chimera Modeler" --capture out.png --scene examples/orrery.json --size 1600x1000 --path 1024`
