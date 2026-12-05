// Chimera modeler: the viewport. A three.js renderer whose background quad is the SDF ray marcher. It writes depth,
// so ordinary three.js objects (the move/rotate handles now, meshes later) sit in the same space.
import * as THREE from '../vendor/three/three.module.js';
import { VERT, FRAG, PT_FRAG, DISPLAY_FRAG, PHOTON_VERT, PHOTON_FRAG } from './shader.js';
import { TYPES, OPS, STYLES, STYLE_INFO, ENVS, boundRadius, sceneBound, hexToLinear } from './scene.js';

export const MAXP = 1024;     // rows in the part texture
const BAND_PIXELS = 120000;   // path-trace pixels per GPU job
const PHOTON_CHUNK = 36864;   // photons per GPU job
export const TEXELS = 8;      // texels per row (layout in shader.js)
const D2R = Math.PI / 180;

// Objects: each object's parts are packed together (objects in order of first appearance, parts in list order inside
// them); the first part of each object after the first gets 512 in its code, where the shader starts a new object.
export function objectOrder(parts) {
  const first = new Map();
  parts.forEach((p, i) => { if (!p.hidden && !first.has(p.group || '')) first.set(p.group || '', i); });
  return parts.map((p, i) => i).filter((i) => !parts[i].hidden)
    .sort((a, b) => (first.get(parts[a].group || '') - first.get(parts[b].group || '')) || a - b);
}
// Writes the visible parts into the float array, one row each. Returns rows[r] = index into parts.
export function packParts(parts, out) {
  const rows = [];
  const m = new THREE.Matrix4();
  const e = new THREE.Euler();
  for (const i of objectOrder(parts)) {
    if (rows.length >= MAXP) break;
    const p = parts[i];
    const startsObject = rows.length > 0 && (parts[rows[rows.length - 1]].group || '') !== (p.group || '');
    const o = rows.length * TEXELS * 4;
    const type = TYPES.indexOf(p.type), op = OPS.indexOf(p.op), st = STYLES.indexOf(p.style);
    if (type < 0 || op < 0 || st < 0) throw new Error(`bad part ${p.id}: ${p.type}/${p.op}/${p.style}`);
    const k = Math.max(p.blend, 0);
    const zone = p.op === 'paint' ? k : k * STYLE_INFO[p.style].zone;
    out[o + 0] = p.pos[0]; out[o + 1] = p.pos[1]; out[o + 2] = p.pos[2];
    out[o + 3] = (p.mirror[0] ? 1 : 0) | (p.mirror[1] ? 2 : 0) | (p.mirror[2] ? 4 : 0);
    out[o + 4] = type | (op << 3) | (st << 6) | (startsObject ? 512 : 0); out[o + 5] = zone; out[o + 6] = boundRadius(p); out[o + 7] = k;
    // The shader needs world -> local: q = R^T (p - pos). Rows of R^T are the columns of R.
    // three.js stores matrices column-major, so column c of R is elements[4c .. 4c+2].
    e.set(p.rot[0] * D2R, p.rot[1] * D2R, p.rot[2] * D2R, 'XYZ');
    m.makeRotationFromEuler(e);
    const me = m.elements;
    out[o + 8] = me[0]; out[o + 9] = me[1]; out[o + 10] = me[2]; out[o + 11] = p.round || 0;
    const wv = p.mat || {};
    out[o + 12] = me[4]; out[o + 13] = me[5]; out[o + 14] = me[6]; out[o + 15] = wv.waves ?? 0;
    out[o + 16] = me[8]; out[o + 17] = me[9]; out[o + 18] = me[10]; out[o + 19] = wv.waveSize ?? 1;
    const mt = p.mat || {};
    out[o + 20] = p.size[0]; out[o + 21] = p.size[1]; out[o + 22] = p.size[2]; out[o + 23] = mt.coat ?? 0;
    const c = hexToLinear(p.color);
    out[o + 24] = c[0]; out[o + 25] = c[1]; out[o + 26] = c[2]; out[o + 27] = mt.rough ?? 0.4;
    out[o + 28] = mt.metal ?? 0; out[o + 29] = mt.glass ?? 0; out[o + 30] = mt.ior ?? 1.5; out[o + 31] = mt.glow ?? 0;
    rows.push(i);
  }
  return rows;
}

