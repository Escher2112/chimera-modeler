// Chimera Modeler: the shaders.
//
// The scene is an ordered list of parts packed into a float texture (one row per part, 8 texels; layout below and in
// renderer.js packParts()). Every pixel walks a ray forward by the distance field (sphere tracing). The field is
// rebuilt from the list at every step, so moving a part moves its fillets with it. Nothing is meshed.
//
// Three programs share COMMON:
//   FRAG          the studio view: fast direct lighting, used while editing; also picking (modes 1 and 2)
//   PT_FRAG       the path tracer: one light path per pixel per pass, summed into a float target
//   DISPLAY_FRAG  shows the path tracer's sum divided by the sample count, through the tone curve
//
// Sources: smooth-min formulas from Inigo Quilez, https://iquilezles.org/articles/smin/ (quadratic, cubic, circular
// geometric, exponential) and hg_sdf fOpUnionChamfer. Primitive SDFs: sphere, box, torus, ellipsoid as on
// https://iquilezles.org/articles/distfunctions/; capsule, cylinder and cone derived here (2D profile distance,
// revolved) and checked by the self-test (?selftest). Tone curve: Khronos PBR Neutral,
// https://github.com/KhronosGroup/ToneMapping (PBR_Neutral/pbrNeutral.glsl), copied as published.
// Path tracing: GGX microfacets with visible-normal sampling (Heitz 2018, JCGT 7(4)), Smith G1, exact dielectric
// Fresnel, next-event estimation toward the sun for the diffuse part. The white-furnace tests in the self-test check
// that diffuse, mirror and glass neither create nor lose much energy.
//
// Blend size k means the same thing for every style: the most the surface moves where two parts meet.

export const VERT = /* glsl */`
in vec3 position;
void main() { gl_Position = vec4(position.xy, 0.0, 1.0); }
`;

