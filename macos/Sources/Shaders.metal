// Chimera Modeler (macOS): the Metal shaders. A line-by-line port of web/js/shader.js (the WebGL version); the maths,
// constants and the 8-float4-per-part layout are the same, so a scene looks and behaves the same in both. Read the
// comments in shader.js for the sources (Quilez smooth-min and distance functions, hg_sdf chamfer, Khronos PBR Neutral).
#include <metal_stdlib>
using namespace metal;

// Must match `Uniforms` in Renderer.swift field for field (all float4/int4/float4x4: no hidden padding). `magic.x` is
// 1234.5 when the layouts agree; the studio pass paints magenta if it isn't, so a mismatch can't go unnoticed.
struct Uniforms {
  float4x4 invProj;
  float4x4 camWorld;
  float4x4 viewProj;
  float4 camPos;      // xyz
  float4 bound;       // scene bounding sphere: xyz centre, w radius (<= 0: empty)
  float4 lightDir;    // xyz towards the sun, w = cos of the sun's angular radius
  float4 floorCol;    // rgb linear, w = floor height
  float4 res;         // x, y = target size in pixels, z = pixel footprint per unit distance, w = step scale
  int4 counts;        // x parts, y max march steps, z shadow steps, w AO samples
  int4 flags;         // x floor on, y grid on, z world (0 studio, 1 sky, 2 dark, 3 furnace), w mode (0 draw, 1 pick ndc, 2 pick ray)
  float4 powers;      // x sun, y world light, z exposure, w backdrop level
  float4 pickNdc;     // xy
  float4 pickRo;      // xyz
  float4 pickRd;      // xyz
  float4 magic;       // x = 1234.5
};

constant float PI = 3.14159265358979;

struct Ctx { constant Uniforms& U; device const float4* parts; };

inline float4 T(Ctx c, int i, int k) { return c.parts[i * 8 + k]; }

// ---------- primitives (local space, centred on the part) ----------
float sdCone(float3 p, float h, float r1, float r2) {
  h = max(h, 1e-4);
  float2 q = float2(length(p.xz), p.y);
  float2 a = q - float2(min(q.x, r1), -h);
  float2 b = q - float2(min(q.x, r2), h);
  float2 e = float2(r2 - r1, 2.0 * h);
  float2 w = q - float2(r1, -h);
  float2 c = w - e * clamp(dot(w, e) / dot(e, e), 0.0, 1.0);
  float d = sqrt(min(dot(a, a), min(dot(b, b), dot(c, c))));
  float rr = mix(r1, r2, clamp((q.y + h) / (2.0 * h), 0.0, 1.0));
  return (abs(q.y) <= h && q.x <= rr) ? -d : d;
}

float sdPrim(int type, float3 q, float3 s, float rnd) {
  if (type == 0) return length(q) - s.x;
  if (type == 1) {
    float r = clamp(rnd, 0.0, min(s.x, min(s.y, s.z)));
    float3 d = abs(q) - s + r;
    return length(max(d, float3(0.0))) + min(max(d.x, max(d.y, d.z)), 0.0) - r;
  }
  if (type == 2) {
    float r = clamp(rnd, 0.0, min(s.x, s.y));
    float2 d = float2(length(q.xz) - s.x + r, abs(q.y) - s.y + r);
    return min(max(d.x, d.y), 0.0) + length(max(d, float2(0.0))) - r;
  }
  if (type == 3) { q.y -= clamp(q.y, -s.y, s.y); return length(q) - s.x; }
  if (type == 4) { float2 t = float2(length(q.xz) - s.x, q.y); return length(t) - s.y; }
  if (type == 5) return sdCone(q, s.y, s.x, s.z);
  float3 r = max(s, float3(1e-4));
  float k0 = length(q / r);
  float k1 = length(q / (r * r));
  return k1 < 1e-9 ? -min(r.x, min(r.y, r.z)) : k0 * (k0 - 1.0) / k1;
}