export const QUALITY = {
  draft: { steps: 110, shadow: 24, ao: 3, stepScale: 0.9 },
  final: { steps: 220, shadow: 64, ao: 6, stepScale: 0.9 },
  pick:  { steps: 400, shadow: 0, ao: 0, stepScale: 0.9 },
};

export class SDFView {
  constructor(canvas) {
    this.canvas = canvas;
    this.gl = new THREE.WebGLRenderer({ canvas, antialias: false, powerPreference: 'high-performance' });
    this.gl.setClearColor(0x000000, 1);
    this.camera = new THREE.PerspectiveCamera(40, 1, 0.05, 500);
    this.scene = new THREE.Scene();

    this.data = new Float32Array(MAXP * TEXELS * 4);
    this.tex = new THREE.DataTexture(this.data, TEXELS, MAXP, THREE.RGBAFormat, THREE.FloatType);
    this.tex.minFilter = THREE.NearestFilter;
    this.tex.magFilter = THREE.NearestFilter;
    this.tex.generateMipmaps = false;
    this.tex.needsUpdate = true;

    const U = (value) => ({ value });
    this.uniforms = {
      uParts: U(this.tex), uCount: U(0),
      uCamPos: U(new THREE.Vector3()), uInvProj: U(new THREE.Matrix4()), uCamWorld: U(new THREE.Matrix4()),
      uViewProj: U(new THREE.Matrix4()), uRes: U(new THREE.Vector2(1, 1)), uPixEps: U(0.001),
      uMaxSteps: U(QUALITY.final.steps), uShadowSteps: U(QUALITY.final.shadow), uAOSamples: U(QUALITY.final.ao),
      uStepScale: U(0.9), uBound: U(new THREE.Vector4(0, 0, 0, 0)), uFloorY: U(0), uFloorOn: U(1),
      uLightDir: U(new THREE.Vector3(0.5, 0.8, 0.4)), uBgLevel: U(1),
      uEnv: U(0), uSunCos: U(Math.cos(2.5 * D2R)), uSunPower: U(1), uSkyPower: U(1), uExposure: U(1),
      uCaustic: U(null), uRecv: U(new THREE.Vector4(0, 0, 1, 0)), uCausticScale: U(0),
      uFloorCol: U(new THREE.Vector3(0.09, 0.093, 0.1)), uGridOn: U(1),
      uMode: U(0), uPickNdc: U(new THREE.Vector2()), uPickRo: U(new THREE.Vector3()), uPickRd: U(new THREE.Vector3(0, -1, 0)),
    };
    this.material = new THREE.RawShaderMaterial({
      glslVersion: THREE.GLSL3, vertexShader: VERT, fragmentShader: FRAG, uniforms: this.uniforms,
      depthTest: true, depthWrite: true,
    });
    const geo = new THREE.PlaneGeometry(2, 2);
    this.quad = new THREE.Mesh(geo, this.material);
    this.quad.frustumCulled = false;
    this.quad.renderOrder = -1000;
    this.scene.add(this.quad);

    // Picking: the same shader, one pixel, into a float target: (part row | -1 sky | -2 floor, hit x, y, z).
    // It shares every uniform object except the mode, so it always sees the same scene.
    this.pickUniforms = Object.assign({}, this.uniforms, { uMode: U(1), uMaxSteps: U(QUALITY.pick.steps), uShadowSteps: U(0), uAOSamples: U(0) });
    this.pickMaterial = new THREE.RawShaderMaterial({
      glslVersion: THREE.GLSL3, vertexShader: VERT, fragmentShader: FRAG, uniforms: this.pickUniforms,
    });
    this.pickScene = new THREE.Scene();
    const pq = new THREE.Mesh(geo, this.pickMaterial);
    pq.frustumCulled = false;
    this.pickScene.add(pq);
    this.pickTarget = new THREE.WebGLRenderTarget(1, 1, {
      type: THREE.FloatType, format: THREE.RGBAFormat, minFilter: THREE.NearestFilter, magFilter: THREE.NearestFilter, depthBuffer: true,
    });
    this.pickBuf = new Float32Array(4);

    // The path tracer: one light path per pixel per pass, summed into float targets that take turns (ping-pong).
    this.ptUniforms = Object.assign({}, this.uniforms, {
      uMode: U(0), uAccum: U(null), uFrame: U(0), uBounces: U(6), uAperture: U(0), uFocus: U(3), uClampLum: U(20), uAbsorb: U(1),
    });
    this.ptMaterial = new THREE.RawShaderMaterial({
      glslVersion: THREE.GLSL3, vertexShader: VERT, fragmentShader: PT_FRAG, uniforms: this.ptUniforms, depthTest: false, depthWrite: false,
    });
    this.ptScene = new THREE.Scene();
    const ptq = new THREE.Mesh(geo, this.ptMaterial);
    ptq.frustumCulled = false;
    this.ptScene.add(ptq);
    this.dispUniforms = Object.assign({}, this.uniforms, { uAccum: U(null), uInvSamples: U(1) });
    this.dispMaterial = new THREE.RawShaderMaterial({
      glslVersion: THREE.GLSL3, vertexShader: VERT, fragmentShader: DISPLAY_FRAG, uniforms: this.dispUniforms, depthTest: false, depthWrite: false,
    });
    this.dispQuad = new THREE.Mesh(geo, this.dispMaterial);
    this.dispQuad.frustumCulled = false;
    this.dispQuad.renderOrder = -1000;
    this.dispQuad.visible = false;
    this.scene.add(this.dispQuad);
    // Caustics: photons from the sun splatted into a floor map (see PHOTON_VERT in shader.js)
    this.causticRes = 1024;
    this.causticRT = new THREE.WebGLRenderTarget(this.causticRes, this.causticRes, {
      type: THREE.HalfFloatType, format: THREE.RGBAFormat, minFilter: THREE.LinearFilter, magFilter: THREE.LinearFilter, depthBuffer: false,
    });
    this.uniforms.uCaustic.value = this.causticRT.texture;
    this.photonGrid = 384;                                   // 147,456 photons per pass
    const pg = new THREE.BufferGeometry();
    pg.setAttribute('position', new THREE.BufferAttribute(new Float32Array(this.photonGrid * this.photonGrid * 3), 3));
    this.photonUniforms = Object.assign({}, this.uniforms, {
      uCaustic: U(null),                                     // never read the map while drawing into it
      uGrid: U(this.photonGrid), uPass: U(0), uLaunch: U(new THREE.Vector4()), uPointSize: U(4), uTexelW: U(0.01),
    });
    this.photonMaterial = new THREE.RawShaderMaterial({
      glslVersion: THREE.GLSL3, vertexShader: PHOTON_VERT, fragmentShader: PHOTON_FRAG, uniforms: this.photonUniforms,
      depthTest: false, depthWrite: false, transparent: true,
      blending: THREE.CustomBlending, blendEquation: THREE.AddEquation, blendSrc: THREE.OneFactor, blendDst: THREE.OneFactor,
    });
    const photons = new THREE.Points(pg, this.photonMaterial);
    photons.frustumCulled = false;
    this.photonScene = new THREE.Scene();
    this.photonScene.add(photons);
    this.causticOn = false;
    this.causticPasses = 0;

    this.acc = null;
    this.accSize = [0, 0];
    this.ptFrame = 0;
    this.ptLatest = null;

    this.rows = [];
    this.parts = [];
    this.pixelRatio = 1;
    this.cssSize = [1, 1];
    this.lost = false;                // the browser reset the graphics: nothing draws until the page reloads
    canvas.addEventListener('webglcontextlost', (e) => { e.preventDefault(); this.lost = true; if (this.onLost) this.onLost(); });
    this._v2 = new THREE.Vector2();
  }

