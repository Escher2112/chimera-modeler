// Chimera modeler: the scene document (plain data, no three.js), so node can test it too.
// The format is written up in modeler/SCENE-FORMAT.md. Keep the two in step.

export const FORMAT = 'chimera-sdf';
export const VERSION = 1;

export const TYPES = ['sphere', 'box', 'cylinder', 'capsule', 'torus', 'cone', 'ellipsoid'];
export const OPS = ['add', 'subtract', 'intersect', 'paint'];
export const STYLES = ['smooth', 'smoother', 'round', 'chamfer', 'goop'];

// size is always 3 numbers. fields: [label shown, index into size, factor shown = size * factor]
export const TYPE_INFO = {
  sphere:    { label: 'Sphere',    size: [0.4, 0.4, 0.4],   round: false, fields: [['Radius', 0, 1]] },
  box:       { label: 'Box',       size: [0.4, 0.3, 0.3],   round: true,  fields: [['Width', 0, 2], ['Height', 1, 2], ['Depth', 2, 2]] },
  cylinder:  { label: 'Cylinder',  size: [0.3, 0.35, 0.3],  round: true,  fields: [['Radius', 0, 1], ['Height', 1, 2]] },
  capsule:   { label: 'Capsule',   size: [0.18, 0.3, 0.18], round: false, fields: [['Radius', 0, 1], ['Length', 1, 2]] },
  torus:     { label: 'Torus',     size: [0.4, 0.12, 0],    round: false, fields: [['Ring radius', 0, 1], ['Tube radius', 1, 1]] },
  cone:      { label: 'Cone',      size: [0.4, 0.4, 0.05],  round: false, fields: [['Bottom radius', 0, 1], ['Top radius', 2, 1], ['Height', 1, 2]] },
  ellipsoid: { label: 'Ellipsoid', size: [0.5, 0.3, 0.35],  round: false, fields: [['Radius X', 0, 1], ['Radius Y', 1, 1], ['Radius Z', 2, 1]] },
};

export const OP_INFO = {
  add:       { label: 'Add',       sym: '+', tip: 'adds to everything above it' },
  subtract:  { label: 'Subtract',  sym: '−', tip: 'carves out of everything above it' },
  intersect: { label: 'Intersect', sym: '∩', tip: 'keeps only where it overlaps everything above it' },
  paint:     { label: 'Paint',     sym: '✎', tip: 'colours what is above it without changing the shape' },
};

// zone: how far apart two distances can be and still blend, in units of the blend size k (from the formulas in
// shader.js). The renderer uses it to skip far-away parts without changing the result.
export const STYLE_INFO = {
  smooth:   { label: 'Smooth',   zone: 4 },
  smoother: { label: 'Smoother', zone: 6 },
  round:    { label: 'Round',    zone: 1 / (1 - Math.SQRT1_2) },
  chamfer:  { label: 'Chamfer',  zone: 1 },
  goop:     { label: 'Goop',     zone: 12 },
};

export const PALETTE = ['#e0823f', '#4f8fe0', '#e3c25a', '#9b72d8', '#3fbfae', '#d9628f', '#9db85a', '#c9ccd4'];
let paletteIndex = 0;
export function nextColor() { return PALETTE[paletteIndex++ % PALETTE.length]; }

export function uid() { return 'p' + Math.random().toString(36).slice(2, 9); }

export function defaultSettings() {
  return {
    floor: true, floorY: 0, floorColor: '#54565a', grid: true, shadows: true, ao: true, lightAz: 35, lightEl: 55, bg: 1, res: 1,
    // the path-traced render (and the exposure, which the studio view uses too)
    env: 'studio', sunSize: 2.5, sunPower: 1, skyPower: 1, exposure: 1, bounces: 6, aperture: 0, maxSamples: 512,
  };
}
export const ENVS = ['studio', 'sky', 'dark'];