// ---------- blends ----------
float smin2(float a, float b, float k, int t) {
  k = max(k, 1e-5);
  if (t == 0) { k *= 4.0; float h = max(k - abs(a - b), 0.0) / k; return min(a, b) - h * h * k * (1.0 / 4.0); }
  if (t == 1) { k *= 6.0; float h = max(k - abs(a - b), 0.0) / k; return min(a, b) - h * h * h * k * (1.0 / 6.0); }
  if (t == 2) { k *= 1.0 / (1.0 - sqrt(0.5)); return max(k, min(a, b)) - length(max(k - float2(a, b), float2(0.0))); }
  if (t == 3) { return min(min(a, b), (a - k + b) * sqrt(0.5)); }
  float m = min(a, b);
  return m - k * log2(exp2((m - a) / k) + exp2((m - b) / k));
}

float wt(float x, float zone) {
  float t = clamp(0.5 + 0.5 * x / max(zone, 1e-4), 0.0, 1.0);
  return t * t * (3.0 - 2.0 * t);
}

float3 mirrorP(float3 p, float3 c, int m) {
  if ((m & 1) != 0) p.x = (c.x < 0.0 ? -1.0 : 1.0) * abs(p.x);
  if ((m & 2) != 0) p.y = (c.y < 0.0 ? -1.0 : 1.0) * abs(p.y);
  if ((m & 4) != 0) p.z = (c.z < 0.0 ? -1.0 : 1.0) * abs(p.z);
  return p;
}

// Layout per part i (same as the WebGL texture rows):
//  0: pos.xyz, mirror bits      1: code (type | op<<3 | style<<6), zone, bound radius, k
//  2: inverse rotation row 0, round      3: row 1, waves      4: row 2, wave size
//  5: size.xyz, coat      6: colour (linear), rough      7: metal, glass, ior, glow
float partDist(Ctx c, int i, float3 v, int code) {
  float4 r0 = T(c, i, 2), r1 = T(c, i, 3), r2 = T(c, i, 4), s = T(c, i, 5);
  float3 q = float3(dot(r0.xyz, v), dot(r1.xyz, v), dot(r2.xyz, v));
  return sdPrim(code & 7, q, s.xyz, r0.w);
}

float mapD(Ctx c, float3 p) {
  float d = 1e9;
  int n = c.U.counts.x;
  for (int i = 0; i < n; i++) {
    float4 t1 = T(c, i, 1);
    int code = int(t1.x + 0.5);
    int op = (code >> 3) & 7;
    if (op == 3) continue;
    float4 t0 = T(c, i, 0);
    float3 v = mirrorP(p, t0.xyz, int(t0.w + 0.5)) - t0.xyz;
    float lb = length(v) - t1.z;
    if (op == 0 && lb >= max(d, 0.0) + t1.y) continue;
    if (op == 1 && lb >= max(-d, 0.0) + t1.y) continue;
    float b = partDist(c, i, v, code);
    int st = (code >> 6) & 7;
    if (op == 0) d = smin2(d, b, t1.w, st);
    else if (op == 1) d = -smin2(-d, b, t1.w, st);
    else d = -smin2(-d, -b, t1.w, st);
  }
  return d;
}

