// node modeler/tests/pack-test.mjs : checks the texture packing against three.js's own transforms, and that the
// scene bound really contains every part. Runs without a browser.
import * as THREE from '../web/vendor/three/three.module.js';
import { packParts, TEXELS } from '../web/js/renderer.js';
import { makePart, sceneBound, boundRadius, TYPES, OPS, STYLES, STYLE_INFO } from '../web/js/scene.js';

let fails = 0;
const ok = (cond, msg) => { if (!cond) { fails++; console.log('FAIL', msg); } };
let seed = 11; const r = () => ((seed = (seed * 1664525 + 1013904223) >>> 0) / 4294967296);

// 1. world -> local through the packed rows equals three.js worldToLocal, for random rotations
const parts = [];
for (let i = 0; i < 50; i++) parts.push(makePart(TYPES[i % 7], {
  mat: { rough: r(), metal: r() < 0.5 ? 0 : 1, glass: r(), ior: 1 + r() * 1.5, coat: r(), glow: r() * 3 },
  pos: [r() * 4 - 2, r() * 2, r() * 4 - 2], rot: [r() * 360 - 180, r() * 360 - 180, r() * 360 - 180],
  op: OPS[i % 4], style: STYLES[i % 5], blend: r() * 0.2, mirror: [i % 3 === 0, false, i % 5 === 0], hidden: i === 7,
}));
const data = new Float32Array(1024 * TEXELS * 4);
const rows = packParts(parts, data);
ok(rows.length === 49 && !rows.includes(7), 'hidden part skipped, rows map back to parts');
let maxErr = 0;
rows.forEach((pi, row) => {
  const p = parts[pi], o = row * TEXELS * 4;
  const obj = new THREE.Object3D();
  obj.position.fromArray(p.pos);
  obj.rotation.set(...p.rot.map((d) => d * Math.PI / 180), 'XYZ');
  obj.updateMatrixWorld();
  for (let k = 0; k < 5; k++) {
    const w = new THREE.Vector3(r() * 6 - 3, r() * 6 - 3, r() * 6 - 3);
    const ref = obj.worldToLocal(w.clone());
    const v = w.clone().sub(new THREE.Vector3(data[o], data[o + 1], data[o + 2]));
    const q = [0, 1, 2].map((j) => data[o + 8 + 4 * j] * v.x + data[o + 9 + 4 * j] * v.y + data[o + 10 + 4 * j] * v.z);
    maxErr = Math.max(maxErr, Math.abs(q[0] - ref.x), Math.abs(q[1] - ref.y), Math.abs(q[2] - ref.z));
  }
  const code = data[o + 4];
  ok((code & 7) === TYPES.indexOf(p.type) && ((code >> 3) & 7) === OPS.indexOf(p.op) && ((code >> 6) & 7) === STYLES.indexOf(p.style), `code row ${row}`);
  const mir = (p.mirror[0] ? 1 : 0) | (p.mirror[1] ? 2 : 0) | (p.mirror[2] ? 4 : 0);
  ok(data[o + 3] === mir, `mirror bits row ${row}`);
  const zone = p.op === 'paint' ? p.blend : p.blend * STYLE_INFO[p.style].zone;
  const mt = p.mat;
  ok(data[o + 23] === Math.fround(mt.coat) && data[o + 27] === Math.fround(mt.rough) && data[o + 28] === Math.fround(mt.metal) &&
     data[o + 29] === Math.fround(mt.glass) && data[o + 30] === Math.fround(mt.ior) && data[o + 31] === Math.fround(mt.glow), `material row ${row}`);
  ok(Math.abs(data[o + 5] - zone) < 1e-6 && Math.abs(data[o + 6] - boundRadius(p)) < 1e-5 && Math.abs(data[o + 7] - p.blend) < 1e-6, `zone/bound/k row ${row}`);
});
ok(maxErr < 1e-5, `world->local max error ${maxErr}`);
console.log('world->local max error', maxErr.toExponential(2));

// 2. the bound sphere contains every point of every add part (sampled on the bounding sphere of each part, incl. mirrors)
const b = sceneBound(parts);
for (const p of parts) {
  if (p.hidden || p.op !== 'add') continue;
  const cs = [p.pos];
  if (p.mirror[0]) cs.push([-p.pos[0], p.pos[1], p.pos[2]]);
  if (p.mirror[2]) cs.slice().forEach((c) => cs.push([c[0], c[1], -c[2]]));
  for (const c of cs) {
    const d = Math.hypot(c[0] - b[0], c[1] - b[1], c[2] - b[2]) + boundRadius(p);
    ok(d <= b[3] + 1e-9, `bound misses part ${p.id} (${d.toFixed(3)} > ${b[3].toFixed(3)})`);
  }
}
console.log(fails ? `${fails} FAILED` : 'pack-test: all passed');
process.exit(fails ? 1 : 0);
