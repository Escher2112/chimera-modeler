# Chimera Modeler: driving it from scripts and AI agents

The modeler takes commands over HTTP: the same actions as the buttons. An agent can build a scene part by part, set
materials and lights, move the camera, and get rendered pictures back. Every edit goes on the page's undo list, like an
edit by hand, and each command shows in the top bar ("agent: add_part") while it runs.

**How it works:** the page in the browser does the drawing, so the page runs the commands. Scripts send them to the
server (`POST /api/cmd`); the server hands them to the open page and waits for its answer. If several tabs are open,
the most recently opened one takes the commands. "Let agents drive this page" in the scene panel turns it off.

## The command-line tool

```
export CHIMERA_URL=http://127.0.0.1:8830          # wherever serve.py runs
python3 tools/chimera.py help
python3 tools/chimera.py get_scene
python3 tools/chimera.py add_part '{"type": "sphere", "pos": [0, 0.5, 0], "size": [0.4, 0.4, 0.4], "preset": "chrome"}'
python3 tools/chimera.py render '{"samples": 256, "width": 1200, "height": 800}' --out shot.png
python3 tools/chimera.py batch - < build.json
```
It prints the JSON answer: `{"ok": true, "result": {...}}` or `{"ok": false, "error": "..."}`, and exits 0 or 1.

Raw HTTP: `POST /api/cmd` with `{"cmd": "...", "args": {...}, "timeout": 120}`. `GET /api/status` says whether a page is
connected. Rendered pictures are stored by the server in `renders/` and served at `/renders/<file>.png`.

## Commands

Part fields (type, op, pos, rot, size, round, blend, style, color, mirror, hidden, mat) are as in
[SCENE-FORMAT.md](SCENE-FORMAT.md). Anything invalid is fixed or dropped and reported in `warnings`.

| command | args | result |
|---|---|---|
| `help` | | command list, types, ops, styles, material presets |
| `get_scene` | | the whole scene (with each part's `id`), its saved name, the selected part |
| `set_scene` | `scene` | replaces everything (one undo step) |
| `load_demo` | `name`: `demo` or `pool` | |
| `add_part` | part fields, optional `preset` (a material preset), optional `index` (position in the list), `group` (the object to build onto; leave it out and the part starts a new object) | the new part's `id` |
| `update_part` | `id` + any part fields; `mat` is merged, so `{"mat": {"rough": 0.1}}` changes only roughness; `preset` replaces the material | |
| `delete_part` | `id` | |
| `move_part` | `id`, `index` | the order matters: each part works on everything above it |
| `select` | `id` (or nothing to deselect) | |
| `set_settings` | any scene settings (merged) | |
| `set_camera` | `pos`, `target` | |
| `frame_all` | | |
| `set_render_mode` | `mode`: `studio` or `path` | |
| `undo`, `redo` | | |
| `save` | `name` | saves on the server like Save as |
| `render` | `samples` (path traced; default 256), `mode` (`path` or `studio`), `width`, `height` | `image` (URL path), `file` (path on the server machine), `seconds` |
| `batch` | `commands`: a list of `{"cmd": ..., "args": {...}}` | one result per command; all the edits are one undo step |

## Tips for agents

- Build with `batch`: one round trip, one undo step.
- Objects: give the parts of one thing the same `group` ("vase", "table"). They blend among themselves; different objects
  only touch, with a clean edge, so a vase sits on a table instead of melting into it. Inside an object, a part blends
  with, cuts or paints what comes **before** it, so put holes after the solid they cut.
- Sizes are half-sizes or radii. A part rests on the floor when `pos.y` equals its "resting" height (SCENE-FORMAT.md).
- `render` with 32 to 64 samples is a quick look; 256 to 1024 is a finished picture. The page renders in small GPU
  pieces so the browser's GPU watchdog is never tripped.