// Materials. rough 0 = mirror-smooth, 1 = chalky. metal 0/1. glass = how much light goes through (0 opaque, 1 clear);
// ior = how hard glass bends light (water 1.33, glass 1.5, diamond 2.42). coat = a clear lacquer layer on top (car paint).
// glow = light it gives off, times its colour. waves = ripples on its upward faces (water), waveSize = how big they are.
export function defaultMat() { return { rough: 0.4, metal: 0, glass: 0, ior: 1.5, coat: 0, glow: 0, waves: 0, waveSize: 1 }; }
export const MAT_PRESETS = {
  plastic:  { label: 'Plastic',       mat: { rough: 0.35 } },
  clay:     { label: 'Clay',          mat: { rough: 0.95 } },
  paint:    { label: 'Car paint',     mat: { rough: 0.45, coat: 1 } },
  metal:    { label: 'Metal',         mat: { rough: 0.3, metal: 1 } },
  chrome:   { label: 'Chrome',        mat: { rough: 0.03, metal: 1 }, color: '#e6e8ec' },
  gold:     { label: 'Gold',          mat: { rough: 0.18, metal: 1 }, color: '#ffe39e' },
  glass:    { label: 'Glass',         mat: { rough: 0, glass: 1, ior: 1.5 }, color: '#ffffff' },
  frosted:  { label: 'Frosted glass', mat: { rough: 0.35, glass: 1, ior: 1.5 }, color: '#ffffff' },
  water:    { label: 'Water',         mat: { rough: 0, glass: 1, ior: 1.33, waves: 0.6 }, color: '#dff3f6' },
  diamond:  { label: 'Diamond',       mat: { rough: 0, glass: 1, ior: 2.42 }, color: '#ffffff' },
  glow:     { label: 'Glow',          mat: { rough: 0.5, glow: 3 } },
};
export function presetMat(key) { return Object.assign(defaultMat(), MAT_PRESETS[key].mat); }

// how high the centre must be for the part to rest on the floor (unrotated)
export function restHeight(type, s) {
  if (type === 'capsule') return s[1] + s[0];
  if (type === 'sphere') return s[0];
  return s[1];
}

export function makePart(type, over = {}) {
  const info = TYPE_INFO[type];
  if (!info) throw new Error('unknown part type ' + type);
  const size = info.size.slice();
  return Object.assign({
    id: uid(), name: info.label, type, op: 'add',
    pos: [0, restHeight(type, size), 0], rot: [0, 0, 0], size,
    round: info.round ? 0.04 : 0, blend: 0.08, style: 'smooth',
    color: nextColor(), mirror: [false, false, false], hidden: false, mat: defaultMat(),
    group: '',   // the object it belongs to: parts blend only with parts of the same object
  }, over);
}

export function emptyScene() {
  return { format: FORMAT, version: VERSION, name: '', settings: defaultSettings(), camera: null, parts: [] };
}

export function demoScene() {
  const s = emptyScene();
  s.name = 'demo';
  s.camera = { pos: [2.2, 1.7, 2.9], target: [0, 0.45, 0] };
  s.parts = [
    makePart('box', { name: 'Base', pos: [0, 0.25, 0], size: [0.6, 0.25, 0.4], round: 0.08, color: '#4f6fae', blend: 0, mat: presetMat('paint') }),
    makePart('sphere', { name: 'Head', pos: [0.22, 0.68, 0], size: [0.36, 0.36, 0.36], color: '#e0823f', blend: 0.12, mat: presetMat('plastic') }),
    makePart('torus', { name: 'Ring', pos: [-0.36, 0.62, 0], rot: [90, 0, 0], size: [0.24, 0.07, 0], color: '#ffe39e', blend: 0.06, mat: presetMat('gold') }),
    makePart('cylinder', { name: 'Hole', op: 'subtract', pos: [0.22, 0.68, 0], rot: [90, 0, 0], size: [0.13, 0.6, 0.13], round: 0, color: '#c9ccd4', blend: 0.03 }),
    makePart('box', { name: 'Stripe', op: 'paint', pos: [0, 0.22, 0], size: [0.7, 0.04, 0.5], round: 0, color: '#e8e8ec', blend: 0.01 }),
  ];
  return s;
}