  setSize(w, h, pixelRatio) {
    w = Math.max(1, Math.floor(w)); h = Math.max(1, Math.floor(h));
    if (w === this.cssSize[0] && h === this.cssSize[1] && pixelRatio === this.pixelRatio) return;
    this.cssSize = [w, h];
    this.pixelRatio = pixelRatio;
    this.gl.setPixelRatio(pixelRatio);
    this.gl.setSize(w, h, false);
    this.camera.aspect = w / h;
    this.camera.updateProjectionMatrix();
    this.gl.getDrawingBufferSize(this._v2);
    this.uniforms.uRes.value.copy(this._v2);
    this.uniforms.uPixEps.value = (2 * Math.tan((this.camera.fov * D2R) / 2)) / this._v2.y;
  }

  setParts(parts) {
    this.parts = parts;
    this.rows = packParts(parts, this.data);
    this.uniforms.uCount.value = this.rows.length;
    this.tex.needsUpdate = true;
    const b = sceneBound(parts);
    this.uniforms.uBound.value.set(b[0], b[1], b[2], b[3]);
    this._causticSetup();
  }

  // ---------------------------------------------------------------- caustics
  // Only worth running when something can focus sunlight: glass, or a mirror-like metal.
  _causticSetup() {
    const u = this.uniforms;
    const focuses = this.parts.some((p) => !p.hidden && p.op !== 'subtract' && p.mat && (p.mat.glass > 0 || (p.mat.metal > 0.5 && p.mat.rough < 0.2)));
    const b = u.uBound.value;
    this.causticOn = focuses && b.w > 0 && u.uFloorOn.value === 1 && u.uSunPower.value > 0 && u.uEnv.value !== 3;
    const sd = u.uLightDir.value.clone().normalize();
    const reach = 1 / Math.max(sd.y / Math.max(Math.hypot(sd.x, sd.z), 1e-3), 0.3);   // light lands further away when the sun is low
    const half = Math.max(0.5, b.w * (1 + reach));
    u.uRecv.value.set(b.x, b.z, half, this.causticOn ? 1 : 0);
    this.photonUniforms.uLaunch.value.set(b.x, b.y, b.z, b.w * 1.05);
    this.photonUniforms.uTexelW.value = (2 * half) / this.causticRes;
    this.causticReset();
  }
  causticReset() {
    this.causticPasses = 0;
    this.uniforms.uCausticScale.value = 0;
    const old = new THREE.Color(), oldA = this.gl.getClearAlpha();
    this.gl.getClearColor(old);
    this.gl.setRenderTarget(this.causticRT);
    this.gl.setClearColor(0x000000, 0);
    this.gl.clear(true, false, false);
    this.gl.setRenderTarget(null);
    this.gl.setClearColor(old, oldA);
  }
  // one more pass of photons; pointSize in map texels (big = smooth but blurry, for while things move)
  causticStep(pointSize = 3) {
    if (!this.causticOn) return;
    this.photonUniforms.uPass.value = this.causticPasses;
    this.photonUniforms.uPointSize.value = pointSize;
    const auto = this.gl.autoClear;
    this.gl.autoClear = false;
    this.gl.setRenderTarget(this.causticRT);
    const geo = this.photonScene.children[0].geometry, total = this.photonGrid * this.photonGrid;
    for (let start = 0; start < total; start += PHOTON_CHUNK) {   // in chunks, for the same watchdog reason as ptStep
      geo.setDrawRange(start, Math.min(PHOTON_CHUNK, total - start));
      this.gl.render(this.photonScene, this.camera);
      this.gl.getContext().flush();
    }
    geo.setDrawRange(0, Infinity);
    this.gl.setRenderTarget(null);
    this.gl.autoClear = auto;
    this.causticPasses++;
    this.uniforms.uCausticScale.value = 1 / this.causticPasses;
  }
  // the caustic map's average irradiance over a small square of floor around (x, z) (the self-test's energy check)
  causticProbe(x, z, halfTexels = 6) {
    const r = this.uniforms.uRecv.value, n = this.causticRes;
    const cx = Math.round(((x - r.x) / (2 * r.z) + 0.5) * n), cz = Math.round(((z - r.y) / (2 * r.z) + 0.5) * n);
    const w = halfTexels * 2 + 1;
    const buf = new Uint16Array(w * w * 4);
    this.gl.readRenderTargetPixels(this.causticRT, cx - halfTexels, cz - halfTexels, w, w, buf);
    const sum = [0, 0, 0];
    for (let i = 0; i < w * w; i++) for (let c = 0; c < 3; c++) sum[c] += THREE.DataUtils.fromHalfFloat(buf[i * 4 + c]);
    return sum.map((v) => (v / (w * w)) * this.uniforms.uCausticScale.value);
  }

