// Chimera modeler: the self-test (?selftest) and the speed test (?bench).
// The self-test fires rays at known shapes through the real shader (the pick pass) and compares where they hit with
// numbers worked out independently here: the primitive sizes, the blend formulas at the point where two equal
// spheres meet, and a box at an odd rotation checked with three.js's own matrices and a slab test.
import * as THREE from '../vendor/three/three.module.js';
import { makePart, defaultMat } from './scene.js';

const TOL = 2e-3;

function P(type, over) { return makePart(type, Object.assign({ pos: [0, 0, 0], blend: 0, round: 0 }, over)); }

// ray from far away along an axis direction toward a point
function along(dir, at = [0, 0, 0]) {
  const L = 4;
  return { ro: [at[0] - dir[0] * L, at[1] - dir[1] * L, at[2] - dir[2] * L], rd: dir };
}

function slabHit(part, ro, rd) {
  // exact ray / rotated box intersection using three.js transforms, independent of the shader's packing
  const o = new THREE.Object3D();
  o.position.fromArray(part.pos);
  o.rotation.set(...part.rot.map((d) => (d * Math.PI) / 180), 'XYZ');
  o.updateMatrixWorld();
  const inv = o.matrixWorld.clone().invert();
  const lro = new THREE.Vector3(...ro).applyMatrix4(inv);
  const lrd = new THREE.Vector3(...rd).transformDirection(inv);
  let t0 = -Infinity, t1 = Infinity;
  for (const [a, h] of [['x', part.size[0]], ['y', part.size[1]], ['z', part.size[2]]]) {
    const ta = (-h - lro[a]) / lrd[a], tb = (h - lro[a]) / lrd[a];
    t0 = Math.max(t0, Math.min(ta, tb)); t1 = Math.min(t1, Math.max(ta, tb));
  }
  return t1 >= t0 ? t0 : null;
}

