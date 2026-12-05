// Chimera modeler: the app. State, panels, mouse and keys, undo, save/load. The drawing is in renderer.js/shader.js.
import * as THREE from '../vendor/three/three.module.js';
import { OrbitControls } from 'three/addons/controls/OrbitControls.js';
import { TransformControls } from 'three/addons/controls/TransformControls.js';
import { SDFView } from './renderer.js';
import {
  TYPES, OPS, STYLES, TYPE_INFO, OP_INFO, STYLE_INFO, makePart, sanitizeScene, demoScene, emptyScene, uid,
  restHeight, sceneBound, MAT_PRESETS, presetMat, poolScene,
} from './scene.js';
import { ghostGeometry, ghostMaterial } from './ghosts.js';
import { runSelfTest, runBench } from './selftest.js';

const $ = (id) => document.getElementById(id);
const R2D = 180 / Math.PI, D2R = Math.PI / 180;
const r4 = (v) => Math.round(v * 10000) / 10000;
const NAME_RE = /^[A-Za-z0-9][A-Za-z0-9 _.-]{0,63}$/;
const SNAP_MOVE = 0.05, SNAP_TURN = 15, SNAP_SIZE = 0.05;

// ---------------------------------------------------------------- state
const state = {
  doc: emptyScene(),
  selId: null,
  name: '',             // the saved name ('' = never saved)
  dirty: false,
  newOp: 'add',
  undo: [], redo: [], committed: null,
  snap: false,
  showCutters: true,
  renderMode: 'studio',  // 'studio' = the fast view; 'path' = path-traced, refining while nothing moves
};

// ---------------------------------------------------------------- view
const canvas = $('view');
const view = new SDFView(canvas);
const camera = view.camera;
camera.position.set(2.2, 1.7, 2.9);

const tc = new TransformControls(camera, canvas);
tc.setColors(0xff8c1a, 0xeeeeee, 0x3d8bff, 0xffe14d);   // X orange, Y white, Z blue: colour-blind safe, never a red/green pair
tc.setSize(0.85);
view.scene.add(tc.getHelper());
const proxy = new THREE.Object3D();
view.scene.add(proxy);
const ghostRoot = new THREE.Group();
view.scene.add(ghostRoot);
const mirrorGroup = new THREE.Group();
const cutGroup = new THREE.Group();
ghostRoot.add(mirrorGroup, cutGroup);

canvas.addEventListener('pointerdown', onPointerDown);   // registered after the handles, before the orbit: order matters
const orbit = new OrbitControls(camera, canvas);
orbit.zoomToCursor = true;
orbit.target.set(0, 0.45, 0);
orbit.update();
orbit.addEventListener('change', () => { touch(); scheduleAutosave(); });

// ---------------------------------------------------------------- drawing loop (only draws when something changed)
let needDraw = true, lastTouch = 0, lastQ = 'final', dragging = false;
let draftTimes = [], finalMs = null;
function requestDraw() { needDraw = true; }
function touch() { lastTouch = performance.now(); needDraw = true; }

function resolutionFor(q) {
  const base = state.doc.settings.res;
  return q === 'draft' ? Math.max(0.35, base * 0.5) : base;
}
let sizeOverride = null;   // a remote render at an exact size (the canvas is stretched on screen while it runs)
function sizeCanvas(q) {
  if (sizeOverride) { view.setSize(sizeOverride[0], sizeOverride[1], 1); return; }
  const r = $('viewport').getBoundingClientRect();
  view.setSize(r.width, r.height, resolutionFor(q));
}
function syncMirrorGhosts() {
  proxy.updateMatrix();
  for (const w of mirrorGroup.children) w.children[0].matrix.copy(proxy.matrix);
}
function draw(q) {
  sizeCanvas(q);
  syncMirrorGhosts();
  if (view.causticOn && view.causticPasses === 0) view.causticStep(q === 'draft' ? 8 : 4);   // live caustics, coarse while moving
  view.render(q);
  lastQ = q;
  const now = performance.now();
  if (q === 'draft') {
    draftTimes.push(now);
    if (draftTimes.length > 20) draftTimes.shift();
  } else {
    const t0 = performance.now();
    view.sync();
    finalMs = performance.now() - t0;
    draftTimes = [];
  }
  renderStatus();
}
let needOverlay = false, ptSpp = 1, ptTimes = [];
function requestOverlay() { needOverlay = true; }   // handles/outlines changed, the picture didn't
function focusDistance() {
  const fwd = new THREE.Vector3();
  camera.getWorldDirection(fwd);
  return Math.max(0.05, orbit.target.clone().sub(camera.position).dot(fwd));
}
function drawPath(now) {
  sizeCanvas('final');
  syncMirrorGhosts();
  view.ptUniforms.uFocus.value = focusDistance();
  const n = Math.min(ptSpp, state.doc.settings.maxSamples - view.ptFrame);
  for (let i = 0; i < n; i++) {
    if (view.causticOn && view.causticPasses < 600) view.causticStep(3);   // the caustic map sharpens alongside the render
    view.ptStep();
  }
  view.ptDisplay();
  lastQ = 'path';
  // keep the page responsive: more samples per frame while frames are quick, fewer when slow
  ptTimes.push(now);
  if (ptTimes.length === 8) {
    const dt = (ptTimes[7] - ptTimes[0]) / 7;
    if (dt < 24 && ptSpp < 8) ptSpp++;
    else if (dt > 45 && ptSpp > 1) ptSpp--;
    ptTimes = [];
  }
  renderStatus();
}
function frame(now) {
  requestAnimationFrame(frame);
  if (remoteRendering || view.lost) return;          // a remote render drives the frames itself; a lost context draws nothing
  const moving = dragging || tc.dragging || now - lastTouch < 160;
  if (state.renderMode === 'path') {
    if (needDraw) view.ptReset();
    if (moving) {
      if (needDraw || needOverlay) { needDraw = needOverlay = false; draw('draft'); }
      return;
    }
    needDraw = false;
    if (view.ptFrame < state.doc.settings.maxSamples) drawPath(now);
    else if (needOverlay || lastQ !== 'path') { needOverlay = false; sizeCanvas('final'); view.ptDisplay(); lastQ = 'path'; renderStatus(); }
    return;
  }
  if (needDraw || needOverlay) { needDraw = needOverlay = false; draw(moving ? 'draft' : 'final'); }
  else if (!moving && lastQ === 'draft') draw('final');
  else if (!moving && view.causticOn && view.causticPasses < 48) {   // still: let the caustics fill in
    view.causticStep(3); view.causticStep(3);
    draw('final');
  }
}
function setRenderMode(mode) {
  state.renderMode = mode;
  const b = $('btn-render');
  b.classList.toggle('on', mode === 'path');
  b.textContent = mode === 'path' ? 'Rendering' : 'Render';
  view.ptReset();
  ptSpp = 1;
  rebuildGhosts(true);
  if (!selected()) renderPanel();
  requestDraw();
}
// pixels (bottom row first, as WebGL reads them) -> a PNG
async function pngFromPixels({ w, h, px }) {
  const rows = new Uint8ClampedArray(w * h * 4);
  for (let y = 0; y < h; y++) rows.set(px.subarray((h - 1 - y) * w * 4, (h - y) * w * 4), y * w * 4);
  const oc = new OffscreenCanvas(w, h);
  oc.getContext('2d').putImageData(new ImageData(rows, w, h), 0, 0);
  return oc.convertToBlob({ type: 'image/png' });
}
async function saveImage() {
  // the picture as it is now, without handles or outlines, at the canvas's resolution
  const path = state.renderMode === 'path' && view.ptFrame > 0;
  if (!path) sizeCanvas('final');
  const blob = await pngFromPixels(view.capture(path));
  const name = (state.name || state.doc.name || 'chimera') + (path ? `-${view.ptFrame}spp` : '') + '.png';
  const a = h('a', { href: URL.createObjectURL(blob), download: name });
  document.body.append(a);
  a.click();
  setTimeout(() => { URL.revokeObjectURL(a.href); a.remove(); }, 1000);
  toast('Saved ' + name);
}

// ---------------------------------------------------------------- document helpers
const partById = (id) => state.doc.parts.find((p) => p.id === id) || null;
const selected = () => (state.selId ? partById(state.selId) : null);

function applyDoc() {
  view.setParts(state.doc.parts);
  view.setSettings(state.doc.settings);
  requestDraw();
}

function liveEdit(opts = {}) {
  applyDoc();
  if (!opts.fromGizmo) syncProxy();
  if (!(tc.dragging && tc.mode === 'scale')) rebuildGhosts();
  refreshPanelValues();
  state.dirty = true;
  touch();
}