  setSettings(s) {
    const u = this.uniforms;
    u.uFloorOn.value = s.floor ? 1 : 0;
    u.uFloorY.value = s.floorY;
    const az = s.lightAz * D2R, el = s.lightEl * D2R;
    u.uLightDir.value.set(Math.cos(el) * Math.sin(az), Math.sin(el), Math.cos(el) * Math.cos(az));
    u.uBgLevel.value = s.bg;
    u.uFloorCol.value.fromArray(hexToLinear(s.floorColor || '#54565a'));
    u.uGridOn.value = s.grid === false ? 0 : 1;
    u.uEnv.value = Math.max(0, ENVS.indexOf(s.env));
    u.uSunCos.value = Math.cos(Math.max(0.05, s.sunSize) * D2R);
    u.uSunPower.value = s.sunPower;
    u.uSkyPower.value = s.skyPower;
    u.uExposure.value = s.exposure;
    this.ptUniforms.uBounces.value = s.bounces;
    this.ptUniforms.uAperture.value = s.aperture;
    this.shadows = !!s.shadows;
    this.ao = !!s.ao;
    this._causticSetup();
  }

  // ---------------------------------------------------------------- path tracing
  _makeAcc(w, h) {
    const opt = { type: THREE.FloatType, format: THREE.RGBAFormat, minFilter: THREE.NearestFilter, magFilter: THREE.NearestFilter, depthBuffer: false };
    return [new THREE.WebGLRenderTarget(w, h, opt), new THREE.WebGLRenderTarget(w, h, opt)];
  }
  ptReset() { this.ptFrame = 0; }
  // one more sample for every pixel
  ptStep() {
    const r = this.uniforms.uRes.value;
    if (!this.acc || this.accSize[0] !== r.x || this.accSize[1] !== r.y) {
      if (this.acc) this.acc.forEach((t) => t.dispose());
      this.acc = this._makeAcc(r.x, r.y);
      this.accSize = [r.x, r.y];
      this.ptFrame = 0;
    }
    this.updateCamera();
    const src = this.acc[this.ptFrame % 2], dst = this.acc[(this.ptFrame + 1) % 2];
    this.ptUniforms.uMode.value = 0;
    this.ptUniforms.uAccum.value = src.texture;
    this.ptUniforms.uFrame.value = this.ptFrame;
    // In bands, each sent to the GPU on its own (flush): one long GPU job trips the browser's watchdog, which resets
    // the graphics, and after a few resets Chrome turns WebGL off for every site until it is restarted (2026-12-04).
    const gl = this.gl.getContext(), w = r.x, h = r.y;
    const rows = Math.max(16, Math.floor(BAND_PIXELS / w));
    const auto = this.gl.autoClear;
    this.gl.autoClear = false;
    dst.scissorTest = true;
    for (let y = 0; y < h; y += rows) {
      dst.scissor.set(0, y, w, Math.min(rows, h - y));
      this.gl.setRenderTarget(dst);
      this.gl.render(this.ptScene, this.camera);
      gl.flush();
    }
    dst.scissorTest = false;
    this.gl.autoClear = auto;
    this.gl.setRenderTarget(null);
    this.ptFrame++;
    this.ptLatest = dst;
  }
  // show the average so far (plus the handles and outlines on top)
  ptDisplay(overlays = true) {
    if (!this.ptLatest || this.ptFrame === 0) return;
    this.dispUniforms.uAccum.value = this.ptLatest.texture;
    this.dispUniforms.uInvSamples.value = 1 / this.ptFrame;
    const hidden = [];
    if (!overlays) this.scene.children.forEach((c) => { if (c !== this.dispQuad && c.visible) { c.visible = false; hidden.push(c); } });
    this.quad.visible = false;
    this.dispQuad.visible = true;
    this.updateCamera();
    this.gl.setRenderTarget(null);
    this.gl.render(this.scene, this.camera);
    this.quad.visible = true;
    this.dispQuad.visible = false;
    hidden.forEach((c) => { c.visible = true; });
  }
  // average radiance along ONE fixed ray over many samples (the self-test's furnace checks)
  ptProbe(ro, rd, samples) {
    const acc = this._makeAcc(1, 1);
    const u = this.ptUniforms;
    u.uMode.value = 2;
    u.uPickRo.value.set(ro[0], ro[1], ro[2]);
    u.uPickRd.value.set(rd[0], rd[1], rd[2]);
    for (let f = 0; f < samples; f++) {
      u.uAccum.value = acc[f % 2].texture;
      u.uFrame.value = f;
      this.gl.setRenderTarget(acc[(f + 1) % 2]);
      this.gl.render(this.ptScene, this.camera);
    }
    this.gl.setRenderTarget(null);
    const buf = new Float32Array(4);
    this.gl.readRenderTargetPixels(acc[samples % 2], 0, 0, 1, 1, buf);
    acc.forEach((t) => t.dispose());
    u.uMode.value = 0;
    return [buf[0] / buf[3], buf[1] / buf[3], buf[2] / buf[3]];
  }