export function runSelfTest(view) {
  const saved = { parts: view.parts, eps: view.uniforms.uPixEps.value, floor: view.uniforms.uFloorOn.value, floorY: view.uniforms.uFloorY.value };
  view.uniforms.uPixEps.value = 1e-6;   // stop at 1e-4 from the surface
  view.uniforms.uFloorOn.value = 0;
  const results = [];
  const check = (name, parts, ray, expect) => {
    view.setParts(parts);
    const h = view.pickRay(ray.ro, ray.rd);
    let ok = true, got;
    if (expect.kind && h.kind !== expect.kind) ok = false;
    if (expect.index !== undefined && h.index !== expect.index) ok = false;
    if (expect.point) {
      if (!h.point) ok = false;
      else {
        const e = expect.point;
        for (let a = 0; a < 3; a++) if (e[a] !== null && Math.abs(h.point.getComponent(a) - e[a]) > TOL) ok = false;
      }
    }
    got = h.point ? h.point.toArray().map((v) => +v.toFixed(4)) : null;
    results.push({ name, ok, kind: h.kind, index: h.index, got, expect });
  };

  const X = [-1, 0, 0], Y = [0, -1, 0], Z = [0, 0, -1];   // rays travelling toward -x, -y, -z
  // primitives, sizes
  check('sphere +x', [P('sphere', { size: [0.5, 0.5, 0.5] })], along(X), { kind: 'part', point: [0.5, 0, 0] });
  check('sphere +y', [P('sphere', { size: [0.5, 0.5, 0.5] })], along(Y), { kind: 'part', point: [0, 0.5, 0] });
  check('box +x', [P('box', { size: [0.5, 0.3, 0.2] })], along(X), { point: [0.5, 0, 0] });
  check('box +y', [P('box', { size: [0.5, 0.3, 0.2] })], along(Y), { point: [0, 0.3, 0] });
  check('box +z', [P('box', { size: [0.5, 0.3, 0.2] })], along(Z), { point: [0, 0, 0.2] });
  check('rounded box face', [P('box', { size: [0.5, 0.3, 0.2], round: 0.1 })], along(X), { point: [0.5, 0, 0] });
  check('cylinder side', [P('cylinder', { size: [0.4, 0.3, 0.4] })], along(Z), { point: [0, 0, 0.4] });
  check('cylinder top', [P('cylinder', { size: [0.4, 0.3, 0.4] })], along(Y), { point: [0, 0.3, 0] });
  check('capsule side', [P('capsule', { size: [0.2, 0.3, 0.2] })], along(X), { point: [0.2, 0, 0] });
  check('capsule top', [P('capsule', { size: [0.2, 0.3, 0.2] })], along(Y), { point: [0, 0.5, 0] });
  check('torus top', [P('torus', { size: [0.5, 0.1, 0] })], along(Y, [0.5, 0, 0]), { point: [0.5, 0.1, 0] });
  check('torus outer', [P('torus', { size: [0.5, 0.1, 0] })], along(X), { point: [0.6, 0, 0] });
  check('cone top', [P('cone', { size: [0.4, 0.3, 0.1] })], along(Y), { point: [0, 0.3, 0] });
  check('cone bottom', [P('cone', { size: [0.4, 0.3, 0.1] })], along([0, 1, 0]), { point: [0, -0.3, 0] });
  check('cone side, mid height', [P('cone', { size: [0.4, 0.3, 0.1] })], along(X), { point: [0.25, 0, 0] });
  check('ellipsoid +x', [P('ellipsoid', { size: [0.5, 0.3, 0.2] })], along(X), { point: [0.5, 0, 0] });
  check('ellipsoid +y', [P('ellipsoid', { size: [0.5, 0.3, 0.2] })], along(Y), { point: [0, 0.3, 0] });
  check('ellipsoid +z', [P('ellipsoid', { size: [0.5, 0.3, 0.2] })], along(Z), { point: [0, 0, 0.2] });

  // rotation: a long box turned 90 degrees about z stands up
  check('box rot z90 top', [P('box', { size: [0.6, 0.2, 0.1], rot: [0, 0, 90] })], along(Y), { point: [0, 0.6, 0] });
  check('box rot z90 side', [P('box', { size: [0.6, 0.2, 0.1], rot: [0, 0, 90] })], along(X), { point: [0.2, 0, 0] });
  // an odd rotation and offset, against an exact slab test done with three.js matrices
  {
    const part = P('box', { size: [0.5, 0.2, 0.3], rot: [30, 45, 60], pos: [0.1, 0.2, -0.15] });
    const ray = { ro: [1.7, 1.3, 2.1], rd: new THREE.Vector3(-1.6, -1.05, -2.3).normalize().toArray() };
    const t = slabHit(part, ray.ro, ray.rd);
    const e = [0, 1, 2].map((a) => ray.ro[a] + ray.rd[a] * t);
    check('box rot (30,45,60) vs slab test', [part], ray, { point: e });
  }

  // blends: two r=0.5 spheres at x = +-0.5, blend 0.1. Where they meet (x = 0) both distances are equal, a = b, so
  // every normalised style lifts the surface by exactly k: sqrt(0.5 + k)^2 - 0.25). Chamfer lifts by k/2.
  const k = 0.1;
  const yk = Math.sqrt((0.5 + k) ** 2 - 0.25), yc = Math.sqrt((0.5 + k / 2) ** 2 - 0.25);
  for (const [style, y] of [['smooth', yk], ['smoother', yk], ['round', yk], ['goop', yk], ['chamfer', yc]]) {
    const parts = [P('sphere', { size: [0.5, 0.5, 0.5], pos: [-0.5, 0, 0] }), P('sphere', { size: [0.5, 0.5, 0.5], pos: [0.5, 0, 0], blend: k, style })];
    check(`blend ${style} at the seam`, parts, along(Y), { point: [0, y, 0] });
  }

  // subtract, intersect, paint, mirror, pick index
  check('subtract dimple', [P('box', { size: [0.5, 0.5, 0.5] }), P('sphere', { op: 'subtract', size: [0.3, 0.3, 0.3], pos: [0, 0.5, 0], blend: 0.05 })], along(Y), { point: [0, 0.2, 0], index: 1 });
  check('intersect', [P('sphere', { size: [0.5, 0.5, 0.5] }), P('box', { op: 'intersect', size: [0.3, 0.3, 0.3] })], along(X), { point: [0.3, 0, 0] });
  check('paint keeps shape, owns colour', [P('sphere', { size: [0.5, 0.5, 0.5] }), P('box', { op: 'paint', size: [0.6, 0.2, 0.6], pos: [0, 0.5, 0] })], along(Y), { point: [0, 0.5, 0], index: 1 });
  check('mirror x copy', [P('sphere', { size: [0.3, 0.3, 0.3], pos: [1, 0, 0], mirror: [true, false, false] })], along(Y, [-1, 0, 0]), { point: [-1, 0.3, 0], index: 0 });
  check('pick picks the right part', [P('sphere', { size: [0.3, 0.3, 0.3], pos: [-1, 0, 0] }), P('sphere', { size: [0.3, 0.3, 0.3], pos: [1, 0, 0] })], along(Y, [1, 0, 0]), { index: 1 });
  check('hidden part is skipped', [P('sphere', { size: [0.3, 0.3, 0.3], pos: [0, 0, 0], hidden: true }), P('sphere', { size: [0.2, 0.2, 0.2], pos: [0, 0, 0] })], along(Y), { point: [0, 0.2, 0], index: 1 });
  check('empty scene misses', [], along(Y), { kind: 'none' });
  // objects: blending stays inside an object; different objects meet with a hard edge; a cut stays in its object
  const ya = Math.sqrt(0.25 - 0.16), yb = Math.sqrt(0.36 - 0.16);
  check('objects: no blend across objects', [P('sphere', { size: [0.5, 0.5, 0.5], pos: [-0.4, 0, 0], group: 'a' }),
    P('sphere', { size: [0.5, 0.5, 0.5], pos: [0.4, 0, 0], blend: 0.1, group: 'b' })], along(Y), { point: [0, ya, 0] });
  check('objects: blends inside one object', [P('sphere', { size: [0.5, 0.5, 0.5], pos: [-0.4, 0, 0], group: 'a' }),
    P('sphere', { size: [0.5, 0.5, 0.5], pos: [0.4, 0, 0], blend: 0.1, group: 'a' })], along(Y), { point: [0, yb, 0] });
  check('objects: a cut stays in its object', [P('box', { size: [0.5, 0.5, 0.5], group: 'a' }),
    P('sphere', { size: [0.2, 0.2, 0.2], pos: [0, 0.55, 0], group: 'b' }),
    P('sphere', { op: 'subtract', size: [0.3, 0.3, 0.3], pos: [0, 0.5, 0], group: 'a' })], along(Y), { point: [0, 0.75, 0], index: 1 });

  // The path tracer, white-furnace style: the world glows a uniform 1 everywhere, no floor, no sun. A white diffuse
  // ball, a mirror ball and a clear glass ball must each come out close to 1 (they neither make nor lose much light);
  // a glowing ball in a dark world must give back its glow.
  const u = view.uniforms, pu = view.ptUniforms;
  const keep = { env: u.uEnv.value, sun: u.uSunPower.value, sky: u.uSkyPower.value, bounces: pu.uBounces.value, clampL: pu.uClampLum.value, ap: pu.uAperture.value };
  u.uSunPower.value = 0; u.uSkyPower.value = 1; pu.uBounces.value = 24; pu.uClampLum.value = 1e9; pu.uAperture.value = 0;
  const probe = (name, env, mat, color, lo, hi) => {
    u.uEnv.value = env;
    view.setParts([P('sphere', { size: [0.5, 0.5, 0.5], color, mat: Object.assign(defaultMat(), mat) })]);
    const v = view.ptProbe([0, 0, 3], [0, 0, -1], 1024);
    const lum = (v[0] + v[1] + v[2]) / 3;
    results.push({ name, ok: lum >= lo && lum <= hi, kind: 'path', index: undefined, got: v.map((x) => +x.toFixed(4)), expect: { range: [lo, hi] } });
  };
  probe('furnace: white diffuse ball ~1', 3, { rough: 1 }, '#ffffff', 0.9, 1.03);
  probe('furnace: mirror ball ~1', 3, { rough: 0.02, metal: 1 }, '#ffffff', 0.96, 1.03);
  probe('furnace: clear glass ball ~1', 3, { rough: 0, glass: 1, ior: 1.5 }, '#ffffff', 0.95, 1.03);
  probe('furnace: rough metal ball <= 1', 3, { rough: 0.6, metal: 1 }, '#ffffff', 0.8, 1.03);
  probe('glowing ball gives its glow (dark world)', 2, { rough: 1, glow: 2 }, '#ffffff', 1.95, 2.1);
  // The caustic map's energy: a flat sheet of "glass" that bends nothing (IOR 1) under a sun straight overhead. Every
  // photon goes straight through it, so the map under the sheet must equal plain sunlight, 3 x (1, 0.93, 0.84).
  {
    const k2 = { light: u.uLightDir.value.clone(), floor: u.uFloorOn.value, floorY: u.uFloorY.value, cos: u.uSunCos.value };
    u.uLightDir.value.set(0, 1, 0); u.uFloorOn.value = 1; u.uFloorY.value = 0; u.uEnv.value = 0; u.uSunPower.value = 1;
    u.uSunCos.value = Math.cos((0.5 * Math.PI) / 180);
    view.setParts([P('box', { size: [0.6, 0.04, 0.6], pos: [0, 0.6, 0], color: '#ffffff', mat: Object.assign(defaultMat(), { glass: 1, ior: 1, rough: 0 }) })]);
    for (let i = 0; i < 24; i++) view.causticStep(3);
    const e = view.causticProbe(0, 0, 8), want = [3, 2.79, 2.52];
    results.push({ name: 'caustic map: light through a flat sheet = plain sunlight', ok: view.causticOn && e.every((v, i) => Math.abs(v / want[i] - 1) < 0.08),
      kind: 'caustic', got: e.map((x) => +x.toFixed(3)), expect: { kind: 'within 8% of 3, 2.79, 2.52' } });
    u.uLightDir.value.copy(k2.light); u.uFloorOn.value = k2.floor; u.uFloorY.value = k2.floorY; u.uSunCos.value = k2.cos;
  }
  u.uEnv.value = keep.env; u.uSunPower.value = keep.sun; u.uSkyPower.value = keep.sky;
  pu.uBounces.value = keep.bounces; pu.uClampLum.value = keep.clampL; pu.uAperture.value = keep.ap;

  view.uniforms.uPixEps.value = saved.eps;
  view.uniforms.uFloorOn.value = saved.floor;
  view.uniforms.uFloorY.value = saved.floorY;
  view.setParts(saved.parts);
  const failed = results.filter((r) => !r.ok);
  return { pass: failed.length === 0, total: results.length, failed: failed.length, results };
}