struct Mat { float3 col; float rough; float metal; float glass; float ior; float glow; float coat; float waves; float wsize; };
Mat partMat(Ctx c, int i) {
  float4 t5 = T(c, i, 5), t6 = T(c, i, 6), t7 = T(c, i, 7);
  return Mat{t6.rgb, t6.w, t7.x, t7.y, t7.z, t7.w, t5.w, T(c, i, 3).w, T(c, i, 4).w};
}
Mat mixMat(Mat a, Mat b, float w) {
  return Mat{mix(a.col, b.col, w), mix(a.rough, b.rough, w), mix(a.metal, b.metal, w), mix(a.glass, b.glass, w),
             mix(a.ior, b.ior, w), mix(a.glow, b.glow, w), mix(a.coat, b.coat, w), mix(a.waves, b.waves, w), mix(a.wsize, b.wsize, w)};
}
float2 waveGrad(float2 x) {
  float2 g = float2(0.0);
  for (int i = 0; i < 6; i++) {
    float fi = float(i);
    float ang = fi * 2.39996 + 0.4;
    float2 dir = float2(cos(ang), sin(ang));
    float k = 2.0 * PI / (0.55 * pow(0.7, fi));
    float amp = 0.012 * pow(0.68, fi);
    g += amp * k * dir * cos(k * dot(dir, x) + fi * 1.7);
  }
  return g;
}
float3 waveNormal(float3 n, float3 p, Mat m) {
  if (m.waves <= 0.0) return n;
  float2 g = waveGrad(p.xz / max(m.wsize, 0.05));
  return normalize(n + m.waves * smoothstep(0.3, 0.8, n.y) * float3(-g.x, 0.0, -g.y));
}

float mapM(Ctx c, float3 p, thread Mat& m, thread int& idx) {
  float d = 1e9;
  m = Mat{float3(0.5), 0.4, 0.0, 0.0, 1.5, 0.0, 0.0, 0.0, 1.0};
  idx = -1;
  int n = c.U.counts.x;
  for (int i = 0; i < n; i++) {
    float4 t1 = T(c, i, 1);
    int code = int(t1.x + 0.5);
    int op = (code >> 3) & 7;
    float4 t0 = T(c, i, 0);
    float3 v = mirrorP(p, t0.xyz, int(t0.w + 0.5)) - t0.xyz;
    float lb = length(v) - t1.z;
    if (op == 3) {
      if (lb >= max(t1.w, 1e-4)) continue;
      float bp = partDist(c, i, v, code);
      float w = 1.0 - smoothstep(0.0, max(t1.w, 1e-4), bp);
      if (w > 0.0) m = mixMat(m, partMat(c, i), w);
      if (w > 0.5) idx = i;
      continue;
    }
    if (op == 0 && lb >= max(d, 0.0) + t1.y) continue;
    if (op == 1 && lb >= max(-d, 0.0) + t1.y) continue;
    float b = partDist(c, i, v, code);
    int st = (code >> 6) & 7;
    float cz = 0.6 * t1.w;
    float w;
    if (op == 0) { w = wt(d - b, cz); d = smin2(d, b, t1.w, st); }
    else if (op == 1) { w = wt(-b - d, cz); d = -smin2(-d, b, t1.w, st); }
    else { w = wt(b - d, cz); d = -smin2(-d, -b, t1.w, st); }
    if (op != 1 && w > 0.0) m = mixMat(m, partMat(c, i), w);
    if (w > 0.5) idx = i;
  }
  return d;
}

// ---------- marching ----------
float2 sphIntersect(float3 ro, float3 rd, float3 ce, float ra) {
  float3 oc = ro - ce;
  float b = dot(oc, rd);
  float cc = dot(oc, oc) - ra * ra;
  float h = b * b - cc;
  if (h < 0.0) return float2(-1.0);
  h = sqrt(h);
  return float2(-b - h, -b + h);
}

float marchS(Ctx c, float3 ro, float3 rd, float tmin, float tmax, float s) {
  float t = tmin;
  int maxSteps = c.U.counts.y;
  for (int i = 0; i < maxSteps; i++) {
    float d = s * mapD(c, ro + rd * t);
    if (d < max(1e-4, 0.5 * c.U.res.z * t)) return t;
    t += max(d, 1e-5) * c.U.res.w;
    if (t > tmax) break;
  }
  return -1.0;
}

float3 calcNormal(Ctx c, float3 p, float e) {
  const float2 k = float2(1.0, -1.0);
  return normalize(k.xyy * mapD(c, p + k.xyy * e) + k.yyx * mapD(c, p + k.yyx * e) +
                   k.yxy * mapD(c, p + k.yxy * e) + k.xxx * mapD(c, p + k.xxx * e));
}

