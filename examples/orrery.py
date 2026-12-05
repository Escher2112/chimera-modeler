# The showpiece: a brass orrery under a glass dome. Writes orrery.json (Chimera scene format).
import json, math, sys
parts = []
G = ''   # the object the next parts belong to (parts blend only inside their own object)
def part(name, type, pos, size, color, mat=None, op='add', rot=(0,0,0), blend=0.0, style='smooth', round=0.0, mirror=(False,False,False), group=None):
    m = dict(rough=0.4, metal=0, glass=0, ior=1.5, coat=0, glow=0, waves=0, waveSize=1)
    if mat: m.update(mat)
    parts.append(dict(name=name, type=type, op=op, pos=list(pos), rot=list(rot), size=list(size), round=round, blend=blend,
                      style=style, color=color, mirror=list(mirror), hidden=False, mat=m, group=group if group is not None else G))
GOLD = dict(metal=1, rough=0.16); BRASS = dict(metal=1, rough=0.28); CHROME = dict(metal=1, rough=0.03)
GLASS = dict(glass=1, ior=1.5, rough=0); WOOD = dict(rough=0.24, coat=1)
C = (0, 0.80, 0)                      # the sun at the heart of it
R = 0.40                              # armillary ring radius
# 1-3: a glass bell jar: a capsule (round top), hollowed, its bottom cut off flat where it sits on the plinth.
# First in the list, so its cuts carve nothing else.
G = 'Bell jar'
part('Bell jar', 'capsule', (0, 0.80, 0), (0.5, 0.26, 0.5), '#ffffff', GLASS)
part('Jar hollow', 'capsule', (0, 0.80, 0), (0.488, 0.26, 0.488), '#ffffff', op='subtract')
part('Jar opening', 'box', (0, 0.0, 0), (0.7, 0.30, 0.7), '#ffffff', op='subtract')
# the plinth: lacquered walnut on four gold feet, a gold trim ring
G = 'Plinth'
part('Plinth', 'cylinder', (0, 0.15, 0), (0.6, 0.1, 0.6), '#1e120e', WOOD, round=0.035)
part('Plinth step', 'cylinder', (0, 0.27, 0), (0.52, 0.03, 0.52), '#1e120e', WOOD, round=0.02, blend=0.025)
part('Trim', 'torus', (0, 0.245, 0), (0.6, 0.016, 0), '#ffd27a', GOLD, blend=0.006)
part('Feet', 'sphere', (0.42, 0.055, 0.42), (0.055,)*3, '#ffd27a', GOLD, blend=0.02, mirror=(True, False, True))
part('Groove', 'torus', (0, 0.13, 0), (0.6, 0.012, 0), '#3b2216', op='subtract', blend=0.004)
for k, a in enumerate((22.5, 67.5)):                    # eight gold beads round the step (two parts, mirrored)
    part('Beads %d' % (k + 1), 'sphere', (0.47 * math.cos(math.radians(a)), 0.305, 0.47 * math.sin(math.radians(a))), (0.016,)*3,
         '#ffd27a', GOLD, blend=0.008, mirror=(True, False, True))