function snapshot() { return JSON.stringify({ parts: state.doc.parts, settings: state.doc.settings }); }

function commit() {
  if (batching > 0) { batchDirty = true; return; }   // a remote batch commits once, at its end (one undo step)
  const s = snapshot();
  if (s === state.committed) return;
  if (state.committed !== null) {
    state.undo.push(state.committed);
    if (state.undo.length > 300) state.undo.shift();
  }
  state.committed = s;
  state.redo = [];
  state.dirty = true;
  renderTitle();
  renderOutliner();
  updateUndoButtons();
  scheduleAutosave();
}

function restore(s) {
  const d = JSON.parse(s);
  state.doc.parts = d.parts;
  state.doc.settings = d.settings;
  if (!partById(state.selId)) state.selId = null;
  applyDoc();
  syncProxy();
  rebuildGhosts(true);
  renderPanel();
  renderOutliner();
  state.dirty = true;
  renderTitle();
  updateUndoButtons();
  scheduleAutosave();
}
function undo() {
  if (dragging || tc.dragging || !state.undo.length) return;
  state.redo.push(state.committed);
  state.committed = state.undo.pop();
  restore(state.committed);
}
function redo() {
  if (dragging || tc.dragging || !state.redo.length) return;
  state.undo.push(state.committed);
  state.committed = state.redo.pop();
  restore(state.committed);
}
function updateUndoButtons() {
  $('btn-undo').disabled = !state.undo.length;
  $('btn-redo').disabled = !state.redo.length;
}

function loadDoc(raw, name) {
  const { scene, warnings } = sanitizeScene(raw);
  state.doc = scene;
  state.name = name || '';
  state.selId = null;
  state.undo = []; state.redo = [];
  state.committed = snapshot();
  state.dirty = false;
  if (scene.camera) {
    camera.position.fromArray(scene.camera.pos);
    orbit.target.fromArray(scene.camera.target);
    orbit.update();
  }
  applyDoc();
  syncProxy();
  rebuildGhosts(true);
  renderPanel();
  renderOutliner();
  renderTitle();
  updateUndoButtons();
  if (warnings.length) toast(`Loaded, with ${warnings.length} fix${warnings.length > 1 ? 'es' : ''}: ${warnings.slice(0, 3).join('; ')}`);
}

function uniqueName(base) {
  const names = new Set(state.doc.parts.map((p) => p.name));
  if (!names.has(base)) return base;
  for (let i = 2; ; i++) if (!names.has(`${base} ${i}`)) return `${base} ${i}`;
}

// ---------------------------------------------------------------- part actions
function select(id) {
  state.selId = id && partById(id) ? id : null;
  syncProxy();
  rebuildGhosts(true);
  renderPanel();
  renderOutliner();
  const li = document.querySelector('#parts li.sel');
  if (li) li.scrollIntoView({ block: 'nearest' });
  requestDraw();
}

// Objects: parts blend only with parts of the same object; different objects touch with a clean edge.
function newObjectName() {
  const names = new Set(state.doc.parts.map((q) => q.group || ''));
  let i = 1;
  while (names.has(`Object ${i}`)) i++;
  return `Object ${i}`;
}
function addPart(type) {
  const p = makePart(type, { op: state.newOp });
  p.group = selected() ? (selected().group || '') : newObjectName();   // build onto the selected part's object, or start a new one
  const t = orbit.target;
  const y = Math.max(t.y, restHeight(type, p.size) + state.doc.settings.floorY);
  p.pos = [r4(t.x), r4(y), r4(t.z)];
  p.name = uniqueName(TYPE_INFO[type].label);
  const i = state.doc.parts.findIndex((q) => q.id === state.selId);
  if (i >= 0) state.doc.parts.splice(i + 1, 0, p); else state.doc.parts.push(p);
  applyDoc();
  select(p.id);
  commit();
}

function duplicate() {
  const p = selected();
  if (!p) return;
  const q = JSON.parse(JSON.stringify(p));
  q.id = uid();
  q.name = uniqueName(p.name.replace(/ \d+$/, ''));
  q.pos = [r4(p.pos[0] + 0.15), p.pos[1], p.pos[2]];
  state.doc.parts.splice(state.doc.parts.indexOf(p) + 1, 0, q);
  applyDoc();
  select(q.id);
  commit();
}

function deleteSelected() {
  const p = selected();
  if (!p) return;
  const i = state.doc.parts.indexOf(p);
  state.doc.parts.splice(i, 1);
  const next = state.doc.parts[Math.min(i, state.doc.parts.length - 1)];
  applyDoc();
  select(next ? next.id : null);
  commit();
}

function moveSelected(dir) {
  const p = selected();
  if (!p) return;
  const a = state.doc.parts, i = a.indexOf(p), j = i + dir;
  if (j < 0 || j >= a.length) return;
  [a[i], a[j]] = [a[j], a[i]];
  applyDoc();
  commit();
  renderPanel();
}

function toggleHidden(p = selected()) {
  if (!p) return;
  p.hidden = !p.hidden;
  liveEdit();
  commit();
  renderPanel();
}

function setOp(p, op) {
  p.op = op;
  liveEdit();
  commit();
  renderPanel();
}

function setType(p, type) {
  if (p.type === type) return;
  const info = TYPE_INFO[type];
  const oldLabel = TYPE_INFO[p.type].label;
  const keptName = !new RegExp(`^${oldLabel}( \\d+)?$`).test(p.name);   // renamed by hand: keep the name
  p.type = type;
  p.size = info.size.slice();
  p.round = info.round ? (p.round || 0.04) : 0;
  if (!keptName) p.name = uniqueName(info.label);
  liveEdit();
  commit();
  renderPanel();
}

function focusSelected() {
  const p = selected();
  if (!p) return;
  orbit.target.fromArray(p.pos);
  orbit.update();
}

function frameAll() {
  const b = sceneBound(state.doc.parts);
  if (b[3] <= 0) return;
  const target = new THREE.Vector3(b[0], b[1], b[2]);
  const dir = camera.position.clone().sub(orbit.target).normalize();
  const dist = (b[3] / Math.sin((camera.fov * D2R) / 2)) * 1.05;
  orbit.target.copy(target);
  camera.position.copy(target).addScaledVector(dir, dist);
  orbit.update();
}

// ---------------------------------------------------------------- handles (move / rotate / size)
function syncProxy() {
  const p = selected();
  if (!p) { tc.detach(); return; }
  if (tc.dragging) return;
  proxy.position.fromArray(p.pos);
  proxy.rotation.set(p.rot[0] * D2R, p.rot[1] * D2R, p.rot[2] * D2R, 'XYZ');
  proxy.scale.set(1, 1, 1);
  proxy.updateMatrixWorld();
  if (tc.object !== proxy) tc.attach(proxy);
}

function setMode(mode) {
  tc.setMode(mode);
  document.querySelectorAll('[data-mode]').forEach((b) => b.classList.toggle('on', b.dataset.mode === mode));
  requestDraw();
}
function toggleSpace() {
  tc.setSpace(tc.space === 'local' ? 'world' : 'local');
  $('btn-space').textContent = tc.space === 'local' ? 'Local' : 'World';
  requestDraw();
}
function setSnap(on) {
  state.snap = on;
  tc.setTranslationSnap(on ? SNAP_MOVE : null);
  tc.setRotationSnap(on ? SNAP_TURN * D2R : null);
  tc.setScaleSnap(on ? SNAP_SIZE : null);
  $('btn-snap').classList.toggle('on', on);
}

// the size handle stretches the part's own dimensions, not a scale on top of them
function scaledSize(type, s0, sc) {
  const f = (v) => Math.max(0.005, r4(v));
  const far = (arr) => arr.reduce((a, b) => (Math.abs(Math.log(b)) > Math.abs(Math.log(a)) ? b : a));
  switch (type) {
    case 'sphere': { const k = far([sc.x, sc.y, sc.z]); return [f(s0[0] * k), f(s0[0] * k), f(s0[0] * k)]; }
    case 'box': case 'ellipsoid': return [f(s0[0] * sc.x), f(s0[1] * sc.y), f(s0[2] * sc.z)];
    case 'cylinder': case 'capsule': { const k = far([sc.x, sc.z]); return [f(s0[0] * k), f(s0[1] * sc.y), s0[2]]; }
    case 'cone': { const k = far([sc.x, sc.z]); return [f(s0[0] * k), f(s0[1] * sc.y), Math.max(0, r4(s0[2] * k))]; }
    case 'torus': { const k = far([sc.x, sc.z]); return [f(s0[0] * k), f(s0[1] * sc.y), 0]; }
  }
  return s0.slice();
}