// Caustics showcase: a pool (its bottom is the floor, so the caustics land on it), water with ripples, and a glass ball.
export function poolScene() {
  const s = emptyScene();
  s.name = 'pool';
  s.settings.env = 'sky';
  s.settings.lightAz = 30;
  s.settings.lightEl = 62;
  s.settings.sunSize = 0.6;
  s.settings.bounces = 10;
  s.settings.floorColor = '#bfe2ec';               // pale pool tiles, so the caustics show
  s.settings.exposure = 0.8;
  s.camera = { pos: [2.3, 2.1, 2.7], target: [0.35, 0.15, 0.05] };
  s.parts = [
    makePart('box', { name: 'Pool walls', pos: [0, 0.25, 0], size: [1.2, 0.25, 0.8], round: 0.03, color: '#e9eef0', blend: 0, mat: Object.assign(defaultMat(), { rough: 0.6 }), group: 'Pool' }),
    makePart('box', { name: 'Pool inside', op: 'subtract', pos: [0, 0.3, 0], size: [1.1, 0.4, 0.7], round: 0, color: '#e9eef0', blend: 0.02, group: 'Pool' }),
    makePart('box', { name: 'Water', pos: [0, 0.17, 0], size: [1.095, 0.22, 0.695], round: 0, color: '#dff3f6', blend: 0, mat: presetMat('water'), group: 'Water' }),
    makePart('sphere', { name: 'Glass ball', pos: [1.75, 0.3, 0.45], size: [0.3, 0.3, 0.3], color: '#ffffff', blend: 0, mat: presetMat('glass'), group: 'Glass ball' }),
  ];
  return s;
}

const isNum = (v) => typeof v === 'number' && Number.isFinite(v);
const vec3ok = (v) => Array.isArray(v) && v.length === 3 && v.every(isNum);
const clamp = (v, a, b) => Math.min(b, Math.max(a, v));