// ---------- lights and the world ----------
constant float3 SUN_COL = float3(1.0, 0.93, 0.84);
float softbox(float3 rd, float3 dir, float2 halfSize, float soft) {
  float cd = dot(rd, dir);
  if (cd <= 0.0) return 0.0;
  float3 up = abs(dir.y) > 0.98 ? float3(0.0, 0.0, 1.0) : float3(0.0, 1.0, 0.0);
  float3 right = normalize(cross(dir, up));
  float3 u2 = cross(right, dir);
  float2 q = float2(dot(rd, right), dot(rd, u2)) / cd;
  float2 e = smoothstep(halfSize, halfSize - soft, abs(q));
  return e.x * e.y;
}
float3 envSky(Ctx c, float3 rd) {
  int env = c.U.flags.z;
  float3 sd = normalize(c.U.lightDir.xyz);
  if (env == 3) return float3(1.0);
  float3 col;
  if (env == 1) {
    float3 zen = float3(0.16, 0.32, 0.75), hor = float3(0.62, 0.74, 0.92), gnd = float3(0.20, 0.18, 0.16);
    col = rd.y > 0.0 ? mix(hor, zen, pow(rd.y, 0.6)) : mix(hor * 0.8, gnd, smoothstep(0.0, 0.25, -rd.y));
    col += SUN_COL * 0.35 * pow(max(dot(rd, sd), 0.0), 12.0) * c.U.powers.x;
  } else if (env == 2) {
    col = float3(0.004, 0.0045, 0.006);
  } else {
    col = mix(float3(0.030, 0.032, 0.038), float3(0.008, 0.009, 0.011), smoothstep(-0.3, 0.9, rd.y));
    float az = atan2(sd.x, sd.z);
    float3 rim = normalize(float3(sin(az + 2.6), 0.35, cos(az + 2.6)));
    col += float3(1.0, 0.97, 0.92) * 4.5 * softbox(rd, sd, float2(0.55, 0.38), 0.12);
    col += float3(0.85, 0.92, 1.0) * 3.0 * softbox(rd, rim, float2(0.10, 0.75), 0.05);
    col += float3(1.0) * 0.7 * softbox(rd, float3(0.0, 1.0, 0.0), float2(0.9, 0.9), 0.4);
  }
  return col * c.U.powers.y;
}

float3 floorAlbedo(Ctx c, float2 g, float fw) {
  fw = max(fw, 1e-5);
  float3 base = c.U.floorCol.rgb;
  if (c.U.flags.y == 0) return base;
  float2 a = abs(fract(g - 0.5) - 0.5) / fw;
  float2 a4 = abs(fract(g * 4.0 - 0.5) - 0.5) / (fw * 4.0);
  float major = 1.0 - min(min(a.x, a.y), 1.0);
  float minor = (1.0 - min(min(a4.x, a4.y), 1.0)) * clamp(1.0 - 8.0 * fw, 0.0, 1.0);
  float lum = dot(base, float3(0.2126, 0.7152, 0.0722));
  float3 line = lum > 0.25 ? base * 0.72 : base * 1.6 + 0.01;
  base = mix(base, line, major * 0.9 + minor * 0.3);
  float2 ax = abs(g) / fw;
  base = mix(base, float3(0.50, 0.24, 0.04), (1.0 - min(ax.y, 1.0)) * 0.8);
  base = mix(base, float3(0.05, 0.17, 0.50), (1.0 - min(ax.x, 1.0)) * 0.8);
  return base;
}

float3 PBRNeutralToneMapping(float3 color) {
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
  return mix(color, newPeak * float3(1, 1, 1), g);
}
float3 toSRGB(float3 c) { return mix(c * 12.92, 1.055 * pow(c, float3(1.0 / 2.4)) - 0.055, step(float3(0.0031308), c)); }
float3 finish(Ctx c, float3 col) { return toSRGB(clamp(PBRNeutralToneMapping(max(col * c.U.powers.z, float3(0.0))), 0.0, 1.0)); }