let sizeAtStart = null;
tc.addEventListener('dragging-changed', (e) => {
  orbit.enabled = !e.value;
  const p = selected();
  if (e.value) {
    sizeAtStart = p ? p.size.slice() : null;
  } else {
    proxy.scale.set(1, 1, 1);
    if (p) commit();
    syncProxy();
    rebuildGhosts(true);
    refreshPanelValues();
    touch();
  }
});
tc.addEventListener('objectChange', () => {
  const p = selected();
  if (!p) return;
  if (tc.mode === 'translate') p.pos = proxy.position.toArray().map(r4);
  else if (tc.mode === 'rotate') p.rot = [proxy.rotation.x, proxy.rotation.y, proxy.rotation.z].map((v) => Math.round(v * R2D * 100) / 100);
  else if (tc.mode === 'scale' && sizeAtStart) p.size = scaledSize(p.type, sizeAtStart, proxy.scale);
  liveEdit({ fromGizmo: true });
});
tc.addEventListener('change', requestOverlay);

// ---------------------------------------------------------------- ghosts (wire outline of the selected part, and the cutters)
const SEL_COLOR = 0x8fc4ff, CUT_COLOR = 0xffb04a;
let selGhost = null, selKey = '', mirKey = '', cutKey = '';
function disposeTree(o, keepGeometry = false) {
  o.traverse((c) => { if (c.geometry && !keepGeometry) c.geometry.dispose(); if (c.material) c.material.dispose(); });
}
function rebuildGhosts(force = false) {
  const p = selected();
  const k = p ? JSON.stringify([p.id, p.type, p.size]) : '';
  if (force || k !== selKey) {
    selKey = k;
    if (selGhost) { proxy.remove(selGhost); disposeTree(selGhost); selGhost = null; }
    if (p) {
      selGhost = new THREE.LineSegments(ghostGeometry(p), ghostMaterial(SEL_COLOR, 0.9));
      selGhost.renderOrder = 10;
      proxy.add(selGhost);
    }
    mirKey = null;
  }
  const mk = p && selGhost ? JSON.stringify([selKey, p.mirror]) : '';
  if (mk !== mirKey) {
    mirKey = mk;
    for (const w of mirrorGroup.children.slice()) { mirrorGroup.remove(w); disposeTree(w, true); }
    if (p && selGhost) {
      let flips = [[1, 1, 1]];
      for (let a = 0; a < 3; a++) if (p.mirror[a]) flips = flips.concat(flips.map((f) => { const g = f.slice(); g[a] = -1; return g; }));
      for (const f of flips.slice(1)) {
        const wrap = new THREE.Group();
        wrap.scale.set(f[0], f[1], f[2]);
        const ls = new THREE.LineSegments(selGhost.geometry, ghostMaterial(SEL_COLOR, 0.35));
        ls.matrixAutoUpdate = false;
        ls.renderOrder = 9;
        wrap.add(ls);
        mirrorGroup.add(wrap);
      }
    }
  }
  cutGroup.visible = state.renderMode !== 'path';                // a render shows the model, not its construction lines
  const cutters = state.showCutters ? state.doc.parts.filter((q) => (q.op === 'subtract' || q.op === 'intersect') && q.id !== state.selId && !q.hidden) : [];
  const ck = JSON.stringify(cutters.map((q) => [q.id, q.type, q.size, q.pos, q.rot]));
  if (force || ck !== cutKey) {
    cutKey = ck;
    for (const c of cutGroup.children.slice()) { cutGroup.remove(c); disposeTree(c); }
    for (const q of cutters) {
      const ls = new THREE.LineSegments(ghostGeometry(q), ghostMaterial(CUT_COLOR, 0.28));
      ls.position.fromArray(q.pos);
      ls.rotation.set(q.rot[0] * D2R, q.rot[1] * D2R, q.rot[2] * D2R, 'XYZ');
      ls.renderOrder = 8;
      cutGroup.add(ls);
    }
  }
  requestDraw();
}

// ---------------------------------------------------------------- mouse
const raycaster = new THREE.Raycaster();
let drag = null, down = null;
function ndcOf(e) {
  const r = canvas.getBoundingClientRect();
  return [((e.clientX - r.left) / r.width) * 2 - 1, -((e.clientY - r.top) / r.height) * 2 + 1];
}
function onPointerDown(e) {
  if (e.button !== 0) return;
  down = { x: e.clientX, y: e.clientY, gizmo: tc.dragging };
  if (tc.dragging) return;                       // the handles took this one
  const [x, y] = ndcOf(e);
  const hit = view.pickNdc(x, y);
  if (hit.kind !== 'part') { drag = null; return; }
  const p = state.doc.parts[hit.index];
  if (p.id !== state.selId) select(p.id);
  orbit.enabled = false;
  const n = new THREE.Vector3();
  if (e.shiftKey) n.set(0, 1, 0); else camera.getWorldDirection(n);
  drag = {
    id: p.id, pointerId: e.pointerId, started: false,
    plane: new THREE.Plane().setFromNormalAndCoplanarPoint(n, hit.point),
    offset: new THREE.Vector3().fromArray(p.pos).sub(hit.point),
  };
  canvas.setPointerCapture(e.pointerId);
}
canvas.addEventListener('pointermove', (e) => {
  if (!drag) return;
  if (!drag.started) {
    if (Math.hypot(e.clientX - down.x, e.clientY - down.y) < 4) return;
    drag.started = true;
    dragging = true;
  }
  const [x, y] = ndcOf(e);
  raycaster.setFromCamera(new THREE.Vector2(x, y), camera);
  const pt = new THREE.Vector3();
  if (!raycaster.ray.intersectPlane(drag.plane, pt)) return;
  pt.add(drag.offset);
  if (state.snap) pt.set(...pt.toArray().map((v) => Math.round(v / SNAP_MOVE) * SNAP_MOVE));
  const p = partById(drag.id);
  if (!p) return;
  p.pos = pt.toArray().map(r4);
  liveEdit();
});
function endPointer(e) {
  if (drag) {
    if (drag.started) commit();
    try { canvas.releasePointerCapture(drag.pointerId); } catch { /* already released */ }
    drag = null;
    dragging = false;
    orbit.enabled = true;
    touch();
  } else if (down && e.button === 0 && !down.gizmo && Math.hypot(e.clientX - down.x, e.clientY - down.y) < 4) {
    const [x, y] = ndcOf(e);
    if (view.pickNdc(x, y).kind !== 'part') select(null);   // a click on empty space or the floor
  }
  down = null;
}
canvas.addEventListener('pointerup', endPointer);
canvas.addEventListener('pointercancel', endPointer);
canvas.addEventListener('dblclick', (e) => {
  const [x, y] = ndcOf(e);
  const hit = view.pickNdc(x, y);
  if (hit.point) { orbit.target.copy(hit.point); orbit.update(); }
});

// ---------------------------------------------------------------- keys
document.addEventListener('keydown', (e) => {
  if (!$('modal').hidden) return;
  const tag = (e.target.tagName || '').toLowerCase();
  if (tag === 'input' || tag === 'select' || tag === 'textarea') {
    if (e.key === 'Escape') e.target.blur();
    return;
  }
  const mod = e.metaKey || e.ctrlKey;
  const k = e.key.toLowerCase();
  if (mod && k === 'z') { e.preventDefault(); if (e.shiftKey) redo(); else undo(); return; }
  if (mod && k === 'y') { e.preventDefault(); redo(); return; }
  if (mod && k === 's') { e.preventDefault(); save(e.shiftKey); return; }
  if (mod && k === 'd') { e.preventDefault(); duplicate(); return; }
  if (mod) return;
  if (k >= '1' && k <= '7') { addPart(TYPES[+k - 1]); return; }
  switch (k) {
    case 'w': setMode('translate'); break;
    case 'e': setMode('rotate'); break;
    case 'r': setMode('scale'); break;
    case 'q': toggleSpace(); break;
    case 's': setSnap(!state.snap); break;
    case 'f': focusSelected(); break;
    case 'a': case 'home': frameAll(); break;
    case 'h': toggleHidden(); break;
    case 'escape': select(null); break;
    case 'delete': case 'backspace': e.preventDefault(); deleteSelected(); break;
    case '[': moveSelected(-1); break;
    case ']': moveSelected(1); break;
    case '?': case '/': toggleHelp(); break;
    case 'p': setRenderMode(state.renderMode === 'path' ? 'studio' : 'path'); break;
    default: return;
  }
});

