// Chimera modeler: the ray-marching shader.
//
// The scene is an ordered list of parts packed into a float texture (one row per part, 8 texels; layout in
// renderer.js packParts()). Every pixel walks a ray forward by the distance field (sphere tracing). The field is
// rebuilt from the list at every step, so moving a part moves its fillets with it. Nothing is meshed.
//
// Sources: smooth-min formulas from Inigo Quilez, https://iquilezles.org/articles/smin/ (quadratic, cubic, circular
// geometric, exponential; checked 2026-12-03) and hg_sdf fOpUnionChamfer (research/research-2026-12-02-sdf-technique.md).
// Primitive SDFs: sphere, box, torus, ellipsoid as on https://iquilezles.org/articles/distfunctions/; capsule,
// cylinder and cone derived here (2D profile distance, revolved) and checked by the self-test (?selftest).
//
// Blend size k means the same thing for every style: the most the surface moves where two parts meet (Quilez's
// normalisation). The self-test checks this for each style.

export const VERT = /* glsl */`
in vec3 position;
void main() { gl_Position = vec4(position.xy, 0.0, 1.0); }
`;

export const FRAG = /* glsl */`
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
uniform int uShadowSteps;     // 0 = shadows off
uniform int uAOSamples;       // 0 = AO off
uniform float uStepScale;
uniform vec4 uBound;          // scene bounding sphere (w <= 0: empty)
uniform float uFloorY;
uniform int uFloorOn;
uniform vec3 uLightDir;
uniform float uBgLevel;
uniform int uMode;            // 0 render, 1 pick at uPickNdc, 2 pick along uPickRo/uPickRd
uniform vec2 uPickNdc;
uniform vec3 uPickRo;
uniform vec3 uPickRd;

out vec4 outColor;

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

// colour weight of the newer part, 0..1 across the blend zone (our choice; colour only)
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
//  0: pos.xyz, mirror bits      1: code (type | op<<3 | style<<6), zone, bound radius, k
//  2: inverse rotation row 0, round      3: row 1, -      4: row 2, -      5: size.xyz, -      6: colour (linear), -
// op: 0 add, 1 subtract, 2 intersect, 3 paint
// Culling: a part is skipped when its bounding sphere is so far away that the blend returns exactly what it had
// (see WHAT-THIS-IS.md). Intersect is never skipped. Paint never changes the distance.

float partDist(int i, vec3 v, int code) {
  vec4 r0 = T(i, 2), r1 = T(i, 3), r2 = T(i, 4), s = T(i, 5);
  vec3 q = vec3(dot(r0.xyz, v), dot(r1.xyz, v), dot(r2.xyz, v));
  return sdPrim(code & 7, q, s.xyz, r0.w);
}

float mapD(vec3 p) {
  float d = 1e9;
  for (int i = 0; i < uCount; i++) {
    vec4 t1 = T(i, 1);
    int code = int(t1.x + 0.5);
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
  return d;
}

// distance plus colour and the index of the part that owns this point (for picking)
float mapC(vec3 p, out vec3 col, out int idx) {
  float d = 1e9;
  col = vec3(0.5);
  idx = -1;
  for (int i = 0; i < uCount; i++) {
    vec4 t1 = T(i, 1);
    int code = int(t1.x + 0.5);
    int op = (code >> 3) & 7;
    vec4 t0 = T(i, 0);
    vec3 v = mirrorP(p, t0.xyz, int(t0.w + 0.5)) - t0.xyz;
    float lb = length(v) - t1.z;
    if (op == 3) {
      if (lb >= max(t1.w, 1e-4)) continue;
      float bp = partDist(i, v, code);
      float w = 1.0 - smoothstep(0.0, max(t1.w, 1e-4), bp);
      col = mix(col, T(i, 6).rgb, w);
      if (w > 0.5) idx = i;
      continue;
    }
    if (op == 0 && lb >= max(d, 0.0) + t1.y) continue;
    if (op == 1 && lb >= max(-d, 0.0) + t1.y) continue;
    float b = partDist(i, v, code);
    int st = (code >> 6) & 7;
    float cz = 0.6 * t1.w;  // colours change within the blend itself, so each part keeps its own colour
    float w;
    if (op == 0) { w = wt(d - b, cz); d = smin2(d, b, t1.w, st); }
    else if (op == 1) { w = wt(-b - d, cz); d = -smin2(-d, b, t1.w, st); }
    else { w = wt(b - d, cz); d = -smin2(-d, -b, t1.w, st); }
    if (op != 1) col = mix(col, T(i, 6).rgb, w);   // a cut keeps the colour of what it cuts into
    if (w > 0.5) idx = i;                          // but clicking the cut surface still selects the cutter
  }
  return d;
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

float march(vec3 ro, vec3 rd, float tmin, float tmax) {
  float t = tmin;
  for (int i = 0; i < 1024; i++) {
    if (i >= uMaxSteps) break;
    float d = mapD(ro + rd * t);
    if (d < max(1e-4, 0.5 * uPixEps * t)) return t;
    t += d * uStepScale;
    if (t > tmax) break;
  }
  return -1.0;
}

vec3 calcNormal(vec3 p, float e) {
  const vec2 k = vec2(1.0, -1.0);
  return normalize(k.xyy * mapD(p + k.xyy * e) + k.yyx * mapD(p + k.yyx * e) +
                   k.yxy * mapD(p + k.yxy * e) + k.xxx * mapD(p + k.xxx * e));
}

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

vec3 sky(vec3 rd) {
  float y = clamp(rd.y, -1.0, 1.0);
  vec3 hor = vec3(0.105, 0.112, 0.128) * uBgLevel;
  vec3 top = vec3(0.028, 0.031, 0.040) * uBgLevel;
  return mix(hor, top, smoothstep(0.0, 0.7, y));
}

vec3 shadePart(vec3 p, vec3 n, vec3 rd, vec3 alb) {
  vec3 L = normalize(uLightDir);
  float dif = max(dot(n, L), 0.0);
  float sh = dif > 0.0 ? softShadow(p + n * 0.003, L, 10.0) : 0.0;
  float ao = calcAO(p, n);
  vec3 h = normalize(L - rd);
  float spe = pow(max(dot(n, h), 0.0), 40.0) * dif * sh;
  float fre = pow(clamp(1.0 + dot(n, rd), 0.0, 1.0), 4.0);
  vec3 lin = vec3(0.0);
  lin += dif * sh * vec3(1.0, 0.96, 0.90) * 1.15;                     // key light
  lin += (0.55 + 0.45 * n.y) * vec3(0.22, 0.25, 0.32) * ao;            // sky fill
  lin += clamp(-n.y, 0.0, 1.0) * vec3(0.15, 0.14, 0.13) * ao;          // floor bounce (keeps undersides from going black)
  vec3 c = alb * lin;
  c += spe * 0.25;
  c += fre * ao * vec3(0.06, 0.07, 0.09);
  return c;
}

vec3 shadeFloor(vec3 p, vec3 rd, float t) {
  vec3 base = vec3(0.050, 0.052, 0.058);
  vec2 g = p.xz;
  vec2 fw = max(fwidth(g), vec2(1e-5));
  vec2 a = abs(fract(g - 0.5) - 0.5) / fw;                    // 1-unit lines
  vec2 a4 = abs(fract(g * 4.0 - 0.5) - 0.5) / (fw * 4.0);     // quarter-unit lines
  float major = 1.0 - min(min(a.x, a.y), 1.0);
  float minor = 1.0 - min(min(a4.x, a4.y), 1.0);
  float fadeMinor = clamp(1.0 - 8.0 * max(fw.x, fw.y), 0.0, 1.0);
  base += vec3(0.030, 0.033, 0.040) * major + vec3(0.010, 0.011, 0.014) * minor * fadeMinor;
  // the x = 0 and z = 0 lines: orange and blue (colour-blind safe: never a red/green pair)
  vec2 ax = abs(g) / fw;
  base = mix(base, vec3(0.45, 0.22, 0.04), (1.0 - min(ax.y, 1.0)) * 0.8);   // the X axis runs along z = 0
  base = mix(base, vec3(0.05, 0.16, 0.45), (1.0 - min(ax.x, 1.0)) * 0.8);   // the Z axis runs along x = 0
  vec3 L = normalize(uLightDir);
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
  vec3 lin = vec3(0.30, 0.33, 0.40) * ao + max(L.y, 0.0) * sh * vec3(1.0, 0.96, 0.90) * 1.0;
  vec3 c = base * lin;
  float fog = 1.0 - exp(-0.035 * t);
  return mix(c, sky(rd), clamp(fog, 0.0, 1.0));
}

vec3 tonemap(vec3 c) {
  // a soft shoulder (1 - e^-x) that keeps a lit part close to the colour that was picked; ACES washed the colours out
  c = 1.0 - exp(-1.1 * c);
  return pow(clamp(c, 0.0, 1.0), vec3(1.0 / 2.2));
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
      if (t1 > t0) tHit = march(ro, rd, t0, t1);
    }
  }

  if (uMode != 0) {
    if (tHit > 0.0) {
      vec3 p = ro + rd * tHit;
      vec3 c; int idx;
      mapC(p, c, idx);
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
    vec3 alb; int idx;
    mapC(p, alb, idx);
    vec3 n = calcNormal(p, clamp(0.5 * uPixEps * tHit, 2e-4, 5e-3));
    col = shadePart(p, n, rd, alb);
    tDepth = tHit;
  } else if (tFloor > 0.0) {
    vec3 p = ro + rd * tFloor;
    col = shadeFloor(p, rd, tFloor);
    tDepth = tFloor;
  } else {
    col = sky(rd);
  }
  outColor = vec4(tonemap(col), 1.0);
  if (tDepth > 0.0) {
    vec4 clip = uViewProj * vec4(ro + rd * tDepth, 1.0);
    gl_FragDepth = clamp(0.5 * clip.z / clip.w + 0.5, 0.0, 1.0);
  } else {
    gl_FragDepth = 1.0;
  }
}
`;