// ---------- speed test ----------
function rng(seed) { let s = seed >>> 0; return () => ((s = (s * 1664525 + 1013904223) >>> 0) / 4294967296); }

export function benchParts(n, seed = 7) {
  const r = rng(seed);
  const types = ['sphere', 'box', 'cylinder', 'capsule', 'torus', 'cone', 'ellipsoid'];
  const parts = [];
  const spread = 0.6 + Math.sqrt(n) * 0.18;
  for (let i = 0; i < n; i++) {
    const type = types[Math.floor(r() * types.length)];
    const s = 0.08 + r() * 0.22;
    const u = r();
    parts.push(makePart(type, {
      pos: [(r() - 0.5) * 2 * spread, 0.1 + r() * spread, (r() - 0.5) * 2 * spread],
      rot: [r() * 180, r() * 180, r() * 180],
      size: [s, s * (0.6 + r()), s * (0.5 + r() * 0.5)],
      op: i === 0 ? 'add' : u < 0.8 ? 'add' : u < 0.95 ? 'subtract' : 'paint',
      blend: 0.02 + r() * 0.1,
      style: ['smooth', 'smooth', 'smoother', 'round'][Math.floor(r() * 4)],
    }));
  }
  return parts;
}

// setRes(q) switches the canvas to the resolution the app uses for that quality (draft = half).
export function runBench(view, sizes = [20, 100, 300], frames = 12, setRes = () => {}) {
  const saved = view.parts;
  const cam = view.camera;
  const camSaved = { pos: cam.position.clone(), quat: cam.quaternion.clone() };
  const out = [];
  for (const n of sizes) {
    const parts = benchParts(n);
    view.setParts(parts);
    const b = view.uniforms.uBound.value;
    const row = { parts: n };
    for (const q of ['draft', 'final']) {
      setRes(q);
      row[q + 'Px'] = view.uniforms.uRes.value.toArray();
      view.render(q); view.sync();               // warm up
      const t0 = performance.now();
      for (let f = 0; f < frames; f++) {
        const a = (f / frames) * Math.PI * 2;
        const R = b.w * 2.2 + 0.5;
        cam.position.set(b.x + Math.sin(a) * R, b.y + R * 0.5, b.z + Math.cos(a) * R);
        cam.lookAt(b.x, b.y, b.z);
        view.render(q);
        view.sync();
      }
      row[q + 'Ms'] = +((performance.now() - t0) / frames).toFixed(1);
    }
    setRes('final');                             // one path-traced sample for every pixel, full resolution
    view.ptReset(); view.ptStep(); view.sync();
    const t1 = performance.now();
    for (let f = 0; f < frames; f++) view.ptStep();
    view.sync();
    row.ptMs = +((performance.now() - t1) / frames).toFixed(1);
    out.push(row);
  }
  cam.position.copy(camSaved.pos);
  cam.quaternion.copy(camSaved.quat);
  view.setParts(saved);
  return out;
}