  updateCamera() {
    const c = this.camera, u = this.uniforms;
    c.updateMatrixWorld();
    c.getWorldPosition(u.uCamPos.value);
    u.uInvProj.value.copy(c.projectionMatrixInverse);
    u.uCamWorld.value.copy(c.matrixWorld);
    u.uViewProj.value.multiplyMatrices(c.projectionMatrix, c.matrixWorldInverse);
  }

  _quality(quality) {
    const q = QUALITY[quality], u = this.uniforms;
    u.uMaxSteps.value = q.steps;
    u.uShadowSteps.value = this.shadows ? q.shadow : 0;
    u.uAOSamples.value = this.ao ? q.ao : 0;
    u.uStepScale.value = q.stepScale;
  }

  // The finished picture (path-traced average, or the studio view), drawn into an off-screen 8-bit target and read
  // back as pixels. It never touches the on-screen canvas, whose contents a hidden tab can hand back empty.
  capture(path) {
    const r = this.uniforms.uRes.value, w = r.x, h = r.y;
    const rt = new THREE.WebGLRenderTarget(w, h, { type: THREE.UnsignedByteType, format: THREE.RGBAFormat, depthBuffer: true });
    const hidden = [];
    this.scene.children.forEach((c) => { if (c !== this.quad && c !== this.dispQuad && c.visible) { c.visible = false; hidden.push(c); } });
    if (path && this.ptLatest && this.ptFrame > 0) {
      this.dispUniforms.uAccum.value = this.ptLatest.texture;
      this.dispUniforms.uInvSamples.value = 1 / this.ptFrame;
      this.quad.visible = false;
      this.dispQuad.visible = true;
    } else {
      this._quality('final');
    }
    this.updateCamera();
    this.gl.setRenderTarget(rt);
    this.gl.render(this.scene, this.camera);
    this.gl.setRenderTarget(null);
    const px = new Uint8Array(w * h * 4);
    this.gl.readRenderTargetPixels(rt, 0, 0, w, h, px);
    rt.dispose();
    this.quad.visible = true;
    this.dispQuad.visible = false;
    hidden.forEach((c) => { c.visible = true; });
    return { w, h, px };
  }