// ---------- the studio view ----------
float softShadow(Ctx c, float3 ro, float3 rd, float k) {
  if (c.U.counts.z <= 0 || c.U.bound.w <= 0.0) return 1.0;
  float2 tb = sphIntersect(ro, rd, c.U.bound.xyz, c.U.bound.w);
  if (tb.y <= 0.0) return 1.0;
  float t = max(tb.x, 0.01);
  float tmax = tb.y;
  float res = 1.0;
  for (int i = 0; i < c.U.counts.z; i++) {
    float h = mapD(c, ro + rd * t);
    res = min(res, k * h / t);
    t += clamp(h, 0.01, 0.25);
    if (res < 0.002 || t > tmax) break;
  }
  res = clamp(res, 0.0, 1.0);
  return res * res * (3.0 - 2.0 * res);
}

float calcAO(Ctx c, float3 p, float3 n) {
  int ns = c.U.counts.w;
  if (ns <= 0) return 1.0;
  float occ = 0.0, sca = 1.0;
  for (int i = 0; i < ns; i++) {
    float h = 0.01 + 0.14 * float(i) / max(float(ns - 1), 1.0);
    float d = mapD(c, p + h * n);
    occ += (h - d) * sca;
    sca *= 0.95;
  }
  return clamp(1.0 - 2.5 * occ, 0.0, 1.0);
}

float3 shadePart(Ctx c, float3 p, float3 n, float3 rd, Mat m) {
  float3 L = normalize(c.U.lightDir.xyz);
  float NoL = max(dot(n, L), 0.0);
  float sh = NoL > 0.0 ? softShadow(c, p + n * 0.003, L, 10.0) : 0.0;
  float ao = calcAO(c, p, n);
  float3 v = -rd;
  float3 h = normalize(L + v);
  float NoV = max(dot(n, v), 1e-3), NoH = max(dot(n, h), 0.0);
  float a = max(m.rough * m.rough, 0.002), a2 = a * a;
  float dd = NoH * NoH * (a2 - 1.0) + 1.0;
  float D = a2 / (PI * dd * dd);
  float3 F0 = mix(float3(0.04), m.col, m.metal);
  float3 Fl = F0 + (1.0 - F0) * pow(1.0 - max(dot(h, v), 0.0), 5.0);
  float3 Fv = F0 + (1.0 - F0) * pow(1.0 - NoV, 5.0);
  float3 key = float3(1.0, 0.96, 0.90) * 1.15 * c.U.powers.x;
  float3 diff = m.col * (1.0 - m.metal) * (1.0 - m.glass);
  float3 col = diff * (NoL * sh * key + (0.55 + 0.45 * n.y) * float3(0.22, 0.25, 0.32) * ao * c.U.powers.y
                       + clamp(-n.y, 0.0, 1.0) * float3(0.15, 0.14, 0.13) * ao);
  col += min(D * 0.25, 30.0) * Fl * NoL * sh * key;
  float3 r = reflect(rd, n);
  float3 env = mix(envSky(c, r), envSky(c, n) * 0.6 + 0.04, m.rough) * ao;
  col += env * Fv * (1.0 - 0.75 * m.rough);
  col += env * m.coat * (0.04 + 0.96 * pow(1.0 - NoV, 5.0));
  if (m.glass > 0.0) {
    float3 tr = refract(rd, n, 1.0 / max(m.ior, 1.0));
    float3 through = envSky(c, dot(tr, tr) > 0.0 ? tr : r) * m.col * 0.6 + m.col * 0.03;
    col = mix(col, through + env * Fv, m.glass);
  }
  col += m.col * m.glow;
  return col;
}

