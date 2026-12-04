// Chimera modeler: wire outlines of a part's own primitive ("ghosts"). The selected part shows its true shape even
// when it is buried in a blend or is a cutter you can't otherwise see. Lines are in the part's local space.
import * as THREE from '../vendor/three/three.module.js';

const TAU = Math.PI * 2;

export function ghostGeometry(part) {
  const s = part.size;
  const pts = [];
  const curve = (fn, a0, a1, seg) => {
    for (let i = 0; i < seg; i++) {
      const u0 = a0 + ((a1 - a0) * i) / seg, u1 = a0 + ((a1 - a0) * (i + 1)) / seg;
      pts.push(...fn(u0), ...fn(u1));
    }
  };
  const ring = (fn) => curve(fn, 0, TAU, 64);
  const line = (a, b) => pts.push(...a, ...b);
  const C = Math.cos, S = Math.sin;

  switch (part.type) {
    case 'sphere': {
      const r = s[0];
      ring((a) => [r * C(a), 0, r * S(a)]); ring((a) => [r * C(a), r * S(a), 0]); ring((a) => [0, r * C(a), r * S(a)]);
      break;
    }
    case 'ellipsoid': {
      const [x, y, z] = s;
      ring((a) => [x * C(a), 0, z * S(a)]); ring((a) => [x * C(a), y * S(a), 0]); ring((a) => [0, y * C(a), z * S(a)]);
      break;
    }
    case 'box': {
      const [x, y, z] = s;
      const v = [];
      for (const i of [-1, 1]) for (const j of [-1, 1]) for (const k of [-1, 1]) v.push([i * x, j * y, k * z]);
      for (let a = 0; a < 8; a++) for (let b = a + 1; b < 8; b++) {
        const d = [0, 1, 2].filter((q) => v[a][q] !== v[b][q]).length;
        if (d === 1) line(v[a], v[b]);
      }
      break;
    }
    case 'cylinder': {
      const [r, h] = s;
      ring((a) => [r * C(a), h, r * S(a)]); ring((a) => [r * C(a), -h, r * S(a)]);
      for (let q = 0; q < 4; q++) { const a = (q * TAU) / 4; line([r * C(a), -h, r * S(a)], [r * C(a), h, r * S(a)]); }
      break;
    }
    case 'capsule': {
      const [r, h] = s;
      ring((a) => [r * C(a), h, r * S(a)]); ring((a) => [r * C(a), -h, r * S(a)]);
      for (let q = 0; q < 4; q++) { const a = (q * TAU) / 4; line([r * C(a), -h, r * S(a)], [r * C(a), h, r * S(a)]); }
      curve((a) => [r * C(a), h + r * S(a), 0], 0, Math.PI, 24); curve((a) => [r * C(a), -h - r * S(a), 0], 0, Math.PI, 24);
      curve((a) => [0, h + r * S(a), r * C(a)], 0, Math.PI, 24); curve((a) => [0, -h - r * S(a), r * C(a)], 0, Math.PI, 24);
      break;
    }
    case 'torus': {
      const [R, r] = s;
      ring((a) => [(R + r) * C(a), 0, (R + r) * S(a)]); ring((a) => [Math.max(R - r, 0) * C(a), 0, Math.max(R - r, 0) * S(a)]);
      ring((a) => [R * C(a), r, R * S(a)]); ring((a) => [R * C(a), -r, R * S(a)]);
      break;
    }
    case 'cone': {
      const [r1, h, r2] = s;
      ring((a) => [r1 * C(a), -h, r1 * S(a)]);
      if (r2 > 1e-4) ring((a) => [r2 * C(a), h, r2 * S(a)]);
      for (let q = 0; q < 4; q++) { const a = (q * TAU) / 4; line([r1 * C(a), -h, r1 * S(a)], [r2 * C(a), h, r2 * S(a)]); }
      break;
    }
  }
  const g = new THREE.BufferGeometry();
  g.setAttribute('position', new THREE.Float32BufferAttribute(pts, 3));
  return g;
}

export function ghostMaterial(color, opacity) {
  return new THREE.LineBasicMaterial({ color, transparent: true, opacity, depthTest: false, depthWrite: false });
}