// ---------------------------------------------------------------- panel (selected part, or the scene)
let panelUpdaters = [];
function h(tag, attrs = {}, ...kids) {
  const el = document.createElement(tag);
  for (const [k, v] of Object.entries(attrs)) {
    if (k === 'class') el.className = v;
    else if (k === 'text') el.textContent = v;
    else if (k.startsWith('on') && typeof v === 'function') el.addEventListener(k.slice(2), v);
    else if (v === true) el.setAttribute(k, '');
    else if (v !== false && v != null) el.setAttribute(k, v);
  }
  for (const c of kids.flat()) if (c != null && c !== false) el.append(c);
  return el;
}
const fmt = (v, d = 3) => String(Math.round(v * 10 ** d) / 10 ** d);

function numRow(label, get, set, o) {
  const num = h('input', { type: 'number', step: o.step, class: 'num' });
  const rng = o.slider === false ? null : h('input', { type: 'range', min: o.min, max: o.max, step: o.step });
  const lo = o.hardMin ?? -1e6, hi = o.hardMax ?? 1e6;
  const upd = () => {
    const v = get();
    if (document.activeElement !== num) num.value = fmt(v, o.digits);
    if (rng && document.activeElement !== rng) rng.value = v;
  };
  const live = (v) => { if (!Number.isFinite(v)) return; set(Math.min(hi, Math.max(lo, v))); liveEdit(); };
  num.addEventListener('input', () => live(parseFloat(num.value)));
  num.addEventListener('change', () => { live(parseFloat(num.value)); commit(); upd(); });
  if (rng) {
    rng.addEventListener('input', () => { live(parseFloat(rng.value)); num.value = fmt(get(), o.digits); });
    rng.addEventListener('change', () => commit());
  }
  panelUpdaters.push(upd);
  upd();
  return h('div', { class: 'row' + (rng ? '' : ' norange') }, h('label', { text: label, title: o.tip || '' }), rng, num);
}

function vecRow(label, get, set, step, digits) {
  const axes = ['x', 'y', 'z'];
  const inputs = axes.map((a, i) => {
    const el = h('input', { type: 'number', step, class: 'num axis-' + a, title: a.toUpperCase() });
    el.addEventListener('input', () => { const v = parseFloat(el.value); if (Number.isFinite(v)) { set(i, v); liveEdit(); } });
    el.addEventListener('change', () => { commit(); upd(); });
    return el;
  });
  const upd = () => inputs.forEach((el, i) => { if (document.activeElement !== el) el.value = fmt(get(i), digits); });
  panelUpdaters.push(upd);
  upd();
  return h('div', { class: 'row vec' }, h('label', { text: label }), h('div', { class: 'xyz' }, inputs));
}

function toggleRow(label, get, set, tip) {
  const cb = h('input', { type: 'checkbox' });
  cb.checked = !!get();
  cb.addEventListener('change', () => { set(cb.checked); liveEdit(); commit(); });
  panelUpdaters.push(() => { cb.checked = !!get(); });
  return h('label', { class: 'row toggle', title: tip || '' }, cb, h('span', { text: label }));
}

function selectRow(label, options, get, set) {
  const sel = h('select', {}, options.map(([v, t]) => h('option', { value: v, text: t })));
  sel.value = String(get());
  sel.addEventListener('change', () => set(sel.value));
  panelUpdaters.push(() => { if (document.activeElement !== sel) sel.value = String(get()); });
  return h('div', { class: 'row' }, h('label', { text: label }), sel);
}

function renderPanel() {
  const panel = $('props');
  panel.replaceChildren();
  panelUpdaters = [];
  const p = selected();
  if (p) partPanel(panel, p); else scenePanel(panel);
}
function refreshPanelValues() { for (const u of panelUpdaters) u(); }

function partPanel(panel, p) {
  const info = TYPE_INFO[p.type];
  const name = h('input', { type: 'text', class: 'pname', value: p.name, maxlength: 48 });
  name.addEventListener('input', () => { p.name = name.value; renderOutliner(); });
  name.addEventListener('change', () => commit());
  panel.append(h('div', { class: 'ptitle' }, h('span', { class: 'opsym op-' + p.op, text: OP_INFO[p.op].sym }), name));

  panel.append(h('div', { class: 'seg ops' }, OPS.map((op) => h('button', {
    class: p.op === op ? 'on' : '', title: OP_INFO[op].tip, text: OP_INFO[op].label, onclick: () => setOp(p, op),
  }))));
  panel.append(selectRow('Shape', TYPES.map((t) => [t, TYPE_INFO[t].label]), () => p.type, (v) => setType(p, v)));
  const groups = [...new Set(state.doc.parts.map((q) => q.group || ''))];
  const gsel = h('select', {}, groups.map((g) => h('option', { value: g, text: g || '(shared)' })));
  gsel.value = p.group || '';
  gsel.addEventListener('change', () => { p.group = gsel.value; liveEdit(); commit(); renderOutliner(); });
  panel.append(h('div', { class: 'row norange', title: 'parts blend only with parts of the same object; different objects meet with a clean edge' },
    h('label', { text: 'Object' }), h('div', { class: 'objrow' }, gsel, h('button', {
      text: 'Separate', title: 'make this its own object: it can touch others but never blends or melts into them',
      onclick: () => { p.group = newObjectName(); liveEdit(); commit(); renderPanel(); },
    }))));

  const blendLabel = p.op === 'paint' ? 'Softness' : 'Blend';
  panel.append(numRow(blendLabel, () => p.blend, (v) => { p.blend = v; }, { min: 0, max: 0.5, step: 0.005, hardMin: 0, hardMax: 100, tip: p.op === 'paint' ? 'how soft the paint edge is' : 'how far the surface flows into what is above it' }));
  if (p.op !== 'paint') {
    panel.append(selectRow('Blend style', STYLES.map((s) => [s, STYLE_INFO[s].label]), () => p.style, (v) => { p.style = v; liveEdit(); commit(); }));
  }
  const color = h('input', { type: 'color', value: p.color });
  color.addEventListener('input', () => { p.color = color.value; liveEdit(); renderOutliner(); });
  color.addEventListener('change', () => commit());
  panelUpdaters.push(() => { if (document.activeElement !== color) color.value = p.color; });
  panel.append(h('div', { class: 'row' }, h('label', { text: 'Colour' }), color));

  panel.append(h('div', { class: 'sub', text: 'Material' }));
  const presetOf = () => Object.keys(MAT_PRESETS).find((k) => {
    const pm = presetMat(k), c = MAT_PRESETS[k].color;
    return Object.keys(pm).every((f) => Math.abs(pm[f] - p.mat[f]) < 1e-6) && (!c || c === p.color);
  }) || '';
  panel.append(selectRow('Preset', [['', 'Custom'], ...Object.entries(MAT_PRESETS).map(([k, v]) => [k, v.label])], presetOf, (v) => {
    if (!v) return;
    p.mat = presetMat(v);
    if (MAT_PRESETS[v].color) p.color = MAT_PRESETS[v].color;
    liveEdit(); commit(); renderPanel();
  }));
  const mrow = (label, key, o) => numRow(label, () => p.mat[key], (v) => { p.mat[key] = v; }, Object.assign({ step: 0.01, digits: 2 }, o));
  panel.append(mrow('Roughness', 'rough', { min: 0, max: 1, hardMin: 0, hardMax: 1, tip: '0 = mirror-smooth, 1 = chalky' }));
  panel.append(mrow('Metal', 'metal', { min: 0, max: 1, hardMin: 0, hardMax: 1 }));
  panel.append(mrow('Glass', 'glass', { min: 0, max: 1, hardMin: 0, hardMax: 1, tip: 'how much light goes through it; its colour tints the light' }));
  panel.append(mrow('Bend (IOR)', 'ior', { min: 1, max: 2.5, hardMin: 1, hardMax: 3, tip: 'how strongly glass bends light: water 1.33, glass 1.5, diamond 2.42' }));
  panel.append(mrow('Clear coat', 'coat', { min: 0, max: 1, hardMin: 0, hardMax: 1, tip: 'a glossy lacquer on top, like car paint' }));
  panel.append(mrow('Glow', 'glow', { min: 0, max: 10, step: 0.05, hardMin: 0, hardMax: 100, tip: 'light it gives off, in its own colour' }));
  panel.append(mrow('Ripples', 'waves', { min: 0, max: 2, hardMin: 0, hardMax: 3, tip: 'ripples on its upper faces, like water; with glass they throw caustics on the floor' }));
  panel.append(mrow('Ripple size', 'waveSize', { min: 0.1, max: 4, hardMin: 0.05, hardMax: 20 }));

  panel.append(h('div', { class: 'sub', text: 'Size' }));
  for (const [label, idx, factor] of info.fields) {
    panel.append(numRow(label, () => p.size[idx] * factor, (v) => { p.size[idx] = Math.max(0, v / factor); if (p.type === 'sphere') p.size = [p.size[0], p.size[0], p.size[0]]; },
      { min: 0.01, max: 2 * factor, step: 0.005, hardMin: 0, hardMax: 1000 }));
  }
  if (info.round) panel.append(numRow('Rounding', () => p.round, (v) => { p.round = v; }, { min: 0, max: 0.4, step: 0.005, hardMin: 0, hardMax: 100 }));

  panel.append(h('div', { class: 'sub', text: 'Place' }));
  panel.append(vecRow('Position', (i) => p.pos[i], (i, v) => { p.pos[i] = v; }, 0.01, 3));
  panel.append(vecRow('Rotation°', (i) => p.rot[i], (i, v) => { p.rot[i] = v; }, 1, 2));
  panel.append(h('div', { class: 'row' }, h('label', { text: 'Mirror' }), h('div', { class: 'seg mirror' }, ['X', 'Y', 'Z'].map((a, i) => h('button', {
    class: (p.mirror[i] ? 'on ' : '') + 'axis-' + a.toLowerCase(), title: `mirror across the ${a} = 0 plane`, text: a,
    onclick: (ev) => { p.mirror[i] = !p.mirror[i]; ev.currentTarget.classList.toggle('on', p.mirror[i]); liveEdit(); commit(); },
  })))));

  panel.append(h('div', { class: 'actions' },
    h('button', { text: 'Duplicate', title: '⌘D', onclick: duplicate }),
    h('button', { text: p.hidden ? 'Show' : 'Hide', title: 'H', onclick: () => toggleHidden(p) }),
    h('button', { text: '↑ Up', title: 'earlier in the list  ([)', onclick: () => moveSelected(-1) }),
    h('button', { text: '↓ Down', title: 'later in the list  (])', onclick: () => moveSelected(1) }),
    h('button', { class: 'danger', text: 'Delete', title: 'Delete key', onclick: deleteSelected }),
  ));
  const i = state.doc.parts.indexOf(p);
  panel.append(h('p', { class: 'note', text: `Part ${i + 1} of ${state.doc.parts.length}. ${OP_INFO[p.op].label} ${OP_INFO[p.op].tip}.` }));
}

