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
  float4 sunCol;      // rgb: the sun's colour (linear); w: cloud cover 0..1 (the open-sky world)
  float4 sky;         // x cloud size, y cloud pattern seed
  float4 gridO;       // the part grid (Renderer.swift buildPartGrid): corner xyz, w one cell
  float4 gridX;       // x the margin every left-out part is at least that far beyond its cell
  int4 gridN;         // cells along x, y, z; w = 1 when the grid is in use
  float4 lights;      // x first light row in the parts buffer, y light count (Model.swift appendLights)
  float4 haze;        // x thickness at the ground (per metre, 0 = none), y the height over which it thins to 1/e
  float4 hazeCol;     // rgb: the haze's own light (linear)
  float4 water;       // x 1 = the floor is open water, y waves (amplitude), z choppiness, w foam
  float4 waterCol;    // rgb: the water body's colour (linear)
  float4 ocean;       // x how far out the true wave surface is traced (metres; the flat sea beyond), y the fold (Jacobian)
                      // under which whitecaps lie (measured coverage for the wind, Ocean.swift), z the same for foam trails
  float4 dev;         // the deviation overlay (Deviation.swift): x 1 = on, y the legend's full scale (metres), z the reference's row
};

constant float PI = 3.14159265358979;

struct PTParams {
  int4 a;      // x unused, y bounces, z first row, w row count (photon pass: x grid, y pass, z first photon, w photons)
  float4 b;    // x aperture, y focus distance, z brightest sample allowed, w glass tint strength
  float4 recv; // the floor patch the caustic map covers: centre x, centre z, half size; w = 1 when the map holds anything
  float4 c;    // x 1 / photon passes, y map resolution, z map texel size in world units, w splat radius in texels
  float4 launch; // photons start over a square facing the sun: centre xyz, half size w
  float4 hash;   // caustics on any surface: x the hash grid's cell size (world units), y = 1 when it holds anything
};

// ---------- caustics on any surface ----------
// Photons that reach a diffuse surface (other than the floor, which has its own map) after bouncing off glass, water or a
// mirror add their power to the cell of a 3D grid they land in. The grid is a hash table (only cells that receive light
// take space), keyed so two cells can never mix: a slot holds its cell's key, and a full slot sends the cell onwards.
constant uint HASH_N = 1u << 21;              // slots; must match `hashSlots` in Renderer.swift
// Keys and slots come from a full avalanche mix (lowbias32, C. Wellons, nullprogram.com), chained over x, y and z, two different ways.
// (XOR-ed products were tried first and collided: on a flat 393 x 393 patch of cells 16% of them shared a key.)
inline uint mix32(uint h) { h ^= h >> 16; h *= 0x7feb352du; h ^= h >> 15; h *= 0x846ca68bu; h ^= h >> 16; return h; }
inline uint cellKey(int3 c) { uint k = mix32(uint(c.x) + mix32(uint(c.y) + mix32(uint(c.z) + 0x9e3779b9u))); return k == 0u ? 1u : k; }
inline uint cellSlot(int3 c) { return mix32(uint(c.z) ^ mix32(uint(c.y) ^ mix32(uint(c.x) ^ 0x85ebca6bu))) & (HASH_N - 1u); }
float3 hashFlux(device const uint* keys, device const float* flux, int3 c) {
  uint key = cellKey(c), s = cellSlot(c);
  for (int i = 0; i < 16; i++) {
    uint k = keys[s];
    if (k == key) return float3(flux[s * 3u], flux[s * 3u + 1u], flux[s * 3u + 2u]);
    if (k == 0u) break;
    s = (s + 1u) & (HASH_N - 1u);
  }
  return float3(0.0);
}
// Irradiance from caustic photons at p on a surface facing n. The cell is jittered across the surface by j (cells, each
// in -0.5..0.5) so the grid's squares blur away over samples. A plane through a grid crosses cells with an average area of
// cell^2 / (|nx| + |ny| + |nz|), which turns the cell's power into irradiance.
float3 causticHashAt(constant PTParams& P, device const uint* keys, device const float* flux, float3 p, float3 n, float2 j) {
  if (P.hash.y <= 0.0) return float3(0.0);
  float r = P.hash.x;
  float3 t1 = normalize(abs(n.y) < 0.9 ? cross(n, float3(0.0, 1.0, 0.0)) : cross(n, float3(1.0, 0.0, 0.0)));
  float3 t2 = cross(n, t1);
  float3 q = p + (t1 * j.x + t2 * j.y) * r;
  float area = r * r / max(abs(n.x) + abs(n.y) + abs(n.z), 1.0);
  return hashFlux(keys, flux, int3(floor(q / r))) * P.c.x / area;
}
void hashDeposit(device atomic_uint* keys, device atomic_float* flux, int3 c, float3 v) {
  uint key = cellKey(c), s = cellSlot(c);
  for (int i = 0; i < 16; i++) {
    uint k = atomic_load_explicit(&keys[s], memory_order_relaxed);
    for (int t = 0; t < 4 && k == 0u; t++) {
      uint e = 0u;
      if (atomic_compare_exchange_weak_explicit(&keys[s], &e, key, memory_order_relaxed, memory_order_relaxed)) k = key;
      else k = e;                                          // someone else took it (or a spurious failure: e is still 0)
    }
    if (k == key) {
      atomic_fetch_add_explicit(&flux[s * 3u], v.x, memory_order_relaxed);
      atomic_fetch_add_explicit(&flux[s * 3u + 1u], v.y, memory_order_relaxed);
      atomic_fetch_add_explicit(&flux[s * 3u + 2u], v.z, memory_order_relaxed);
      return;
    }
    s = (s + 1u) & (HASH_N - 1u);
  }
}

float3 causticAt(constant PTParams& P, device const float* caus, float2 xz) {
  if (P.recv.w <= 0.0) return float3(0.0);
  int res = int(P.c.y);
  float2 uv = (xz - P.recv.xy) / (2.0 * P.recv.z) + 0.5;
  if (any(uv < 0.0) || any(uv > 1.0)) return float3(0.0);
  float2 q = uv * float(res) - 0.5;
  int2 i0 = int2(floor(q));
  float2 f = q - float2(i0);
  float3 acc = float3(0.0);
  for (int j = 0; j < 2; j++) for (int i = 0; i < 2; i++) {
    int2 t = clamp(i0 + int2(i, j), int2(0), int2(res - 1));
    int k = (t.y * res + t.x) * 3;
    float w = (i == 0 ? 1.0 - f.x : f.x) * (j == 0 ? 1.0 - f.y : f.y);
    acc += w * float3(caus[k], caus[k + 1], caus[k + 2]);
  }
  return acc * P.c.x;
}


// A mesh part's distance field (see Mesh.swift): a grid of 8x8x8-cell bricks; bricks near the surface keep all 9x9x9
// of their points, the rest of the grid one value per brick corner. Distances are stored in cells, negative inside.
// Must match `MeshInfoGPU` in Mesh.swift (5 x 16 bytes, then three GPU addresses and padding: 112 bytes).
struct MeshInfo {
  float4 a;                     // the grid's corner in the mesh's units (xyz), one cell (w)
  float4 b;                     // the middle of the mesh's box
  float4 c;                     // half the mesh's box
  uint4 d;                      // grid size in cells
  uint4 e;                      // grid size in bricks
  device const uint* index;     // per brick: 0 = far from the surface (use coarse), else 1 + its number in bricks
  device const half* coarse;    // one value per brick corner, e + 1 per axis
  device const half* bricks;    // the kept bricks at their levels (Adaptive.swift)
  ulong pad;
};

// cells: per grid cell (first entry, count) into list; list entries are part row | object number << 10
struct Ctx { constant Uniforms& U; device const float4* parts; device const MeshInfo* meshes; device const uint2* cells; device const uint* list;
             device const float4* ocean; };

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