float3 shadeFloor(Ctx c, float3 p, float3 rd, float t, float fwv) {
  float3 alb = floorAlbedo(c, p.xz, fwv);
  float3 L = normalize(c.U.lightDir.xyz);
  float sh = 1.0, ao = 1.0;
  if (c.U.bound.w > 0.0 && length(p - c.U.bound.xyz) < c.U.bound.w + 1.5) {
    sh = softShadow(c, p + float3(0.0, 0.002, 0.0), L, 10.0);
    if (c.U.counts.w > 0) {
      float o = 0.0;
      o += max(0.03 - mapD(c, p + float3(0.0, 0.03, 0.0)), 0.0) * 4.0;
      o += max(0.10 - mapD(c, p + float3(0.0, 0.10, 0.0)), 0.0) * 1.8;
      o += max(0.25 - mapD(c, p + float3(0.0, 0.25, 0.0)), 0.0) * 0.8;
      ao = clamp(1.0 - o, 0.0, 1.0);
    }
  }
  float3 lin = float3(0.30, 0.33, 0.40) * ao * c.U.powers.y + max(L.y, 0.0) * sh * float3(1.0, 0.96, 0.90) * c.U.powers.x;
  float3 col = alb * lin;
  float fog = 1.0 - exp(-0.035 * t);
  return mix(col, envSky(c, rd) * c.U.powers.w, clamp(fog, 0.0, 1.0));
}

struct Hit { float tHit; float tFloor; float3 ro; float3 rd; };

Hit castRay(Ctx c, float3 ro, float3 rd) {
  Hit h;
  h.ro = ro; h.rd = rd; h.tHit = -1.0; h.tFloor = -1.0;
  float floorY = c.U.floorCol.w;
  if (c.U.flags.x == 1 && rd.y < -1e-6 && ro.y > floorY) h.tFloor = (floorY - ro.y) / rd.y;
  if (c.U.counts.x > 0 && c.U.bound.w > 0.0) {
    float2 tb = sphIntersect(ro, rd, c.U.bound.xyz, c.U.bound.w);
    if (tb.y > 0.0) {
      float t0 = max(tb.x, 0.0), t1 = tb.y;
      if (h.tFloor > 0.0) t1 = min(t1, h.tFloor);
      if (t1 > t0) h.tHit = marchS(c, ro, rd, t0, t1, 1.0);
    }
  }
  return h;
}

void cameraRay(Ctx c, float2 ndc, thread float3& ro, thread float3& rd) {
  float4 v = c.U.invProj * float4(ndc, 1.0, 1.0);
  v.xyz /= v.w;
  rd = normalize((c.U.camWorld * float4(v.xyz, 0.0)).xyz);
  ro = c.U.camPos.xyz;
}

struct VOut { float4 position [[position]]; float2 uv; };

vertex VOut fullscreenVertex(uint vid [[vertex_id]]) {
  float2 p = float2((vid << 1) & 2, vid & 2);          // a triangle that covers the screen
  VOut o;
  o.position = float4(p * 2.0 - 1.0, 0.0, 1.0);
  o.uv = float2(p.x, 1.0 - p.y);
  return o;
}

fragment float4 studioFragment(VOut in [[stage_in]], constant Uniforms& U [[buffer(0)]], device const float4* parts [[buffer(1)]]) {
  Ctx c{U, parts};
  if (abs(U.magic.x - 1234.5) > 0.01) return float4(1.0, 0.0, 1.0, 1.0);   // Swift and Metal disagree about Uniforms
  float2 ndc = float2(in.position.x / U.res.x * 2.0 - 1.0, 1.0 - in.position.y / U.res.y * 2.0);
  float3 ro, rd;
  cameraRay(c, ndc, ro, rd);
  Hit h = castRay(c, ro, rd);
  float3 col;
  if (h.tHit > 0.0) {
    float3 p = ro + rd * h.tHit;
    Mat m; int idx;
    mapM(c, p, m, idx);
    float3 n = waveNormal(calcNormal(c, p, clamp(0.5 * U.res.z * h.tHit, 2e-4, 5e-3)), p, m);
    col = shadePart(c, p, n, rd, m);
  } else if (h.tFloor > 0.0) {
    float3 p = ro + rd * h.tFloor;
    float2 fwv = fwidth(p.xz);
    col = shadeFloor(c, p, rd, h.tFloor, max(fwv.x, fwv.y));
  } else {
    col = envSky(c, rd) * U.powers.w;
  }
  return float4(finish(c, col), 1.0);
}