function scenePanel(panel) {
  const s = state.doc.settings;
  panel.append(h('div', { class: 'ptitle' }, h('span', { class: 'scene-ttl', text: 'Scene' })));
  panel.append(h('p', { class: 'note', text: 'Click a shape to select it, then drag it. Add shapes from the left (or keys 1-7).' }));
  panel.append(toggleRow('Floor', () => s.floor, (v) => { s.floor = v; }));
  const fc = h('input', { type: 'color', value: s.floorColor });
  fc.addEventListener('input', () => { s.floorColor = fc.value; liveEdit(); });
  fc.addEventListener('change', () => commit());
  panel.append(h('div', { class: 'row' }, h('label', { text: 'Floor colour' }), fc));
  panel.append(toggleRow('Grid lines', () => s.grid !== false, (v) => { s.grid = v; }));
  panel.append(numRow('Floor height', () => s.floorY, (v) => { s.floorY = v; }, { min: -2, max: 2, step: 0.01, digits: 3 }));
  panel.append(toggleRow('Shadows (studio view)', () => s.shadows, (v) => { s.shadows = v; }));
  panel.append(toggleRow('Contact shading (studio view)', () => s.ao, (v) => { s.ao = v; }, 'ambient occlusion: darkens creases and where things meet'));
  panel.append(numRow('Light angle', () => s.lightAz, (v) => { s.lightAz = v; }, { min: 0, max: 360, step: 1, digits: 0 }));
  panel.append(numRow('Light height', () => s.lightEl, (v) => { s.lightEl = v; }, { min: 5, max: 89, step: 1, digits: 0, hardMin: 1, hardMax: 89 }));
  panel.append(numRow('Background', () => s.bg, (v) => { s.bg = v; }, { min: 0.2, max: 3, step: 0.05, digits: 2, hardMin: 0, hardMax: 10 }));
  panel.append(selectRow('Sharpness', [['0.75', 'Fast (0.75×)'], ['1', 'Normal (1×)'], ['1.5', 'Sharp (1.5×)'], ['2', 'Retina (2×)']],
    () => s.res, (v) => { s.res = parseFloat(v); liveEdit(); commit(); }));
  const rc = h('input', { type: 'checkbox' });
  rc.checked = remoteAllowed;
  rc.addEventListener('change', () => { remoteAllowed = rc.checked; });
  panel.append(h('label', { class: 'row toggle', title: 'scripts and AI agents can build and render here (API.md); their edits can be undone' }, rc, h('span', { text: 'Let agents drive this page' })));
  const cut = h('input', { type: 'checkbox' });
  cut.checked = state.showCutters;
  cut.addEventListener('change', () => { state.showCutters = cut.checked; rebuildGhosts(true); });
  panel.append(h('label', { class: 'row toggle', title: 'faint outlines of the subtract and intersect parts' }, cut, h('span', { text: 'Show cutter outlines' })));
  panel.append(h('div', { class: 'sub', text: 'Render' }));
  panel.append(h('div', { class: 'seg ops' }, [['studio', 'Studio view'], ['path', 'Path traced']].map(([m, t]) => h('button', {
    class: state.renderMode === m ? 'on' : '', text: t, title: m === 'path' ? 'light bounces, soft shadows, reflections, glass; refines while nothing moves (P)' : 'the fast view for modelling (P)',
    onclick: () => setRenderMode(m),
  }))));
  panel.append(selectRow('World', [['studio', 'Studio lights'], ['sky', 'Open sky'], ['dark', 'Dark']], () => s.env, (v) => { s.env = v; liveEdit(); commit(); }));
  panel.append(numRow('Exposure', () => s.exposure, (v) => { s.exposure = v; }, { min: 0.1, max: 4, step: 0.05, digits: 2, hardMin: 0.01, hardMax: 100 }));
  panel.append(numRow('Sun strength', () => s.sunPower, (v) => { s.sunPower = v; }, { min: 0, max: 5, step: 0.05, digits: 2, hardMin: 0, hardMax: 100 }));
  panel.append(numRow('Sun size°', () => s.sunSize, (v) => { s.sunSize = v; }, { min: 0.25, max: 15, step: 0.05, digits: 2, hardMin: 0.05, hardMax: 45, tip: 'a bigger sun gives softer shadows' }));
  panel.append(numRow('World light', () => s.skyPower, (v) => { s.skyPower = v; }, { min: 0, max: 4, step: 0.05, digits: 2, hardMin: 0, hardMax: 100 }));
  panel.append(numRow('Bounces', () => s.bounces, (v) => { s.bounces = Math.round(v); }, { min: 1, max: 16, step: 1, digits: 0, hardMin: 1, hardMax: 16, tip: 'glass needs 8 or more' }));
  panel.append(numRow('Samples', () => s.maxSamples, (v) => { s.maxSamples = Math.round(v); }, { min: 16, max: 4096, step: 16, digits: 0, hardMin: 1, hardMax: 100000, tip: 'the render stops refining here' }));
  panel.append(numRow('Lens blur', () => s.aperture, (v) => { s.aperture = v; }, { min: 0, max: 0.2, step: 0.002, digits: 3, hardMin: 0, hardMax: 10, tip: 'depth of field; sharp at the orbit pivot (double-click a spot to focus there)' }));
  panel.append(h('div', { class: 'actions' },
    h('button', { text: 'Save image', title: 'the picture as a PNG, without handles', onclick: saveImage }),
    h('button', { text: 'Frame all', title: 'A', onclick: frameAll }),
    h('button', { text: 'Self-test', title: 'fire test rays through the real shader', onclick: doSelfTest }),
    h('button', { text: 'Speed test', title: 'time 20, 100 and 300 parts', onclick: () => doBench() }),
  ));
  panel.append(h('div', { class: 'gpu', text: view.gpuName() }));
}