const COMMON = /* glsl */`
precision highp float;
precision highp int;
precision highp sampler2D;

uniform sampler2D uParts;     // 8 x MAXP, RGBA32F
uniform int uCount;           // parts packed
uniform vec3 uCamPos;
uniform mat4 uInvProj;
uniform mat4 uCamWorld;
uniform mat4 uViewProj;
uniform vec2 uRes;
uniform float uPixEps;        // pixel footprint per unit of distance
uniform int uMaxSteps;
uniform float uStepScale;
uniform vec4 uBound;          // scene bounding sphere (w <= 0: empty)
uniform float uFloorY;
uniform int uFloorOn;
uniform vec3 uLightDir;
uniform float uBgLevel;
uniform int uEnv;             // 0 studio, 1 sky, 2 dark, 3 white furnace (tests only)
uniform float uSunCos;        // cosine of the sun's angular radius
uniform float uSunPower;
uniform float uSkyPower;
uniform float uExposure;
uniform int uMode;            // 0 render, 1 pick at uPickNdc, 2 one fixed ray uPickRo/uPickRd
uniform vec2 uPickNdc;
uniform vec3 uPickRo;
uniform vec3 uPickRd;

uniform sampler2D uCaustic;   // light focused onto the floor by glass and water (sum of photon passes)
uniform vec4 uRecv;           // the patch of floor it covers: centre x, centre z, half size; w = 1 when it holds anything
uniform float uCausticScale;  // 1 / number of photon passes
uniform vec3 uFloorCol;       // the floor's colour (linear)
uniform int uGridOn;

const float PI = 3.14159265358979;

vec3 causticAt(vec2 xz) {
  if (uRecv.w <= 0.0) return vec3(0.0);
  vec2 uv = (xz - uRecv.xy) / (2.0 * uRecv.z) + 0.5;
  if (any(lessThan(uv, vec2(0.0))) || any(greaterThan(uv, vec2(1.0)))) return vec3(0.0);
  return texture(uCaustic, uv).rgb * uCausticScale;    // irradiance on the floor
}

vec4 T(int i, int k) { return texelFetch(uParts, ivec2(k, i), 0); }

// ---------- primitives (local space, centred on the part) ----------
float sdCone(vec3 p, float h, float r1, float r2) {
  // solid of revolution of the trapezoid y in [-h, h], radius r1 at the bottom, r2 at the top
  h = max(h, 1e-4);
  vec2 q = vec2(length(p.xz), p.y);
  vec2 a = q - vec2(min(q.x, r1), -h);                 // bottom cap
  vec2 b = q - vec2(min(q.x, r2),  h);                 // top cap
  vec2 e = vec2(r2 - r1, 2.0 * h);                     // side
  vec2 w = q - vec2(r1, -h);
  vec2 c = w - e * clamp(dot(w, e) / dot(e, e), 0.0, 1.0);
  float d = sqrt(min(dot(a, a), min(dot(b, b), dot(c, c))));
  float rr = mix(r1, r2, clamp((q.y + h) / (2.0 * h), 0.0, 1.0));
  return (abs(q.y) <= h && q.x <= rr) ? -d : d;
}

float sdPrim(int type, vec3 q, vec3 s, float rnd) {
  if (type == 0) return length(q) - s.x;                                        // sphere: radius s.x
  if (type == 1) {                                                              // box: half sizes s, rounded edges
    float r = clamp(rnd, 0.0, min(s.x, min(s.y, s.z)));
    vec3 d = abs(q) - s + r;
    return length(max(d, 0.0)) + min(max(d.x, max(d.y, d.z)), 0.0) - r;
  }
  if (type == 2) {                                                              // cylinder: radius s.x, half height s.y
    float r = clamp(rnd, 0.0, min(s.x, s.y));
    vec2 d = vec2(length(q.xz) - s.x + r, abs(q.y) - s.y + r);
    return min(max(d.x, d.y), 0.0) + length(max(d, 0.0)) - r;
  }
  if (type == 3) { q.y -= clamp(q.y, -s.y, s.y); return length(q) - s.x; }      // capsule: radius s.x, half segment s.y
  if (type == 4) { vec2 t = vec2(length(q.xz) - s.x, q.y); return length(t) - s.y; } // torus: ring s.x, tube s.y (XZ plane)
  if (type == 5) return sdCone(q, s.y, s.x, s.z);                               // cone: bottom r s.x, half height s.y, top r s.z
  vec3 r = max(s, vec3(1e-4));                                                  // ellipsoid (a bound, not exact)
  float k0 = length(q / r);
  float k1 = length(q / (r * r));
  return k1 < 1e-9 ? -min(r.x, min(r.y, r.z)) : k0 * (k0 - 1.0) / k1;
}

// ---------- blends ----------
// t: 0 smooth (quadratic), 1 smoother (cubic), 2 round (circular geometric), 3 chamfer, 4 goop (exponential)
float smin2(float a, float b, float k, int t) {
  k = max(k, 1e-5);
  if (t == 0) { k *= 4.0; float h = max(k - abs(a - b), 0.0) / k; return min(a, b) - h * h * k * (1.0 / 4.0); }
  if (t == 1) { k *= 6.0; float h = max(k - abs(a - b), 0.0) / k; return min(a, b) - h * h * h * k * (1.0 / 6.0); }
  if (t == 2) { k *= 1.0 / (1.0 - sqrt(0.5)); return max(k, min(a, b)) - length(max(k - vec2(a, b), 0.0)); }
  if (t == 3) { return min(min(a, b), (a - k + b) * sqrt(0.5)); }
  float m = min(a, b);                                   // exponential, written so it can't overflow
  return m - k * log2(exp2((m - a) / k) + exp2((m - b) / k));
}

// colour/material weight of the newer part, 0..1 across the blend zone (our choice; looks only)
float wt(float x, float zone) {
  float t = clamp(0.5 + 0.5 * x / max(zone, 1e-4), 0.0, 1.0);
  return t * t * (3.0 - 2.0 * t);
}

vec3 mirrorP(vec3 p, vec3 c, int m) {
  if ((m & 1) != 0) p.x = (c.x < 0.0 ? -1.0 : 1.0) * abs(p.x);
  if ((m & 2) != 0) p.y = (c.y < 0.0 ? -1.0 : 1.0) * abs(p.y);
  if ((m & 4) != 0) p.z = (c.z < 0.0 ? -1.0 : 1.0) * abs(p.z);
  return p;
}

// Texel layout per part row i:
//  0: pos.xyz, mirror bits      1: code (type | op<<3 | style<<6 | 512 if this part starts a new object), zone, bound radius, k
//  2: inverse rotation row 0, round      3: row 1, -      4: row 2, -
//  5: size.xyz, coat      6: colour (linear), rough      7: metal, glass, ior, glow
// op: 0 add, 1 subtract, 2 intersect, 3 paint
// Culling: a part is skipped when its bounding sphere is so far away that the blend returns exactly what it had.
// Intersect is never skipped. Paint never changes the distance.

float partDist(int i, vec3 v, int code) {
  vec4 r0 = T(i, 2), r1 = T(i, 3), r2 = T(i, 4), s = T(i, 5);
  vec3 q = vec3(dot(r0.xyz, v), dot(r1.xyz, v), dot(r2.xyz, v));
  return sdPrim(code & 7, q, s.xyz, r0.w);
}

float mapD(vec3 p) {
  float d = 1e9, dAll = 1e9;     // d: the object being built; dAll: the finished objects, joined with a hard min
  for (int i = 0; i < uCount; i++) {
    vec4 t1 = T(i, 1);
    int code = int(t1.x + 0.5);
    if ((code & 512) != 0) { dAll = min(dAll, d); d = 1e9; }   // a new object: nothing blends across objects
    int op = (code >> 3) & 7;
    if (op == 3) continue;
    vec4 t0 = T(i, 0);
    vec3 v = mirrorP(p, t0.xyz, int(t0.w + 0.5)) - t0.xyz;
    float lb = length(v) - t1.z;
    if (op == 0 && lb >= max(d, 0.0) + t1.y) continue;
    if (op == 1 && lb >= max(-d, 0.0) + t1.y) continue;
    float b = partDist(i, v, code);
    int st = (code >> 6) & 7;
    if (op == 0) d = smin2(d, b, t1.w, st);
    else if (op == 1) d = -smin2(-d, b, t1.w, st);
    else d = -smin2(-d, -b, t1.w, st);
  }
  return min(dAll, d);
}

struct Mat { vec3 col; float rough; float metal; float glass; float ior; float glow; float coat; float waves; float wsize; };
Mat partMat(int i) {
  vec4 t5 = T(i, 5), t6 = T(i, 6), t7 = T(i, 7);
  return Mat(t6.rgb, t6.w, t7.x, t7.y, t7.z, t7.w, t5.w, T(i, 3).w, T(i, 4).w);
}
Mat mixMat(Mat a, Mat b, float w) {
  return Mat(mix(a.col, b.col, w), mix(a.rough, b.rough, w), mix(a.metal, b.metal, w), mix(a.glass, b.glass, w),
             mix(a.ior, b.ior, w), mix(a.glow, b.glow, w), mix(a.coat, b.coat, w), mix(a.waves, b.waves, w), mix(a.wsize, b.wsize, w));
}
// Ripples: a sum of six sine waves across the world's x-z, applied to the normals of upward faces (the shape itself
// stays flat, so it costs nothing to march). The photon pass bends light by the same normals, so caustics match.
vec2 waveGrad(vec2 x) {
  vec2 g = vec2(0.0);
  for (int i = 0; i < 6; i++) {
    float fi = float(i);
    float ang = fi * 2.39996 + 0.4;
    vec2 dir = vec2(cos(ang), sin(ang));
    float k = 2.0 * PI / (0.55 * pow(0.7, fi));          // wavelengths 0.55, 0.39, 0.27, ...
    float amp = 0.012 * pow(0.68, fi);
    g += amp * k * dir * cos(k * dot(dir, x) + fi * 1.7);
  }
  return g;                                             // slopes stay the same whatever the size
}
vec3 waveNormal(vec3 n, vec3 p, Mat m) {
  if (m.waves <= 0.0) return n;
  vec2 g = waveGrad(p.xz / max(m.wsize, 0.05));
  return normalize(n + m.waves * smoothstep(0.3, 0.8, n.y) * vec3(-g.x, 0.0, -g.y));
}

// distance plus the material here and the index of the part that owns this point (for picking)
float mapM(vec3 p, out Mat m, out int idx) {
  float d = 1e9;
  m = Mat(vec3(0.5), 0.4, 0.0, 0.0, 1.5, 0.0, 0.0, 0.0, 1.0);
  idx = -1;
  float dAll = 1e9;
  Mat m0 = m, mAll = m;
  int idxAll = -1;
  for (int i = 0; i < uCount; i++) {
    vec4 t1 = T(i, 1);
    int code = int(t1.x + 0.5);
    if ((code & 512) != 0) {                                  // a new object: keep the nearer one, start fresh
      if (d < dAll) { dAll = d; mAll = m; idxAll = idx; }
      d = 1e9; m = m0; idx = -1;
    }
    int op = (code >> 3) & 7;
    vec4 t0 = T(i, 0);
    vec3 v = mirrorP(p, t0.xyz, int(t0.w + 0.5)) - t0.xyz;
    float lb = length(v) - t1.z;
    if (op == 3) {
      if (lb >= max(t1.w, 1e-4)) continue;
      float bp = partDist(i, v, code);
      float w = 1.0 - smoothstep(0.0, max(t1.w, 1e-4), bp);
      if (w > 0.0) m = mixMat(m, partMat(i), w);       // paint carries the whole material
      if (w > 0.5) idx = i;
      continue;
    }
    if (op == 0 && lb >= max(d, 0.0) + t1.y) continue;
    if (op == 1 && lb >= max(-d, 0.0) + t1.y) continue;
    float b = partDist(i, v, code);
    int st = (code >> 6) & 7;
    float cz = 0.6 * t1.w;  // materials change within the blend itself, so each part keeps its own
    float w;
    if (op == 0) { w = wt(d - b, cz); d = smin2(d, b, t1.w, st); }
    else if (op == 1) { w = wt(-b - d, cz); d = -smin2(-d, b, t1.w, st); }
    else { w = wt(b - d, cz); d = -smin2(-d, -b, t1.w, st); }
    if (op != 1 && w > 0.0) m = mixMat(m, partMat(i), w);   // a cut keeps the material of what it cuts into
    if (w > 0.5) idx = i;                                    // but clicking the cut surface still selects the cutter
  }
  if (d < dAll) { dAll = d; mAll = m; idxAll = idx; }
  m = mAll;
  idx = idxAll;
  return dAll;
}

// ---------- marching ----------
vec2 sphIntersect(vec3 ro, vec3 rd, vec3 ce, float ra) {
  vec3 oc = ro - ce;
  float b = dot(oc, rd);
  float c = dot(oc, oc) - ra * ra;
  float h = b * b - c;
  if (h < 0.0) return vec2(-1.0);
  h = sqrt(h);
  return vec2(-b - h, -b + h);
}

// s = 1 outside, -1 inside a solid (glass): then it walks to where the ray comes out
float marchS(vec3 ro, vec3 rd, float tmin, float tmax, float s) {
  float t = tmin;
  for (int i = 0; i < 1024; i++) {
    if (i >= uMaxSteps) break;
    float d = s * mapD(ro + rd * t);
    if (d < max(1e-4, 0.5 * uPixEps * t)) return t;
    t += max(d, 1e-5) * uStepScale;
    if (t > tmax) break;
  }
  return -1.0;
}

vec3 calcNormal(vec3 p, float e) {
  const vec2 k = vec2(1.0, -1.0);
  return normalize(k.xyy * mapD(p + k.xyy * e) + k.yyx * mapD(p + k.yyx * e) +
                   k.yxy * mapD(p + k.yxy * e) + k.xxx * mapD(p + k.xxx * e));
}

// ---------- lights and the world around ----------
vec3 sunDir() { return normalize(uLightDir); }
const vec3 SUN_COL = vec3(1.0, 0.93, 0.84);
vec3 sunIrr() { return SUN_COL * 3.0 * uSunPower; }                       // light falling on a surface facing the sun
vec3 sunRad() { return sunIrr() / (2.0 * PI * max(1.0 - uSunCos, 1e-7)); } // the brightness of the sun's disc itself

float softbox(vec3 rd, vec3 dir, vec2 halfSize, float soft) {
  float c = dot(rd, dir);
  if (c <= 0.0) return 0.0;
  vec3 up = abs(dir.y) > 0.98 ? vec3(0.0, 0.0, 1.0) : vec3(0.0, 1.0, 0.0);
  vec3 right = normalize(cross(dir, up));
  vec3 u2 = cross(right, dir);
  vec2 q = vec2(dot(rd, right), dot(rd, u2)) / c;
  vec2 e = smoothstep(halfSize, halfSize - soft, abs(q));
  return e.x * e.y;
}

// the environment without the sun's disc
vec3 envSky(vec3 rd) {
  if (uEnv == 3) return vec3(1.0);
  vec3 c;
  if (uEnv == 1) {                       // sky: blue overhead, pale at the horizon, warm haze round the sun
    vec3 zen = vec3(0.16, 0.32, 0.75), hor = vec3(0.62, 0.74, 0.92), gnd = vec3(0.20, 0.18, 0.16);
    c = rd.y > 0.0 ? mix(hor, zen, pow(rd.y, 0.6)) : mix(hor * 0.8, gnd, smoothstep(0.0, 0.25, -rd.y));
    c += SUN_COL * 0.35 * pow(max(dot(rd, sunDir()), 0.0), 12.0) * uSunPower;
  } else if (uEnv == 2) {
    c = vec3(0.004, 0.0045, 0.006);
  } else {                               // studio: a dark sweep, a big key box in the light's direction, a rim strip, a top fill
    c = mix(vec3(0.030, 0.032, 0.038), vec3(0.008, 0.009, 0.011), smoothstep(-0.3, 0.9, rd.y));
    vec3 k = sunDir();
    float az = atan(k.x, k.z);
    vec3 rim = normalize(vec3(sin(az + 2.6), 0.35, cos(az + 2.6)));
    c += vec3(1.0, 0.97, 0.92) * 4.5 * softbox(rd, k, vec2(0.55, 0.38), 0.12);
    c += vec3(0.85, 0.92, 1.0) * 3.0 * softbox(rd, rim, vec2(0.10, 0.75), 0.05);
    c += vec3(1.0) * 0.7 * softbox(rd, vec3(0.0, 1.0, 0.0), vec2(0.9, 0.9), 0.4);
  }
  return c * uSkyPower;
}

// the floor's colour: grey with a grid; the X axis line orange, the Z axis line blue (colour-blind safe: no red/green)
vec3 floorAlbedo(vec2 g, float fw) {
  fw = max(fw, 1e-5);
  vec3 base = uFloorCol;
  if (uGridOn == 0) return base;
  vec2 a = abs(fract(g - 0.5) - 0.5) / fw;
  vec2 a4 = abs(fract(g * 4.0 - 0.5) - 0.5) / (fw * 4.0);
  float major = 1.0 - min(min(a.x, a.y), 1.0);
  float minor = (1.0 - min(min(a4.x, a4.y), 1.0)) * clamp(1.0 - 8.0 * fw, 0.0, 1.0);
  float lum = dot(base, vec3(0.2126, 0.7152, 0.0722));
  vec3 line = lum > 0.25 ? base * 0.72 : base * 1.6 + 0.01;   // dark lines on a light floor, light lines on a dark one
  base = mix(base, line, major * 0.9 + minor * 0.3);
  vec2 ax = abs(g) / fw;
  base = mix(base, vec3(0.50, 0.24, 0.04), (1.0 - min(ax.y, 1.0)) * 0.8);
  base = mix(base, vec3(0.05, 0.17, 0.50), (1.0 - min(ax.x, 1.0)) * 0.8);
  return base;
}

// ---------- the tone curve ----------
vec3 PBRNeutralToneMapping( vec3 color ) {
  const float startCompression = 0.8 - 0.04;
  const float desaturation = 0.15;
  float x = min(color.r, min(color.g, color.b));
  float offset = x < 0.08 ? x - 6.25 * x * x : 0.04;
  color -= offset;
  float peak = max(color.r, max(color.g, color.b));
  if (peak < startCompression) return color;
  const float d = 1. - startCompression;
  float newPeak = 1. - d * d / (peak + d - startCompression);
  color *= newPeak / peak;
  float g = 1. - 1. / (desaturation * (peak - newPeak) + 1.);
  return mix(color, newPeak * vec3(1, 1, 1), g);
}
vec3 toSRGB(vec3 c) { return mix(c * 12.92, 1.055 * pow(c, vec3(1.0 / 2.4)) - 0.055, step(vec3(0.0031308), c)); }
vec3 finish(vec3 c) { return toSRGB(clamp(PBRNeutralToneMapping(max(c * uExposure, 0.0)), 0.0, 1.0)); }

// an orthonormal basis around n (Duff et al. 2017, "Building an Orthonormal Basis, Revisited")
mat3 basisFrom(vec3 n) {
  float s = n.z >= 0.0 ? 1.0 : -1.0;
  float a = -1.0 / (s + n.z);
  float b = n.x * n.y * a;
  return mat3(vec3(1.0 + s * n.x * n.x * a, s * b, -s * n.x), vec3(b, s + n.y * n.y * a, -n.y), n);
}
`;

