# Meshes for the Roman Daydream remake: an Ionic column and a brass urn. Y up, metres, every piece a closed solid, written
# as OBJ objects (Chimera bakes each object as a solid of its own).
import math

class Mesh:
    def __init__(self): self.objs = []          # (name, [triangles as 3 points])
    def add(self, name, tris): self.objs.append((name, tris))
    def write(self, path):
        with open(path, 'w') as f:
            base = 1
            for name, tris in self.objs:
                f.write('o %s\n' % name)
                for t in tris:
                    for p in t: f.write('v %.5f %.5f %.5f\n' % p)
                for i in range(len(tris)):
                    f.write('f %d %d %d\n' % (base + 3 * i, base + 3 * i + 1, base + 3 * i + 2))
                base += 3 * len(tris)

def lathe(profile, seg=64, radius_fn=None):
    # profile: [(r, y)] from the bottom centre (r = 0) round to the top centre (r = 0); radius_fn(r, y, angle) may reshape
    tris = []
    rings = []
    for (r, y) in profile:
        ring = []
        for k in range(seg):
            a = 2 * math.pi * k / seg
            rr = radius_fn(r, y, a) if radius_fn else r
            ring.append((rr * math.cos(a), y, rr * math.sin(a)))
        rings.append(ring)
    for i in range(len(rings) - 1):
        A, B = rings[i], rings[i + 1]
        for k in range(seg):
            j = (k + 1) % seg
            tris.append((A[k], B[k], B[j])); tris.append((A[k], B[j], A[j]))
    return tris

def box(cx, cy, cz, hx, hy, hz):
    v = [(cx + sx * hx, cy + sy * hy, cz + sz * hz) for sx in (-1, 1) for sy in (-1, 1) for sz in (-1, 1)]
    q = [(0, 1, 3, 2), (4, 6, 7, 5), (0, 4, 5, 1), (2, 3, 7, 6), (0, 2, 6, 4), (1, 5, 7, 3)]
    t = []
    for a, b, c, d in q: t.append((v[a], v[b], v[c])); t.append((v[a], v[c], v[d]))
    return t

def sweep(path, radius, sides=10):
    # a tube along a polyline, capped
    tris = []
    rings = []
    for i, p in enumerate(path):
        a = path[max(i - 1, 0)]; b = path[min(i + 1, len(path) - 1)]
        d = [b[k] - a[k] for k in range(3)]; L = math.sqrt(sum(x * x for x in d)) or 1; d = [x / L for x in d]
        up = (0, 1, 0) if abs(d[1]) < 0.9 else (1, 0, 0)
        x = [up[1] * d[2] - up[2] * d[1], up[2] * d[0] - up[0] * d[2], up[0] * d[1] - up[1] * d[0]]
        lx = math.sqrt(sum(c * c for c in x)) or 1; x = [c / lx for c in x]
        y = [d[1] * x[2] - d[2] * x[1], d[2] * x[0] - d[0] * x[2], d[0] * x[1] - d[1] * x[0]]
        r = radius(i / (len(path) - 1)) if callable(radius) else radius
        rings.append([tuple(p[k] + r * (math.cos(2 * math.pi * s / sides) * x[k] + math.sin(2 * math.pi * s / sides) * y[k]) for k in range(3)) for s in range(sides)])
    for i in range(len(rings) - 1):
        A, B = rings[i], rings[i + 1]
        for s in range(sides):
            j = (s + 1) % sides
            tris.append((A[s], B[s], B[j])); tris.append((A[s], B[j], A[j]))
    for ring, c in ((rings[0], path[0]), (rings[-1], path[-1])):
        for s in range(sides): tris.append((tuple(c), ring[s], ring[(s + 1) % sides]))
    return tris