// ---------------------------------------------------------------- outliner
function renderOutliner() {
  const ol = $('parts');
  ol.replaceChildren(...state.doc.parts.map((p) => h('li', {
    class: (p.id === state.selId ? 'sel ' : '') + (p.hidden ? 'hidden' : ''), onclick: () => select(p.id),
  },
  h('span', { class: 'sw', style: `background:${p.color}` }),
  h('span', { class: 'opsym op-' + p.op, text: OP_INFO[p.op].sym, title: OP_INFO[p.op].label }),
  h('span', { class: 'nm', text: p.name || TYPE_INFO[p.type].label }),
  p.group ? h('span', { class: 'grp', text: p.group }) : null,
  h('span', { class: 'ty', text: TYPE_INFO[p.type].label.toLowerCase() }),
  h('button', {
    class: 'eye', title: p.hidden ? 'Show' : 'Hide', text: p.hidden ? '○' : '●',
    onclick: (e) => { e.stopPropagation(); toggleHidden(p); },
  }))));
  $('parts-count').textContent = String(state.doc.parts.length);
}

// ---------------------------------------------------------------- top bar, title, status
function renderTitle() {
  const n = state.name || state.doc.name || 'untitled';
  $('scene-name').textContent = n + (state.name ? (state.dirty ? ' •' : '') : ' (not saved)');
  document.title = `${n} · Chimera modeler`;
}
function renderStatus() {
  const parts = state.doc.parts.length;
  const shown = view.rows.length;
  let fps = '';
  if (draftTimes.length > 4) {
    const dt = (draftTimes[draftTimes.length - 1] - draftTimes[0]) / (draftTimes.length - 1);
    fps = ` · moving ${Math.round(1000 / dt)} fps`;
  }
  const fin = finalMs != null ? ` · still frame ${Math.round(finalMs)} ms` : '';
  const px = view.uniforms.uRes.value;
  const pt = state.renderMode === 'path' && lastQ === 'path'
    ? ` · path traced ${view.ptFrame} / ${state.doc.settings.maxSamples} samples${view.ptFrame >= state.doc.settings.maxSamples ? ' (done)' : ` (${ptSpp} per frame)`}`
    : (fps + fin);
  $('status').textContent = `${parts} part${parts === 1 ? '' : 's'}${shown !== parts ? ` (${parts - shown} hidden)` : ''} · ${px.x}×${px.y} px${pt}`;
}

let toastTimer = null;
function toast(msg) {
  const t = $('toast');
  t.textContent = msg;
  t.hidden = false;
  clearTimeout(toastTimer);
  toastTimer = setTimeout(() => { t.hidden = true; }, 3500);
}

function modal(title, body, buttons) {
  return new Promise((resolve) => {
    const m = $('modal');
    const close = (v) => { m.hidden = true; m.replaceChildren(); document.removeEventListener('keydown', key, true); resolve(v); };
    const primary = buttons.find((b) => b.primary);
    const key = (e) => {
      if (e.key === 'Escape') { e.preventDefault(); e.stopPropagation(); close(null); }
      else if (e.key === 'Enter' && primary && e.target.tagName !== 'BUTTON') { e.preventDefault(); e.stopPropagation(); close(typeof primary.value === 'function' ? primary.value() : primary.value); }
    };
    document.addEventListener('keydown', key, true);
    m.replaceChildren(h('div', { class: 'box' }, h('h3', { text: title }), body,
      h('div', { class: 'btns' }, buttons.map((b) => h('button', {
        class: b.primary ? 'primary' : '', text: b.label,
        onclick: () => close(typeof b.value === 'function' ? b.value() : b.value),
      })))));
    m.hidden = false;
    const inp = m.querySelector('input');
    if (inp) { inp.focus(); inp.select(); }
  });
}
const confirmBox = (title, text, yes) => modal(title, h('p', { text }), [{ label: 'Cancel', value: false }, { label: yes, value: true, primary: true }]);

async function askName(title, def) {
  const inp = h('input', { type: 'text', value: def, maxlength: 64, class: 'wide' });
  const note = h('p', { class: 'note', text: 'Letters, numbers, spaces, dots, dashes and underscores.' });
  for (;;) {
    const v = await modal(title, h('div', {}, inp, note), [{ label: 'Cancel', value: null }, { label: 'Save', value: () => inp.value.trim(), primary: true }]);
    if (v === null) return null;
    if (NAME_RE.test(v)) return v;
    note.textContent = `"${v}" won't work as a file name. Letters, numbers, spaces, dots, dashes and underscores, starting with a letter or number.`;
    note.classList.add('warn');
  }
}

// ---------------------------------------------------------------- files (kept by the server in scenes/)
function docForSave() {
  const d = JSON.parse(JSON.stringify(state.doc));
  d.camera = { pos: camera.position.toArray().map(r4), target: orbit.target.toArray().map(r4) };
  return d;
}
async function putScene(name, doc) {
  const r = await fetch('/api/scenes/' + encodeURIComponent(name), {
    method: 'PUT', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(doc, null, 1),
  });
  if (!r.ok) throw new Error(await r.text());
}
async function save(saveAs = false) {
  let name = saveAs ? '' : state.name;
  if (!name) {
    name = await askName('Save as', state.name || state.doc.name || 'my-model');
    if (!name) return;
  }
  const d = docForSave();
  d.name = name;
  try {
    await putScene(name, d);
  } catch (err) {
    toast('Save failed: ' + err.message);
    return;
  }
  state.name = name;
  state.doc.name = name;
  state.dirty = false;
  renderTitle();
  toast(`Saved "${name}"`);
  scheduleAutosave();
}
let autosaveTimer = null;
function scheduleAutosave() { clearTimeout(autosaveTimer); autosaveTimer = setTimeout(autosave, 1500); }
async function autosave() {
  const d = docForSave();
  d.name = state.name;
  d._dirty = state.dirty;
  try { await putScene('_autosave', d); } catch { /* the server may be down; the page keeps working */ }
}
async function guardUnsaved() {
  if (!state.dirty) return true;
  const n = state.name || 'this model';
  return confirmBox('Unsaved changes', `${n} has changes that aren't saved. Throw them away?`, 'Throw away');
}
async function openDialog() {
  picked = null;
  let list = [];
  try { list = await (await fetch('/api/scenes')).json(); } catch { toast('Could not reach the server'); return; }
  const items = [{ name: 'demo', builtin: true }, { name: 'pool', builtin: true }].concat(list.filter((s) => !s.name.startsWith('_')));
  const choice = await modal('Open', h('ul', { class: 'filelist' }, items.map((s) => h('li', {
    onclick: (e) => { e.currentTarget.closest('.box').querySelectorAll('li').forEach((li) => li.classList.remove('on')); e.currentTarget.classList.add('on'); picked = s; },
    ondblclick: () => { picked = s; $('modal').querySelector('.btns .primary').click(); },
  }, h('span', { class: 'fn', text: s.name + (s.builtin ? ' (built in)' : '') }),
  h('span', { class: 'meta', text: s.builtin ? '' : `${s.parts} parts · ${new Date(s.mtime * 1000).toLocaleString()}` })))),
  [{ label: 'Cancel', value: null }, { label: 'Open', value: () => picked, primary: true }]);
  if (!choice) return;
  if (!(await guardUnsaved())) return;
  if (choice.builtin) { loadDoc(choice.name === 'pool' ? poolScene() : demoScene(), ''); commitAutosaveNow(); return; }
  try {
    const r = await fetch('/api/scenes/' + encodeURIComponent(choice.name));
    if (!r.ok) throw new Error(await r.text());
    loadDoc(await r.json(), choice.name);
    commitAutosaveNow();
  } catch (err) { toast('Open failed: ' + err.message); }
}
let picked = null;
function commitAutosaveNow() { clearTimeout(autosaveTimer); autosave(); }
async function newScene() {
  if (!(await guardUnsaved())) return;
  loadDoc(emptyScene(), '');
  camera.position.set(2.2, 1.7, 2.9);
  orbit.target.set(0, 0.4, 0);
  orbit.update();
  commitAutosaveNow();
}
function exportJson() {
  const d = docForSave();
  const blob = new Blob([JSON.stringify(d, null, 1)], { type: 'application/json' });
  const a = h('a', { href: URL.createObjectURL(blob), download: (state.name || state.doc.name || 'model') + '.chimera.json' });
  document.body.append(a);
  a.click();
  setTimeout(() => { URL.revokeObjectURL(a.href); a.remove(); }, 1000);
}
async function importJson(file) {
  if (!(await guardUnsaved())) return;
  try {
    const raw = JSON.parse(await file.text());
    loadDoc(raw, '');
    state.dirty = true;
    renderTitle();
    commitAutosaveNow();
  } catch (err) { toast('Import failed: ' + err.message); }
}