// ============================================================== the studio view (and picking)
export const FRAG = COMMON + /* glsl */`
uniform int uShadowSteps;     // 0 = shadows off
uniform int uAOSamples;       // 0 = AO off
out vec4 outColor;

float softShadow(vec3 ro, vec3 rd, float k) {
  if (uShadowSteps <= 0 || uBound.w <= 0.0) return 1.0;
  vec2 tb = sphIntersect(ro, rd, uBound.xyz, uBound.w);
  if (tb.y <= 0.0) return 1.0;                          // the shadow ray never comes near anything
  float t = max(tb.x, 0.01);
  float tmax = tb.y;
  float res = 1.0;
  for (int i = 0; i < 256; i++) {
    if (i >= uShadowSteps) break;
    float h = mapD(ro + rd * t);
    res = min(res, k * h / t);
    t += clamp(h, 0.01, 0.25);
    if (res < 0.002 || t > tmax) break;
  }
  res = clamp(res, 0.0, 1.0);
  return res * res * (3.0 - 2.0 * res);
}

float calcAO(vec3 p, vec3 n) {
  if (uAOSamples <= 0) return 1.0;
  float occ = 0.0, sca = 1.0;
  for (int i = 0; i < 16; i++) {
    if (i >= uAOSamples) break;
    float h = 0.01 + 0.14 * float(i) / max(float(uAOSamples - 1), 1.0);
    float d = mapD(p + h * n);
    occ += (h - d) * sca;
    sca *= 0.95;
  }
  return clamp(1.0 - 2.5 * occ, 0.0, 1.0);
}

vec3 shadePart(vec3 p, vec3 n, vec3 rd, Mat m) {
  vec3 L = sunDir();
  float NoL = max(dot(n, L), 0.0);
  float sh = NoL > 0.0 ? softShadow(p + n * 0.003, L, 10.0) : 0.0;
  float ao = calcAO(p, n);
  vec3 v = -rd;
  vec3 h = normalize(L + v);
  float NoV = max(dot(n, v), 1e-3), NoH = max(dot(n, h), 0.0);
  float a = max(m.rough * m.rough, 0.002), a2 = a * a;
  float dd = NoH * NoH * (a2 - 1.0) + 1.0;
  float D = a2 / (PI * dd * dd);
  vec3 F0 = mix(vec3(0.04), m.col, m.metal);
  vec3 Fl = F0 + (1.0 - F0) * pow(1.0 - max(dot(h, v), 0.0), 5.0);
  vec3 Fv = F0 + (1.0 - F0) * pow(1.0 - NoV, 5.0);
  vec3 key = vec3(1.0, 0.96, 0.90) * 1.15 * uSunPower;
  vec3 diff = m.col * (1.0 - m.metal) * (1.0 - m.glass);
  vec3 c = diff * (NoL * sh * key + (0.55 + 0.45 * n.y) * vec3(0.22, 0.25, 0.32) * ao * uSkyPower
                   + clamp(-n.y, 0.0, 1.0) * vec3(0.15, 0.14, 0.13) * ao);
  c += min(D * 0.25, 30.0) * Fl * NoL * sh * key;                         // the sun's highlight
  vec3 r = reflect(rd, n);
  vec3 env = mix(envSky(r), envSky(n) * 0.6 + 0.04, m.rough) * ao;        // reflections of the world, blurrier when rough
  c += env * Fv * (1.0 - 0.75 * m.rough);
  c += env * m.coat * (0.04 + 0.96 * pow(1.0 - NoV, 5.0));
  if (m.glass > 0.0) {                                                    // a hint of glass: reflections plus a tinted look through
    vec3 tr = refract(rd, n, 1.0 / max(m.ior, 1.0));
    vec3 through = envSky(dot(tr, tr) > 0.0 ? tr : r) * m.col * 0.6 + m.col * 0.03;
    c = mix(c, through + env * Fv, m.glass);
  }
  c += m.col * m.glow;
  return c;
}

vec3 shadeFloor(vec3 p, vec3 rd, float t) {
  vec2 fwv = fwidth(p.xz);
  vec3 alb = floorAlbedo(p.xz, max(fwv.x, fwv.y));
  vec3 L = sunDir();
  float sh = 1.0, ao = 1.0;
  if (uBound.w > 0.0 && length(p - uBound.xyz) < uBound.w + 1.5) {
    sh = softShadow(p + vec3(0.0, 0.002, 0.0), L, 10.0);
    if (uAOSamples > 0) {
      float o = 0.0;
      o += max(0.03 - mapD(p + vec3(0.0, 0.03, 0.0)), 0.0) * 4.0;
      o += max(0.10 - mapD(p + vec3(0.0, 0.10, 0.0)), 0.0) * 1.8;
      o += max(0.25 - mapD(p + vec3(0.0, 0.25, 0.0)), 0.0) * 0.8;
      ao = clamp(1.0 - o, 0.0, 1.0);
    }
  }
  vec3 lin = vec3(0.30, 0.33, 0.40) * ao * uSkyPower + max(L.y, 0.0) * sh * vec3(1.0, 0.96, 0.90) * uSunPower;
  vec3 c = alb * lin;
  c += alb * causticAt(p.xz) * (1.0 / 3.0);   // the studio sun gives albedo x 1 where the path tracer gives albedo x 3/pi
  float fog = 1.0 - exp(-0.035 * t);
  return mix(c, envSky(rd) * uBgLevel, clamp(fog, 0.0, 1.0));
}

void main() {
  vec3 ro, rd;
  if (uMode == 2) {
    ro = uPickRo;
    rd = normalize(uPickRd);
  } else {
    vec2 ndc = uMode == 1 ? uPickNdc : (gl_FragCoord.xy / uRes) * 2.0 - 1.0;
    vec4 v = uInvProj * vec4(ndc, 1.0, 1.0);
    v.xyz /= v.w;
    rd = normalize((uCamWorld * vec4(v.xyz, 0.0)).xyz);
    ro = uCamPos;
  }

  float tFloor = -1.0;
  if (uFloorOn == 1 && rd.y < -1e-6 && ro.y > uFloorY) tFloor = (uFloorY - ro.y) / rd.y;

  float tHit = -1.0;
  if (uCount > 0 && uBound.w > 0.0) {
    vec2 tb = sphIntersect(ro, rd, uBound.xyz, uBound.w);
    if (tb.y > 0.0) {
      float t0 = max(tb.x, 0.0);
      float t1 = tb.y;
      if (tFloor > 0.0) t1 = min(t1, tFloor);
      if (t1 > t0) tHit = marchS(ro, rd, t0, t1, 1.0);
    }
  }

  if (uMode != 0) {
    if (tHit > 0.0) {
      vec3 p = ro + rd * tHit;
      Mat m; int idx;
      mapM(p, m, idx);
      outColor = vec4(float(idx), p);
    } else if (tFloor > 0.0) {
      outColor = vec4(-2.0, ro + rd * tFloor);
    } else {
      outColor = vec4(-1.0, 0.0, 0.0, 0.0);
    }
    gl_FragDepth = 0.5;
    return;
  }

  vec3 col;
  float tDepth = -1.0;
  if (tHit > 0.0) {
    vec3 p = ro + rd * tHit;
    Mat m; int idx;
    mapM(p, m, idx);
    vec3 n = waveNormal(calcNormal(p, clamp(0.5 * uPixEps * tHit, 2e-4, 5e-3)), p, m);
    col = shadePart(p, n, rd, m);
    tDepth = tHit;
  } else if (tFloor > 0.0) {
    vec3 p = ro + rd * tFloor;
    col = shadeFloor(p, rd, tFloor);
    tDepth = tFloor;
  } else {
    col = envSky(rd) * uBgLevel;
  }
  outColor = vec4(finish(col), 1.0);
  if (tDepth > 0.0) {
    vec4 clip = uViewProj * vec4(ro + rd * tDepth, 1.0);
    gl_FragDepth = clamp(0.5 * clip.z / clip.w + 0.5, 0.0, 1.0);
  } else {
    gl_FragDepth = 1.0;
  }
}
`;