// picking: one ray, answer (part row | -1 nothing | -2 floor, hit x, y, z)
kernel void pickKernel(constant Uniforms& U [[buffer(0)]], device const float4* parts [[buffer(1)]], device float4* out [[buffer(2)]],
                       uint gid [[thread_position_in_grid]]) {
  if (gid != 0) return;
  Ctx c{U, parts};
  float3 ro, rd;
  if (U.flags.w == 2) { ro = U.pickRo.xyz; rd = normalize(U.pickRd.xyz); }
  else cameraRay(c, U.pickNdc.xy, ro, rd);
  Hit h = castRay(c, ro, rd);
  if (h.tHit > 0.0) {
    float3 p = ro + rd * h.tHit;
    Mat m; int idx;
    mapM(c, p, m, idx);
    out[0] = float4(float(idx), p);
  } else if (h.tFloor > 0.0) {
    out[0] = float4(-2.0, ro + rd * h.tFloor);
  } else {
    out[0] = float4(-1.0, 0.0, 0.0, 0.0);
  }
}

// ---------- showing the picture, and lines on top ----------
fragment float4 presentFragment(VOut in [[stage_in]], texture2d<float> src [[texture(0)]]) {
  constexpr sampler s(filter::linear, address::clamp_to_edge);
  return float4(src.sample(s, in.uv).rgb, 1.0);
}

// A thick line: each segment instance is drawn as a quad 'width' pixels wide in screen space.
struct Segment { float4 a; float4 b; float4 color; };   // a.w = width in pixels
struct LineUniforms { float4x4 viewProj; float4 viewport; };   // viewport.xy = drawable size in pixels
struct LOut { float4 position [[position]]; float4 color; };

vertex LOut lineVertex(uint vid [[vertex_id]], uint iid [[instance_id]], device const Segment* segs [[buffer(0)]],
                       constant LineUniforms& LU [[buffer(1)]]) {
  Segment s = segs[iid];
  float4 ca = LU.viewProj * float4(s.a.xyz, 1.0), cb = LU.viewProj * float4(s.b.xyz, 1.0);
  // keep both ends in front of the camera
  const float nearW = 1e-3;
  if (ca.w < nearW) ca = mix(ca, cb, (nearW - ca.w) / (cb.w - ca.w + 1e-9));
  if (cb.w < nearW) cb = mix(cb, ca, (nearW - cb.w) / (ca.w - cb.w + 1e-9));
  float2 sa = ca.xy / ca.w * LU.viewport.xy * 0.5, sb = cb.xy / cb.w * LU.viewport.xy * 0.5;
  float2 dir = sb - sa;
  float len = length(dir);
  dir = len > 1e-6 ? dir / len : float2(1.0, 0.0);
  float2 nrm = float2(-dir.y, dir.x) * s.a.w * 0.5;
  uint corner = vid % 6;                                // two triangles
  bool atB = corner == 1 || corner == 4 || corner == 5;
  float side = (corner == 2 || corner == 3 || corner == 5) ? 1.0 : -1.0;   // triangles (A-, B-, A+) and (A+, B-, B+)
  float4 cp = atB ? cb : ca;
  float2 off = nrm * side / (LU.viewport.xy * 0.5) * cp.w;
  LOut o;
  o.position = float4(cp.xy + off, 0.0, cp.w);           // z = 0: always on top
  o.color = s.color;
  return o;
}

fragment float4 lineFragment(LOut in [[stage_in]]) { return in.color; }