# the brass stem rises into the sun
G = 'Armillary'
part('Stem', 'cylinder', (0, 0.5, 0), (0.03, 0.22, 0.03), '#e0b064', BRASS, blend=0.03)
part('Collar', 'torus', (0, 0.31, 0), (0.05, 0.015, 0), '#e0b064', BRASS, blend=0.02)
part('Collar 2', 'torus', (0, 0.48, 0), (0.038, 0.01, 0), '#e0b064', BRASS, blend=0.012)
part('Collar 3', 'torus', (0, 0.62, 0), (0.036, 0.008, 0), '#e0b064', BRASS, blend=0.01)
part('Sun', 'sphere', C, (0.085,)*3, '#ff8a1a', dict(glow=1.7, rough=0.5), blend=0.03)
# armillary rings, filleting into each other where they cross
part('Equator ring', 'torus', C, (R, 0.013, 0), '#ffd27a', GOLD, blend=0.012)
part('Meridian ring', 'torus', C, (R, 0.013, 0), '#ffd27a', GOLD, rot=(90, 0, 0), blend=0.012)
part('Ecliptic ring', 'torus', C, (R * 0.92, 0.009, 0), '#ffd27a', GOLD, rot=(23.4, 0, 0), blend=0.012)
part('Colure ring', 'torus', C, (R, 0.009, 0), '#ffd27a', GOLD, rot=(90, 0, 50), blend=0.012)
part('Spokes x', 'capsule', C, (0.006, R, 0.006), '#e0b064', BRASS, rot=(0, 0, 90), blend=0.01)
part('Spokes z', 'capsule', C, (0.006, R, 0.006), '#e0b064', BRASS, rot=(90, 0, 0), blend=0.01)
def on_equator(a, r): return (C[0] + R * math.cos(math.radians(a)), C[1], C[2] + R * math.sin(math.radians(a)))
def on_meridian(a): return (C[0] + R * math.cos(math.radians(a)), C[1] + R * math.sin(math.radians(a)), C[2])
G = 'Mercury'
part('Mercury', 'sphere', on_equator(35, R), (0.028,)*3, '#e6e8ec', CHROME, blend=0.01)
G = 'Venus'
part('Venus', 'sphere', on_equator(150, R), (0.04,)*3, '#ffc36b', dict(rough=0.25, coat=0.6), blend=0.01)
earth = on_meridian(62)
G = 'Earth'
part('Earth', 'sphere', earth, (0.054,)*3, '#2d6ad8', dict(rough=0.4, coat=1), blend=0.01)
part('Moon orbit', 'torus', earth, (0.08, 0.003, 0), '#e6e8ec', CHROME, rot=(70, 0, 20), blend=0.003)
mo = (earth[0] + 0.08 * math.cos(math.radians(20)), earth[1] + 0.08 * math.sin(math.radians(20)), earth[2])
part('Moon', 'sphere', mo, (0.016,)*3, '#d8d8dc', dict(rough=0.8), group='Moon')
G = 'Mars'
part('Mars', 'sphere', on_equator(250, R), (0.036,)*3, '#c4552b', dict(rough=0.7), blend=0.01)
sat = on_meridian(128)
G = 'Saturn'
part('Saturn', 'sphere', sat, (0.058,)*3, '#ecd7a4', dict(rough=0.35, coat=0.4), blend=0.01)
part('Saturn ring', 'torus', sat, (0.095, 0.004, 0), '#ffd27a', GOLD, rot=(25, 0, 15), blend=0.004)
# Jupiter on the colure ring (90,0,50): a point on that ring, with a painted cloud band round its middle
def on_colure(a):
    # the colure torus: rot (90, 0, 50) turns the x-z ring into a vertical plane; take a point on it the same way
    x0, z0 = R * math.cos(math.radians(a)), R * math.sin(math.radians(a))
    # rows of three's XYZ rotation for (90, 0, 50)
    cx, sx, cz, sz = math.cos(math.radians(90)), math.sin(math.radians(90)), math.cos(math.radians(50)), math.sin(math.radians(50))
    Rm = [[cz, -sz, 0], [sx * cz, cx * cz - sx * 0 * sz if False else cx * cz - sx * sz * 0, -sx], [0, 0, 0]]
    return None
jup_local = (R * math.cos(math.radians(-40)), 0.0, R * math.sin(math.radians(-40)))
def rot_xyz(v, deg):    # three.js makeRotationFromEuler('XYZ') applied to v
    x, y, z = (math.radians(d) for d in deg)
    a, b, c, d, e, f = math.cos(x), math.sin(x), math.cos(y), math.sin(y), math.cos(z), math.sin(z)
    ae, af, be, bf = a * e, a * f, b * e, b * f
    M = [[c * e, -c * f, d], [af + be * d, ae - bf * d, -b * c], [bf - ae * d, be + af * d, a * c]]
    return tuple(sum(M[i][j] * v[j] for j in range(3)) for i in range(3))
jp = rot_xyz(jup_local, (90, 0, 50)); jup = (C[0] + jp[0], C[1] + jp[1], C[2] + jp[2])
G = 'Jupiter'
part('Jupiter', 'sphere', jup, (0.068,)*3, '#d9a066', dict(rough=0.45, coat=0.3), blend=0.01)
part('Jupiter band', 'torus', jup, (0.064, 0.016, 0), '#9c4f2a', dict(rough=0.5), op='paint', blend=0.012)
part('Jupiter band 2', 'torus', (jup[0], jup[1] + 0.03, jup[2]), (0.058, 0.008, 0), '#c98a55', dict(rough=0.5), op='paint', blend=0.008)
# on the table, in front: a crystal ball, a diamond, a chrome sphere
G = 'Crystal ball'
part('Crystal ball', 'sphere', (-0.95, 0.22, 0.72), (0.22,)*3, '#ffffff', GLASS)
# a gold pocket watch lying on the table, turned by YAW: case, bezel, ivory dial (paint), twelve markers and two hands
# (paint), centre pin, crown and bow, and a chain of linked rings trailing away across the table
def rot_y(v, deg):
    t = math.radians(deg); return (v[0] * math.cos(t) + v[2] * math.sin(t), v[1], -v[0] * math.sin(t) + v[2] * math.cos(t))
def euler_xyz(M):   # three.js Euler.setFromRotationMatrix, order XYZ (M = rows)
    m13 = M[0][2]; y = math.asin(max(-1, min(1, m13)))
    if abs(m13) < 0.9999999: x = math.atan2(-M[1][2], M[2][2]); z = math.atan2(-M[0][1], M[0][0])
    else: x = math.atan2(M[2][1], M[1][1]); z = 0
    return tuple(round(math.degrees(a), 3) for a in (x, y, z))