// ============================================================== the path tracer
export const PT_FRAG = COMMON + /* glsl */`
uniform sampler2D uAccum;     // the running sum so far (ignored on pass 0)
uniform int uFrame;           // pass number
uniform int uBounces;
uniform float uAperture;      // lens radius, 0 = everything sharp
uniform float uFocus;         // focus distance along the view direction
uniform float uClampLum;      // brightest a single sample may be (fireflies)
uniform float uAbsorb;        // how strongly coloured glass tints per unit of thickness
out vec4 outColor;

uint gSeed;
uint pcg(uint v) {            // PCG hash (Jarzynski and Olano 2020)
  uint s = v * 747796405u + 2891336453u;
  uint w = ((s >> ((s >> 28u) + 4u)) ^ s) * 277803737u;
  return (w >> 22u) ^ w;
}
float rnd() { gSeed = pcg(gSeed); return float(gSeed) * (1.0 / 4294967296.0); }

vec3 cosineSample(vec3 n) {
  float r1 = rnd(), r2 = rnd();
  float phi = 2.0 * PI * r1, r = sqrt(r2);
  return basisFrom(n) * vec3(r * cos(phi), r * sin(phi), sqrt(max(0.0, 1.0 - r2)));
}
vec3 coneSample(vec3 dir, float cosMax) {
  float c = 1.0 - rnd() * (1.0 - cosMax);
  float s = sqrt(max(0.0, 1.0 - c * c));
  float phi = 2.0 * PI * rnd();
  return basisFrom(dir) * vec3(s * cos(phi), s * sin(phi), c);
}
// GGX visible normals (Heitz 2018); Ve = the view direction in the surface's own frame (z = normal)
vec3 sampleVNDF(vec3 Ve, float alpha) {
  vec3 Vh = normalize(vec3(alpha * Ve.x, alpha * Ve.y, Ve.z));
  float lensq = Vh.x * Vh.x + Vh.y * Vh.y;
  vec3 T1 = lensq > 0.0 ? vec3(-Vh.y, Vh.x, 0.0) * inversesqrt(lensq) : vec3(1.0, 0.0, 0.0);
  vec3 T2 = cross(Vh, T1);
  float r = sqrt(rnd()), phi = 2.0 * PI * rnd();
  float t1 = r * cos(phi), t2 = r * sin(phi);
  float s = 0.5 * (1.0 + Vh.z);
  t2 = (1.0 - s) * sqrt(max(0.0, 1.0 - t1 * t1)) + s * t2;
  vec3 Nh = t1 * T1 + t2 * T2 + sqrt(max(0.0, 1.0 - t1 * t1 - t2 * t2)) * Vh;
  return normalize(vec3(alpha * Nh.x, alpha * Nh.y, max(0.0, Nh.z)));
}
float smithG1(float NoX, float a) { float a2 = a * a; return 2.0 * NoX / (NoX + sqrt(a2 + (1.0 - a2) * NoX * NoX)); }
float fresnelDielectric(float cosi, float eta) {      // eta = n(from) / n(to)
  float sint2 = eta * eta * (1.0 - cosi * cosi);
  if (sint2 >= 1.0) return 1.0;
  float cost = sqrt(1.0 - sint2);
  float rs = (eta * cosi - cost) / (eta * cosi + cost);
  float rp = (cosi - eta * cost) / (cosi + eta * cost);
  return 0.5 * (rs * rs + rp * rp);
}

bool occluded(vec3 ro, vec3 rd) {
  if (uCount == 0 || uBound.w <= 0.0) return false;
  vec2 tb = sphIntersect(ro, rd, uBound.xyz, uBound.w);
  if (tb.y <= 0.0) return false;
  return marchS(ro, rd, max(tb.x, 0.0), tb.y, 1.0) > 0.0;
}

vec3 trace(vec3 ro, vec3 rd) {
  vec3 L = vec3(0.0), thr = vec3(1.0);
  bool inside = false, lastSpec = true;     // lastSpec: the sun's disc may be counted when a ray hits it
  bool floorBounce = false;                 // after a diffuse bounce off the floor, sunlight through glass is the caustic map's job
  vec3 sd = sunDir();
  for (int b = 0; b < 32; b++) {
    if (b >= uBounces) break;
    float tF = -1.0;                         // the floor stops rays even inside water that stands on it
    if (uFloorOn == 1 && rd.y < -1e-6 && ro.y > uFloorY) tF = (uFloorY - ro.y) / rd.y;
    float tH = -1.0;
    if (uCount > 0 && uBound.w > 0.0) {
      vec2 tb = sphIntersect(ro, rd, uBound.xyz, uBound.w);
      if (tb.y > 0.0) {
        float t0 = max(tb.x, 0.0), t1 = tb.y;
        if (tF > 0.0) t1 = min(t1, tF);
        if (t1 > t0) tH = marchS(ro, rd, t0, t1, inside ? -1.0 : 1.0);
      }
    }
    if (tH < 0.0 && tF < 0.0) {
      vec3 e = envSky(rd);
      bool viaMap = floorBounce && uRecv.w > 0.0;
      if (lastSpec && !viaMap && uSunPower > 0.0 && uEnv != 3 && dot(rd, sd) > uSunCos) e += sunRad();
      if (b == 0) e *= uBgLevel;            // the backdrop the camera sees directly
      L += thr * e;
      break;
    }
    bool isFloor = tH < 0.0;
    float t = isFloor ? tF : tH;
    vec3 p = ro + rd * t;
    Mat m; vec3 n;
    Mat medium;                               // what we were travelling through (for its tint)
    if (inside) { int i2; mapM(ro, medium, i2); thr *= pow(max(medium.col, vec3(0.002)), vec3(t * uAbsorb)); }
    if (isFloor) {
      n = vec3(0.0, 1.0, 0.0);
      m = Mat(floorAlbedo(p.xz, uPixEps * t * 1.5), 1.0, 0.0, 0.0, 1.5, 0.0, 0.0, 0.0, 1.0);
      L += thr * m.col / PI * causticAt(p.xz);  // sunlight focused here by glass and water
    } else {
      int idx;
      mapM(p, m, idx);
      n = waveNormal(calcNormal(p, clamp(0.5 * uPixEps * t, 2e-4, 5e-3)), p, m);
    }
    if (m.glow > 0.0 && !inside) L += thr * m.col * m.glow;
    vec3 wo = -rd;
    float eps = max(2e-3, uPixEps * t);

    // glass: reflect or refract (Fresnel decides), rough glass tilts the surface per microfacet
    if (!isFloor && (inside || (m.glass > 0.0 && rnd() < m.glass))) {
      bool entering = dot(n, wo) > 0.0;
      vec3 nf = entering ? n : -n;
      float eta = entering ? 1.0 / m.ior : m.ior;
      vec3 h = nf;
      float a = m.rough * m.rough;
      if (a > 1e-3) { mat3 B = basisFrom(nf); h = B * sampleVNDF(transpose(B) * wo, a); }
      float F = fresnelDielectric(clamp(dot(wo, h), 0.0, 1.0), eta);
      vec3 tdir = refract(rd, h, eta);
      if (rnd() < F || dot(tdir, tdir) < 1e-6) { rd = reflect(rd, h); ro = p + nf * eps; }
      else { rd = normalize(tdir); ro = p - nf * eps; inside = !inside; }
      lastSpec = true;
      continue;
    }

    vec3 nf = dot(n, wo) > 0.0 ? n : -n;
    float NoV = max(dot(nf, wo), 1e-4);
    if (m.coat > 0.0) {                     // clear coat: a smooth lacquer on top
      float Fc = m.coat * (0.04 + 0.96 * pow(1.0 - NoV, 5.0));
      if (rnd() < Fc) {
        mat3 B = basisFrom(nf);
        rd = reflect(rd, B * sampleVNDF(transpose(B) * wo, 0.03));
        if (dot(rd, nf) <= 0.0) break;
        ro = p + nf * eps;
        lastSpec = true;
        continue;
      }
    }
    vec3 F0 = mix(vec3(0.04), m.col, m.metal);
    vec3 Fv = F0 + (1.0 - F0) * pow(1.0 - NoV, 5.0);
    float pSpec = m.metal > 0.999 ? 1.0 : clamp(max(Fv.r, max(Fv.g, Fv.b)) * (1.0 - m.metal) + m.metal, 0.06, 0.94);
    vec3 diffAlb = m.col * (1.0 - m.metal) * (1.0 - Fv);
    float a = max(m.rough * m.rough, 0.002);
    bool sharp = a < 0.04;                   // near-mirror gloss sees the sun by reflection; rough gloss gets it by a shadow ray
    // next-event estimation: one shadow ray at the sun, for the diffuse part and for rough gloss
    // (a rough surface finding the small sun by chance is what makes white speckles)
    if (uSunPower > 0.0 && uEnv != 3 && (pSpec < 1.0 || !sharp)) {
      vec3 ws = coneSample(sd, uSunCos);
      float c = dot(nf, ws);
      if (c > 0.0 && !occluded(p + nf * eps, ws)) {
        vec3 f = diffAlb / PI;
        if (!sharp) {                        // GGX: D * G * F / (4 NoV NoL)
          vec3 hh = normalize(ws + wo);
          float NoH = max(dot(nf, hh), 0.0), a2 = a * a, dd = NoH * NoH * (a2 - 1.0) + 1.0;
          vec3 Fh = F0 + (1.0 - F0) * pow(1.0 - clamp(dot(ws, hh), 0.0, 1.0), 5.0);
          f += Fh * (a2 / (PI * dd * dd)) * smithG1(NoV, a) * smithG1(c, a) / (4.0 * NoV * c);
        }
        L += thr * f * c * sunIrr();
      }
    }
    if (rnd() < pSpec) {
      mat3 B = basisFrom(nf);
      vec3 h = B * sampleVNDF(transpose(B) * wo, a);
      vec3 wi = reflect(rd, h);
      float NoL = dot(nf, wi);
      if (NoL <= 0.0) break;
      vec3 F = F0 + (1.0 - F0) * pow(1.0 - clamp(dot(wi, h), 0.0, 1.0), 5.0);
      thr *= F * smithG1(NoL, a) / pSpec;
      rd = wi;
      lastSpec = sharp;
    } else {
      rd = cosineSample(nf);
      thr *= diffAlb / (1.0 - pSpec);
      lastSpec = false;
      if (isFloor) floorBounce = true;
    }
    ro = p + nf * eps;
    if (b >= 3) {                            // Russian roulette: end weak paths early, without bias
      float q = clamp(max(thr.r, max(thr.g, thr.b)), 0.05, 0.95);
      if (rnd() > q) break;
      thr /= q;
    }
  }
  return L;
}

void main() {
  gSeed = pcg(uint(gl_FragCoord.x) + pcg(uint(gl_FragCoord.y) + pcg(uint(uFrame) * 7919u)));
  vec3 ro, rd;
  if (uMode == 2) {
    ro = uPickRo;
    rd = normalize(uPickRd);
  } else {
    vec2 jit = vec2(rnd(), rnd()) - 0.5;                 // a different spot inside the pixel each pass: smooth edges
    vec2 ndc = ((gl_FragCoord.xy + jit) / uRes) * 2.0 - 1.0;
    vec4 v = uInvProj * vec4(ndc, 1.0, 1.0);
    v.xyz /= v.w;
    rd = normalize((uCamWorld * vec4(v.xyz, 0.0)).xyz);
    ro = uCamPos;
    if (uAperture > 0.0) {                               // thin lens: depth of field
      vec3 fwd = -normalize(uCamWorld[2].xyz);
      vec3 right = normalize(uCamWorld[0].xyz), up = normalize(uCamWorld[1].xyz);
      vec3 focusP = ro + rd * (uFocus / max(dot(rd, fwd), 1e-4));
      float r = uAperture * sqrt(rnd()), phi = 2.0 * PI * rnd();
      ro += right * (r * cos(phi)) + up * (r * sin(phi));
      rd = normalize(focusP - ro);
    }
  }
  vec3 L = trace(ro, rd);
  if (any(isnan(L)) || any(isinf(L))) L = vec3(0.0);
  float mx = max(L.r, max(L.g, L.b));
  if (mx > uClampLum) L *= uClampLum / mx;
  vec4 prev = uFrame == 0 ? vec4(0.0) : texelFetch(uAccum, ivec2(gl_FragCoord.xy), 0);
  outColor = prev + vec4(L, 1.0);
}
`;