// Turns anything (a loaded file, an AI's output) into a valid scene, with a list of what was wrong.
export function sanitizeScene(raw) {
  const warnings = [];
  const src = raw && typeof raw === 'object' ? raw : {};
  if (src.format !== undefined && src.format !== FORMAT) warnings.push(`format is "${src.format}", expected "${FORMAT}"`);
  const out = emptyScene();
  if (typeof src.name === 'string') out.name = src.name.slice(0, 64);
  if (src.settings && typeof src.settings === 'object') {
    for (const k of Object.keys(out.settings)) {
      if (typeof src.settings[k] === typeof out.settings[k]) out.settings[k] = src.settings[k];
    }
    if (!/^#[0-9a-fA-F]{6}$/.test(out.settings.floorColor)) out.settings.floorColor = '#54565a';
    if (!ENVS.includes(out.settings.env)) { warnings.push(`unknown env ${out.settings.env}`); out.settings.env = 'studio'; }
    out.settings.bounces = clamp(Math.round(out.settings.bounces), 1, 16);
    out.settings.maxSamples = clamp(Math.round(out.settings.maxSamples), 1, 100000);
  }
  if (src.camera && vec3ok(src.camera.pos) && vec3ok(src.camera.target)) {
    out.camera = { pos: src.camera.pos.slice(), target: src.camera.target.slice() };
  }
  const ids = new Set();
  const parts = Array.isArray(src.parts) ? src.parts : [];
  parts.forEach((p, i) => {
    if (!p || typeof p !== 'object' || !TYPES.includes(p.type)) {
      warnings.push(`part ${i}: unknown type ${p && p.type}`);
      return;
    }
    const q = makePart(p.type);
    q.id = typeof p.id === 'string' && p.id && !ids.has(p.id) ? p.id.slice(0, 32) : uid();
    ids.add(q.id);
    if (typeof p.name === 'string') q.name = p.name.slice(0, 48);
    if (p.op !== undefined) { if (OPS.includes(p.op)) q.op = p.op; else warnings.push(`part ${i}: unknown op ${p.op}`); }
    if (p.style !== undefined) { if (STYLES.includes(p.style)) q.style = p.style; else warnings.push(`part ${i}: unknown style ${p.style}`); }
    if (vec3ok(p.pos)) q.pos = p.pos.slice();
    if (vec3ok(p.rot)) q.rot = p.rot.slice();
    if (vec3ok(p.size)) q.size = p.size.map((v) => clamp(v, 0, 1000));
    if (isNum(p.round)) q.round = clamp(p.round, 0, 1000);
    if (isNum(p.blend)) q.blend = clamp(p.blend, 0, 1000);
    if (typeof p.color === 'string' && /^#[0-9a-fA-F]{6}$/.test(p.color)) q.color = p.color.toLowerCase();
    if (Array.isArray(p.mirror) && p.mirror.length === 3) q.mirror = p.mirror.map(Boolean);
    if (typeof p.hidden === 'boolean') q.hidden = p.hidden;
    if (typeof p.group === 'string') q.group = p.group.slice(0, 48);
    if (p.mat && typeof p.mat === 'object') {
      const lim = { rough: [0, 1], metal: [0, 1], glass: [0, 1], ior: [1, 3], coat: [0, 1], glow: [0, 100], waves: [0, 3], waveSize: [0.05, 20] };
      for (const [k, [a, b]] of Object.entries(lim)) if (isNum(p.mat[k])) q.mat[k] = clamp(p.mat[k], a, b);
    }
    out.parts.push(q);
  });
  return { scene: out, warnings };
}

// A sphere around the part's centre that contains it at any rotation (local size only).
export function boundRadius(p) {
  const s = p.size;
  switch (p.type) {
    case 'sphere': return s[0];
    case 'box': return Math.hypot(s[0], s[1], s[2]);
    case 'cylinder': return Math.hypot(s[0], s[1]);
    case 'capsule': return s[1] + s[0];
    case 'torus': return s[0] + s[1];
    case 'cone': return Math.hypot(Math.max(s[0], s[2]), s[1]);
    case 'ellipsoid': return Math.max(s[0], s[1], s[2]);
  }
  return 1;
}

// Every centre the part appears at (itself plus its mirror copies).
export function mirrorCentres(p) {
  let cs = [p.pos.slice()];
  for (let a = 0; a < 3; a++) {
    if (!p.mirror[a]) continue;
    cs = cs.concat(cs.map((c) => { const m = c.slice(); m[a] = -m[a]; return m; }));
  }
  return cs;
}

// One sphere around everything that adds material. The ray marcher only marches inside it.
export function sceneBound(parts) {
  const spheres = [];
  for (const p of parts) {
    if (p.hidden || p.op !== 'add') continue;
    const grow = (p.style === 'goop' ? 3 : 1.5) * Math.max(p.blend, 0);
    const r = boundRadius(p) + grow + 0.01;
    for (const c of mirrorCentres(p)) spheres.push([c[0], c[1], c[2], r]);
  }
  if (!spheres.length) return [0, 0, 0, 0];
  const lo = [Infinity, Infinity, Infinity], hi = [-Infinity, -Infinity, -Infinity];
  for (const s of spheres) for (let a = 0; a < 3; a++) { lo[a] = Math.min(lo[a], s[a] - s[3]); hi[a] = Math.max(hi[a], s[a] + s[3]); }
  const c = [0, 1, 2].map((a) => (lo[a] + hi[a]) / 2);
  let r = 0;
  for (const s of spheres) r = Math.max(r, Math.hypot(s[0] - c[0], s[1] - c[1], s[2] - c[2]) + s[3]);
  return [c[0], c[1], c[2], r];
}

export function hexToLinear(hex) {
  const n = parseInt(hex.slice(1), 16);
  return [(n >> 16) & 255, (n >> 8) & 255, n & 255].map((v) => {
    const c = v / 255;
    return c <= 0.04045 ? c / 12.92 : Math.pow((c + 0.055) / 1.055, 2.4);
  });
}