  render(quality = 'final', overlays = true) {
    this._quality(quality);
    this.updateCamera();
    this.gl.setRenderTarget(null);
    const hidden = [];
    if (!overlays) this.scene.children.forEach((c) => { if (c !== this.quad && c.visible) { c.visible = false; hidden.push(c); } });
    this.gl.render(this.scene, this.camera);
    hidden.forEach((c) => { c.visible = true; });
  }

  _pick() {
    this.updateCamera();
    this.gl.setRenderTarget(this.pickTarget);
    this.gl.render(this.pickScene, this.camera);
    this.gl.setRenderTarget(null);
    this.gl.readRenderTargetPixels(this.pickTarget, 0, 0, 1, 1, this.pickBuf);
    const b = this.pickBuf;
    const code = Math.round(b[0]);
    const point = new THREE.Vector3(b[1], b[2], b[3]);
    if (code >= 0) return { kind: 'part', row: code, index: this.rows[code], point };
    if (code === -2) return { kind: 'floor', point };
    return { kind: 'none', point: null };
  }

  // ndc: -1..1 in both axes, y up
  pickNdc(x, y) {
    this.pickUniforms.uMode.value = 1;
    this.pickUniforms.uPickNdc.value.set(x, y);
    return this._pick();
  }

  pickRay(ro, rd) {
    this.pickUniforms.uMode.value = 2;
    this.pickUniforms.uPickRo.value.set(ro[0], ro[1], ro[2]);
    this.pickUniforms.uPickRd.value.set(rd[0], rd[1], rd[2]);
    return this._pick();
  }

  gpuName() {
    const gl = this.gl.getContext();
    const ext = gl.getExtension('WEBGL_debug_renderer_info');
    return ext ? gl.getParameter(ext.UNMASKED_RENDERER_WEBGL) : gl.getParameter(gl.RENDERER);
  }

  // blocks until the GPU has finished everything queued (used by the speed test)
  sync() {
    const gl = this.gl.getContext();
    const px = new Uint8Array(4);
    gl.readPixels(0, 0, 1, 1, gl.RGBA, gl.UNSIGNED_BYTE, px);
  }
}