def ionic_column(H=4.0):
    m = Mesh()
    # plinth, then the Attic base: torus, scotia, torus
    m.add('plinth', box(0, 0.06, 0, 0.34, 0.06, 0.34))
    base = [(0, 0.12), (0.30, 0.12), (0.325, 0.135), (0.335, 0.16), (0.325, 0.185), (0.30, 0.20), (0.275, 0.205), (0.262, 0.225),
            (0.265, 0.245), (0.282, 0.255), (0.292, 0.27), (0.285, 0.29), (0.268, 0.30), (0.255, 0.31), (0, 0.31)]
    m.add('base', lathe(base, 72))
    # the fluted shaft: 24 flutes, tapering (entasis) from r 0.25 to 0.215
    y0, y1 = 0.30, H - 0.46
    flutes, depth = 24, 0.017
    def shaft_r(r, y, a):
        if r == 0: return 0
        t = (y - y0) / (y1 - y0)
        R = 0.25 * (1 - 0.14 * t ** 1.4)
        u = (a * flutes / (2 * math.pi)) % 1.0
        f = math.sqrt(max(0.0, 1 - ((u - 0.5) / 0.42) ** 2)) if abs(u - 0.5) < 0.42 else 0.0
        ends = min(1.0, (y - y0) / 0.08, (y1 - y) / 0.08)
        return R - depth * f * max(0.0, ends)
    prof = [(0, y0)] + [(1, y0 + (y1 - y0) * k / 56) for k in range(57)] + [(0, y1)]
    m.add('shaft', lathe(prof, 24 * 8, shaft_r))
    # the capital: astragal ring, echinus (egg moulding), the volute cushion, abacus
    cap0 = y1
    m.add('astragal', lathe([(0, cap0 - 0.02), (0.222, cap0 - 0.02), (0.235, cap0), (0.222, cap0 + 0.02), (0, cap0 + 0.02)], 64))
    m.add('echinus', lathe([(0, cap0 + 0.01), (0.22, cap0 + 0.01), (0.27, cap0 + 0.06), (0.285, cap0 + 0.11), (0.26, cap0 + 0.15), (0, cap0 + 0.15)], 64))
    m.add('cushion', box(0, cap0 + 0.21, 0, 0.36, 0.075, 0.24))
    m.add('abacus', box(0, cap0 + 0.31, 0, 0.36, 0.035, 0.36))
    # the volutes: a bolster at each side running front to back, and a spiral on its front and back face
    for sx in (-1, 1):
        cx, cy = sx * 0.34, cap0 + 0.18
        path = [(cx, cy, -0.24 + 0.48 * k / 12) for k in range(13)]
        m.add('bolster', sweep(path, lambda t: 0.105 - 0.025 * math.sin(math.pi * t), 18))
        for sz in (-1, 1):
            pts = []
            for k in range(90):
                phi = k / 89 * 3.2 * math.pi
                r = 0.095 * math.exp(-0.16 * phi)
                pts.append((cx + sx * r * math.cos(phi + math.pi * 0.5), cy + r * math.sin(phi + math.pi * 0.5) - 0.0, sz * (0.245)))
            m.add('volute', sweep(pts, lambda t: 0.016 - 0.008 * t, 8))
            m.add('eye', box(cx, cy, sz * 0.245, 0.016, 0.016, 0.012))
    return m

def urn():
    m = Mesh()
    prof = [(0, 0), (0.17, 0), (0.17, 0.03), (0.13, 0.05), (0.09, 0.08), (0.085, 0.12), (0.14, 0.15), (0.22, 0.20), (0.28, 0.28),
            (0.30, 0.36), (0.29, 0.44), (0.26, 0.50), (0.23, 0.54), (0.225, 0.56), (0.25, 0.575), (0.27, 0.59), (0.265, 0.61), (0.24, 0.62), (0, 0.60)]
    m.add('urn', lathe(prof, 72))
    # two handles: rings on the shoulder
    for sx in (-1, 1):
        pts = [(sx * (0.27 + 0.07 * math.sin(math.pi * k / 20)), 0.33 + 0.18 * k / 20, 0) for k in range(21)]
        m.add('handle', sweep(pts, 0.016, 10))
    return m

if __name__ == '__main__':
    ionic_column().write('column.obj')
    urn().write('urn.obj')
    for f in ('column.obj', 'urn.obj'):
        print(f, sum(1 for l in open(f) if l.startswith('f ')), 'triangles')