// ============================================================== showing the path tracer's picture
export const DISPLAY_FRAG = COMMON + /* glsl */`
uniform sampler2D uAccum;
uniform float uInvSamples;
out vec4 outColor;
void main() {
  vec3 c = texelFetch(uAccum, ivec2(gl_FragCoord.xy), 0).rgb * uInvSamples;
  outColor = vec4(finish(c), 1.0);
}
`;

// ============================================================== caustics: photons from the sun, splatted onto the floor
// Each vertex is one photon. It starts on a square facing the sun, big enough to cover the scene, and travels with the
// sunlight. It dies on anything that isn't glass or a mirror (that light is already counted as direct sunlight); through
// glass and water it refracts or reflects (Fresnel decides) and is tinted on the way. If it reaches the floor after at
// least one such bounce, it is drawn there as a small soft dot, added into the caustic map. The dot's weight integrates
// to the photon's power, so the map holds irradiance (the self-test checks this with a sheet of "glass" that bends nothing).
export const PHOTON_VERT = COMMON + /* glsl */`
in vec3 position;
uniform int uGrid;            // photons per side, per pass
uniform int uPass;
uniform vec4 uLaunch;         // centre and radius of the area the photons start over
uniform float uPointSize;
out vec3 vPow;

uint gSeed;
uint pcg(uint v) {
  uint s = v * 747796405u + 2891336453u;
  uint w = ((s >> ((s >> 28u) + 4u)) ^ s) * 277803737u;
  return (w >> 22u) ^ w;
}
float rnd() { gSeed = pcg(gSeed); return float(gSeed) * (1.0 / 4294967296.0); }
vec3 coneSample(vec3 dir, float cosMax) {
  float c = 1.0 - rnd() * (1.0 - cosMax);
  float s = sqrt(max(0.0, 1.0 - c * c));
  float phi = 2.0 * PI * rnd();
  return basisFrom(dir) * vec3(s * cos(phi), s * sin(phi), c);
}
float fresnelDielectric(float cosi, float eta) {
  float sint2 = eta * eta * (1.0 - cosi * cosi);
  if (sint2 >= 1.0) return 1.0;
  float cost = sqrt(1.0 - sint2);
  float rs = (eta * cosi - cost) / (eta * cosi + cost);
  float rp = (cosi - eta * cost) / (cosi + eta * cost);
  return 0.5 * (rs * rs + rp * rp);
}

void main() {
  gl_Position = vec4(2.0, 2.0, 2.0, 1.0);    // off screen unless it lands
  gl_PointSize = uPointSize;
  vPow = vec3(0.0);
  int id = gl_VertexID;
  gSeed = pcg(uint(id) * 9781u + pcg(uint(uPass) * 6271u + 17u));
  vec3 sd = sunDir();
  mat3 B = basisFrom(sd);
  vec2 o = ((vec2(float(id % uGrid), float(id / uGrid)) + vec2(rnd(), rnd())) / float(uGrid)) * 2.0 - 1.0;
  float R = uLaunch.w;
  vec3 ro = uLaunch.xyz + sd * (2.5 * R) + (B[0] * o.x + B[1] * o.y) * R;
  vec3 rd = -coneSample(sd, uSunCos);
  vec3 thr = sunIrr() * (4.0 * R * R) / float(uGrid * uGrid);    // the power each photon carries
  bool inside = false;
  int bounces = 0;
  for (int b = 0; b < 12; b++) {
    float tF = -1.0;
    if (uFloorOn == 1 && rd.y < -1e-6 && ro.y > uFloorY) tF = (uFloorY - ro.y) / rd.y;
    float tH = -1.0;
    if (uCount > 0 && uBound.w > 0.0) {
      vec2 tb = sphIntersect(ro, rd, uBound.xyz, uBound.w);
      if (tb.y > 0.0) {
        float t0 = max(tb.x, 0.0), t1 = tb.y;
        if (tF > 0.0) t1 = min(t1, tF);
        if (t1 > t0) tH = marchS(ro, rd, t0, t1, inside ? -1.0 : 1.0);
      }
    }
    if (tH < 0.0 && tF < 0.0) return;                 // flew off into the sky
    float t = tH < 0.0 ? tF : tH;
    vec3 p = ro + rd * t;
    if (inside) { Mat md; int i2; mapM(ro, md, i2); thr *= pow(max(md.col, vec3(0.002)), vec3(t)); }
    if (tH < 0.0) {                                    // the floor
      if (bounces == 0) return;                       // plain sunlight: the shadow rays already count it
      vec2 uv = (p.xz - uRecv.xy) / (2.0 * uRecv.z) + 0.5;
      if (any(lessThan(uv, vec2(0.0))) || any(greaterThan(uv, vec2(1.0)))) return;
      gl_Position = vec4(uv * 2.0 - 1.0, 0.0, 1.0);
      vPow = thr;
      return;
    }
    Mat m; int idx;
    mapM(p, m, idx);
    vec3 n = waveNormal(calcNormal(p, 1e-3), p, m);
    vec3 wo = -rd;
    float eps = 2e-3;
    if (inside || (m.glass > 0.0 && rnd() < m.glass)) {
      bool entering = dot(n, wo) > 0.0;
      vec3 nf = entering ? n : -n;
      float eta = entering ? 1.0 / m.ior : m.ior;
      float F = fresnelDielectric(clamp(dot(wo, nf), 0.0, 1.0), eta);
      vec3 tdir = refract(rd, nf, eta);
      if (rnd() < F || dot(tdir, tdir) < 1e-6) { rd = reflect(rd, nf); ro = p + nf * eps; }
      else { rd = normalize(tdir); ro = p - nf * eps; inside = !inside; }
      bounces++;
      continue;
    }
    if (m.metal > 0.5 && m.rough < 0.2) {             // a mirror-like metal also focuses light
      vec3 nf = dot(n, wo) > 0.0 ? n : -n;
      vec3 F0 = mix(vec3(0.04), m.col, m.metal);
      thr *= F0 + (1.0 - F0) * pow(1.0 - clamp(dot(nf, wo), 0.0, 1.0), 5.0);
      rd = reflect(rd, nf);
      ro = p + nf * eps;
      bounces++;
      continue;
    }
    return;                                            // anything else soaks it up
  }
}
`;

export const PHOTON_FRAG = /* glsl */`
precision highp float;
uniform float uPointSize;
uniform float uTexelW;        // world size of one caustic-map texel
in vec3 vPow;
out vec4 outColor;
void main() {
  vec2 q = gl_PointCoord * 2.0 - 1.0;
  float d2 = dot(q, q);
  if (d2 > 1.0) discard;
  float rw = 0.5 * uPointSize * uTexelW;              // the dot's radius in world units
  // Epanechnikov kernel 2/(pi r^2) (1 - d^2): it integrates to 1 over the dot, so the map holds irradiance
  outColor = vec4(vPow * (2.0 / (3.14159265358979 * rw * rw)) * (1.0 - d2), 1.0);
}
`;