// a mesh part: q in the part's own frame, s its half size in the world. The part's box maps onto the mesh's box (so a
// size other than the mesh's own proportions stretches it, and the distance is scaled by the smallest stretch, which
// keeps it safe to march). grow pushes the surface out (or in, when negative): the part's Rounding.
float meshDist(Ctx c, int slot, float3 q, float3 s, float grow) {
  device const MeshInfo& M = c.meshes[slot];
  float3 sc = max(s, float3(1e-6)) / max(M.c.xyz, float3(1e-9));     // world units per mesh unit, along each axis
  float3 g = (M.b.xyz + q / sc - M.a.xyz) / M.a.w;                   // the grid, in cells
  float3 gc = clamp(g, float3(0.0), float3(M.d.xyz));
  float outside = length(g - gc);                                    // past the grid's edge: add the distance to it
  uint3 B = M.e.xyz;
  uint3 b = min(uint3(gc * 0.125), B - 1u);
  uint slotB = M.index[(b.z * B.y + b.y) * B.x + b.x];
  float v;
  if (slotB != 0u) {
    // a kept brick at its level (Adaptive.swift): 0 = 9^3 points every cell, 1 = 5^3 every 2nd, 2 = 3^3 every 4th; the entry
    // is level << 30 | (offset in 27-value units + 1). MUST MATCH MeshVolume.sample.
    int lev = int(slotB >> 30u), n = 8 >> lev, P = n + 1;
    device const half* br = M.bricks + ((slotB & 0x3FFFFFFFu) - 1u) * 27u;
    float3 l = (gc - float3(b) * 8.0) / float(1 << lev);
    int3 i0 = min(int3(l), int3(n - 1));
    float3 f = l - float3(i0);
    int o = i0.z * P * P + i0.y * P + i0.x, PP = P * P;
    float c00 = mix(float(br[o]), float(br[o + 1]), f.x), c10 = mix(float(br[o + P]), float(br[o + P + 1]), f.x);
    float c01 = mix(float(br[o + PP]), float(br[o + PP + 1]), f.x), c11 = mix(float(br[o + PP + P]), float(br[o + PP + P + 1]), f.x);
    v = mix(mix(c00, c10, f.y), mix(c01, c11, f.y), f.z);
  } else {
    uint sy = B.x + 1u, sz = (B.x + 1u) * (B.y + 1u);
    float3 l = gc * 0.125;
    int3 i0 = min(int3(l), int3(B) - 1);
    float3 f = l - float3(i0);
    uint o = uint(i0.z) * sz + uint(i0.y) * sy + uint(i0.x);
    device const half* co = M.coarse;
    float c00 = mix(float(co[o]), float(co[o + 1u]), f.x), c10 = mix(float(co[o + sy]), float(co[o + sy + 1u]), f.x);
    float c01 = mix(float(co[o + sz]), float(co[o + sz + 1u]), f.x), c11 = mix(float(co[o + sz + sy]), float(co[o + sz + sy + 1u]), f.x);
    v = mix(mix(c00, c10, f.y), mix(c01, c11, f.y), f.z);
  }
  // Past the grid's edge, "the value at the edge + the way to it" is an upper bound, and sphere tracing needs a lower one:
  // stepping by it jumped rays straight past a thin spear near the grid's edge (Athene, 2026-12-04). Both of these are
  // safe: the distance to the mesh's own box (the grid minus its padding), and the edge value minus the way to the edge.
  // At the edge itself the second is the edge value, so the field stays continuous.
  if (outside > 0.0) {
    float3 bl = (M.b.xyz - M.c.xyz - M.a.xyz) / M.a.w, bh = (M.b.xyz + M.c.xyz - M.a.xyz) / M.a.w;
    float dbox = length(max(max(bl - g, g - bh), float3(0.0)));
    v = max(dbox, v - outside);
  }
  return v * M.a.w * min(sc.x, min(sc.y, sc.z)) - grow;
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

// ---------- the fabric (Model.swift FabricSpec): rounded tiles, or square rings, lying on a wave surface ----------
// Block rows (fabricGPU): F0 pitch, tile (strand) half size, corner radius, edge rounding; F1 wave kind, height, wavenumber,
// direction; F2 dent centre x, z, depth, radius; F3 hole half size, slab, L, hole corner radius; F4 pattern (0 tiles,
// 1 weave), the weave's rise and dip.
// The surface's height at the sheet's own (x, z) and its slope g: the same maths as Model.swift fabricHeight. B is the
// part's block (B[1] the wave, B[2] the first dent, B[4].z how many more dents follow from B[5]).
float fabricH(device const float4* B, float2 x, thread float2& g) {
  float4 F1 = B[1], F2 = B[2];
  float h = 0.0;
  g = float2(0.0);
  int kind = int(F1.x + 0.5);
  float amp = F1.y, k = F1.z, ang = F1.w;
  if (kind == 1) {                                   // swell: three waves crossing, each a golden angle from the last
    const float w[3] = {1.0, 0.55, 0.3}, m[3] = {1.0, 1.43, 2.07}, ph[3] = {0.0, 1.7, 4.1};
    for (int j = 0; j < 3; j++) {
      float a = ang + 2.39996 * float(j);
      float2 d = float2(cos(a), sin(a));
      float kk = k * m[j], s = amp * w[j] / 1.85, arg = kk * dot(d, x) + ph[j];
      h += s * sin(arg);
      g += s * kk * cos(arg) * d;
    }
  } else if (kind == 2) {                            // egg crate
    float ca = cos(ang), sa = sin(ang), u = ca * x.x + sa * x.y, v = -sa * x.x + ca * x.y;
    float su = sin(k * u), cu = cos(k * u), sv = sin(k * v), cv = cos(k * v);
    h = amp * su * sv;
    float gu = amp * k * cu * sv, gv = amp * k * su * cv;
    g = float2(gu * ca - gv * sa, gu * sa + gv * ca);
  } else if (kind == 3) {                            // ripples spreading from the dent's centre, fading over two wavelengths
    float2 dd = x - F2.xy;
    float eps = 0.5 / max(k, 1e-6), D = 4.0 * PI / max(k, 1e-6);
    float r = sqrt(dot(dd, dd) + eps * eps), e = exp(-r / D);
    h = amp * cos(k * r) * e;
    g = amp * e * (-k * sin(k * r) - cos(k * r) / D) * dd / r;
  }
  int nd = int(B[4].z + 0.5);
  for (int m = -1; m < nd; m++) {                    // the dents: the first, then the others
    float4 D = m < 0 ? F2 : B[5 + m];
    if (D.z == 0.0) continue;
    float2 dd = x - D.xy;
    float R2 = D.w * D.w, e = exp(-dot(dd, dd) / R2);
    h -= D.z * e;
    g += D.z * 2.0 * e / R2 * dd;
  }
  return h;
}
float rrect(float2 p, float b, float r) { float2 q = abs(p) - b + r; return length(max(q, float2(0.0))) + min(max(q.x, q.y), 0.0) - r; }
// one tile in its own frame (uw across it, v up from its middle): its outline seen from above (a ring if it has a hole),
// shrunk by the edge rounding, then thickened to the tile's half thickness ht with that rounding on every edge
float tileDist(float2 uw, float v, float4 F0, float4 F3, float ht) {
  float re = F0.w;
  float d2 = rrect(uw, F0.y - re, max(F0.z - re, 0.0));
  if (F3.x > 0.0) d2 = max(d2, -rrect(uw, F3.x + re, F3.w + re));
  float2 e = float2(d2, abs(v) - ht + re);
  return min(max(e.x, e.y), 0.0) + length(max(e, float2(0.0))) - re;
}
// The weave (Model.swift weaveTop has the same strands): q is moved into the surface's own coordinates, (u, v) where its
// foot on the surface is and w its height along the normal there (one refinement step), and the strands are measured
// there: the strand along x at v = j pitch rises a cos(pi u / pitch), alternate ones dip, the strands along z do the
// opposite; each a rounded ribbon (half width F0.y, half thickness s.y, edges F0.w), measured upright on its own slope.
// The map to surface coordinates is close to, not exactly, a distance-keeping one: the 0.8 keeps the steps short of it.
float rbox2(float2 p, float2 b, float r) { float2 q = abs(p) - b + r; return length(max(q, float2(0.0))) + min(max(q.x, q.y), 0.0) - r; }
// a strand's cross-section: a rounded ribbon, blended toward a full oval (no flat face, no edge anywhere) by `oval`; the oval
// is the same close estimate as the ellipsoid shape's (sdPrim), good to march near the strand
float strand2(float2 p, float2 b, float r, float oval) {
  float d = rbox2(p, b, r);
  if (oval <= 0.0) return d;
  float k0 = length(p / b), k1 = length(p / (b * b));
  return mix(d, k1 < 1e-9 ? -min(b.x, b.y) : k0 * (k0 - 1.0) / k1, oval);
}
float weaveDist(device const float4* B, float3 q, float3 s, float h, float2 g, float4 F0, float4 F4) {
  float p = F0.x, hw = F0.y, re = F0.w, ht = s.y, a = F4.y, k = PI / p;
  float L = sqrt(1.0 + dot(g, g));
  float w = (q.y - h) / L;
  float2 uv = q.xz + w * g / L, g2;
  float h2 = fabricH(B, uv, g2);
  w = dot(q - float3(uv.x, h2, uv.y), normalize(float3(-g2.x, 1.0, -g2.y)));
  int2 n = int2(floor(s.xz / p + 1e-4));
  float2 ends = float2(n) * p + hw;                   // where the strands stop
  int j0 = int(round(uv.y / p)), i0 = int(round(uv.x / p));
  float d = 1e9;
  for (int t = -1; t <= 1; t++) {
    int j = clamp(j0 + t, -n.y, n.y);                 // a strand along x
    float sg = (j & 1) == 0 ? 1.0 : -1.0;
    float wc = a * sg * cos(k * uv.x), sl = a * sg * k * sin(k * uv.x);
    float dd = strand2(float2(uv.y - float(j) * p, (w - wc) / sqrt(1.0 + sl * sl)), float2(hw, ht), re, F4.w);
    d = min(d, max(dd, abs(uv.x) - ends.x));
    int i = clamp(i0 + t, -n.x, n.x);                 // a strand along z
    sg = (i & 1) == 0 ? 1.0 : -1.0;
    wc = -a * sg * cos(k * uv.y); sl = a * sg * k * sin(k * uv.y);
    dd = strand2(float2(uv.x - float(i) * p, (w - wc) / sqrt(1.0 + sl * sl)), float2(hw, ht), re, F4.w);
    d = min(d, max(dd, abs(uv.y) - ends.y));
  }
  return 0.8 * d;
}
// q in the sheet's own frame, s = (half width, half tile thickness, half depth). Far from the sheet: a bound that is always
// safe (the tiles all lie within `slab` of the surface, which climbs at most L per unit across). Near it: the exact
// distance to the nine tiles around q; any other tile is at least a pitch away across, farther than one of these.
float fabricDist(Ctx c, int i, float3 q, float3 s) {
  int r = int(T(c, i, 7).x + 0.5);
  device const float4* B = c.parts + r;
  float4 F0 = B[0], F3 = B[3], F4 = B[4];
  float pitch = F0.x;
  float2 g;
  float h = fabricH(B, q.xz, g);
  float far = max((abs(q.y - h) - F3.y) / F3.z, length(max(abs(q.xz) - (s.xz + pitch), float2(0.0))));
  if (far > 0.5 * pitch) return far;
  if (F4.x > 0.5) return weaveDist(B, q, s, h, g, F0, F4);
  int2 n = int2(floor(s.xz / pitch + 1e-4));        // tiles run from -n to n
  int2 b = clamp(int2(round(q.xz / pitch)), -n, n);
  float d = 1e9;
  for (int j = -1; j <= 1; j++) for (int k = -1; k <= 1; k++) {
    int2 t = b + int2(k, j);
    if (abs(t.x) > n.x || abs(t.y) > n.y) continue;
    float2 cxz = float2(t) * pitch, gt;
    float hc = fabricH(B, cxz, gt);
    float3 nrm = normalize(float3(-gt.x, 1.0, -gt.y)), t1 = normalize(float3(1.0, gt.x, 0.0)), t2 = cross(t1, nrm);
    float3 dv = q - float3(cxz.x, hc, cxz.y);
    d = min(d, tileDist(float2(dot(dv, t1), dot(dv, t2)), dot(dv, nrm), F0, F3, s.y));
  }
  return d;
}

// ---------- profiles: extrude and revolve (Profiles.swift, Sketch.swift) ----------
// A profile's block: [0] (segments, z centre, z half-length, tan taper), [1] (revolve angle), then two rows a segment:
// (a, b) and (bulge): straight, or a true circular arc (0 straight, +-1 a half circle, + bows to the left of a -> b).
// The exact signed distance to all of them: the nearest segment or arc; inside by even-odd crossings of the chords,
// flipped again inside each arc's sliver between its chord and the arc (Inigo Quilez's sdPolygon, extended with arcs and
// any number of loops: a loop inside a loop is a hole).
float sdSegs(device const float4* S, int n, float2 p) {
  if (n < 1) return 1e9;
  float d = 1e9;
  bool inside = false;
  for (int i = 0; i < n; i++) {
    float4 ab = S[2 * i];
    float2 a = ab.xy, b = ab.zw, e = b - a;
    if ((a.y > p.y) != (b.y > p.y) && p.x < a.x + (p.y - a.y) * e.x / (b.y - a.y)) inside = !inside;
    float bl = clamp(S[2 * i + 1].x, -1.0, 1.0), L = length(e);
    if (abs(bl) < 1e-3 || L < 1e-7) {
      float2 w = p - a;
      d = min(d, length(w - e * clamp(dot(w, e) / max(dot(e, e), 1e-12), 0.0, 1.0)));
      continue;
    }
    float2 nrm = float2(-e.y, e.x) / L, m = (a + b) * 0.5;
    float sg = bl * L * 0.5;
    float R = (L * L * 0.25 + sg * sg) / (2.0 * abs(sg));
    float2 apex = m + nrm * sg, cc = apex - nrm * sign(sg) * R;
    float2 u = p - cc, ua = a - cc, ub = b - cc, uc = apex - cc;
    float turn = sign(ua.x * uc.y - ua.y * uc.x);
    bool within = turn * (ua.x * u.y - ua.y * u.x) >= 0.0 && turn * (u.x * ub.y - u.y * ub.x) >= 0.0;
    float lu = length(u);
    d = min(d, within ? abs(lu - R) : min(length(p - a), length(p - b)));
    // in the sliver between chord and arc; a point exactly on the chord goes to the arc that bows up (or, level, right),
    // so a circle's two halves, which share their chord, never both claim it nor both drop it
    float side = dot(p - m, nrm) * sg;
    float2 bow = nrm * sign(sg);
    bool tie = bow.y > 0.0 || (bow.y == 0.0 && bow.x > 0.0);
    if (lu < R && (side > 0.0 || (side == 0.0 && tie))) inside = !inside;
  }
  return inside ? -d : d;
}
float sdProfile(device const float4* B, float2 p) { return sdSegs(B + 2, int(B[0].x + 0.5), p); }
// Sweep (mode 1): the profile carried along a path drawn in the part's plane (z = 0). At a point, the nearest place on
// the path gives the profile's two coordinates: u, across (left of the way the path runs, +), and v, up (z). Past an
// open end, the end's flat face caps it. Closed paths (frames, rings, gaskets) have no ends.
float sweepDist(device const float4* B, float3 q) {
  int nP = int(B[0].x + 0.5), nQ = int(B[1].z + 0.5);
  device const float4* Q = B + 2 + 2 * nP;
  float best = 1e9, along = -1e9;
  float2 bc = float2(0.0), bt = float2(1.0, 0.0);
  bool capped = false, joint = false;
  float2 p = q.xy;
  for (int k = 0; k < nQ; k++) {
    float4 ab = Q[2 * k], f = Q[2 * k + 1];
    float2 a = ab.xy, b = ab.zw, e = b - a;
    float bl = clamp(f.x, -1.0, 1.0), L = length(e);
    float2 c, t;
    int atEnd = 0;                                        // 1 clamped at a, 2 at b
    if (abs(bl) < 1e-3 || L < 1e-7) {
      float s = dot(p - a, e) / max(dot(e, e), 1e-12);
      if (s <= 0.0) atEnd = 1; else if (s >= 1.0) atEnd = 2;
      c = a + e * clamp(s, 0.0, 1.0); t = e / max(L, 1e-12);
    } else {
      float2 nrm = float2(-e.y, e.x) / L, m = (a + b) * 0.5;
      float sg = bl * L * 0.5, R = (L * L * 0.25 + sg * sg) / (2.0 * abs(sg));
      float2 apex = m + nrm * sg, cc = apex - nrm * sign(sg) * R;
      float2 u = p - cc, ua = a - cc, ub = b - cc, uc = apex - cc;
      float turn = sign(ua.x * uc.y - ua.y * uc.x);
      bool within = turn * (ua.x * u.y - ua.y * u.x) >= 0.0 && turn * (u.x * ub.y - u.y * ub.x) >= 0.0;
      float2 r;
      if (within) { r = normalize(u); c = cc + r * R; }
      else if (length(p - a) < length(p - b)) { c = a; r = normalize(ua); atEnd = 1; }
      else { c = b; r = normalize(ub); atEnd = 2; }
      t = bl < 0.0 ? float2(-r.y, r.x) : float2(r.y, -r.x);   // counter-clockwise when it bows right of a -> b
    }
    float d = length(p - c);
    if (d < best - 1e-7) {
      best = d; bc = c; bt = t;
      capped = (atEnd == 1 && f.y > 0.5) || (atEnd == 2 && f.z > 0.5);
      along = atEnd == 1 ? dot(p - a, -t) : (atEnd == 2 ? dot(p - b, t) : -1e9);
      joint = atEnd != 0 && !capped;
    }
  }
  // across the path: on a segment, the signed offset from it; round a corner the path turns (the nearest place is the
  // corner itself), the distance from the corner, on the side it lies: the profile turns round the corner (a round join)
  // instead of running on past it
  float side = bt.x * (p - bc).y - bt.y * (p - bc).x;
  float u = joint ? sign(side) * length(p - bc) : side;
  float d2 = sdSegs(B + 2, nP, float2(u, q.z));
  if (!capped) return d2;
  float2 w = float2(d2, along);
  return min(max(w.x, w.y), 0.0) + length(max(w, float2(0.0)));
}
// Loft (mode 2): the bottom profile at the extent's start blending into the top one at its end (their distances mixed
// by height), capped flat at both; the step factor (B[0].w) allows for how far the blend leans.
float loftDist(device const float4* B, float3 q, float rnd) {
  int nA = int(B[0].x + 0.5), nB = int(B[1].z + 0.5);
  float zc = B[0].y, zh = max(B[0].z, 1e-6);
  float t = clamp((q.z - (zc - zh)) / (2.0 * zh), 0.0, 1.0);
  float r = clamp(rnd, 0.0, zh * 0.99);
  float d2 = mix(sdSegs(B + 2, nA, q.xy), sdSegs(B + 2 + 2 * nA, nB, q.xy), t) + r;
  float2 w = float2(d2, abs(q.z - zc) - zh + r);
  return (min(max(w.x, w.y), 0.0) + length(max(w, float2(0.0))) - r) * B[0].w;
}
// Extrude: the profile pushed along z over its extent, every edge rounded by the part's rounding; a taper narrows it as
// it goes out (the profile offset inward by the height times tan, measured from the extent's start; the bound shrinks
// by 1/sqrt(1 + tan^2) so steps stay safe). Revolve: the profile in the (radius, height) plane spun round y, all the way
// or through its angle (from +x toward +z), its two cut faces closed by the profile itself.
float profileDist(Ctx c, int i, float3 q, float3 s, float rnd, int type) {
  device const float4* B = c.parts + int(T(c, i, 7).x + 0.5);
  if (type == 9) {
    int mode = int(B[1].y + 0.5);
    if (mode == 1) return sweepDist(B, q);
    if (mode == 2) return loftDist(B, q, rnd);
    float zc = B[0].y, zh = max(B[0].z, 1e-6), tt = B[0].w;
    float z = q.z - zc;
    float r = clamp(rnd, 0.0, zh * 0.99);
    float d2 = sdProfile(B, q.xy) + r + abs(q.z) * tt;     // the taper grows with the distance from the sketch's plane, either way
    float2 e = float2(d2, abs(z) - zh + r);
    return (min(max(e.x, e.y), 0.0) + length(max(e, float2(0.0))) - r) / sqrt(1.0 + tt * tt);
  }
  float ang = B[1].x, rr = length(q.xz);
  float d = sdProfile(B, float2(rr, q.y));
  if (ang >= 6.2831) return d;
  float a = atan2(q.z, q.x);
  if (a < 0.0) a += 6.2831853;
  float2 c0 = float2(1.0, 0.0), c1 = float2(cos(ang), sin(ang));
  // each cut face: the profile standing in the half-plane at that angle
  float best = 1e9;
  for (int k = 0; k < 2; k++) {
    float2 cd = k == 0 ? c0 : c1, cn = float2(-cd.y, cd.x);
    float u = dot(q.xz, cd), h = abs(dot(q.xz, cn));
    float dp = sdProfile(B, float2(u, q.y));
    best = min(best, dp > 0.0 ? sqrt(dp * dp + h * h) : h);   // off the face's region: corner distance; on it: straight across
  }
  if (a <= ang) return d < 0.0 ? max(d, -best) : d;      // within the turn: the profile, held inside by the cut faces
  return best;                                            // past it: the nearer cut face
}

float fbmN(float3 x, int oct);
// ---------- terrain (Terrain.swift) ----------
// A terrain's block: [0] (texels across R, tiles across T, look, snow line); then T*T tile slopes, four to a row (the
// steepest the ground gets in the tile and round it, height 0...1 per texel); then R*R texels (height 0...1, flow,
// deposit, 0), row-major from the part's (-x, -z) corner. The ground is a Catmull-Rom surface through the texels (smooth
// normals up close); the distance is the height gap over the local slope bound (Lipschitz, per tile), never a step past
// the tile's neighbours, and never less than the box's.
inline float4 terrTex(device const float4* B, int R, int T, int x, int z) {
  return B[1 + (T * T + 3) / 4 + clamp(z, 0, R - 1) * R + clamp(x, 0, R - 1)];
}
inline float terrCR(float p0, float p1, float p2, float p3, float t) {
  return 0.5 * (2.0 * p1 + (p2 - p0) * t + (2.0 * p0 - 5.0 * p1 + 4.0 * p2 - p3) * t * t + (-p0 + 3.0 * p1 - 3.0 * p2 + p3) * t * t * t);
}
float terrainHeight01(device const float4* B, float2 uv) {
  int R = int(B[0].x + 0.5), T = int(B[0].y + 0.5);
  float2 g = clamp(uv, 0.0, 1.0) * float(R - 1);
  int2 i0 = int2(floor(g));
  float2 f = g - float2(i0);
  float r[4];
  for (int j = 0; j < 4; j++) {
    int z = i0.y - 1 + j;
    r[j] = terrCR(terrTex(B, R, T, i0.x - 1, z).x, terrTex(B, R, T, i0.x, z).x, terrTex(B, R, T, i0.x + 1, z).x, terrTex(B, R, T, i0.x + 2, z).x, f.x);
  }
  return terrCR(r[0], r[1], r[2], r[3], f.y);
}
float terrainDist(Ctx c, int i, float3 q, float3 s) {
  device const float4* B = c.parts + int(T(c, i, 7).x + 0.5);
  float3 dq = abs(q) - s;
  float box = length(max(dq, 0.0)) + min(max(dq.x, max(dq.y, dq.z)), 0.0);
  if (box > 0.02 * (s.x + s.z)) return box;
  int R = int(B[0].x + 0.5), T = int(B[0].y + 0.5);
  float2 uv = q.xz / (2.0 * s.xz) + 0.5;
  float hy = -s.y + 2.0 * s.y * terrainHeight01(B, uv);
  int2 ti = clamp(int2(clamp(uv, 0.0, 1.0) * float(R - 1)) / 16, int2(0), int2(T - 1));
  int tk = ti.y * T + ti.x;
  float texel = 2.0 * min(s.x, s.z) / float(max(R - 1, 1));
  float G = B[1 + tk / 4][tk % 4] * 2.0 * s.y / texel;   // metres up per metre across
  float d = min((q.y - hy) / sqrt(1.0 + G * G), 15.0 * texel);
  return max(box, d);
}
// ---------- forests (Forest.swift) ----------
// A tree in its own frame (y up from its foot), H tall: a conifer of three stacked cones on a trunk, or a broadleaf, a
// trunk under a crown of three blended balls; v (0...1) varies it. Crowns get a little noise (the march takes 0.8 of the
// distance for it) so they read as foliage, not plastic.
float vnoise(float3 p);
float treeConifer(float3 p, float H, float v) {
  float trunk = max(length(p.xz) - 0.03 * H, abs(p.y - 0.15 * H) - 0.15 * H);
  // five tiers, each a cone whose rim is notched into branch tips (the notches turn with the tier), drooping a little
  float a = atan2(p.z, p.x), r = length(p.xz), crown = 1e9;
  for (int k = 0; k < 5; k++) {
    float fk = float(k), h = H * (0.30 - 0.03 * fk), y0 = H * (0.14 + 0.16 * fk);
    float R = H * (0.23 - 0.038 * fk) * (0.9 + 0.2 * v);
    float notch = 1.0 - 0.18 * pow(0.5 + 0.5 * sin(a * (7.0 + fk) + fk * 1.7 + v * 6.0), 3.0);
    float3 q = float3(p.x, p.y - y0 - 0.5 * h + 0.05 * H * (r / max(R, 1e-3)), p.z);
    crown = min(crown, sdCone(q, 0.5 * h, R * notch, 0.0));
  }
  crown += 0.02 * H * (vnoise(p * (9.0 / H) + v * 13.0) - 0.5);
  return min(trunk, crown * 0.85);
}
float treeBroadleaf(float3 p, float H, float v) {
  float trunk = max(length(p.xz) - 0.04 * H, abs(p.y - 0.3 * H) - 0.3 * H);
  // a crown of five clumps round a centre, blended loosely, then broken up by two scales of noise
  float3 c0 = float3(0.0, 0.64 * H, 0.0);
  float k = 0.06 * H, sum = 0.0;
  for (int i = 0; i < 5; i++) {
    float fi = float(i), an = fi * 2.399 + v * 6.283;
    float3 o = float3(cos(an) * 0.17, (fract(fi * 0.618 + v) - 0.5) * 0.22, sin(an) * 0.17) * H;
    float rr = H * (0.15 + 0.05 * fract(fi * 0.754 + v * 3.1));
    sum += exp(-(length(p - c0 - o) - rr) / k);
  }
  float crown = -log(sum) * k;
  crown += 0.05 * H * (vnoise(p * (5.0 / H) + v * 7.0) - 0.5) + 0.025 * H * (vnoise(p * (14.0 / H) + 3.0) - 0.5);
  return min(trunk, crown * 0.8);
}
// the forest: the 3 x 3 slots round the point, each tree measured in its own frame; a step never passes half a slot
// unseen; above every crown, straight down to the tallest
float forestDist(Ctx c, int i, float3 q, float3 s, thread int* hitSlot) {
  device const float4* B = c.parts + int(T(c, i, 7).x + 0.5);
  float3 dq = abs(q) - s;
  float box = length(max(dq, 0.0)) + min(max(dq.x, max(dq.y, dq.z)), 0.0);
  int nx = int(B[0].x + 0.5), nz = int(B[0].y + 0.5);
  float sp = B[0].z, H = B[0].w;
  if (B[1].w < 0.5) return max(box, sp);                  // no trees at all
  if (box > sp) return box;
  float2 mn = B[1].xy;
  int2 c0 = int2(floor((q.xz - mn) / sp));
  float d = 1e9;
  for (int dz = -1; dz <= 1; dz++) for (int dx = -1; dx <= 1; dx++) {
    int2 cc = c0 + int2(dx, dz);
    if (cc.x < 0 || cc.y < 0 || cc.x >= nx || cc.y >= nz) continue;
    int k = cc.y * nx + cc.x;
    float4 r = B[2 + k];
    if (r.w == 0.0) continue;
    float sc = abs(r.w), v = fract(float(k) * 0.6180339);
    float3 tp = (q - float3(mn.x + (float(cc.x) + 0.5) * sp + r.x, r.z, mn.y + (float(cc.y) + 0.5) * sp + r.y)) / sc;
    float t = (r.w > 0.0 ? treeConifer(tp, H, v) : treeBroadleaf(tp, H, v)) * sc * 0.8;
    if (t < d) { d = t; if (hitSlot) *hitSlot = k; }
  }
  d = min(d, 0.5 * sp);
  if (q.y > B[1].z) d = max(d, q.y - B[1].z);
  return max(box, d);
}
// Layout per part i (the WebGL texture rows, except the code's bits and row 7 of a fabric, extrude, revolve, terrain or forest):
//  0: pos.xyz, mirror bits      1: code (type | op<<4 | style<<7 | 1024 if this part starts a new object | mesh slot<<11),
//                                  zone, bound radius, k
//  2: inverse rotation row 0, round      3: row 1, waves      4: row 2, wave size
//  5: size.xyz, coat      6: material row, colour (linear)      7: metal, glass, ior, glow (a fabric: x = its block's row)
float partDist(Ctx c, int i, float3 v, int code) {
  float4 r0 = T(c, i, 2), r1 = T(c, i, 3), r2 = T(c, i, 4), s = T(c, i, 5);
  float3 q = float3(dot(r0.xyz, v), dot(r1.xyz, v), dot(r2.xyz, v));
  int type = code & 15;
  if (type == 7) return meshDist(c, code >> 11, q, s.xyz, r0.w);   // a mesh; its slot is in the code's top bits
  if (type == 8) return fabricDist(c, i, q, s.xyz);
  if (type == 9 || type == 10) return profileDist(c, i, q, s.xyz, r0.w, type);
  if (type == 11) return terrainDist(c, i, q, s.xyz);
  if (type == 12) return forestDist(c, i, q, s.xyz, nullptr);
  return sdPrim(type, q, s.xyz, r0.w);
}

// one part's step of the distance loop (add, subtract or intersect; paint never changes the distance)
inline void partStep(Ctx c, int i, float3 p, float4 t1, int code, thread float& d) {
  int op = (code >> 4) & 7;
  if (op == 3) return;
  float4 t0 = T(c, i, 0);
  float3 v = mirrorP(p, t0.xyz, int(t0.w + 0.5)) - t0.xyz;
  float lb = length(v) - t1.z;
  if (op == 0 && lb >= max(d, 0.0) + t1.y) return;
  if (op == 1 && lb >= max(-d, 0.0) + t1.y) return;
  float b = partDist(c, i, v, code);
  int st = (code >> 7) & 7;
  if (op == 0) d = smin2(d, b, t1.w, st);
  else if (op == 1) d = -smin2(-d, b, t1.w, st);
  else d = -smin2(-d, -b, t1.w, st);
}

// ---------- the CSG tree, as a program (Model.swift csgProgram / packParts) ----------
// The rows are a program: parts, and groups' opening (type 15) and closing (type 14) rows. Opening a group puts what was
// built so far on a stack and starts the group from nothing; its children fold in, each with its own op; closing it takes
// the group's result and joins it to what the stack gave back, with the group's own op, blend and style, as a part would.
// An add or subtract group whose bounding sphere is too far to matter is skipped whole (its opening row's row 2 .x is the
// row that closes it). The top level holds groups only (objects), joined with blend 0: a clean union, as objects always were.
#define CSG_DEPTH 16
inline void joinGroup(thread float& d, float b, float k, int op, int st) {
  if (op == 0) d = smin2(d, b, k, st);
  else if (op == 1) d = -smin2(-d, b, k, st);
  else d = -smin2(-d, -b, k, st);
}
inline bool skipGroup(Ctx c, int i, float3 p, float4 t1, int code, float d) {
  int op = (code >> 4) & 7;
  float lb = length(p - T(c, i, 0).xyz) - t1.z;
  return (op == 0 && lb >= max(d, 0.0) + t1.y) || (op == 1 && lb >= max(-d, 0.0) + t1.y);
}

// The distance to the scene. With the part grid on, only the rows listed for p's cell are run (in program order, every
// group they sit in opened and closed round them); every part left out is, by construction, at least (the way out of the
// cell + the margin) away, so the answer is capped there and can never overstate the distance. Outside the grid, all rows.
float mapDAll(Ctx c, float3 p);
float mapD(Ctx c, float3 p) {
  if (c.U.gridN.w == 0) return mapDAll(c, p);
  float3 g = (p - c.U.gridO.xyz) / c.U.gridO.w;
  int3 ci = int3(floor(g));
  if (any(ci < 0) || any(ci >= c.U.gridN.xyz)) return mapDAll(c, p);
  uint2 cell = c.cells[(ci.z * c.U.gridN.y + ci.y) * c.U.gridN.x + ci.x];
  float3 f = g - float3(ci);
  float exitD = min(min(min(f.x, f.y), f.z), min(min(1.0 - f.x, 1.0 - f.y), 1.0 - f.z)) * c.U.gridO.w;
  float stk[CSG_DEPTH];
  int sp = 0;
  float d = 1e9;
  for (uint k = 0; k < cell.y; k++) {
    int i = int(c.list[cell.x + k]);
    float4 t1 = T(c, i, 1);
    int code = int(t1.x + 0.5), type = code & 15;
    if (type == 15) { if (sp < CSG_DEPTH) stk[sp] = d; sp++; d = 1e9; continue; }
    if (type == 14) { float b = d; sp--; d = (sp >= 0 && sp < CSG_DEPTH) ? stk[sp] : 1e9; joinGroup(d, b, t1.w, (code >> 4) & 7, (code >> 7) & 7); continue; }
    partStep(c, i, p, t1, code, d);
  }
  return min(d, exitD + c.U.gridX.x);
}

float mapDAll(Ctx c, float3 p) {
  float stk[CSG_DEPTH];
  int sp = 0;
  float d = 1e9;
  int n = c.U.counts.x;
  for (int i = 0; i < n; i++) {
    float4 t1 = T(c, i, 1);
    int code = int(t1.x + 0.5), type = code & 15;
    if (type == 15) {
      if (skipGroup(c, i, p, t1, code, d)) { i = int(T(c, i, 2).x + 0.5); continue; }   // on to just past its closing row
      if (sp < CSG_DEPTH) stk[sp] = d;
      sp++; d = 1e9;
      continue;
    }
    if (type == 14) { float b = d; sp--; d = (sp >= 0 && sp < CSG_DEPTH) ? stk[sp] : 1e9; joinGroup(d, b, t1.w, (code >> 4) & 7, (code >> 7) & 7); continue; }
    partStep(c, i, p, t1, code, d);
  }
  return d;
}

// ---------- the deviation overlay (Deviation.swift; docs/ADAPTIVE-RESOLUTION-PLAN.md stage A0) ----------
// The reference (a scan, say) is packed alone after everything else; its row is U.dev.z. Its signed distance at a point of
// the model's surface IS the deviation there: positive, the model stands outside the reference (too full); negative, inside
// (too thin). Drawn as a contour plot: 11 bands over -full..+full, the middle band (within full/11 of zero) white, blue
// below, orange above (a red-green-safe pair), darker still past the scale. MUST MATCH DeviationMap in Deviation.swift.
float devDist(Ctx c, float3 p) {
  int i = int(c.U.dev.z + 0.5);
  float4 t0 = T(c, i, 0);
  float3 v = mirrorP(p, t0.xyz, int(t0.w + 0.5)) - t0.xyz;
  return partDist(c, i, v, int(T(c, i, 1).x + 0.5));
}
float3 devColour(float d, float full) {
  float t = d / max(full, 1e-9);
  if (t < -1.0) return float3(0.06, 0.12, 0.40);
  if (t > 1.0) return float3(0.50, 0.20, 0.02);
  float b = clamp(floor((t + 1.0) * 5.5), 0.0, 10.0);       // band 0..10; band 5 holds zero
  float s = (b - 5.0) / 5.0;
  float3 white = float3(0.97, 0.97, 0.97);
  return s < 0.0 ? mix(white, float3(0.15, 0.42, 0.85), -s) : mix(white, float3(0.93, 0.50, 0.10), s);
}

struct Mat { float3 col; float rough; float metal; float glass; float ior; float glow; float coat; float waves; float wsize; };
// ---------- materials ----------
// The material table sits after the parts in the same buffer (Model.swift gpuMaterial / packScene), 6 rows per material,
// rows addressed absolutely: 0 colour, rough  1 metal, glass, ior, coat  2 glow, waves, wave size, pattern
// 3 second colour, pattern scale  4 contrast, bump, sheen, subsurface  5 first layer row, layer count.
// A part's row 6 .x is its material's first row. Layers: 2 rows each: (material row, mask, threshold, softness),
// (scale, invert, amount, -).
float hash31(float3 p);
float vnoise(float3 p);
float fbmN(float3 x, int oct) {
  float s = 0.0, a = 0.5, tot = 0.0;
  for (int k = 0; k < oct; k++) { s += a * vnoise(x); tot += a; x = x * 2.03 + 17.1; a *= 0.5; }
  return s / tot;
}
float cellF1(float3 x) {                       // distance to the nearest of one random point per cell
  float3 i = floor(x), f = fract(x);
  float d = 9.0;
  for (int z = -1; z <= 1; z++) for (int y = -1; y <= 1; y++) for (int xx = -1; xx <= 1; xx++) {
    float3 o = float3(xx, y, z);
    float3 q = o + float3(hash31(i + o), hash31(i + o + 11.7), hash31(i + o + 27.3));
    d = min(d, length(q - f));
  }
  return d;
}
// a solid pattern at x (the part's own frame divided by the feature size): how much of the second colour (t), and a
// height for bump (h). Patterns: 1 marble 2 wood 3 granite 4 brushed 5 hammered 6 rust 7 concrete 8 checker 9 noise
float patternT(int pat, float3 x, thread float& h) {
  h = 0.0;
  if (pat == 1) {                              // marble: a cloudy body, bold veins, and finer veins across them
    float n = fbmN(x, 5), n2 = fbmN(x * 2.7 + 3.1, 4);
    float v = abs(sin((x.x + 0.4 * x.y + 5.0 * n) * 3.14159)), v2 = abs(sin((1.7 * x.z - x.y + 6.0 * n2) * 3.14159));
    float t = pow(1.0 - v, 10.0) * 0.8 + pow(1.0 - v2, 18.0) * 0.4 + (n - 0.5) * 0.3 + 0.1;
    t = clamp(t, 0.0, 1.0); h = -t; return t; }
  if (pat == 2) { float r = length(x.xz) * 6.0 + 2.0 * fbmN(x * float3(1.0, 0.15, 1.0), 3); float ring = fract(r);
                  float t = smoothstep(0.0, 0.25, ring) * (1.0 - smoothstep(0.55, 1.0, ring));
                  t = mix(t, vnoise(x * float3(40.0, 1.5, 40.0)), 0.25); h = 0.3 * t; return t; }
  if (pat == 3) { float t = smoothstep(0.62, 0.68, vnoise(x * 9.0)) * 0.7 + smoothstep(0.7, 0.75, vnoise(x * 23.0 + 5.0)) * 0.6 + fbmN(x, 3) * 0.2;
                  t = clamp(t, 0.0, 1.0); h = 0.2 * t; return t; }
  if (pat == 4) { float t = vnoise(float3(x.x * 0.6, x.y * 90.0, x.z * 90.0)) * 0.7 + vnoise(float3(x.x * 0.2, x.y * 25.0, x.z * 25.0)) * 0.3;
                  h = t; return t; }
  if (pat == 5) { float d = cellF1(x * 3.0); h = d * d; return 1.0 - smoothstep(0.0, 0.7, d); }
  if (pat == 6) { float n = fbmN(x, 5); float t = smoothstep(0.45, 0.6, n); h = t * (0.5 + 0.2 * vnoise(x * 30.0)); return t; }
  if (pat == 7) { float n = fbmN(x, 4); float pits = smoothstep(0.75, 0.8, vnoise(x * 25.0)); h = 0.1 * n - 0.5 * pits; return clamp(0.6 * n + 0.4 * pits, 0.0, 1.0); }
  if (pat == 8) { int3 f = int3(floor(x)); return float((f.x + f.y + f.z) & 1); }
  if (pat == 9) { float t = fbmN(x, 5); h = t; return t; }
  return 0.0;
}
Mat matAt(Ctx c, int r, float3 q) {
  float4 a = c.parts[r], b = c.parts[r + 1], e = c.parts[r + 2];
  Mat m = Mat{a.rgb, a.w, b.x, b.y, b.z, e.x, b.w, e.y, e.z};
  int pat = int(e.w + 0.5);
  if (pat > 0) {
    float4 f = c.parts[r + 3], g = c.parts[r + 4];
    float h;
    float t = clamp(0.5 + (patternT(pat, q / max(f.w, 1e-4), h) - 0.5) * g.x, 0.0, 1.0);
    m.col = mix(m.col, f.rgb, t);
    if (pat == 6) { m.rough = mix(m.rough, 0.9, t); m.metal = mix(m.metal, 0.0, t); }   // rust is rough and not metal
  }
  return m;
}
inline float3 partLocal(Ctx c, int i, float3 v) {
  float4 r0 = T(c, i, 2), r1 = T(c, i, 3), r2 = T(c, i, 4);
  return float3(dot(r0.xyz, v), dot(r1.xyz, v), dot(r2.xyz, v));
}
Mat partMat(Ctx c, int i, float3 v) { return matAt(c, int(T(c, i, 6).x + 0.5), partLocal(c, i, v)); }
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

// The surface's material at p, and the part that owns it (idx): the same program as mapDAll, carrying each level's material
// and owner on the stack too. A group joins its parent's material the way a part does (mixed across the blend; a cut keeps
// what it cuts, but owns the cut surface for picking).
float mapM(Ctx c, float3 p, thread Mat& m, thread int& idx) {
  const Mat m0 = Mat{float3(0.5), 0.4, 0.0, 0.0, 1.5, 0.0, 0.0, 0.0, 1.0};
  float sd[CSG_DEPTH];
  Mat sm[CSG_DEPTH];
  int si[CSG_DEPTH];
  int sp = 0;
  float d = 1e9;
  m = m0;
  idx = -1;
  int n = c.U.counts.x;
  for (int i = 0; i < n; i++) {
    float4 t1 = T(c, i, 1);
    int code = int(t1.x + 0.5), type = code & 15;
    if (type == 15) {
      if (skipGroup(c, i, p, t1, code, d)) { i = int(T(c, i, 2).x + 0.5); continue; }
      if (sp < CSG_DEPTH) { sd[sp] = d; sm[sp] = m; si[sp] = idx; }
      sp++; d = 1e9; m = m0; idx = -1;
      continue;
    }
    int op = (code >> 4) & 7, st = (code >> 7) & 7;
    float cz = 0.6 * t1.w;
    if (type == 14) {
      float b = d; Mat mb = m; int ib = idx;
      sp--;
      if (sp >= 0 && sp < CSG_DEPTH) { d = sd[sp]; m = sm[sp]; idx = si[sp]; } else { d = 1e9; m = m0; idx = -1; }
      float w;
      if (op == 0) { w = wt(d - b, cz); d = smin2(d, b, t1.w, st); }
      else if (op == 1) { w = wt(-b - d, cz); d = -smin2(-d, b, t1.w, st); }
      else { w = wt(b - d, cz); d = -smin2(-d, -b, t1.w, st); }
      if (op != 1 && w > 0.0) m = mixMat(m, mb, w);
      if (w > 0.5) idx = ib;
      continue;
    }
    float4 t0 = T(c, i, 0);
    float3 v = mirrorP(p, t0.xyz, int(t0.w + 0.5)) - t0.xyz;
    float lb = length(v) - t1.z;
    if (op == 3) {
      if (lb >= max(t1.w, 1e-4)) continue;
      float bp = partDist(c, i, v, code);
      float w = 1.0 - smoothstep(0.0, max(t1.w, 1e-4), bp);
      if ((int(t0.w + 0.5) & 8) != 0) w = w > 0.5 ? 1.0 : 0.0;          // a hard material edge
      if (w > 0.0) m = mixMat(m, partMat(c, i, v), w);
      if (w > 0.5) idx = i;
      continue;
    }
    if (op == 0 && lb >= max(d, 0.0) + t1.y) continue;
    if (op == 1 && lb >= max(-d, 0.0) + t1.y) continue;
    float b = partDist(c, i, v, code);
    float w;
    if (op == 0) { w = wt(d - b, cz); d = smin2(d, b, t1.w, st); }
    else if (op == 1) { w = wt(-b - d, cz); d = -smin2(-d, b, t1.w, st); }
    else { w = wt(b - d, cz); d = -smin2(-d, -b, t1.w, st); }
    if ((int(t0.w + 0.5) & 8) != 0) w = w > 0.5 ? 1.0 : 0.0;            // a hard material edge: the nearer one, no mixing
    if (op != 1 && w > 0.0) m = mixMat(m, partMat(c, i, v), w);
    if (w > 0.5) idx = i;
  }
  return d;
}

// Layers and bump of the material of the part that owns the surface at p (idx from mapM). Masks: 0 everywhere 1 edges
// (convex: the field's Laplacian over the layer's scale) 2 cavity (occlusion along the normal) 3 facing up 4 facing down
// 5 height (world y) 6 noise. Softness 0 = a hard line.
// The terrain's own colours, as Gaea's selectors paint: rock where steep, ground (grass, scrub, sand) where gentle, darker
// soil in the drainage channels (flow), pale sediment in the fans (deposit), snow above the snow line on all but the
// steepest faces, sand by open water. Looks: 0 alpine, 1 desert, 2 volcanic, 3 arctic, 4 plain (the part's own colour).
void terrainPaint(Ctx c, int idx, float3 p, float3 q, float3 n, thread Mat& m) {
  device const float4* B = c.parts + int(T(c, idx, 7).x + 0.5);
  int look = int(B[0].z + 0.5);
  if (look >= 4) return;
  float3 s = T(c, idx, 5).xyz;
  int R = int(B[0].x + 0.5), Tn = int(B[0].y + 0.5);
  float2 g = clamp(q.xz / (2.0 * s.xz) + 0.5, 0.0, 1.0) * float(R - 1);
  int2 i0 = int2(floor(g));
  float2 f = g - float2(i0);
  float4 v = mix(mix(terrTex(B, R, Tn, i0.x, i0.y), terrTex(B, R, Tn, i0.x + 1, i0.y), f.x),
                 mix(terrTex(B, R, Tn, i0.x, i0.y + 1), terrTex(B, R, Tn, i0.x + 1, i0.y + 1), f.x), f.y);
  float flow = v.y, dep = v.z;
  float h01 = clamp((q.y + s.y) / (2.0 * s.y), 0.0, 1.0);
  float slope = 1.0 - clamp(n.y, 0.0, 1.0);
  float nz = fbmN(p * (6.0 / max(s.x, 0.1)), 4), fine = fbmN(p * 3.1, 3);
  float3 ground, rock, soil, sedi, snow = float3(0.80, 0.83, 0.88), sand = float3(0.52, 0.42, 0.25);
  float snowLine = B[0].w;
  if (look == 1)      { ground = float3(0.50, 0.29, 0.13); rock = float3(0.26, 0.11, 0.05); soil = float3(0.36, 0.17, 0.07); sedi = float3(0.56, 0.38, 0.20); snowLine = 2.0; }
  else if (look == 2) { ground = float3(0.040, 0.036, 0.033); rock = float3(0.022, 0.019, 0.017); soil = float3(0.065, 0.040, 0.028); sedi = float3(0.13, 0.10, 0.08); }
  else if (look == 3) { ground = float3(0.66, 0.72, 0.80); rock = float3(0.09, 0.10, 0.12); soil = float3(0.23, 0.27, 0.34); sedi = float3(0.53, 0.60, 0.70); }
  else                { ground = float3(0.075, 0.105, 0.032); rock = float3(0.135, 0.115, 0.095); soil = float3(0.062, 0.042, 0.024); sedi = float3(0.22, 0.18, 0.11); }
  ground *= 0.8 + 0.4 * fine;
  rock *= 0.75 + 0.5 * nz;
  float3 col = mix(ground, soil, smoothstep(0.45, 0.85, flow) * 0.85);
  col = mix(col, sedi, smoothstep(0.2, 0.75, dep) * 0.55);
  float rockAmt = smoothstep(0.26, 0.42, slope + (nz - 0.5) * 0.08 + (fine - 0.5) * 0.06);
  col = mix(col, rock, rockAmt);
  if (c.U.water.x > 0.5) col = mix(col, sand, (1.0 - smoothstep(0.15, 0.7, p.y - c.U.floorCol.w)) * (1.0 - rockAmt * 0.7));
  // a ragged snow line: it reaches lower in the gullies (snow collects where water runs) and on shaded faces, higher on
  // faces the sun warms, and it never holds on the steepest rock
  float3 sd = normalize(c.U.lightDir.xyz);
  float lineHere = snowLine - 0.12 * smoothstep(0.4, 0.9, flow) + 0.06 * clamp(dot(n, normalize(float3(sd.x, 0.0, sd.z))), -1.0, 1.0);
  float snowAmt = smoothstep(lineHere - 0.03, lineHere + 0.05, h01 + (nz - 0.5) * 0.24 + (fine - 0.5) * 0.06) * (1.0 - smoothstep(0.42, 0.62, slope));
  col = mix(col, snow, snowAmt);
  m.col = col;
  m.rough = mix(mix(0.92, 0.75, rockAmt), 0.55, snowAmt);
  m.metal = 0.0; m.glass = 0.0;
}

// a forest's colours: trunk or crown by where the point sits in its tree; crowns vary tree to tree
void forestPaint(Ctx c, int idx, float3 q, thread Mat& m) {
  device const float4* B = c.parts + int(T(c, idx, 7).x + 0.5);
  int slot = -1;
  forestDist(c, idx, q, T(c, idx, 5).xyz, &slot);
  if (slot < 0) return;
  int nx = int(B[0].x + 0.5);
  float sp = B[0].z, H = B[0].w;
  float4 r = B[2 + slot];
  float sc = abs(r.w), v = fract(float(slot) * 0.6180339), w = fract(float(slot) * 0.7548777);
  int2 cc = int2(slot % nx, slot / nx);
  float3 tp = (q - float3(B[1].x + (float(cc.x) + 0.5) * sp + r.x, r.z, B[1].y + (float(cc.y) + 0.5) * sp + r.y)) / sc;
  bool conifer = r.w > 0.0;
  float trunkR = (conifer ? 0.035 : 0.045) * H * 1.25, trunkTop = (conifer ? 0.3 : 0.56) * H;
  if (length(tp.xz) < trunkR && tp.y < trunkTop) { m.col = float3(0.07, 0.045, 0.03) * (0.8 + 0.4 * w); m.rough = 0.9; m.metal = 0.0; return; }
  float3 crown = conifer ? float3(0.018, 0.045, 0.022) : float3(0.045, 0.085, 0.022);
  crown *= 0.7 + 0.6 * v;
  crown = mix(crown, crown * float3(1.25, 1.1, 0.7), w * 0.5);
  m.col = crown * (0.75 + 0.5 * vnoise(q * 3.0));
  m.rough = 0.8; m.metal = 0.0; m.glass = 0.0;
}

void surfaceDetail(Ctx c, float3 p, thread float3& n, int idx, thread Mat& m) {
  if (idx < 0) return;
  int r = int(T(c, idx, 6).x + 0.5);
  float4 t0 = T(c, idx, 0);
  float3 q = partLocal(c, idx, mirrorP(p, t0.xyz, int(t0.w + 0.5)) - t0.xyz);
  float4 e5 = c.parts[r + 5];
  int start = int(e5.x + 0.5), cnt = int(e5.y + 0.5);
  if ((int(T(c, idx, 1).x + 0.5) & 15) == 11) terrainPaint(c, idx, p, q, n, m);
  if ((int(T(c, idx, 1).x + 0.5) & 15) == 12) forestPaint(c, idx, q, m);
  for (int k = 0; k < cnt; k++) {
    float4 L0 = c.parts[start + 2 * k], L1 = c.parts[start + 2 * k + 1];
    int mask = int(L0.y + 0.5);
    float s = max(L1.x, 1e-4), val = 1.0;
    if (mask == 1) {
      float d0 = mapD(c, p);
      float lap = mapD(c, p + float3(s, 0, 0)) + mapD(c, p - float3(s, 0, 0)) + mapD(c, p + float3(0, s, 0)) + mapD(c, p - float3(0, s, 0))
                + mapD(c, p + float3(0, 0, s)) + mapD(c, p - float3(0, 0, s)) - 6.0 * d0;
      val = lap / s * 0.5;                     // a sphere of radius R reads s / R
    } else if (mask == 2) {
      float occ = 0.0;
      for (int j = 1; j <= 3; j++) { float hh = s * float(j); occ += (hh - mapD(c, p + n * hh)) / hh; }
      val = occ / 3.0;
    } else if (mask == 3) val = n.y;
    else if (mask == 4) val = -n.y;
    else if (mask == 5) val = p.y;
    else if (mask == 6) val = fbmN(p / s, 5);
    float a = L0.w <= 1e-4 ? step(L0.z, val) : smoothstep(L0.z - 0.5 * L0.w, L0.z + 0.5 * L0.w, val);
    if (L1.y > 0.5) a = 1.0 - a;
    a *= L1.z;
    if (a > 0.0) m = mixMat(m, matAt(c, int(L0.x + 0.5), q), a);
  }
  float4 e2 = c.parts[r + 2], e3 = c.parts[r + 3], e4 = c.parts[r + 4];
  int pat = int(e2.w + 0.5);
  if (pat == 10 || pat == 11) {
    // tiles (10) and mosaic (11): laid flat on the face the surface turns toward, in the part's own frame: its two axes
    // across that face, divided by the tile size (the pattern scale). Grout: 6% of a tile, darker and rougher; each tile
    // a little different in tone; a mosaic's rows are staggered and its tesserae take colours between the two.
    float3 nl = float3(dot(T(c, idx, 2).xyz, n), dot(T(c, idx, 3).xyz, n), dot(T(c, idx, 4).xyz, n)), an = abs(nl);
    float2 uv = (an.y >= an.x && an.y >= an.z) ? q.xz : (an.x >= an.z ? q.zy : q.xy);
    uv /= max(e3.w, 1e-4);
    if (pat == 11) uv.x += 0.5 * hash31(float3(floor(uv.y), 7.1, 3.3));
    float2 cell = floor(uv), f = fract(uv);
    float edge = min(min(f.x, 1.0 - f.x), min(f.y, 1.0 - f.y));
    float grout = 1.0 - smoothstep(0.03, 0.045, edge);
    float h1 = hash31(float3(cell, 1.7)), h2 = hash31(float3(cell, 9.3));
    float3 tile = pat == 10 ? m.col * (0.92 + 0.16 * h1) : mix(m.col, e3.rgb, h1) * (0.85 + 0.3 * h2);
    float3 groutCol = pat == 10 ? e3.rgb : 0.3 * (m.col + e3.rgb) * 0.5;
    m.col = mix(tile, groutCol, grout);
    m.rough = mix(m.rough, 0.95, grout);
    m.metal *= 1.0 - grout;
    return;
  }
  if (pat > 0 && abs(e4.y) > 1e-5) {          // bump: the pattern's height, 5% of the feature size per unit
    float sc = max(e3.w, 1e-4), eps = 0.01, h0, hx, hy, hz;
    float3 x = q / sc;
    patternT(pat, x, h0); patternT(pat, x + float3(eps, 0, 0), hx); patternT(pat, x + float3(0, eps, 0), hy); patternT(pat, x + float3(0, 0, eps), hz);
    float3 g = float3(hx - h0, hy - h0, hz - h0) / eps * (0.05 * e4.y);
    float3 G = T(c, idx, 2).xyz * g.x + T(c, idx, 3).xyz * g.y + T(c, idx, 4).xyz * g.z;
    n = normalize(n - (G - dot(G, n) * n));
  }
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
// the studio's key light: the sun's colour, a touch cooler (with the default sun it is the (1, 0.96, 0.90) it always was)
float3 keyCol(Ctx c) { return c.U.sunCol.rgb * float3(1.0, 1.032, 1.071); }

// value noise and its octaves, for clouds
float hash31(float3 p) { p = fract(p * 0.1031); p += dot(p, p.zyx + 31.32); return fract((p.x + p.y) * p.z); }
float vnoise(float3 p) {
  float3 i = floor(p), f = fract(p);
  f = f * f * (3.0 - 2.0 * f);
  return mix(mix(mix(hash31(i), hash31(i + float3(1, 0, 0)), f.x), mix(hash31(i + float3(0, 1, 0)), hash31(i + float3(1, 1, 0)), f.x), f.y),
             mix(mix(hash31(i + float3(0, 0, 1)), hash31(i + float3(1, 0, 1)), f.x), mix(hash31(i + float3(0, 1, 1)), hash31(i + float3(1, 1, 1)), f.x), f.y), f.z);
}
float fbm(float3 p) {
  float s = 0.0, a = 0.5;
  for (int i = 0; i < 5; i++) { s += a * vnoise(p); p = p * 2.03 + 17.1; a *= 0.5; }
  return s / 0.96875;
}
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
    // golden hour: as the sun nears the horizon the zenith deepens and the horizon warms, most on the sun's side
    float gold = 1.0 - smoothstep(0.02, 0.45, sd.y);
    float sunSide = pow(clamp(dot(normalize(float2(rd.x, rd.z) + 1e-6), normalize(float2(sd.x, sd.z) + 1e-6)) * 0.5 + 0.5, 0.0, 1.0), 2.0);
    float3 zen = mix(float3(0.16, 0.32, 0.75), float3(0.09, 0.17, 0.46), gold * 0.6);
    float3 hor = mix(float3(0.62, 0.74, 0.92), float3(1.0, 0.60, 0.32), gold * (0.25 + 0.75 * sunSide));
    float3 gnd = float3(0.20, 0.18, 0.16);
    col = rd.y > 0.0 ? mix(hor, zen, pow(rd.y, 0.6)) : mix(hor * 0.8, gnd, smoothstep(0.0, 0.25, -rd.y));
    float cs = max(dot(rd, sd), 0.0);
    col += c.U.sunCol.rgb * (0.35 * pow(cs, 12.0) + gold * 0.5 * pow(cs, 4.0)) * c.U.powers.x;
    // clouds: a deck of noise seen in perspective, lit from the sun's side (brighter, silver-edged toward the sun, greyer
    // underneath), thinning out toward the horizon
    float cover = c.U.sunCol.w;
    if (cover > 0.0 && rd.y > 0.0) {
      float2 uv = float2(rd.x, rd.z) / (rd.y + 0.06) * (0.55 / max(c.U.sky.x, 0.05));
      float3 q = float3(uv, c.U.sky.y * 7.31);
      float n = fbm(q);
      float dens = smoothstep(1.0 - cover, 1.0 - cover + 0.28, n) * smoothstep(0.0, 0.12, rd.y);
      if (dens > 0.0) {
        float toward = fbm(q + float3(sd.x, sd.z, 0.0) * 0.12);      // denser toward the sun = this side is in shade
        float lit = clamp(0.62 + (n - toward) * 4.0, 0.15, 1.0);
        float3 shade = mix(float3(0.42, 0.45, 0.52), float3(0.62, 0.52, 0.50), gold) * (0.5 + 0.5 * rd.y);
        float3 cloud = mix(shade, c.U.sunCol.rgb * (1.15 + 0.6 * gold), lit) + c.U.sunCol.rgb * 0.9 * pow(cs, 8.0) * (1.0 - dens);
        col = mix(col, cloud * max(c.U.powers.x, 0.25), dens);
      }
    }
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

// ---------- haze (aerial perspective) ----------
// Thickness sigma(y) = sigma0 exp(-y / H): thick at the ground, thinning with height. Along a ray from height y0 going up at
// dy per unit, over a distance t, the optical depth is the integral of sigma: sigma0 H e^(-y0/H) (1 - e^(-t dy / H)) / dy
// (and sigma0 e^(-y0/H) t when level). What reaches the eye: the scene times e^(-depth), plus the haze's own light times
// the rest. A ray to the sky (t = infinity) going up crosses a finite depth (the zenith stays clear); one going level or down
// is swallowed whole (the horizon fades into the haze).
float hazeDepth(Ctx c, float3 ro, float3 rd, float t) {
  float s0 = c.U.haze.x, H = max(c.U.haze.y, 1e-3), dy = rd.y;
  float base = s0 * exp(-ro.y / H);
  if (abs(dy) < 1e-5) return t > 1e8 ? 1e9 : base * t;
  if (t > 1e8) return dy > 0.0 ? base * H / dy : 1e9;
  return base * H * (1.0 - exp(-t * dy / H)) / dy;
}
float3 applyHaze(Ctx c, float3 col, float3 ro, float3 rd, float t) {
  if (c.U.haze.x <= 0.0) return col;
  float T = exp(-min(hazeDepth(c, ro, rd, t), 80.0));
  return col * T + c.U.hazeCol.rgb * (1.0 - T);
}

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

// ---------- lights (Model.swift appendLights: 5 rows each, after everything else in the parts buffer) ----------
struct LightG { float3 pos; int type; float3 dir; float radius; float3 emit; bool visible; float4 r3; float2 cells; };
LightG lightAt(Ctx c, int k) {
  int r = int(c.U.lights.x + 0.5) + 5 * k;
  float4 a = c.parts[r], b = c.parts[r + 1], e = c.parts[r + 2], f = c.parts[r + 3], g = c.parts[r + 4];
  LightG L;
  L.pos = a.xyz; L.type = int(a.w + 0.5); L.dir = b.xyz; L.radius = b.w; L.emit = e.rgb; L.visible = e.w > 0.5; L.r3 = f; L.cells = g.xy;
  return L;
}
inline float3 areaDepthAxis(LightG L) { return normalize(cross(normalize(L.r3.xyz), L.dir)); }
// The light reaching p from the point q on L, per unit of cos at the receiver (unshadowed): a point or spot light gives
// I / d^2 (inside the spot's beam); an area light, sampled uniformly, gives radiance * cos at the light * area / d^2.
float3 lightFrom(LightG L, float3 p, float3 q, thread float3& wi, thread float& dist) {
  float3 d = q - p;
  dist = length(d);
  wi = d / max(dist, 1e-6);
  float inv2 = 1.0 / max(dist * dist, 1e-6);
  if (L.type == 2) return L.emit * max(dot(L.dir, -wi), 0.0) * (4.0 * length(L.r3.xyz) * L.r3.w) * inv2;
  float3 E = L.emit * inv2;
  if (L.type == 1) E *= smoothstep(L.r3.x, max(L.r3.y, L.r3.x + 1e-4), dot(L.dir, -wi));
  return E;
}
// A shadow toward a light for the studio view. The quick penumbra estimate min(k h / t) darkens a ray for passing NEAR
// anything, and a ceiling or wall light is mounted right against a surface, so every ray toward it ends skimming that
// surface: rings and scallops (2026-12-05, isolated by switching shadows off). So the estimate only runs over the first 60%
// of the way; the last stretch, by the fixture, only asks whether the ray really hits something.
float shadowTo(Ctx c, float3 ro, float3 rd, float dist, float k) {
  if (c.U.counts.z <= 0 || c.U.bound.w <= 0.0) return 1.0;
  float2 tb = sphIntersect(ro, rd, c.U.bound.xyz, c.U.bound.w);
  float tmax = min(tb.y, dist - 0.01), soft = 0.6 * dist;
  if (tmax <= 0.0) return 1.0;
  float t = max(tb.x, 0.01), res = 1.0;
  for (int i = 0; i < 2 * c.U.counts.z && t < tmax; i++) {
    float h = mapD(c, ro + rd * t);
    if (h < 5e-4) return 0.0;
    if (t < soft) res = min(res, k * h / t);
    t += max(h, 0.004);
  }
  res = clamp(res, 0.0, 1.0);
  return res * res * (3.0 - 2.0 * res);
}
// the nearest glowing light a ray meets before tMax: its radiance, where (tE), and which light (kE)
float3 emitterHit(Ctx c, float3 ro, float3 rd, float tMax, thread float& tE, thread int& kE) {
  tE = tMax;
  kE = -1;
  float3 Le = float3(0.0);
  int n = int(c.U.lights.y + 0.5);
  for (int k = 0; k < n; k++) {
    LightG L = lightAt(c, k);
    if (!L.visible) continue;
    if (L.type == 2) {
      float dn = dot(rd, L.dir);
      if (dn >= 0.0) continue;                        // a panel shines one way: from behind it is dark (the fixture hides it)
      float t = dot(L.pos - ro, L.dir) / dn;
      if (t <= 1e-4 || t >= tE) continue;
      float3 h = ro + rd * t - L.pos;
      float hw = length(L.r3.xyz);
      if (abs(dot(h, L.r3.xyz / max(hw, 1e-6))) > hw || abs(dot(h, areaDepthAxis(L))) > L.r3.w) continue;
      tE = t; Le = L.emit; kE = k;
    } else if (L.radius > 0.0) {
      float2 ts = sphIntersect(ro, rd, L.pos, L.radius);
      if (ts.y <= 0.0) continue;
      float t = ts.x > 1e-4 ? ts.x : ts.y;
      if (t >= tE) continue;
      tE = t; kE = k;
      Le = L.emit / (PI * L.radius * L.radius);           // a ball sending I per steradian has radiance I / (pi r^2)
      if (L.type == 1) Le *= smoothstep(L.r3.x, max(L.r3.y, L.r3.x + 1e-4), dot(L.dir, -rd));   // a spot's, inside its beam
    }
  }
  return Le;
}
// the studio view's share of every light: diffuse and highlight, shadowed for the first eight that matter here
float3 studioLights(Ctx c, float3 p, float3 n, float3 v, float3 diff, float3 F0, float a2, bool spec) {
  int nl = int(c.U.lights.y + 0.5);
  float3 col = float3(0.0);
  int shadowed = 0;
  for (int k = 0; k < nl; k++) {
    LightG L = lightAt(c, k);
    float3 wi; float dist;
    float3 E = lightFrom(L, p, L.pos, wi, dist) / PI;
    float NoL = dot(n, wi);
    if (NoL <= 0.0 || max(E.r, max(E.g, E.b)) < 1e-4) continue;
    float sh = 1.0;
    if (shadowed < 8) { sh = shadowTo(c, p + n * 0.003, wi, dist, 10.0); shadowed++; }
    float3 add = diff * NoL;
    if (spec) {
      float3 h = normalize(wi + v);
      float NoH = max(dot(n, h), 0.0), dd = NoH * NoH * (a2 - 1.0) + 1.0;
      add += min(a2 / (PI * dd * dd) * 0.25, 30.0) * (F0 + (1.0 - F0) * pow(1.0 - max(dot(h, v), 0.0), 5.0)) * NoL;
    }
    col += add * sh * E;
  }
  return col;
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
  float3 key = keyCol(c) * 1.15 * c.U.powers.x;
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
  if (c.U.lights.y > 0.5) col += studioLights(c, p, n, v, diff, F0, a2, true);
  return col;
}

float fresnelDielectric(float cosi, float eta);
float3 sunIrr(Ctx c);
// ---------- open water: the ocean (Ocean.swift builds the buffer: header, then per cascade two maps with mip chains) ----------
inline int oceanN(Ctx c) { return int(c.ocean[0].x + 0.5); }
inline bool oceanOn(Ctx c) { return c.U.water.x > 0.5 && oceanN(c) > 0 && c.U.water.y > 0.0; }
inline int oceanMipOff(int N, int l) { int n = N >> l; return (4 * N * N - 4 * n * n) / 3; }
// bilinear, wrapping, at level l of map m (0: Dx, eta, Dz, dDx/dz; 1: slope x, slope z, dDx/dx, dDz/dz) of cascade k;
// uv in patches (texel (x, z) sits at (x + 0.5) / size)
float4 oceanBil(Ctx c, int k, int m, int l, float2 uv) {
  int N = oceanN(c), S = N >> l;
  int base = 32 + (k * 2 + m) * ((4 * N * N - 4) / 3 + 1) + oceanMipOff(N, l);
  float2 q = (uv - floor(uv)) * float(S) - 0.5;
  float2 fl = floor(q), f = q - fl;
  int x0 = int(fl.x) & (S - 1), z0 = int(fl.y) & (S - 1), x1 = (x0 + 1) & (S - 1), z1 = (z0 + 1) & (S - 1);
  device const float4* O = c.ocean + base;
  return mix(mix(O[z0 * S + x0], O[z0 * S + x1], f.x), mix(O[z1 * S + x0], O[z1 * S + x1], f.x), f.y);
}
float4 oceanTri(Ctx c, int k, int m, float lod, float2 uv) {
  int top = int(c.ocean[0].y + 0.5) - 1;
  lod = clamp(lod, 0.0, float(top));
  int l0 = int(floor(lod));
  float t = lod - float(l0);
  float4 a = oceanBil(c, k, m, l0, uv);
  if (t < 1e-3 || l0 >= top) return a;
  return mix(a, oceanBil(c, k, m, l0 + 1, uv), t);
}
// the slope variance a level can't show (its waves averaged away), at a fractional level
float oceanLost(Ctx c, int k, float lod) {
  int top = int(c.ocean[0].y + 0.5) - 1;
  lod = clamp(lod, 0.0, float(top));
  int l0 = int(floor(lod)), l1 = min(l0 + 1, top);
  float4 a = c.ocean[3 + k * (top + 1) + l0], b = c.ocean[3 + k * (top + 1) + l1];
  return mix(a.x + a.y, b.x + b.y, lod - float(l0));
}
inline float oceanLod(Ctx c, int k, float foot) { return log2(max(foot, 1e-7) * c.ocean[0].x / c.ocean[1][k]); }
// Undo the sideways displacement: find the point x whose wave carries it over X (x + D(x) = X). One plain step
// (x = X - D(X)), then Newton steps with the displacement's own derivatives (its Jacobian, held invertible the same way as
// the normal), which converge even on steep crests where plain repeats wander and leave seams.
float2 oceanUndo(Ctx c, float2 X, thread const float* lod, int newton) {
  float amp = c.U.water.y, chop = c.U.water.z, k2 = amp * chop;
  float2 d = float2(0.0);
  for (int k = 0; k < 3; k++) d += oceanTri(c, k, 0, lod[k], X / c.ocean[1][k]).xz;
  float2 x = X - d * k2;
  for (int it = 0; it < newton; it++) {
    float4 A = float4(0.0), B = float4(0.0);
    for (int k = 0; k < 3; k++) { float2 uv = x / c.ocean[1][k]; A += oceanTri(c, k, 0, lod[k], uv); B += oceanTri(c, k, 1, lod[k], uv); }
    float2 F = x + A.xz * k2 - X;
    float m11 = max(1.0 + k2 * B.z, 0.2), m22 = max(1.0 + k2 * B.w, 0.2), lim = 0.8 * sqrt(m11 * m22);
    float m12 = clamp(k2 * A.w, -lim, lim), det = m11 * m22 - m12 * m12;
    x -= float2(m22 * F.x - m12 * F.y, m11 * F.y - m12 * F.x) / det;
  }
  return x;
}
// the sea's height over world point X (x, z); foot = a pixel's width on the water
float oceanHeight(Ctx c, float2 X, float foot) {
  float lod[3];
  for (int k = 0; k < 3; k++) lod[k] = oceanLod(c, k, foot);
  float2 x = oceanUndo(c, X, lod, 1);
  float h = 0.0;
  for (int k = 0; k < 3; k++) h += oceanTri(c, k, 0, lod[k], x / c.ocean[1][k]).y;
  return h * c.U.water.y;
}
struct Sea { float h; float3 n; float J; float Jc; float var; };
// the sea at X: height, normal of the displaced surface, the Jacobian (folding: J near 0 or below) here and blurred
// (foam trails), and the slope variance the pixel can't show (-> roughness: alpha^2 = var)
Sea oceanAt(Ctx c, float2 X, float foot) {
  Sea s;
  s.h = 0.0; s.n = float3(0.0, 1.0, 0.0); s.J = 1.0; s.Jc = 1.0; s.var = 0.0;
  if (!oceanOn(c)) return s;
  float amp = c.U.water.y, chop = c.U.water.z;
  float lod[3];
  for (int k = 0; k < 3; k++) lod[k] = oceanLod(c, k, foot);
  float2 x = oceanUndo(c, X, lod, 2);
  float4 A = float4(0.0), B = float4(0.0), Ac = float4(0.0), Bc = float4(0.0);
  float var = c.ocean[2].w;
  for (int k = 0; k < 3; k++) {
    float2 uv = x / c.ocean[1][k];
    A += oceanTri(c, k, 0, lod[k], uv); B += oceanTri(c, k, 1, lod[k], uv);
    Ac += oceanTri(c, k, 0, lod[k] + 2.5, uv); Bc += oceanTri(c, k, 1, lod[k] + 2.5, uv);
    var += oceanLost(c, k, lod[k]);
  }
  A *= amp; B *= amp; Ac *= amp; Bc *= amp;
  // Where a crest folds over itself (J < 0) the displaced surface's tangents would cross and its normal turn under, a
  // thin bright line on every breaking crest. The stretches are held at 0.2 or more, and the shear under them, so the
  // normal always faces up; the foam still reads the true fold (J). (Ocean.swift surface() does the same.)
  float sxx = max(1.0 + chop * B.z, 0.2), szz = max(1.0 + chop * B.w, 0.2), sxz = clamp(chop * A.w, -0.8 * sqrt(sxx * szz), 0.8 * sqrt(sxx * szz));
  float3 tx = float3(sxx, B.x, sxz), tz = float3(sxz, B.y, szz);
  s.h = A.y;
  s.n = normalize(cross(tz, tx));
  s.J = (1.0 + chop * B.z) * (1.0 + chop * B.w) - chop * chop * A.w * A.w;
  s.Jc = (1.0 + chop * Bc.z) * (1.0 + chop * Bc.w) - chop * chop * Ac.w * Ac.w;
  s.var = amp * amp * var;
  return s;
}
// a pixel's width on the water at distance t, stretched the way a slanting look stretches it
inline float oceanFoot(Ctx c, float t, float3 rd) { return c.U.res.z * t / sqrt(max(abs(rd.y), 0.03)); }
float oceanNoise(float2 p) {                              // value noise, for breaking foam into bubbles and streaks
  float2 i = floor(p), f = p - i, u = f * f * (3.0 - 2.0 * f);
  float a = fract(sin(dot(i, float2(127.1, 311.7))) * 43758.5453), b = fract(sin(dot(i + float2(1, 0), float2(127.1, 311.7))) * 43758.5453);
  float c0 = fract(sin(dot(i + float2(0, 1), float2(127.1, 311.7))) * 43758.5453), d = fract(sin(dot(i + float2(1, 1), float2(127.1, 311.7))) * 43758.5453);
  return mix(mix(a, b, u.x), mix(c0, d, u.x), u.y);
}
// whitecaps: where the surface folds past the threshold that gives the measured coverage for this wind (U.ocean.y), and
// softer trails around them (the blurred fold under U.ocean.z), broken into patches and bubbles by noise
float oceanFoam(Ctx c, Sea s, float2 X) {
  if (c.U.water.w <= 0.0 || c.U.ocean.y < -50.0) return 0.0;
  float thr = c.U.ocean.y, thr2 = c.U.ocean.z;
  float core = clamp((thr + 0.06 - s.J) / 0.12, 0.0, 1.0);
  core = core * core * (3.0 - 2.0 * core);
  float trail = 0.45 * clamp((thr2 - s.Jc) / 0.25, 0.0, 1.0);
  float n = 0.6 * oceanNoise(X * 2.7) + 0.4 * oceanNoise(X * 9.1 + 17.0);
  float foam = max(core, trail) * clamp(n * 1.8 - 0.35 + core, 0.0, 1.0);
  return clamp(foam, 0.0, 1.0);
}
// light through the thin top of a crest (the green-blue glow of a wave with the sun behind it): strongest looking toward
// a low sun, scaled by how high the crest stands
float3 oceanGlow(Ctx c, Sea s, float3 rd) {
  float hs = max(c.ocean[1].w * c.U.water.y, 1e-3);
  float crest = clamp(s.h / (0.5 * hs), 0.0, 1.0);
  float3 sd = normalize(c.U.lightDir.xyz);
  float toward = pow(clamp(dot(normalize(float3(rd.x, 0.0, rd.z)), normalize(float3(sd.x, 0.0, sd.z))) * 0.5 + 0.5, 0.0, 1.0), 4.0);
  float3 tint = clamp(c.U.waterCol.rgb * 5.0 + float3(0.0, 0.05, 0.04), 0.0, 1.0);
  return tint * sunIrr(c) * crest * crest * (0.05 + 0.6 * toward) * (1.0 - clamp(sd.y, 0.0, 1.0) * 0.6) * 0.06;
}
// Where a ray meets the sea: the true wave surface out to U.ocean.x metres (marched; then halved down onto it), the flat
// sea beyond (its waves live in the shading there). -1 if it never does. `gone`: how far the path has already come (the
// pixel's footprint grows with it, so a bounced ray sees the sea as blurred as its shading did). A ray that starts under
// the surface it sees (a bounce off a wave, at a finer level than it was shaded at) counts a hit only once it has been
// above the sea: it never hits the water from below.
float oceanHit(Ctx c, float3 ro, float3 rd, float gone) {
  float y0 = c.U.floorCol.w;
  float tPlane = (rd.y < -1e-6 && ro.y > y0) ? (y0 - ro.y) / rd.y : -1.0;
  if (!oceanOn(c)) return tPlane;
  float H = c.U.water.y * c.ocean[2].x + 1e-3;           // no crest stands higher (the cascades' highest, added)
  if (ro.y < y0 - H) return -1.0;
  float t0 = 0.0;
  if (ro.y > y0 + H) { if (rd.y >= -1e-6) return -1.0; t0 = (y0 + H - ro.y) / rd.y; }
  float near = c.U.ocean.x;
  float tOut = rd.y < -1e-6 ? (y0 - H - ro.y) / rd.y : (rd.y > 1e-6 ? (y0 + H - ro.y) / rd.y : near);
  float t1 = min(tOut, near);
  if (t0 >= t1) return tPlane > t0 ? tPlane : -1.0;
  float G = c.U.water.y * c.ocean[2].z * (1.0 + c.U.water.z) + 0.05;   // a bound on how steep it gets
  float rate = abs(rd.y) + G * length(rd.xz);
  float t = t0, tPrev = t0;
  bool above = false;
  for (int i = 0; i < 128; i++) {
    float3 p = ro + rd * t;
    float f = p.y - (y0 + oceanHeight(c, p.xz, c.U.res.z * (gone + t)));
    if (f >= 0.0) above = true;
    else if (!above) { tPrev = t; t = min(t + 1e-3 + 2e-4 * t, t1); if (t >= t1) break; continue; }
    if (f < 0.0) {
      float a = tPrev, b = t;
      for (int j = 0; j < 14; j++) {                     // the step can be metres long: 14 halvings land within 0.3 mm
        float m = 0.5 * (a + b);
        float3 q = ro + rd * m;
        if (q.y - (y0 + oceanHeight(c, q.xz, c.U.res.z * (gone + m))) < 0.0) b = m; else a = m;
      }
      return 0.5 * (a + b);
    }
    tPrev = t;
    if (t >= t1) break;                                   // the end of the stretch was tested too: not met in it
    t = min(t + max(1.6 * f / rate, 1e-3 + 2e-4 * t), t1);   // never step past the end without testing it
  }
  // not met within the traced stretch: the flat sea (beyond it, or where the march gave up)
  return rd.y < -1e-6 ? tPlane : -1.0;
}
float3 shadeFloor(Ctx c, float3 p, float3 rd, float t, float fwv) {
  if (c.U.water.x > 0.5) {                               // open water: the sky mirrored by Fresnel over the deep colour
    Sea s = oceanAt(c, p.xz, oceanFoot(c, t, rd));
    float3 v = -rd, n = s.n;
    float nv = dot(n, v);
    if (nv < 0.02) n = normalize(n + v * (0.02 - nv));   // facing the eye (as in the path tracer)
    float3 r = reflect(rd, n);
    r.y = abs(r.y);
    float NoV = clamp(dot(v, n), 1e-3, 1.0), alpha = sqrt(max(s.var, 0.0));
    float F = fresnelDielectric(NoV, 1.0 / 1.33);
    float3 L = normalize(c.U.lightDir.xyz);
    float3 key = keyCol(c) * c.U.powers.x;
    float3 body = c.U.waterCol.rgb * (float3(0.30, 0.33, 0.40) * c.U.powers.y + max(L.y, 0.0) * key);
    float3 env = mix(envSky(c, r), envSky(c, float3(0.0, 1.0, 0.0)) * 0.6 + 0.04, clamp(alpha * 1.5, 0.0, 1.0));
    float3 col = mix(body, env, F);
    float NoL = dot(n, L);
    if (NoL > 0.0 && L.y > 0.0) {                        // the sun's glitter: GGX with the waves the pixel can't show as roughness
      float3 h = normalize(L + v);
      float a2 = max(alpha * alpha, 1e-5), NoH = max(dot(n, h), 0.0), dd = NoH * NoH * (a2 - 1.0) + 1.0;
      float Fh = fresnelDielectric(clamp(dot(h, v), 0.0, 1.0), 1.0 / 1.33);
      col += min(a2 / (PI * dd * dd) * Fh / (4.0 * NoV), 60.0) * key * 1.15;
    }
    col += oceanGlow(c, s, rd);
    float foam = oceanFoam(c, s, p.xz);
    col = mix(col, float3(0.85, 0.87, 0.90) * (float3(0.30, 0.33, 0.40) * c.U.powers.y + max(L.y, 0.0) * key), foam);
    return col;
  }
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
  float3 lin = float3(0.30, 0.33, 0.40) * ao * c.U.powers.y + max(L.y, 0.0) * sh * keyCol(c) * c.U.powers.x;
  float3 col = alb * lin;
  if (c.U.lights.y > 0.5) col += studioLights(c, p, float3(0.0, 1.0, 0.0), -rd, alb, float3(0.04), 1.0, false);
  float fog = 1.0 - exp(-0.035 * t);
  return mix(col, envSky(c, rd) * c.U.powers.w, clamp(fog, 0.0, 1.0));
}

struct Hit { float tHit; float tFloor; float3 ro; float3 rd; };

Hit castRay(Ctx c, float3 ro, float3 rd) {
  Hit h;
  h.ro = ro; h.rd = rd; h.tHit = -1.0; h.tFloor = -1.0;
  float floorY = c.U.floorCol.w;
  if (c.U.flags.x == 1 && rd.y < -1e-6 && ro.y > floorY) h.tFloor = (floorY - ro.y) / rd.y;
  if (c.U.flags.x == 1 && oceanOn(c)) h.tFloor = oceanHit(c, ro, rd, 0.0);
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

fragment float4 studioFragment(VOut in [[stage_in]], constant Uniforms& U [[buffer(0)]], device const float4* parts [[buffer(1)]],
                               constant PTParams& P [[buffer(2)]], device const float* caus [[buffer(3)]],
                               device const MeshInfo* meshes [[buffer(4)]], device const uint* hkeys [[buffer(5)]],
                               device const float* hflux [[buffer(6)]], device const uint2* gcells [[buffer(7)]],
                               device const uint* glist [[buffer(8)]], device const float4* ocean [[buffer(9)]]) {
  Ctx c{U, parts, meshes, gcells, glist, ocean};
  if (abs(U.magic.x - 1234.5) > 0.01) return float4(1.0, 0.0, 1.0, 1.0);   // Swift and Metal disagree about Uniforms
  float2 ndc = float2(in.position.x / U.res.x * 2.0 - 1.0, 1.0 - in.position.y / U.res.y * 2.0);
  float3 ro, rd;
  cameraRay(c, ndc, ro, rd);
  Hit h = castRay(c, ro, rd);
  if (U.lights.y > 0.5) {                                 // a bulb or panel in front of everything else
    float tE; int kE;
    float3 Le = emitterHit(c, ro, rd, h.tHit > 0.0 ? h.tHit : (h.tFloor > 0.0 ? h.tFloor : 1e9), tE, kE);
    if (any(Le > 0.0)) return float4(finish(c, applyHaze(c, Le, ro, rd, tE)), 1.0);
  }
  float3 col;
  float tSeen = h.tHit > 0.0 ? h.tHit : (h.tFloor > 0.0 ? h.tFloor : 1e9);
  if (h.tHit > 0.0) {
    float3 p = ro + rd * h.tHit;
    Mat m; int idx;
    mapM(c, p, m, idx);
    float3 n = waveNormal(calcNormal(c, p, clamp(0.5 * U.res.z * h.tHit, 2e-4, 5e-3)), p, m);
    if (U.dev.x > 0.5) {                                  // the deviation overlay: the band's colour, lit from the eye
      // the march stops up to half a pixel short of the surface (a few mm on a small picture): onto it first, two
      // Newton steps along the normal, or the stop itself would read as deviation
      float3 q = p;
      q -= n * mapD(c, q); q -= n * mapD(c, q);
      float3 k = devColour(devDist(c, q), U.dev.y);
      return float4(k * (0.45 + 0.55 * abs(dot(n, rd))), 1.0);
    }
    surfaceDetail(c, p, n, idx, m);
    col = shadePart(c, p, n, rd, m);
    if (P.hash.y > 0.0) {                                 // caustics on the part: four taps across the surface
      p -= n * max(mapD(c, p), 0.0);
      float3 e = causticHashAt(P, hkeys, hflux, p, n, float2(-0.25, -0.25)) + causticHashAt(P, hkeys, hflux, p, n, float2(0.25, -0.25))
               + causticHashAt(P, hkeys, hflux, p, n, float2(-0.25, 0.25)) + causticHashAt(P, hkeys, hflux, p, n, float2(0.25, 0.25));
      col += m.col * (1.0 - m.metal) * (1.0 - m.glass) * e * 0.25 * (1.0 / 3.0);
    }
  } else if (h.tFloor > 0.0) {
    float3 p = ro + rd * h.tFloor;
    float2 fwv = fwidth(p.xz);
    col = shadeFloor(c, p, rd, h.tFloor, max(fwv.x, fwv.y));
    if (U.water.x < 0.5) col += floorAlbedo(c, p.xz, max(fwv.x, fwv.y)) * causticAt(P, caus, p.xz) * (1.0 / 3.0) * (1.0 - clamp(1.0 - exp(-0.035 * h.tFloor), 0.0, 1.0));
  } else {
    col = envSky(c, rd) * U.powers.w;
  }
  return float4(finish(c, applyHaze(c, col, ro, rd, tSeen)), 1.0);
}

// the scene's distance at many points at once (fitting shapes to a scan: BlobFit.swift)
kernel void sdfProbeKernel(constant Uniforms& U [[buffer(0)]], device const float4* parts [[buffer(1)]],
                           device const MeshInfo* meshes [[buffer(4)]], device const uint2* gcells [[buffer(7)]],
                           device const uint* glist [[buffer(8)]], device const float4* ocean [[buffer(9)]],
                           device const float4* pts [[buffer(10)]], device float* out [[buffer(11)]], constant uint& n [[buffer(12)]],
                           uint gid [[thread_position_in_grid]]) {
  if (gid >= n) return;
  Ctx c{U, parts, meshes, gcells, glist, ocean};
  out[gid] = mapD(c, pts[gid].xyz);
}

// the deviation reference's signed distance at many points (Deviation.swift deviationStats)
kernel void devProbeKernel(constant Uniforms& U [[buffer(0)]], device const float4* parts [[buffer(1)]],
                           device const MeshInfo* meshes [[buffer(4)]], device const uint2* gcells [[buffer(7)]],
                           device const uint* glist [[buffer(8)]], device const float4* ocean [[buffer(9)]],
                           device const float4* pts [[buffer(10)]], device float* out [[buffer(11)]], constant uint& n [[buffer(12)]],
                           uint gid [[thread_position_in_grid]]) {
  if (gid >= n) return;
  Ctx c{U, parts, meshes, gcells, glist, ocean};
  out[gid] = U.dev.x > 0.5 ? devDist(c, pts[gid].xyz) : 1e9;
}

// Orthographic views for drawings (Drawing.swift outlineView): one ray per point of a view's grid, all along one direction
// (dir.xyz; dir.w = the hit tolerance in metres, far finer than the screen's 0.1 mm floor in marchS, which would fatten every
// outline by up to that). The parts only: no floor, no sea. out: (t of the first surface, or -1; the normal there, measured
// across nrmEps), and the row of the part that owns the point (or -1).
kernel void viewKernel(constant Uniforms& U [[buffer(0)]], device const float4* parts [[buffer(1)]],
                       device const MeshInfo* meshes [[buffer(4)]], device const uint2* gcells [[buffer(7)]],
                       device const uint* glist [[buffer(8)]], device const float4* ocean [[buffer(9)]],
                       device const float4* origins [[buffer(10)]], device float4* out [[buffer(11)]], device int* owner [[buffer(12)]],
                       constant float4& dir [[buffer(13)]], constant float2& eps [[buffer(14)]], constant uint& n [[buffer(15)]],
                       device float* graze [[buffer(16)]], uint gid [[thread_position_in_grid]]) {
  if (gid >= n) return;
  Ctx c{U, parts, meshes, gcells, glist, ocean};
  float3 ro = origins[gid].xyz, rd = dir.xyz;
  float t = -1.0;
  // graze: the smallest LOCAL minimum of the distance along the way (it fell, then rose again): how close the ray skimmed
  // past a surface before it hit, or missed. A ray that skims the top of a rounded edge and then hits something behind it
  // has just crossed that edge's outline (its contour), however small the step behind is (2026-12-07: a plate's rounded top
  // edge, 0.9 mm in front of a fillet's foot, drew no line by the depth rule alone).
  float gz = 1e9, prev = 1e9;
  bool falling = false;
  if (U.counts.x > 0 && U.bound.w > 0.0) {
    float2 tb = sphIntersect(ro, rd, U.bound.xyz, U.bound.w);
    float t0 = max(tb.x, 0.0), t1 = tb.y;
    if (t1 > t0) {
      float tt = t0;
      // steps never shorter than dir.w (a quarter of the view's ray spacing): a ray running alongside a wall a few microns
      // off it crept in micron steps and ran out of them before it reached the floor behind, so it read as a miss and drew
      // a false outline (2026-12-07, the first boss seen from above). Running alongside, the longer step never enters the
      // wall; heading in, it lands at most dir.w inside, which reads as the hit.
      float minStep = max(eps.x * 0.5, dir.w);
      for (int i = 0; i < 4000; i++) {
        float d = mapD(c, ro + rd * tt);
        if (d < eps.x) { t = tt; break; }
        if (d > prev && falling) { gz = min(gz, prev); falling = false; } else if (d < prev) { falling = true; }
        prev = d;
        tt += max(d, minStep);
        if (tt > t1) break;
      }
    }
  }
  graze[gid] = gz;
  if (t > 0.0) {
    float3 p = ro + rd * t;
    Mat m; int idx;
    mapM(c, p, m, idx);
    out[gid] = float4(t, calcNormal(c, p, eps.y));
    owner[gid] = idx;
  } else {
    out[gid] = float4(-1.0, 0.0, 0.0, 0.0);
    owner[gid] = -1;
  }
}

// picking: one ray, answer (part row | -1 nothing | -2 floor, hit x, y, z)
kernel void pickKernel(constant Uniforms& U [[buffer(0)]], device const float4* parts [[buffer(1)]], device float4* out [[buffer(2)]],
                       device const MeshInfo* meshes [[buffer(4)]], device const uint2* gcells [[buffer(7)]],
                       device const uint* glist [[buffer(8)]], device const float4* ocean [[buffer(9)]], uint gid [[thread_position_in_grid]]) {
  if (gid != 0) return;
  Ctx c{U, parts, meshes, gcells, glist, ocean};
  float3 ro, rd;
  if (U.flags.w == 2) { ro = U.pickRo.xyz; rd = normalize(U.pickRd.xyz); }
  else cameraRay(c, U.pickNdc.xy, ro, rd);
  Hit h = castRay(c, ro, rd);
  if (h.tHit > 0.0) {
    float3 p = ro + rd * h.tHit;
    Mat m; int idx;
    mapM(c, p, m, idx);
    out[0] = float4(float(idx), p);
    out[1] = float4(calcNormal(c, p, 2e-4), 0.0);       // the surface's normal there (sketching on a face)
  } else if (h.tFloor > 0.0) {
    out[0] = float4(-2.0, ro + rd * h.tFloor);
    if (U.pickRo.w > 0.5) {                               // the self-test asks for the sea's normal there too
      float3 p = ro + rd * h.tFloor;
      Sea s = oceanAt(c, p.xz, oceanFoot(c, h.tFloor, rd));
      out[1] = float4(s.n, s.h);
      out[2] = float4(s.J, s.var, oceanFoam(c, s, p.xz), 0.0);
    }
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

// ======================================================================== the path tracer and the caustic photons
// Port of PT_FRAG and PHOTON_VERT in web/js/shader.js. Differences, all for speed and the GPU budget: the path tracer is
// a compute kernel that does a band of rows per dispatch (the renderer sizes the band to fit a time budget per frame);
// each pixel keeps its own sample count in the alpha channel; photons are a compute kernel that adds into the caustic
// map with atomic adds (the same Epanechnikov kernel, so the map still holds irradiance).


inline uint pcg(uint v) {
  uint s = v * 747796405u + 2891336453u;
  uint w = ((s >> ((s >> 28u) + 4u)) ^ s) * 277803737u;
  return (w >> 22u) ^ w;
}
inline float rnd(thread uint& seed) { seed = pcg(seed); return float(seed) * (1.0 / 4294967296.0); }

float3x3 basisFrom(float3 n) {
  float s = n.z >= 0.0 ? 1.0 : -1.0;
  float a = -1.0 / (s + n.z);
  float b = n.x * n.y * a;
  return float3x3(float3(1.0 + s * n.x * n.x * a, s * b, -s * n.x), float3(b, s + n.y * n.y * a, -n.y), n);
}
float3 cosineSample(float3 n, thread uint& seed) {
  float r1 = rnd(seed), r2 = rnd(seed);
  float phi = 2.0 * PI * r1, r = sqrt(r2);
  return basisFrom(n) * float3(r * cos(phi), r * sin(phi), sqrt(max(0.0, 1.0 - r2)));
}
float3 coneSample(float3 dir, float cosMax, thread uint& seed) {
  float cz = 1.0 - rnd(seed) * (1.0 - cosMax);
  float s = sqrt(max(0.0, 1.0 - cz * cz));
  float phi = 2.0 * PI * rnd(seed);
  return basisFrom(dir) * float3(s * cos(phi), s * sin(phi), cz);
}
float3 sampleVNDF(float3 Ve, float alpha, thread uint& seed) {
  float3 Vh = normalize(float3(alpha * Ve.x, alpha * Ve.y, Ve.z));
  float lensq = Vh.x * Vh.x + Vh.y * Vh.y;
  float3 T1 = lensq > 0.0 ? float3(-Vh.y, Vh.x, 0.0) * rsqrt(lensq) : float3(1.0, 0.0, 0.0);
  float3 T2 = cross(Vh, T1);
  float r = sqrt(rnd(seed)), phi = 2.0 * PI * rnd(seed);
  float t1 = r * cos(phi), t2 = r * sin(phi);
  float s = 0.5 * (1.0 + Vh.z);
  t2 = (1.0 - s) * sqrt(max(0.0, 1.0 - t1 * t1)) + s * t2;
  float3 Nh = t1 * T1 + t2 * T2 + sqrt(max(0.0, 1.0 - t1 * t1 - t2 * t2)) * Vh;
  return normalize(float3(alpha * Nh.x, alpha * Nh.y, max(0.0, Nh.z)));
}
float smithG1(float NoX, float a) { float a2 = a * a; return 2.0 * NoX / (NoX + sqrt(a2 + (1.0 - a2) * NoX * NoX)); }
float fresnelDielectric(float cosi, float eta) {
  float sint2 = eta * eta * (1.0 - cosi * cosi);
  if (sint2 >= 1.0) return 1.0;
  float cost = sqrt(1.0 - sint2);
  float rs = (eta * cosi - cost) / (eta * cosi + cost);
  float rp = (cosi - eta * cost) / (cosi + eta * cost);
  return 0.5 * (rs * rs + rp * rp);
}
float3 sunIrr(Ctx c) { return c.U.sunCol.rgb * 3.0 * c.U.powers.x; }
float3 sunRad(Ctx c) { return sunIrr(c) / (2.0 * PI * max(1.0 - c.U.lightDir.w, 1e-7)); }


bool occluded(Ctx c, float3 ro, float3 rd) {
  if (c.U.counts.x == 0 || c.U.bound.w <= 0.0) return false;
  float2 tb = sphIntersect(ro, rd, c.U.bound.xyz, c.U.bound.w);
  if (tb.y <= 0.0) return false;
  return marchS(c, ro, rd, max(tb.x, 0.0), tb.y, 1.0) > 0.0;
}

// a shadow ray that stops at the light it is aimed at
bool occludedTo(Ctx c, float3 ro, float3 rd, float dist) {
  if (c.U.counts.x == 0 || c.U.bound.w <= 0.0) return false;
  float2 tb = sphIntersect(ro, rd, c.U.bound.xyz, c.U.bound.w);
  float t0 = max(tb.x, 0.0), t1 = min(tb.y, dist - 1e-3);
  if (t1 <= t0) return false;
  return marchS(c, ro, rd, t0, t1, 1.0) > 0.0;
}
// ---------- multiple importance sampling (2026-12-06) ----------
// A surface that isn't a perfect mirror is lit two ways: by aiming at a light ("light sampling") and by following its own
// reflection until it happens to meet one ("BSDF sampling"). Each way counts with a weight from the power heuristic
// (Veach 1997): its own probability squared over the sum of both squared, for that direction, so the two always add to
// one and each wins where it is the reliable one (light sampling on matte surfaces, the reflection on shiny ones). Perfect
// mirrors, glass and clear coat stay pure reflection; bulbs of radius 0 and lights hidden from view stay pure light sampling.
inline float misW(float a, float b) { float a2 = a * a, b2 = b * b; return a2 + b2 > 0.0 ? a2 / (a2 + b2) : 1.0; }
inline float oneMinusCosCone(float r, float d) { float x = min(r * r / max(d * d, 1e-12), 1.0); return x / (1.0 + sqrt(1.0 - x)); }
// a direction inside the cone of half-angle given by 1 - cos (exact for tiny cones: 1 - cos is used directly)
float3 coneSampleS(float3 dir, float omc, thread uint& seed) {
  float u = rnd(seed) * omc;                          // 1 - cos of the sampled direction
  float cz = 1.0 - u, s = sqrt(max(u * (2.0 - u), 0.0)), phi = 2.0 * PI * rnd(seed);
  return basisFrom(dir) * float3(s * cos(phi), s * sin(phi), cz);
}
// the probability (per solid angle, the light's pick of 1 in n included) that light sampling from ro chooses the direction
// rd that met light k at distance t
float lightPdfHit(Ctx c, int k, float3 ro, float3 rd, float t) {
  if (k < 0) return 0.0;
  float n = max(c.U.lights.y, 1.0);
  LightG L = lightAt(c, k);
  if (L.type == 2) {
    float A = 4.0 * length(L.r3.xyz) * L.r3.w, cl = max(dot(L.dir, -rd), 1e-6);
    return t * t / (cl * max(A, 1e-12)) / n;
  }
  float d = length(L.pos - ro);
  if (L.radius <= 0.0 || d <= L.radius) return 0.0;
  return 1.0 / (2.0 * PI * oneMinusCosCone(L.radius, d)) / n;
}
// light sampling: one light picked at random (weighted back by the count): a random cell of an area light, jittered inside
// it; a bulb with a radius by the cone it fills in the sky (it glows with radiance I / pi r^2); a bulb of radius 0 at its
// point. Returns light per unit cos (0 if blocked), the direction, its probability (per solid angle, with the pick), and
// whether reflection could also have found it (mis: it can be met by a ray, so the two ways share it).
float3 sampleLights(Ctx c, float3 p, thread uint& seed, thread float3& wi, thread float& pdf, thread bool& mis) {
  int n = int(c.U.lights.y + 0.5);
  int k = min(int(rnd(seed) * float(n)), n - 1);
  LightG L = lightAt(c, k);
  pdf = 0.0; mis = false;
  float3 E;
  float dist;
  if (L.type == 2) {
    float cu = max(L.cells.x, 1.0), cv = max(L.cells.y, 1.0);
    float su = (floor(rnd(seed) * cu) + rnd(seed)) / cu, sv = (floor(rnd(seed) * cv) + rnd(seed)) / cv;
    float3 q = L.pos + (2.0 * su - 1.0) * L.r3.xyz + (2.0 * sv - 1.0) * L.r3.w * areaDepthAxis(L);
    E = lightFrom(L, p, q, wi, dist);
    float A = 4.0 * length(L.r3.xyz) * L.r3.w, cl = dot(L.dir, -wi);
    if (cl > 0.0) { pdf = dist * dist / (cl * max(A, 1e-12)) / float(n); mis = L.visible; }
  } else if (L.radius > 0.0 && length(L.pos - p) > L.radius * 1.001) {
    float3 toC = L.pos - p;
    float d = length(toC), omc = oneMinusCosCone(L.radius, d);
    wi = coneSampleS(toC / d, omc, seed);
    float b = dot(toC, wi), h = b * b - (d * d - L.radius * L.radius);   // where the ray meets the ball
    dist = b - sqrt(max(h, 0.0));
    float pc = 1.0 / (2.0 * PI * omc);
    E = L.emit / (PI * L.radius * L.radius) / pc;      // radiance / probability: light per unit cos
    if (L.type == 1) E *= smoothstep(L.r3.x, max(L.r3.y, L.r3.x + 1e-4), dot(L.dir, -wi));
    pdf = pc / float(n); mis = L.visible;
  } else {
    E = lightFrom(L, p, L.pos, wi, dist);
  }
  if (max(E.r, max(E.g, E.b)) <= 0.0 || occludedTo(c, p, wi, dist)) return float3(0.0);
  return E * float(n);
}
// the probability (per solid angle) that this surface's own sampling picks wi: the shiny lobe (visible normals, Heitz
// 2018: G1(v) D(h) / (4 n.v)) chosen with pSpec, the matte one (cos / pi) otherwise; specOn false when the shiny lobe is a
// perfect mirror and so never lands on a sampled light
float bsdfPdf(float3 nf, float3 wo, float3 wi, float a, float pSpec, bool specOn) {
  float NoL = dot(nf, wi);
  if (NoL <= 0.0) return 0.0;
  float pd = (1.0 - pSpec) * NoL / PI;
  if (!specOn) return pd;
  float NoV = max(dot(nf, wo), 1e-4);
  float3 h = normalize(wi + wo);
  float NoH = max(dot(nf, h), 0.0), a2 = a * a, dd = NoH * NoH * (a2 - 1.0) + 1.0;
  return pd + pSpec * smithG1(NoV, a) * (a2 / (PI * dd * dd)) / (4.0 * NoV);
}

// gA, gB: the denoiser's guide, taken at the first surface that isn't glass or a mirror (what the pixel really shows,
// through any water or reflection): its colour (gA.rgb, gA.w = 1 once set), its normal and the path's length so far (gB)
float3 trace(Ctx c, constant PTParams& P, device const float* caus, device const uint* hkeys, device const float* hflux,
             float3 ro, float3 rd, thread uint& seed, thread float4& gA, thread float4& gB) {
  float3 L = float3(0.0), thr = float3(1.0);
  float travelled = 0.0;
  // covered: the last diffuse bounce took its caustics from a photon map (the floor's, or the grid), so sunlight reached
  // from there through glass or a mirror is already counted and mustn't be counted again
  // lastDelta: the ray came from the camera or a perfect mirror, glass or clear coat (whatever it meets counts in full);
  // otherwise lastPdf is how likely the last bounce was to send it this way (for the weights, multiple importance sampling)
  bool inside = false, lastDelta = true, covered = false;
  float lastPdf = 0.0;
  float3 ro0 = ro, rd0 = rd;
  float tFirst = 1e9;                                    // how far the camera's first stretch went (the haze lies along it)
  float pSun = 1.0 / (2.0 * PI * max(1.0 - c.U.lightDir.w, 1e-7));   // the sun's light sampling: uniform over its disc
  float3 sd = normalize(c.U.lightDir.xyz);
  float floorY = c.U.floorCol.w;
  int env = c.U.flags.z;
  for (int b = 0; b < 32; b++) {
    if (b >= P.a.y) break;
    float tF = -1.0;
    if (c.U.flags.x == 1 && rd.y < -1e-6 && ro.y > floorY) tF = (floorY - ro.y) / rd.y;
    if (c.U.flags.x == 1 && oceanOn(c) && !inside) tF = oceanHit(c, ro, rd, travelled);
    float tH = -1.0;
    if (c.U.counts.x > 0 && c.U.bound.w > 0.0) {
      float2 tb = sphIntersect(ro, rd, c.U.bound.xyz, c.U.bound.w);
      if (tb.y > 0.0) {
        float t0 = max(tb.x, 0.0), t1 = tb.y;
        if (tF > 0.0) t1 = min(t1, tF);
        if (t1 > t0) tH = marchS(c, ro, rd, t0, t1, inside ? -1.0 : 1.0);
      }
    }
    if (c.U.lights.y > 0.5) {                             // a bulb or panel met by the ray: in full after a mirror, else weighted
      float tE; int kE;
      float3 Le = emitterHit(c, ro, rd, tH > 0.0 ? tH : (tF > 0.0 ? tF : 1e9), tE, kE);
      if (any(Le > 0.0)) {
        if (gA.w == 0.0) { gA = float4(1.0, 1.0, 1.0, 1.0); gB = float4(-rd, travelled + tE); }
        L += thr * Le * (lastDelta ? 1.0 : misW(lastPdf, lightPdfHit(c, kE, ro, rd, tE)));
        if (b == 0) tFirst = tE;
        break;
      }
    }
    if (tH < 0.0 && tF < 0.0) {
      if (gA.w == 0.0) { gA = float4(1.0, 1.0, 1.0, 1.0); gB = float4(-rd, 1e4); }   // the sky: nothing to divide out
      float3 e = envSky(c, rd);
      bool viaMap = covered;
      if (!viaMap && c.U.powers.x > 0.0 && env != 3 && dot(rd, sd) > c.U.lightDir.w) e += sunRad(c) * (lastDelta ? 1.0 : misW(lastPdf, pSun));
      if (b == 0) e *= c.U.powers.w;
      L += thr * e;
      break;
    }
    bool isFloor = tH < 0.0;
    float t = isFloor ? tF : tH;
    if (b == 0) tFirst = t;
    float3 p = ro + rd * t;
    if (inside) { Mat md; int i2; mapM(c, ro, md, i2); thr *= pow(max(md.col, float3(0.002)), float3(t * P.b.w)); }
    Mat m; float3 n;
    bool isWater = false;                                // the open sea: a smooth dielectric skin (IOR 1.33) over a matte body
    if (isFloor && c.U.water.x > 0.5) {
      // The surface reflects (Fresnel, F0 0.02) with a roughness made of the waves this pixel can't show (Ocean.swift);
      // the rest enters the body, which gives back its colour diffusely. Foam is a rough white skin; crests glow.
      Sea s = oceanAt(c, p.xz, oceanFoot(c, travelled + t, rd));
      float foam = oceanFoam(c, s, p.xz);
      n = s.n;
      // The shading normal (smoothed, the chop held in) can face away from the eye on the back of a crest whose true
      // surface still faces it; the path would then turn under the sea and come back black (dark lines along crests).
      // Bend it just far enough to face the eye.
      float nv = dot(n, -rd);
      if (nv < 0.02) n = normalize(n + (-rd) * (0.02 - nv));
      float alpha = sqrt(max(s.var, 0.0));
      m = Mat{mix(c.U.waterCol.rgb, float3(0.85, 0.87, 0.90), foam), mix(sqrt(alpha), 0.85, foam), 0.0, 0.0, 1.33, 0.0, 0.0, 0.0, 1.0};
      L += thr * oceanGlow(c, s, rd) * (1.0 - foam);
      isWater = true;
    } else if (isFloor) {
      n = float3(0.0, 1.0, 0.0);
      m = Mat{floorAlbedo(c, p.xz, c.U.res.z * t * 1.5), 1.0, 0.0, 0.0, 1.5, 0.0, 0.0, 0.0, 1.0};
      L += thr * m.col / PI * causticAt(P, caus, p.xz);
    } else {
      int idx;
      mapM(c, p, m, idx);
      n = waveNormal(calcNormal(c, p, clamp(0.5 * c.U.res.z * t, 2e-4, 5e-3)), p, m);
      surfaceDetail(c, p, n, idx, m);
    }
    if (m.glow > 0.0 && !inside) L += thr * m.col * m.glow;
    travelled += t;
    if (gA.w == 0.0 && (isFloor || !(inside || m.glass > 0.5 || (m.metal > 0.5 && m.rough < 0.2)))) {
      gA = float4(max(m.col, float3(0.02)), 1.0);
      gB = float4(n, travelled);
    }
    float3 wo = -rd;
    float eps = max(2e-3, c.U.res.z * t);
    if (!isFloor && (inside || (m.glass > 0.0 && rnd(seed) < m.glass))) {
      bool entering = dot(n, wo) > 0.0;
      float3 nf = entering ? n : -n;
      float eta = entering ? 1.0 / m.ior : m.ior;
      float3 h = nf;
      float a = m.rough * m.rough;
      if (a > 1e-3) { float3x3 B = basisFrom(nf); h = B * sampleVNDF(transpose(B) * wo, a, seed); }
      float F = fresnelDielectric(clamp(dot(wo, h), 0.0, 1.0), eta);
      float3 tdir = refract(rd, h, eta);
      if (rnd(seed) < F || dot(tdir, tdir) < 1e-6) { rd = reflect(rd, h); ro = p + nf * eps; }
      else { rd = normalize(tdir); ro = p - nf * eps; inside = !inside; }
      lastDelta = true;
      continue;
    }
    float3 nf = dot(n, wo) > 0.0 ? n : -n;
    float NoV = max(dot(nf, wo), 1e-4);
    if (m.coat > 0.0) {
      float Fc = m.coat * (0.04 + 0.96 * pow(1.0 - NoV, 5.0));
      if (rnd(seed) < Fc) {
        float3x3 B = basisFrom(nf);
        rd = reflect(rd, B * sampleVNDF(transpose(B) * wo, 0.03, seed));
        if (dot(rd, nf) <= 0.0) break;
        ro = p + nf * eps;
        lastDelta = true;
        covered = false;                                 // photons don't bounce off clear coat
        continue;
      }
    }
    float3 F0 = isWater ? float3(0.0201) : mix(float3(0.04), m.col, m.metal);   // water: ((1.33 - 1) / 2.33)^2
    float3 Fv = F0 + (1.0 - F0) * pow(1.0 - NoV, 5.0);
    float pSpec = m.metal > 0.999 ? 1.0 : clamp(max(Fv.r, max(Fv.g, Fv.b)) * (1.0 - m.metal) + m.metal, 0.06, 0.94);
    float3 diffAlb = m.col * (1.0 - m.metal) * (1.0 - Fv);
    if (!isFloor && P.hash.y > 0.0) {                    // the hit is up to a pixel's width off the surface: step back onto it first
      float3 ps = p - nf * max(mapD(c, p), 0.0);
      L += thr * diffAlb / PI * causticHashAt(P, hkeys, hflux, ps, nf, float2(rnd(seed), rnd(seed)) - 0.5);
    }
    float a = max(m.rough * m.rough, 0.002);
    // a perfect mirror lobe (roughness about 0.045 or less) is never found by aiming at a light: it stays pure reflection.
    // (Before 2026-12-06 everything smoother than roughness 0.2 counted as a mirror, and small lights came out grainy.)
    bool delta = a <= 0.0021;
    bool specOn = !delta;
    // sunlight onto a smooth metal that a photon-mapped surface already received by this mirror: don't count it twice
    bool sunInMap = covered && m.metal > 0.5 && m.rough < 0.2;
    if (c.U.powers.x > 0.0 && env != 3 && (pSpec < 1.0 || !delta) && !sunInMap) {
      float3 ws = coneSample(sd, c.U.lightDir.w, seed);
      float cw = dot(nf, ws);
      if (cw > 0.0 && !occluded(c, p + nf * eps, ws)) {
        float3 f = diffAlb / PI;
        if (specOn) {
          float3 hh = normalize(ws + wo);
          float NoH = max(dot(nf, hh), 0.0), a2 = a * a, dd = NoH * NoH * (a2 - 1.0) + 1.0;
          float3 Fh = F0 + (1.0 - F0) * pow(1.0 - clamp(dot(ws, hh), 0.0, 1.0), 5.0);
          f += Fh * (a2 / (PI * dd * dd)) * smithG1(NoV, a) * smithG1(cw, a) / (4.0 * NoV * cw);
        }
        L += thr * f * cw * sunIrr(c) * misW(pSun, bsdfPdf(nf, wo, ws, a, pSpec, specOn));
      }
    }
    if (c.U.lights.y > 0.5 && (pSpec < 1.0 || !delta)) {   // the scene's lights, the same way as the sun
      float3 wl; float pl; bool mis;
      float3 El = sampleLights(c, p + nf * eps, seed, wl, pl, mis);
      float cw = dot(nf, wl);
      if (cw > 0.0 && any(El > 0.0)) {
        float3 f = diffAlb / PI;
        if (specOn) {
          float3 hh = normalize(wl + wo);
          float NoH = max(dot(nf, hh), 0.0), a2 = a * a, dd = NoH * NoH * (a2 - 1.0) + 1.0;
          float3 Fh = F0 + (1.0 - F0) * pow(1.0 - clamp(dot(wl, hh), 0.0, 1.0), 5.0);
          f += Fh * (a2 / (PI * dd * dd)) * smithG1(NoV, a) * smithG1(cw, a) / (4.0 * NoV * cw);
        }
        L += thr * f * cw * El * (mis ? misW(pl, bsdfPdf(nf, wo, wl, a, pSpec, specOn)) : 1.0);
      }
    }
    if (rnd(seed) < pSpec) {
      float3x3 B = basisFrom(nf);
      float3 h = B * sampleVNDF(transpose(B) * wo, a, seed);
      float3 wi = reflect(rd, h);
      if (isWater && wi.y < 0.0) wi.y = -wi.y;           // a wave can't send it under: it glances off the next one, upward
      float NoL = dot(nf, wi);
      if (NoL <= 0.0) break;
      float3 F = F0 + (1.0 - F0) * pow(1.0 - clamp(dot(wi, h), 0.0, 1.0), 5.0);
      thr *= F * smithG1(NoL, a) / pSpec;
      rd = wi;
      lastDelta = delta;
      lastPdf = bsdfPdf(nf, wo, wi, a, pSpec, specOn);
      if (!(m.metal > 0.5 && m.rough < 0.2)) covered = false;   // the photons' mirrors are smooth metals only
    } else {
      rd = cosineSample(nf, seed);
      thr *= diffAlb / (1.0 - pSpec);
      lastDelta = false;
      lastPdf = bsdfPdf(nf, wo, rd, a, pSpec, specOn);
      covered = isWater ? false : (isFloor ? P.recv.w > 0.0 : P.hash.y > 0.0);
    }
    ro = p + nf * eps;
    if (b >= 3) {
      float q = clamp(max(thr.r, max(thr.g, thr.b)), 0.05, 0.95);
      if (rnd(seed) > q) break;
      thr /= q;
    }
  }
  return applyHaze(c, L, ro0, rd0, tFirst);
}

kernel void ptKernel(constant Uniforms& U [[buffer(0)]], device const float4* parts [[buffer(1)]], constant PTParams& P [[buffer(2)]],
                     device const float* caus [[buffer(3)]], device const MeshInfo* meshes [[buffer(4)]],
                     device const uint* hkeys [[buffer(5)]], device const float* hflux [[buffer(6)]],
                     device const uint2* gcells [[buffer(7)]], device const uint* glist [[buffer(8)]], device const float4* ocean [[buffer(9)]],
                     texture2d<float, access::read_write> acc [[texture(0)]], texture2d<float, access::read_write> auxA [[texture(1)]],
                     texture2d<float, access::read_write> auxB [[texture(2)]], uint2 gid [[thread_position_in_grid]]) {
  uint w = acc.get_width(), h = acc.get_height();
  uint x = gid.x, y = gid.y + uint(P.a.z);
  if (x >= w || y >= h || int(gid.y) >= P.a.w) return;
  Ctx c{U, parts, meshes, gcells, glist, ocean};
  float4 prev = acc.read(uint2(x, y));
  uint seed = pcg(x + pcg(y + pcg(uint(prev.a) * 7919u + 13u)));
  float3 ro, rd;
  if (U.flags.w == 2) { ro = U.pickRo.xyz; rd = normalize(U.pickRd.xyz); }
  else {
    float2 jit = float2(rnd(seed), rnd(seed));
    float2 ndc = float2((float(x) + jit.x) / float(w) * 2.0 - 1.0, 1.0 - (float(y) + jit.y) / float(h) * 2.0);
    cameraRay(c, ndc, ro, rd);
    if (P.b.x > 0.0) {
      float3 fwd = -normalize(U.camWorld[2].xyz), right = normalize(U.camWorld[0].xyz), up = normalize(U.camWorld[1].xyz);
      float3 focusP = ro + rd * (P.b.y / max(dot(rd, fwd), 1e-4));
      float r = P.b.x * sqrt(rnd(seed)), phi = 2.0 * PI * rnd(seed);
      ro += right * (r * cos(phi)) + up * (r * sin(phi));
      rd = normalize(focusP - ro);
    }
  }
  float4 gA = float4(0.0), gB = float4(0.0);
  float3 L = trace(c, P, caus, hkeys, hflux, ro, rd, seed, gA, gB);
  if (any(isnan(L)) || any(isinf(L))) L = float3(0.0);
  float mx = max(L.r, max(L.g, L.b));
  if (mx > P.b.z) L *= P.b.z / mx;
  acc.write(prev + float4(L, 1.0), uint2(x, y));
  if (P.a.x == 1) {                                        // the denoiser's sums: guide colour + brightness squared, normal + distance
    float l = dot(L, float3(0.2126, 0.7152, 0.0722));
    auxA.write(auxA.read(uint2(x, y)) + float4(gA.rgb, l * l), uint2(x, y));
    auxB.write(auxB.read(uint2(x, y)) + gB, uint2(x, y));
  }
}

// ======================================================================== the denoiser
// Edge-avoiding a-trous wavelet filter (Dammertz et al. 2010), with the variance-guided brightness test of SVGF (Schied et
// al. 2017), spatial only. The surface colour is divided out first so the filter blurs light, not texture, and put back at
// the end. Weights: the 5x5 B3-spline kernel, spread 1, 2, 4, 8, 16 pixels; normals must agree; distances must agree up
// to what the distance's own slope across the screen predicts; brightness must agree within the noise measured there.
inline float lumOf(float3 c) { return dot(c, float3(0.2126, 0.7152, 0.0722)); }

// illum: light with the colour divided out (rgb), and the noise of its mean (a: the variance of the pixel's mean);
// guide: normal, distance; slope: the distance's change per pixel in x and y
kernel void denoisePrep(texture2d<float, access::read> acc [[texture(0)]], texture2d<float, access::read> auxA [[texture(1)]],
                        texture2d<float, access::read> auxB [[texture(2)]], texture2d<float, access::write> illum [[texture(3)]],
                        texture2d<float, access::write> guide [[texture(4)]], texture2d<float, access::write> slope [[texture(5)]],
                        uint2 gid [[thread_position_in_grid]]) {
  uint w = acc.get_width(), h = acc.get_height();
  if (gid.x >= w || gid.y >= h) return;
  float4 a = acc.read(gid), x = auxA.read(gid), y = auxB.read(gid);
  float n = max(a.a, 1.0);
  float3 mean = a.rgb / n, alb = max(x.rgb / n, float3(0.02));
  float l = lumOf(mean);
  float varMean = max(x.a / n - l * l, 0.0) / n;
  float la = max(lumOf(alb), 0.02);
  illum.write(float4(mean / alb, varMean / (la * la)), gid);
  float3 nn = length(y.xyz) > 1e-6 ? normalize(y.xyz) : float3(0.0, 0.0, 1.0);
  float z = y.w / n;
  guide.write(float4(nn, z), gid);
  float zr = auxB.read(uint2(min(gid.x + 1, w - 1), gid.y)).w / max(acc.read(uint2(min(gid.x + 1, w - 1), gid.y)).a, 1.0);
  float zl = auxB.read(uint2(gid.x > 0 ? gid.x - 1 : 0, gid.y)).w / max(acc.read(uint2(gid.x > 0 ? gid.x - 1 : 0, gid.y)).a, 1.0);
  float zd = auxB.read(uint2(gid.x, min(gid.y + 1, h - 1))).w / max(acc.read(uint2(gid.x, min(gid.y + 1, h - 1))).a, 1.0);
  float zu = auxB.read(uint2(gid.x, gid.y > 0 ? gid.y - 1 : 0)).w / max(acc.read(uint2(gid.x, gid.y > 0 ? gid.y - 1 : 0)).a, 1.0);
  slope.write(float4(min(abs(zr - z), abs(z - zl)), min(abs(zd - z), abs(z - zu)), 0.0, 0.0), gid);
}

kernel void denoiseStep(texture2d<float, access::read> src [[texture(0)]], texture2d<float, access::read> guide [[texture(1)]],
                        texture2d<float, access::read> slope [[texture(2)]], texture2d<float, access::write> dst [[texture(3)]],
                        constant int4& step [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) {
  int w = int(src.get_width()), h = int(src.get_height());
  if (int(gid.x) >= w || int(gid.y) >= h) return;
  const float kern[5] = {1.0 / 16.0, 1.0 / 4.0, 3.0 / 8.0, 1.0 / 4.0, 1.0 / 16.0};
  float4 cp = src.read(gid), gp = guide.read(gid);
  float2 sp = slope.read(gid).xy;
  float lp = lumOf(cp.rgb);
  float sigL = 4.0 * sqrt(max(cp.a, 0.0)) + 1e-4;
  float3 sum = float3(0.0); float wsum = 0.0, vsum = 0.0;
  int s = step.x;
  for (int j = -2; j <= 2; j++) for (int i = -2; i <= 2; i++) {
    int2 q = int2(gid) + int2(i, j) * s;
    if (q.x < 0 || q.y < 0 || q.x >= w || q.y >= h) continue;
    float4 cq = src.read(uint2(q)), gq = guide.read(uint2(q));
    float wn = pow(max(dot(gp.xyz, gq.xyz), 0.0), 32.0);
    float zTol = (abs(float(i * s)) * sp.x + abs(float(j * s)) * sp.y) * 1.5 + gp.w * 0.002 + 1e-4;
    float wz = exp(-abs(gp.w - gq.w) / zTol);
    float wl = exp(-abs(lp - lumOf(cq.rgb)) / sigL);
    float wgt = kern[i + 2] * kern[j + 2] * wn * wz * wl;
    sum += cq.rgb * wgt; wsum += wgt; vsum += cq.a * wgt * wgt;
  }
  dst.write(wsum > 1e-9 ? float4(sum / wsum, vsum / (wsum * wsum)) : cp, gid);
}

// back to colour, written like an accumulation (rgb, count 1) so the usual display shows it
kernel void denoiseFinish(texture2d<float, access::read> illum [[texture(0)]], texture2d<float, access::read> acc [[texture(1)]],
                          texture2d<float, access::read> auxA [[texture(2)]], texture2d<float, access::write> out [[texture(3)]],
                          uint2 gid [[thread_position_in_grid]]) {
  if (gid.x >= out.get_width() || gid.y >= out.get_height()) return;
  float n = max(acc.read(gid).a, 1.0);
  float3 alb = max(auxA.read(gid).rgb / n, float3(0.02));
  out.write(float4(illum.read(gid).rgb * alb, 1.0), gid);
}

fragment float4 ptDisplayFragment(VOut in [[stage_in]], constant Uniforms& U [[buffer(0)]], texture2d<float> acc [[texture(0)]]) {
  float4 a = acc.read(uint2(in.position.xy));
  float3 col = a.a > 0.0 ? a.rgb / a.a : float3(0.0);
  return float4(toSRGB(clamp(PBRNeutralToneMapping(max(col * U.powers.z, float3(0.0))), 0.0, 1.0)), 1.0);
}

kernel void photonKernel(constant Uniforms& U [[buffer(0)]], device const float4* parts [[buffer(1)]], constant PTParams& P [[buffer(2)]],
                         device atomic_float* caus [[buffer(3)]], device const MeshInfo* meshes [[buffer(4)]],
                         device atomic_uint* hkeys [[buffer(5)]], device atomic_float* hflux [[buffer(6)]],
                         device const uint2* gcells [[buffer(7)]], device const uint* glist [[buffer(8)]], device const float4* ocean [[buffer(9)]],
                         uint gid [[thread_position_in_grid]]) {
  if (int(gid) >= P.a.w) return;
  Ctx c{U, parts, meshes, gcells, glist, ocean};
  int grid = P.a.x;
  int id = int(gid) + P.a.z;
  uint seed = pcg(uint(id) * 9781u + pcg(uint(P.a.y) * 6271u + 17u));
  float3 sd = normalize(U.lightDir.xyz);
  float3x3 B = basisFrom(sd);
  float2 o = ((float2(float(id % grid), float(id / grid)) + float2(rnd(seed), rnd(seed))) / float(grid)) * 2.0 - 1.0;
  float R = P.launch.w;
  float3 ro = P.launch.xyz + sd * (2.5 * R) + (B[0] * o.x + B[1] * o.y) * R;
  float3 rd = -coneSample(sd, U.lightDir.w, seed);
  float3 thr = sunIrr(c) * (4.0 * R * R) / float(grid * grid);
  bool inside = false;
  int bounces = 0;
  float floorY = U.floorCol.w;
  for (int b = 0; b < 12; b++) {
    float tF = -1.0;
    if (U.flags.x == 1 && rd.y < -1e-6 && ro.y > floorY) tF = (floorY - ro.y) / rd.y;
    float tH = -1.0;
    if (U.counts.x > 0 && U.bound.w > 0.0) {
      float2 tb = sphIntersect(ro, rd, U.bound.xyz, U.bound.w);
      if (tb.y > 0.0) {
        float t0 = max(tb.x, 0.0), t1 = tb.y;
        if (tF > 0.0) t1 = min(t1, tF);
        if (t1 > t0) tH = marchS(c, ro, rd, t0, t1, inside ? -1.0 : 1.0);
      }
    }
    if (tH < 0.0 && tF < 0.0) return;
    float t = tH < 0.0 ? tF : tH;
    float3 p = ro + rd * t;
    if (inside) { Mat md; int i2; mapM(c, ro, md, i2); thr *= pow(max(md.col, float3(0.002)), float3(t)); }
    if (tH < 0.0) {
      if (bounces == 0) return;
      int res = int(P.c.y);
      float2 uv = (p.xz - P.recv.xy) / (2.0 * P.recv.z) + 0.5;
      if (any(uv < 0.0) || any(uv > 1.0)) return;
      float2 q = uv * float(res);
      float rad = P.c.w;                              // splat radius in texels
      int r = int(ceil(rad));
      // Epanechnikov weights (1 - d^2), normalised by their actual sum on the texel grid, so each photon lands exactly
      // its power: value = power * w / (sum w * texel area) is irradiance, and summed over its texels gives the power back
      float wsum = 0.0;
      for (int j = -r; j <= r; j++) for (int i = -r; i <= r; i++) {
        float2 d = (float2(int2(floor(q)) + int2(i, j)) + 0.5 - q) / rad;
        wsum += max(1.0 - dot(d, d), 0.0);
      }
      if (wsum <= 0.0) return;
      float norm = 1.0 / (wsum * P.c.z * P.c.z);
      for (int j = -r; j <= r; j++) for (int i = -r; i <= r; i++) {
        int2 tx = int2(floor(q)) + int2(i, j);
        if (any(tx < 0) || any(tx >= res)) continue;
        float2 d = (float2(tx) + 0.5 - q) / rad;
        float d2 = dot(d, d);
        if (d2 >= 1.0) continue;
        float3 v = thr * norm * (1.0 - d2);
        int k = (tx.y * res + tx.x) * 3;
        atomic_fetch_add_explicit(&caus[k], v.x, memory_order_relaxed);
        atomic_fetch_add_explicit(&caus[k + 1], v.y, memory_order_relaxed);
        atomic_fetch_add_explicit(&caus[k + 2], v.z, memory_order_relaxed);
      }
      return;
    }
    Mat m; int idx;
    mapM(c, p, m, idx);
    float3 n = waveNormal(calcNormal(c, p, 1e-3), p, m);
    surfaceDetail(c, p, n, idx, m);
    float3 wo = -rd;
    float eps = 2e-3;
    if (inside || (m.glass > 0.0 && rnd(seed) < m.glass)) {
      bool entering = dot(n, wo) > 0.0;
      float3 nf = entering ? n : -n;
      float eta = entering ? 1.0 / m.ior : m.ior;
      float F = fresnelDielectric(clamp(dot(wo, nf), 0.0, 1.0), eta);
      float3 tdir = refract(rd, nf, eta);
      if (rnd(seed) < F || dot(tdir, tdir) < 1e-6) { rd = reflect(rd, nf); ro = p + nf * eps; }
      else { rd = normalize(tdir); ro = p - nf * eps; inside = !inside; }
      bounces++;
      continue;
    }
    if (m.metal > 0.5 && m.rough < 0.2) {
      float3 nf = dot(n, wo) > 0.0 ? n : -n;
      float3 F0 = mix(float3(0.04), m.col, m.metal);
      thr *= F0 + (1.0 - F0) * pow(1.0 - clamp(dot(nf, wo), 0.0, 1.0), 5.0);
      rd = reflect(rd, nf);
      ro = p + nf * eps;
      bounces++;
      continue;
    }
    // a diffuse surface: after glass, water or a mirror, the photon's power goes into the grid there
    if (bounces > 0 && P.hash.x > 0.0) hashDeposit(hkeys, hflux, int3(floor(p / P.hash.x)), thr);
    return;
  }
}

// ======================================================================== baking a mesh into its distance field
// See Mesh.swift. Everything here is in grid cells. BVH node i is 4 float4: (lo, first triangle or right child),
// (hi, triangle count; 0 = inner node whose left child is i + 1), (sum of area vectors, radius), (area-weighted centre).
struct BakeParams {
  int4 a;      // x what (0 coarse grid points, 1 brick centres, unsigned, 2 points of the near bricks), y count, z first,
               // w parts
  int4 dims;   // bricks along x, y, z
};

float3 closestOnTri(float3 p, float3 a, float3 b, float3 c) {     // Ericson, Real-Time Collision Detection 5.1.5
  float3 ab = b - a, ac = c - a, ap = p - a;
  float d1 = dot(ab, ap), d2 = dot(ac, ap);
  if (d1 <= 0.0 && d2 <= 0.0) return a;
  float3 bp = p - b;
  float d3 = dot(ab, bp), d4 = dot(ac, bp);
  if (d3 >= 0.0 && d4 <= d3) return b;
  float vc = d1 * d4 - d3 * d2;
  if (vc <= 0.0 && d1 >= 0.0 && d3 <= 0.0) return a + ab * (d1 / (d1 - d3));
  float3 cp = p - c;
  float d5 = dot(ab, cp), d6 = dot(ac, cp);
  if (d6 >= 0.0 && d5 <= d6) return c;
  float vb = d5 * d2 - d1 * d6;
  if (vb <= 0.0 && d2 >= 0.0 && d6 <= 0.0) return a + ac * (d2 / (d2 - d6));
  float va = d3 * d6 - d5 * d4;
  if (va <= 0.0 && (d4 - d3) >= 0.0 && (d5 - d6) >= 0.0) return b + (c - b) * ((d4 - d3) / ((d4 - d3) + (d5 - d6)));
  float den = va + vb + vc;
  if (!(abs(den) > 1e-30)) {                                       // a flat (zero-area) triangle: its nearest corner
    float da = distance_squared(p, a), db = distance_squared(p, b), dc = distance_squared(p, c);
    return da <= db && da <= dc ? a : (db <= dc ? b : c);
  }
  return a + ab * (vb / den) + ac * (vc / den);
}

float boxDist2(device const float4* nodes, int i, float3 p) {
  float3 lo = nodes[i * 4].xyz, hi = nodes[i * 4 + 1].xyz;
  float3 d = max(max(lo - p, p - hi), float3(0.0));
  return dot(d, d);
}

// squared distance from p to the nearest triangle of the part whose BVH starts at `root` (nearer child first, anything
// farther than the best so far skipped)
float nearestDist2(device const float4* nodes, device const float4* tris, float3 p, int root) {
  float best = INFINITY;
  int stack[64];
  int sp = 0;
  stack[sp++] = root;
  while (sp > 0) {
    int i = stack[--sp];
    if (boxDist2(nodes, i, p) >= best) continue;
    uint first = as_type<uint>(nodes[i * 4].w), count = as_type<uint>(nodes[i * 4 + 1].w);
    if (count > 0u) {
      for (uint t = first; t < first + count; t++) {
        float3 q = closestOnTri(p, tris[t * 3].xyz, tris[t * 3 + 1].xyz, tris[t * 3 + 2].xyz);
        best = min(best, distance_squared(p, q));
      }
    } else if (sp < 62) {
      int l = i + 1, r = int(first);
      float dl = boxDist2(nodes, l, p), dr = boxDist2(nodes, r, p);
      if (dl <= dr) { stack[sp++] = r; stack[sp++] = l; } else { stack[sp++] = l; stack[sp++] = r; }
    }
  }
  return best;
}

// solid angle of a triangle seen from the origin (Van Oosterom and Strackee 1983); a, b, c relative to the point
float solidAngle(float3 a, float3 b, float3 c) {
  float la = length(a), lb = length(b), lc = length(c);
  float num = dot(a, cross(b, c));
  float den = la * lb * lc + dot(a, b) * lc + dot(b, c) * la + dot(c, a) * lb;
  return 2.0 * atan2(num, den);
}

// generalised winding number at p: 1 inside a closed outward-facing surface, 0 outside. A node far enough away (more
// than twice its radius) counts as one dipole (Barill et al. 2018, first order); near ones are summed exactly.
float windingNumber(device const float4* nodes, device const float4* tris, float3 p, int root) {
  float w = 0.0;
  int stack[64];
  int sp = 0;
  stack[sp++] = root;
  while (sp > 0) {
    int i = stack[--sp];
    float4 nv = nodes[i * 4 + 2], ce = nodes[i * 4 + 3];
    float3 d = ce.xyz - p;
    float dl = length(d);
    if (dl > 2.0 * nv.w) { w += dot(d, nv.xyz) / (4.0 * PI * dl * dl * dl); continue; }
    uint first = as_type<uint>(nodes[i * 4].w), count = as_type<uint>(nodes[i * 4 + 1].w);
    if (count > 0u) {
      for (uint t = first; t < first + count; t++) {
        w += solidAngle(tris[t * 3].xyz - p, tris[t * 3 + 1].xyz - p, tris[t * 3 + 2].xyz - p) / (4.0 * PI);
      }
    } else if (sp < 62) {
      stack[sp++] = int(first);
      stack[sp++] = i + 1;
    }
  }
  return w;
}

kernel void meshBakeKernel(device const float4* nodes [[buffer(0)]], device const float4* tris [[buffer(1)]],
                           constant BakeParams& B [[buffer(2)]], device const uint* list [[buffer(3)]],
                           device float* outF [[buffer(4)]], device half* outH [[buffer(5)]],
                           device const float4* parts [[buffer(6)]], uint gid [[thread_position_in_grid]]) {
  if (int(gid) >= B.a.y) return;
  uint id = gid + uint(B.a.z);
  uint bx = uint(B.dims.x), by = uint(B.dims.y);
  float3 p;
  if (B.a.x == 0) {                                   // a corner of the coarse grid: (bricks + 1) per axis
    uint nx = bx + 1u, ny = by + 1u;
    p = float3(float(id % nx), float((id / nx) % ny), float(id / (nx * ny))) * 8.0;
  } else if (B.a.x == 1) {                            // the middle of a brick
    p = (float3(float(id % bx), float((id / bx) % by), float(id / (bx * by))) + 0.5) * 8.0;
  } else {                                            // point l of near brick k
    uint k = id / 729u, l = id % 729u;
    uint b = list[k];
    float3 corner = float3(float(b % bx), float((b / bx) % by), float(b / (bx * by))) * 8.0;
    p = corner + float3(float(l % 9u), float((l / 9u) % 9u), float(l / 81u));
  }
  // every part is a solid of its own: the field is the smallest of their signed distances (their union). A part whose box
  // is farther than the best so far can't win (outside its box it is outside the part); inside or outside is asked only of
  // parts whose box holds the point. abs(winding): a part whose triangles all face inwards works too.
  float s = INFINITY;
  for (int k = 0; k < B.a.w; k++) {
    float4 lo = parts[2 * k], hi = parts[2 * k + 1];
    float3 o = max(max(lo.xyz - p, p - hi.xyz), float3(0.0));
    float bd = length(o);
    if (bd > 0.0 && (bd >= s || (B.a.x != 1 && s < 0.0))) continue;   // outside its box it can only be farther (and positive)
    int root = as_type<int>(lo.w);
    float d = sqrt(nearestDist2(nodes, tris, p, root));
    if (B.a.x == 1) { s = min(s, d); continue; }
    float sk = (bd == 0.0 && abs(windingNumber(nodes, tris, p, root)) > 0.5) ? -d : d;
    s = min(s, sk);
  }
  if (B.a.x == 1) { outF[id] = s; return; }
  if (B.a.x == 0) outF[id] = s;
  else outH[id] = half(clamp(s, -60000.0, 60000.0));
}

// ============================================================================ point clouds on the GPU (PointCloud.swift)
// The cloud bake's field at every point of every kept brick (2026-12-07, his "anything you can move to GPU, let's go").
// The same maths as CloudBaker's CPU path, which the self-test holds this to: within r = 3h, the mean of the IMLS distance
// (f1) and the distance to the weighted mean plane (f2); with no point within r, the nearest point's distance signed by its
// normal. The points come sorted into a spatial hash (cells of 1.02 r, so every point within r of q lies in q's cell or a
// neighbour, even when a cell edge rounds differently here than on the CPU); a bucket two cells share is read once.
// Output in cells, as half; NaN where the nearest point lies beyond the rings searched (the CPU fills those in).
// MUST MATCH struct CloudParams in PointCloud.swift.
struct CloudParams {
  float4 g;      // x cell (world), y 1 / h^2, z r^2, w hash cell (world)
  float4 h;      // x 1 / hash cell
  int4 a;        // x count, y first, z hash table mask, w most rings for the nearest point
  int4 dims;     // bricks along x, y, z
};

static inline uint cloudBucket(int3 c, uint mask) {
  return ((uint(c.x) * 73856093u) ^ (uint(c.y) * 19349663u) ^ (uint(c.z) * 83492791u)) & mask;
}

kernel void cloudBakeKernel(device const float4* pts [[buffer(0)]], device const float4* nrm [[buffer(1)]],
                            device const uint2* table [[buffer(2)]], constant CloudParams& C [[buffer(3)]],
                            device const uint* list [[buffer(4)]], device half* out [[buffer(5)]],
                            uint gid [[thread_position_in_grid]]) {
  if (int(gid) >= C.a.x) return;
  uint id = gid + uint(C.a.y);
  uint bx = uint(C.dims.x), by = uint(C.dims.y);
  uint k = id / 729u, l = id % 729u;
  uint b = list[k];
  float3 cp = float3(float(b % bx), float((b / bx) % by), float(b / (bx * by))) * 8.0
            + float3(float(l % 9u), float((l / 9u) % 9u), float(l / 81u));
  float3 q = cp * C.g.x;                              // world units, from the grid's corner (the points are too)
  int3 qc = int3(floor(q * C.h.x));
  uint mask = uint(C.a.z);
  // near: every point within r, each bucket once
  uint seen[27];
  int ns = 0;
  float sw = 0.0, sf = 0.0;
  float3 sd = float3(0.0), sn = float3(0.0);
  for (int dz = -1; dz <= 1; dz++) for (int dy = -1; dy <= 1; dy++) for (int dx = -1; dx <= 1; dx++) {
    uint bk = cloudBucket(qc + int3(dx, dy, dz), mask);
    bool dup = false;
    for (int i = 0; i < ns; i++) { if (seen[i] == bk) { dup = true; break; } }
    if (dup) continue;
    seen[ns++] = bk;
    uint2 se = table[bk];
    for (uint j = se.x; j < se.y; j++) {
      float3 d = q - pts[j].xyz;
      float d2 = dot(d, d);
      if (d2 > C.g.z) continue;
      float w = precise::exp(-d2 * C.g.y);
      float3 n = nrm[j].xyz;
      sw += w; sf += w * dot(d, n); sd += w * d; sn += w * n;
    }
  }
  if (sw > 1e-12) {
    float f1 = sf / sw, ln = length(sn);
    float f2 = ln > 1e-9 ? dot(sd / sw, sn / ln) : f1;   // = (q - weighted centroid) . mean normal
    out[id] = half(clamp(0.5 * (f1 + f2) / C.g.x, -60000.0, 60000.0));
    return;
  }
  // far: the nearest point, ring by ring of cells; after ring k nothing unseen is nearer than k cells (less a margin for
  // a cell edge that rounds differently), so stop once the best is that near
  float best = INFINITY;
  uint bi = 0xffffffffu;
  bool sure = false;
  for (int ring = 0; ring <= C.a.w; ring++) {
    for (int dz = -ring; dz <= ring; dz++) for (int dy = -ring; dy <= ring; dy++) for (int dx = -ring; dx <= ring; dx++) {
      if (max(max(abs(dx), abs(dy)), abs(dz)) != ring) continue;
      uint2 se = table[cloudBucket(qc + int3(dx, dy, dz), mask)];
      for (uint j = se.x; j < se.y; j++) {
        float3 d = q - pts[j].xyz;
        float d2 = dot(d, d);
        if (d2 < best) { best = d2; bi = j; }
      }
    }
    float reach = float(ring) * C.g.w * 0.99;
    if (bi != 0xffffffffu && best <= reach * reach) { sure = true; break; }
  }
  if (!sure) { out[id] = as_type<half>(ushort(0x7E00)); return; }
  float dd = sqrt(best);
  out[id] = half(clamp((dot(q - pts[bi].xyz, nrm[bi].xyz) < 0.0 ? -dd : dd) / C.g.x, -60000.0, 60000.0));
}

// ============================================================================ the blob fit on the GPU (BlobFitGPU.swift)
// BlobFit's Levenberg-Marquardt refinement, many blobs at once (2026-12-07): the blobs of one batch reach no common
// sample point, so refining them together is the same as refining them one after another. The maths is BlobFit's, line
// for line, in float (the CPU's is double; the fit checks the two agree on its first batch, and falls back to the CPU if
// not). MUST MATCH struct Params in BlobFitGPU.swift.
struct FitParams {
  float4 a;   // x k (the blend), y T (the band), z the smallest radius, w the step for centre and radii (1e-5 m)
  float4 b;   // x the step for the turns (0.02)
  int4 m;     // x mode (0 normal equations, 1 cost, 2 the rest of the blend, 3 update the sums), y chunks (or points)
};

// the renderer's ellipsoid (BlobFit.dist): v from the centre, the turn as three columns, r the radii
static inline float fitDist(float3 v, float4 c0, float4 c1, float4 c2, float3 r) {
  float3 q = float3(dot(c0.xyz, v), dot(c1.xyz, v), dot(c2.xyz, v));
  r = max(r, float3(1e-4));
  float k0 = length(q / r), k1 = length(q / (r * r));
  return k1 < 1e-9 ? -min(min(r.x, r.y), r.z) : k0 * (k0 - 1.0) / k1;
}
static inline float fitTerm(float e, float k) { return exp2(clamp(-e / k, -60.0f, 60.0f)); }
static inline float fitRes(float f, float t, float T) {
  if (abs(t) < T) return f - t;
  if (t >= T) return 0.5 * max(0.0f, T - f);
  return 0.5 * max(0.0f, f + T);
}
static inline float fitResAt(float3 v, float rs, float t, device const float4* M, float3 r, float k, float T) {
  return fitRes(-k * log2(max(rs + fitTerm(fitDist(v, M[0], M[1], M[2], r), k), 1e-30f)), t, T);
}

// One threadgroup (32 threads, one SIMD group) per chunk of up to 1024 (point, blob) pairs. A blob is 19 float4:
// [0] centre, [1] radii, [2..13] four turns as columns (as is, then + the step about x, y, z), [14] the old centre,
// [15] the old radii, [16..18] the old turn. Points: xyz from the fit's middle, w the scan's distance there.
// Mode 0 writes 55 sums a chunk (the upper triangle of J^T J row by row, J^T r, then the cost), mode 1 the cost.
kernel void blobFitKernel(device const float4* P [[buffer(0)]], device float* sum [[buffer(1)]],
                          device const uint* pairPt [[buffer(2)]], device float* rest [[buffer(3)]],
                          device const uint4* chunks [[buffer(4)]], device const float4* bl [[buffer(5)]],
                          constant FitParams& F [[buffer(6)]], device float* partial [[buffer(7)]],
                          uint tg [[threadgroup_position_in_grid]], uint lane [[thread_index_in_threadgroup]]) {
  if (int(tg) >= F.m.y) return;
  uint4 ch = chunks[tg];
  device const float4* B = bl + ch.x * 19u;
  float k = F.a.x, T = F.a.y, minR = F.a.z, st = F.a.w, rst = F.b.x;
  int mode = F.m.x;
  if (mode == 2 || mode == 3) {
    for (uint j = ch.y + lane; j < ch.z; j += 32u) {
      uint i = pairPt[j];
      float3 p = P[i].xyz;
      float s = max(sum[i] - fitTerm(fitDist(p - B[14].xyz, B[16], B[17], B[18], B[15].xyz), k), 0.0f);
      if (mode == 2) rest[j] = s;
      else sum[i] = s + fitTerm(fitDist(p - B[0].xyz, B[2], B[3], B[4], B[1].xyz), k);
    }
    return;
  }
  float3 c = B[0].xyz, r = max(B[1].xyz, float3(minR));
  float acc[55];
  for (int t = 0; t < 55; t++) acc[t] = 0.0;
  for (uint j = ch.y + lane; j < ch.z; j += 32u) {
    float4 pt = P[pairPt[j]];
    float3 v = pt.xyz - c;
    float rs = rest[j];
    float r0 = fitResAt(v, rs, pt.w, B + 2, r, k, T);
    acc[54] += r0 * r0;
    if (mode == 1) continue;
    float J[9];
    for (int a = 0; a < 3; a++) { float3 va = v; va[a] -= st; J[a] = (fitResAt(va, rs, pt.w, B + 2, r, k, T) - r0) / st; }
    for (int a = 0; a < 3; a++) { float3 ra = B[1].xyz; ra[a] += st; J[3 + a] = (fitResAt(v, rs, pt.w, B + 2, max(ra, float3(minR)), k, T) - r0) / st; }
    for (int a = 0; a < 3; a++) { J[6 + a] = (fitResAt(v, rs, pt.w, B + 5 + 3 * a, r, k, T) - r0) / rst; }
    int t = 0;
    for (int a = 0; a < 9; a++) {
      acc[45 + a] += J[a] * r0;
      for (int cc = a; cc < 9; cc++) { acc[t] += J[a] * J[cc]; t++; }
    }
  }
  if (mode == 1) {
    float s = simd_sum(acc[54]);
    if (lane == 0) partial[tg] = s;
    return;
  }
  for (int t = 0; t < 55; t++) {
    float s = simd_sum(acc[t]);
    if (lane == 0) partial[tg * 55u + uint(t)] = s;
  }
}

// The blend's sum at every sample point (BlobFit.rebuildSums): each point's cell lists the blobs whose reach covers it,
// in blob order, so the sum is the CPU's, added up in the same order.
kernel void blobSumKernel(device const float4* P [[buffer(0)]], device float* sum [[buffer(1)]],
                          device const uint* cellOf [[buffer(2)]], device const uint2* cellRange [[buffer(3)]],
                          device const uint* cellBlobs [[buffer(4)]], device const float4* bl [[buffer(5)]],
                          constant FitParams& F [[buffer(6)]], uint gid [[thread_position_in_grid]]) {
  if (int(gid) >= F.m.y) return;
  float3 p = P[gid].xyz;
  uint2 rg = cellRange[cellOf[gid]];
  float s = 0.0;
  for (uint j = rg.x; j < rg.y; j++) {
    device const float4* B = bl + cellBlobs[j] * 19u;
    s += fitTerm(fitDist(p - B[0].xyz, B[2], B[3], B[4], B[1].xyz), F.a.x);
  }
  sum[gid] = s;
}