// ---------------------------------------------------------------- tests
async function postLog(kind, body) {
  try { await fetch('/api/log/' + kind, { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(body) }); } catch { /* optional */ }
}
function doSelfTest() {
  sizeCanvas('final');
  const res = runSelfTest(view);
  window.__chimeraSelfTest = res;
  postLog('selftest', { ua: navigator.userAgent, gpu: view.gpuName(), pass: res.pass, total: res.total, failed: res.failed, results: res.results });
  requestDraw();
  const rows = res.results.map((r) => h('tr', { class: r.ok ? 'ok' : 'bad' }, h('td', { text: r.ok ? '✓' : '✗' }), h('td', { text: r.name }),
    h('td', { text: r.got ? r.got.join(', ') : r.kind }), h('td', { text: r.expect.point ? r.expect.point.map((v) => (v === null ? '·' : (+v).toFixed(4))).join(', ') : r.expect.range ? `${r.expect.range[0]} to ${r.expect.range[1]}` : (r.expect.kind || '') })));
  modal(res.pass ? `Self-test: all ${res.total} passed` : `Self-test: ${res.failed} of ${res.total} FAILED`,
    h('div', { class: 'scroll' }, h('table', { class: 'tests' }, h('tr', {}, h('th'), h('th', { text: 'check' }), h('th', { text: 'hit' }), h('th', { text: 'expected' })), rows)),
    [{ label: 'Close', value: true, primary: true }]);
  return res;
}
function doBench(arg) {
  const sizes = (arg && arg !== '1' ? String(arg).split(',').map(Number).filter((n) => n > 0) : [20, 100, 300]);
  toast('Speed test running…');
  return new Promise((resolve) => setTimeout(() => {
    const res = runBench(view, sizes, 12, (q) => sizeCanvas(q));
    window.__chimeraBench = res;
    postLog('bench', { ua: navigator.userAgent, gpu: view.gpuName(), css: [...view.cssSize], res: state.doc.settings.res, results: res });
    sizeCanvas(lastQ);
    requestDraw();
    const rows = res.map((r) => h('tr', {}, h('td', { text: String(r.parts) }),
      h('td', { text: `${r.draftMs} ms (${Math.round(1000 / r.draftMs)} fps) at ${r.draftPx.join('×')}` }),
      h('td', { text: `${r.finalMs} ms at ${r.finalPx.join('×')}` }),
      h('td', { text: `${r.ptMs} ms` })));
    modal('Speed test', h('div', {}, h('table', { class: 'tests' }, h('tr', {}, h('th', { text: 'parts' }), h('th', { text: 'while moving (draft)' }), h('th', { text: 'still frame' }), h('th', { text: 'one path-traced sample' })), rows),
      h('p', { class: 'note', text: 'Random scenes, camera circling. Draft is what you see while dragging; the still frame is drawn once you let go.' })),
    [{ label: 'Close', value: true, primary: true }]);
    resolve(res);
  }, 50));
}

// ---------------------------------------------------------------- remote control (API.md)
// Agents and scripts send commands to the server (POST /api/cmd, or tools/chimera.py); this page runs them. They are the
// same actions as the buttons, they go on the undo list like hand edits, and each one shows in the top bar as it runs.
let batching = 0, batchDirty = false, remoteRendering = false, remoteAllowed = true;
const viewerId = Math.random().toString(36).slice(2, 12);
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const yieldNow = () => new Promise((res) => { const ch = new MessageChannel(); ch.port1.onmessage = () => res(); ch.port2.postMessage(0); });
const clampN = (v, a, b) => Math.min(b, Math.max(a, v));

function partFromRaw(raw, keepId) {
  const { scene, warnings } = sanitizeScene({ parts: [raw] });
  if (!scene.parts.length) throw new Error(warnings.join('; ') || 'not a valid part');
  const p = scene.parts[0];
  if (keepId) p.id = keepId;
  return { part: p, warnings };
}
function withPreset(raw) {
  if (!raw.preset) return raw;
  if (!MAT_PRESETS[raw.preset]) throw new Error(`unknown preset "${raw.preset}" (${Object.keys(MAT_PRESETS).join(', ')})`);
  const out = Object.assign({}, raw);
  out.mat = Object.assign(presetMat(raw.preset), raw.mat || {});
  if (MAT_PRESETS[raw.preset].color && !raw.color) out.color = MAT_PRESETS[raw.preset].color;
  delete out.preset;
  return out;
}
function setCamera({ pos, target }) {
  if (Array.isArray(pos) && pos.length === 3) camera.position.fromArray(pos.map(Number));
  if (Array.isArray(target) && target.length === 3) orbit.target.fromArray(target.map(Number));
  orbit.update();
  touch();
  return { pos: camera.position.toArray().map(r4), target: orbit.target.toArray().map(r4) };
}
function afterRemoteEdit() { applyDoc(); syncProxy(); rebuildGhosts(); renderPanel(); commit(); }

const COMMANDS = {
  help: () => ({
    commands: Object.keys(COMMANDS), types: TYPES, ops: OPS, styles: STYLES, presets: Object.keys(MAT_PRESETS),
    docs: 'API.md (commands) and SCENE-FORMAT.md (the scene and part fields) in the repo',
  }),
  get_scene: () => ({ scene: docForSave(), name: state.name, selected: state.selId }),
  set_scene: ({ scene }) => {
    const { scene: sc, warnings } = sanitizeScene(scene || {});
    state.doc.parts = sc.parts;
    state.doc.settings = sc.settings;
    if (sc.camera) setCamera(sc.camera);
    state.selId = null;
    afterRemoteEdit();
    return { parts: sc.parts.map((p) => ({ id: p.id, name: p.name })), warnings };
  },
  load_demo: ({ name = 'demo' }) => COMMANDS.set_scene({ scene: name === 'pool' ? poolScene() : demoScene() }),
  add_part: (a) => {
    const raw = withPreset(Object.assign({}, a));
    delete raw.index;
    if (!raw.name && TYPE_INFO[raw.type]) raw.name = uniqueName(TYPE_INFO[raw.type].label);
    if (raw.group === undefined) raw.group = newObjectName();       // agents name the object to build onto; otherwise a new one
    const { part, warnings } = partFromRaw(raw);
    const idx = Number.isInteger(a.index) ? clampN(a.index, 0, state.doc.parts.length) : state.doc.parts.length;
    state.doc.parts.splice(idx, 0, part);
    afterRemoteEdit();
    return { id: part.id, name: part.name, index: idx, warnings };
  },
  update_part: (a) => {
    const p = partById(a.id);
    if (!p) throw new Error(`no part with id "${a.id}" (get_scene lists them)`);
    const merged = JSON.parse(JSON.stringify(p));
    const upd = withPreset(Object.assign({}, a));
    for (const [k, v] of Object.entries(upd)) {
      if (k === 'id') continue;
      if (k === 'mat' && v && typeof v === 'object') Object.assign(merged.mat, v);
      else merged[k] = v;
    }
    const { part, warnings } = partFromRaw(merged, p.id);
    state.doc.parts[state.doc.parts.indexOf(p)] = part;
    afterRemoteEdit();
    return { id: p.id, warnings };
  },
  delete_part: ({ id }) => {
    const i = state.doc.parts.findIndex((p) => p.id === id);
    if (i < 0) throw new Error(`no part with id "${id}"`);
    state.doc.parts.splice(i, 1);
    if (state.selId === id) state.selId = null;
    afterRemoteEdit();
    return { deleted: id };
  },
  move_part: ({ id, index }) => {
    const a = state.doc.parts, i = a.findIndex((p) => p.id === id);
    if (i < 0) throw new Error(`no part with id "${id}"`);
    const [p] = a.splice(i, 1);
    const j = clampN(Math.round(index), 0, a.length);
    a.splice(j, 0, p);
    afterRemoteEdit();
    return { id, index: j };
  },
  select: ({ id = null }) => { select(id); return { selected: state.selId }; },
  set_settings: (a) => {
    const { scene, warnings } = sanitizeScene({ settings: Object.assign({}, state.doc.settings, a), parts: [] });
    state.doc.settings = scene.settings;
    afterRemoteEdit();
    return { settings: state.doc.settings, warnings };
  },
  set_camera: (a) => ({ camera: setCamera(a) }),
  frame_all: () => { frameAll(); return { camera: setCamera({}) }; },
  set_render_mode: ({ mode }) => { setRenderMode(mode === 'path' ? 'path' : 'studio'); return { mode: state.renderMode }; },
  undo: () => { undo(); return { undo: state.undo.length, redo: state.redo.length }; },
  redo: () => { redo(); return { undo: state.undo.length, redo: state.redo.length }; },
  save: async ({ name }) => {
    if (!name || !NAME_RE.test(name)) throw new Error('save needs a name: letters, numbers, spaces, dots, dashes, underscores');
    const d = docForSave();
    d.name = name;
    await putScene(name, d);
    state.name = name; state.doc.name = name; state.dirty = false;
    renderTitle();
    return { saved: name };
  },
  // A picture of the scene: path traced to `samples`, or the studio view. Comes back as a PNG stored by the server.
  render: async ({ mode = 'path', samples = 256, width, height }) => {
    const t0 = performance.now();
    const keepMode = state.renderMode;
    const n = clampN(Math.round(samples), 1, 20000);
    if (width && height) sizeOverride = [clampN(Math.round(width), 64, 4096), clampN(Math.round(height), 64, 4096)];
    remoteRendering = true;
    try {
      if (view.lost) throw new Error('the graphics were reset; reload the modeler page first');
      if (mode === 'path') {
        if (state.renderMode !== 'path') setRenderMode('path');
        sizeCanvas('final');
        syncMirrorGhosts();
        view.ptUniforms.uFocus.value = focusDistance();
        view.ptReset();
        while (view.ptFrame < n) {                    // one sample at a time, waiting for the GPU after each
          if (view.causticOn && view.causticPasses < 600) view.causticStep(3);
          view.ptStep();
          view.sync();
          if (view.lost) throw new Error(`the graphics were reset after ${view.ptFrame} samples; reload the modeler page`);
          await yieldNow();
        }
      } else {
        sizeCanvas('final');
        if (view.causticOn) while (view.causticPasses < 24) view.causticStep(3);
      }
      const shot = view.capture(mode === 'path');
      view.ptDisplay(true);                            // and show it on screen too
      let lit = 0;                                     // a picture with no lit pixels means the GPU didn't draw
      for (let i = 0; i < shot.px.length; i += 4 * 997) if (shot.px[i + 3] > 0) lit++;
      if (!lit) throw new Error(`the page drew nothing (tab ${document.visibilityState}; ${view.ptFrame} samples). Bring the modeler's tab to the front and try again.`);
      const blob = await pngFromPixels(shot);
      const up = await fetch('/api/renders', { method: 'POST', headers: { 'Content-Type': 'image/png' }, body: blob }).then((r) => r.json());
      return { image: up.path, file: up.file, mode, samples: mode === 'path' ? view.ptFrame : 0, width: shot.w, height: shot.h,
        seconds: +((performance.now() - t0) / 1000).toFixed(1) };
    } finally {
      remoteRendering = false;
      sizeOverride = null;
      if (keepMode !== state.renderMode) setRenderMode(keepMode);
      touch();
    }
  },
  // several commands in one go; edits become a single undo step
  batch: async ({ commands = [] }) => {
    const results = [];
    batching++;
    try {
      for (const c of commands) {
        try {
          if (!COMMANDS[c.cmd] || c.cmd === 'batch') throw new Error(`unknown command "${c.cmd}"`);
          results.push({ ok: true, result: await COMMANDS[c.cmd](c.args || {}) });
        } catch (e) { results.push({ ok: false, error: String((e && e.message) || e) }); }
      }
    } finally {
      batching--;
      if (batchDirty && batching === 0) { batchDirty = false; commit(); }
    }
    return { results };
  },
};