def align_y_to(a):  # rotation taking the y axis to unit vector a (Rodrigues), as rows
    y = (0, 1, 0); c = sum(p * q for p, q in zip(y, a)); k = (y[1] * a[2] - y[2] * a[1], y[2] * a[0] - y[0] * a[2], y[0] * a[1] - y[1] * a[0])
    s_ = math.sqrt(sum(v * v for v in k))
    if s_ < 1e-9: return [[1, 0, 0], [0, 1, 0], [0, 0, 1]]
    k = tuple(v / s_ for v in k); K = [[0, -k[2], k[1]], [k[2], 0, -k[0]], [-k[1], k[0], 0]]
    KK = [[sum(K[i][m] * K[m][j] for m in range(3)) for j in range(3)] for i in range(3)]
    return [[(1 if i == j else 0) + s_ * K[i][j] + (1 - c) * KK[i][j] for j in range(3)] for i in range(3)]
W = (0.66, 0.0, 0.58); WR = 0.17; YAW = -110
def wpos(dx, y, dz):
    o = rot_y((dx, 0, dz), YAW); return (W[0] + o[0], y, W[2] + o[2])
G = 'Pocket watch'
part('Watch case', 'cylinder', (W[0], 0.024, W[2]), (WR, 0.024, WR), '#ffd27a', GOLD, round=0.016)
part('Watch bezel', 'torus', (W[0], 0.047, W[2]), (WR - 0.004, 0.011, 0), '#ffd27a', GOLD, blend=0.005)
part('Dial', 'cylinder', (W[0], 0.049, W[2]), (WR - 0.02, 0.006, WR - 0.02), '#f1ead9', dict(rough=0.35), op='paint', blend=0.002)
for h in range(12):
    a = math.radians(h * 30); big = h % 3 == 0
    part('Marker %d' % (h if h else 12), 'box', wpos(0.118 * math.sin(a), 0.05, -0.118 * math.cos(a)),
         (0.004 if not big else 0.006, 0.006, 0.014 if big else 0.009), '#16161a', dict(rough=0.3), op='paint', rot=(0, -h * 30 + YAW, 0), blend=0.0008)
part('Hour hand', 'box', wpos(0.03 * math.sin(math.radians(300)), 0.05, -0.03 * math.cos(math.radians(300))),
     (0.005, 0.006, 0.035), '#16161a', dict(rough=0.3), op='paint', rot=(0, -300 + YAW, 0), blend=0.0008)
part('Minute hand', 'box', wpos(0.05 * math.sin(math.radians(48)), 0.05, -0.05 * math.cos(math.radians(48))),
     (0.0035, 0.006, 0.055), '#16161a', dict(rough=0.3), op='paint', rot=(0, -48 + YAW, 0), blend=0.0008)
part('Centre pin', 'sphere', (W[0], 0.05, W[2]), (0.009,)*3, '#ffd27a', GOLD, blend=0.003)
part('Crown', 'cylinder', wpos(0, 0.024, -WR - 0.012), (0.017, 0.014, 0.017), '#ffd27a', GOLD,
     rot=euler_xyz(align_y_to(rot_y((0, 0, -1), YAW))), round=0.004, blend=0.006)
bow = wpos(0, 0.024, -WR - 0.052)
part('Bow', 'torus', bow, (0.03, 0.006, 0), '#ffd27a', GOLD, blend=0.004)
# chain: a gentle S across the table, starting at the bow (its own object, so it meets the bow cleanly)
G = 'Chain'
pts = []
for k in range(11):
    u = k * 0.036
    pts.append(wpos(0.05 * math.sin(k * 0.55), 0.0, -WR - 0.088 - u))
for k, p in enumerate(pts):
    q = pts[k + 1] if k + 1 < len(pts) else (2 * p[0] - pts[k - 1][0], 0, 2 * p[2] - pts[k - 1][2])
    d = (q[0] - p[0], 0, q[2] - p[2]); n = math.hypot(d[0], d[2]); d = (d[0] / n, 0, d[2] / n)
    if k % 2 == 0:
        part('Chain link %d' % (k + 1), 'torus', (p[0], 0.006, p[2]), (0.019, 0.005, 0), '#ffd27a', GOLD)
    else:   # upright: the ring's axis lies flat and across the chain
        axis = (d[2], 0, -d[0])
        part('Chain link %d' % (k + 1), 'torus', (p[0], 0.021, p[2]), (0.019, 0.005, 0), '#ffd27a', GOLD, rot=euler_xyz(align_y_to(axis)))
G = 'Chrome sphere'
part('Chrome sphere', 'sphere', (1.0, 0.13, -0.5), (0.13,)*3, '#e6e8ec', CHROME)
settings = dict(floor=True, floorY=0, floorColor='#30333a', grid=False, shadows=True, ao=True, lightAz=205, lightEl=33, bg=1, res=1,
                env='studio', sunSize=0.8, sunPower=2.3, skyPower=0.75, exposure=1.1, bounces=10, aperture=0.012, maxSamples=512)
doc = dict(format='chimera-sdf', version=1, name='orrery', settings=settings,
           camera=dict(pos=[1.85, 1.95, 2.8], target=[0.1, 0.5, 0.32]), parts=parts)
json.dump(doc, open(sys.argv[1] if len(sys.argv) > 1 else 'orrery.json', 'w'), indent=1)
print(len(parts), 'parts')