function remoteBadge(text, cls) {
  const b = $('remote-badge');
  b.textContent = text;
  b.className = cls || '';
}
async function remoteLoop() {
  try { await fetch('/api/viewer/hello', { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ viewer: viewerId }) }); } catch { /* server down */ }
  remoteBadge('agents: ready', 'idle');
  for (;;) {
    if (!remoteAllowed) { remoteBadge('agents: off', 'off'); await sleep(1500); continue; }
    let job = null;
    try {
      const r = await fetch(`/api/viewer/next?wait=25&viewer=${viewerId}`, { cache: 'no-store' });
      if (r.headers.get('X-Not-Active')) { remoteBadge('agents: another tab', 'off'); continue; }
      if (r.status === 200) job = await r.json();
    } catch { remoteBadge('agents: no server', 'off'); await sleep(3000); continue; }
    if (!job) { remoteBadge('agents: ready', 'idle'); continue; }
    remoteBadge(`agent: ${job.cmd}`, 'busy');
    let out;
    try {
      const fn = COMMANDS[job.cmd];
      if (!fn) throw new Error(`unknown command "${job.cmd}" (try "help")`);
      out = { ok: true, result: await fn(job.args || {}) };
    } catch (e) { out = { ok: false, error: String((e && e.message) || e) }; }
    try {
      await fetch('/api/viewer/result', { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(Object.assign({ id: job.id }, out)) });
    } catch { /* the caller will time out */ }
  }
}

// ---------------------------------------------------------------- help
function toggleHelp() { $('help').hidden = !$('help').hidden; }

// ---------------------------------------------------------------- wiring
function wire() {
  document.querySelectorAll('[data-type]').forEach((b) => b.addEventListener('click', () => addPart(b.dataset.type)));
  document.querySelectorAll('[data-newop]').forEach((b) => b.addEventListener('click', () => {
    state.newOp = b.dataset.newop;
    document.querySelectorAll('[data-newop]').forEach((x) => x.classList.toggle('on', x === b));
  }));
  document.querySelectorAll('[data-mode]').forEach((b) => b.addEventListener('click', () => setMode(b.dataset.mode)));
  $('btn-space').addEventListener('click', toggleSpace);
  $('btn-snap').addEventListener('click', () => setSnap(!state.snap));
  $('btn-undo').addEventListener('click', undo);
  $('btn-redo').addEventListener('click', redo);
  $('btn-new').addEventListener('click', newScene);
  $('btn-open').addEventListener('click', openDialog);
  $('btn-save').addEventListener('click', () => save(false));
  $('btn-saveas').addEventListener('click', () => save(true));
  $('btn-export').addEventListener('click', exportJson);
  $('btn-import').addEventListener('click', () => $('file-import').click());
  $('file-import').addEventListener('change', (e) => { const f = e.target.files[0]; e.target.value = ''; if (f) importJson(f); });
  $('btn-help').addEventListener('click', toggleHelp);
  $('btn-render').addEventListener('click', () => setRenderMode(state.renderMode === 'path' ? 'studio' : 'path'));
  $('btn-shot').addEventListener('click', saveImage);
  $('help').addEventListener('click', toggleHelp);
  new ResizeObserver(() => requestDraw()).observe($('viewport'));
  // closing the tab: send the last state even if the 1.5 s autosave hasn't fired yet
  window.addEventListener('pagehide', () => {
    clearTimeout(autosaveTimer);
    const d = docForSave();
    d.name = state.name;
    d._dirty = state.dirty;
    navigator.sendBeacon('/api/autosave', new Blob([JSON.stringify(d)], { type: 'application/json' }));
  });
}

async function start() {
  wire();
  setMode('translate');
  const params = new URLSearchParams(location.search);
  let loaded = false;
  const want = params.get('scene');
  if (want) {
    try {
      const r = await fetch('/api/scenes/' + encodeURIComponent(want));
      if (r.ok) { loadDoc(await r.json(), want); loaded = true; }
    } catch { /* fall through */ }
  }
  if (!loaded && params.has('pool')) { loadDoc(poolScene(), ''); loaded = true; }
  if (!loaded && !params.has('demo') && !params.has('selftest') && !params.has('bench')) {
    try {
      const r = await fetch('/api/scenes/_autosave');
      if (r.ok) {
        const j = await r.json();
        loadDoc(j, typeof j.name === 'string' && NAME_RE.test(j.name) ? j.name : '');
        state.dirty = !!j._dirty;
        renderTitle();
        loaded = true;
      }
    } catch { /* fall through */ }
  }
  if (!loaded) loadDoc(demoScene(), '');
  requestAnimationFrame(frame);
  // for the browser test script (tests/interact-check.cjs) and for poking at it from the console
  view.onLost = () => {
    remoteBadge('graphics reset', 'off');
    modal('The graphics were reset', h('p', { text: 'The browser reset the 3D graphics (usually because one job ran too long). Your scene is autosaved. Reload the page to carry on. If 3D stays off in every site, quit the browser completely and reopen it.' }),
      [{ label: 'Reload', value: true, primary: true }]).then(() => location.reload());
  };
  window.__chimera = { view, state, tc, orbit, camera, doSelfTest, doBench, loadDoc, select, addPart, THREE, setRenderMode, saveImage, COMMANDS };
  if (!params.has('selftest') && !params.has('bench')) remoteLoop();   // test pages never take commands
  if (params.has('render')) setRenderMode('path');
  if (params.has('selftest')) setTimeout(doSelfTest, 200);
  if (params.has('bench')) setTimeout(() => doBench(params.get('bench')), 400);
}
start();
