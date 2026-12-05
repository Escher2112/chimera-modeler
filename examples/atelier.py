# The atelier, furnished: sun through two windows, radiosity off coloured walls. Writes atelier.json.
import json, math
def M(**kw):
    m = dict(rough=0.9, metal=0, glass=0, ior=1.5, coat=0, glow=0, waves=0, waveSize=1); m.update(kw); return m
a = []
OBJ = ['']
def P(name, type, pos, size, color, mat=None, op='add', rot=(0,0,0), blend=0.0, style='smooth', round=0.0):
    a.append(dict(name=name, type=type, op=op, pos=list(pos), rot=list(rot), size=list(size), round=round, blend=blend, style=style,
                  color=color, mirror=[False]*3, hidden=False, mat=mat or M(), group=OBJ[0]))
WALNUT = M(rough=0.32, coat=0.7); GOLD = M(rough=0.07, metal=1); PLASTER = '#ece6dc'
H = 1.5
OBJ[0] = 'Room'
P('Back wall', 'box', (0, H, -2.05), (2.6, H, 0.06), PLASTER)
P('Left wall', 'box', (-2.55, H, 0), (0.06, H, 2.1), '#c8643c')
P('Right wall', 'box', (2.55, H, 0), (0.06, H, 2.1), '#2f7fa6')
P('Ceiling', 'box', (0, 2 * H + 0.05, 0), (2.6, 0.06, 2.1), '#f1ede6')
P('Window', 'box', (2.55, 1.6, -0.75), (0.2, 0.6, 0.45), '#2f7fa6', op='subtract')
P('Window 2', 'box', (2.55, 1.6, 0.55), (0.2, 0.6, 0.45), '#2f7fa6', op='subtract')
P('Skirting', 'box', (0, 0.05, -1.985), (2.5, 0.05, 0.012), '#f6f3ee', M(rough=0.5), blend=0.002)
OBJ[0] = 'Rug'
P('Rug', 'box', (0.3, 0.012, -0.25), (1.35, 0.012, 0.95), '#6b3d8c', M(rough=1), round=0.01)
# a painting on the back wall: gold frame, a navy canvas, abstract paint (paint parts colour the frame's face)
OBJ[0] = 'Painting'
P('Frame', 'box', (0.35, 1.75, -1.975), (0.62, 0.42, 0.025), '#f0c46a', GOLD, round=0.008)
P('Canvas', 'box', (0.35, 1.75, -1.94), (0.56, 0.36, 0.02), '#1d2c55', M(rough=0.85), op='paint', blend=0.002)
for i, (x, y, r, col) in enumerate([(0.12, 1.86, 0.14, '#e8873a'), (0.5, 1.66, 0.18, '#f2d36b'), (0.66, 1.9, 0.09, '#f4efe6'),
                                     (0.28, 1.58, 0.07, '#c2553c'), (0.02, 1.62, 0.06, '#7fb2d8')]):
    P('Paint %d' % (i + 1), 'sphere', (x, y, -1.94), (r, r, 0.03), col, M(rough=0.7), op='paint', blend=0.01)
# a walnut bookshelf with three open shelves and books
SX, SZ = -1.5, -1.72
OBJ[0] = 'Bookshelf'
P('Bookshelf', 'box', (SX, 0.95, SZ), (0.48, 0.95, 0.22), '#4a2e1c', WALNUT, round=0.01)
for k, y in enumerate((0.42, 0.98, 1.52)):
    P('Shelf %d' % (k + 1), 'box', (SX, y, SZ + 0.04), (0.44, 0.24, 0.2), '#4a2e1c', op='subtract', blend=0.004)
books = [(-0.36, 0.11, '#b8442f'), (-0.3, 0.12, '#2d4f8c'), (-0.245, 0.1, '#e1c25c'), (-0.19, 0.13, '#3d7a6a'), (-0.13, 0.11, '#8c3f6e'),
         (-0.07, 0.12, '#d8d2c4'), (0.1, 0.1, '#c9682c'), (0.16, 0.13, '#25324d'), (0.22, 0.11, '#a7a39a'), (0.3, 0.12, '#6b3d8c')]
OBJ[0] = 'Books'
for k, (dx, h, col) in enumerate(books):
    y0 = 0.98 - 0.24 if k < 6 else 0.42 - 0.24
    P('Book %d' % (k + 1), 'box', (SX + dx, y0 + h, SZ + 0.03), (0.024, h, 0.13), col, M(rough=0.6), rot=(0, 0, 6 if k == 5 else 0), round=0.004)
OBJ[0] = 'Globe'
P('Globe', 'sphere', (SX + 0.1, 1.52 - 0.24 + 0.09, SZ + 0.03), (0.09,)*3, '#2f6ab0', M(rough=0.35, coat=0.8))
# Brancusi's "Bird in Space", in polished gold, on a white plinth in the sun
BX, BZ = -0.7, -1.05
OBJ[0] = 'Plinth'
P('Plinth', 'box', (BX, 0.4, BZ), (0.2, 0.4, 0.2), '#f2efe9', M(rough=0.7), round=0.015)
OBJ[0] = 'Bird in Space'
P('Bird foot', 'cone', (BX, 0.86, BZ), (0.06, 0.06, 0.02), '#f0c46a', GOLD, blend=0.01)
P('Bird', 'ellipsoid', (BX, 1.42, BZ), (0.055, 0.52, 0.04), '#f0c46a', GOLD, rot=(0, 30, 6), blend=0.05)
P('Bird neck', 'capsule', (BX + 0.01, 0.98, BZ), (0.016, 0.06, 0.016), '#f0c46a', GOLD, blend=0.04)
# a table with a glass vase of flowers and a brass bowl; a walnut chair
TX, TZ = 0.95, -0.55
OBJ[0] = 'Table'
P('Table top', 'cylinder', (TX, 0.62, TZ), (0.38, 0.025, 0.38), '#5a3a26', WALNUT, round=0.012)
P('Table leg', 'cylinder', (TX, 0.31, TZ), (0.04, 0.31, 0.04), '#5a3a26', WALNUT, blend=0.04)
P('Table foot', 'cylinder', (TX, 0.02, TZ), (0.2, 0.02, 0.2), '#5a3a26', WALNUT, round=0.015, blend=0.04)
VX, VZ = TX - 0.12, TZ - 0.08
OBJ[0] = 'Vase'
P('Vase', 'capsule', (VX, 0.86, VZ), (0.1, 0.12, 0.1), '#e9f5f4', M(rough=0, glass=1, ior=1.5))
P('Vase hollow', 'capsule', (VX, 0.9, VZ), (0.088, 0.12, 0.088), '#e9f5f4', op='subtract')
P('Vase lip', 'box', (VX, 1.12, VZ), (0.2, 0.1, 0.2), '#e9f5f4', op='subtract')
OBJ[0] = 'Flowers'
for k, (dx, dz, hgt, tilt, col) in enumerate([(-0.03, 0.01, 0.3, (10, 0, 16), '#f08a3c'), (0.03, 0.02, 0.26, (-12, 0, -20), '#f4e8d8'),
                                              (0.0, -0.03, 0.4, (-4, 0, 4), '#e2b440')]):
    # the stem is a capsule turned by `tilt`; its top end is where the bloom goes (three.js XYZ rotation of (0, h/2, 0))
    x, y, z = (math.radians(d) for d in tilt)
    a_, b_, c_, d_, e_, f_ = math.cos(x), math.sin(x), math.cos(y), math.sin(y), math.cos(z), math.sin(z)
    up = (-c_ * f_, a_ * e_ - b_ * f_ * d_, b_ * e_ + a_ * f_ * d_)        # second column of R
    mid = (VX + dx, 0.78 + hgt / 2, VZ + dz)
    top = tuple(m + u * hgt / 2 for m, u in zip(mid, up))
    P('Stem %d' % (k + 1), 'capsule', mid, (0.006, hgt / 2, 0.006), '#4f7a3a', M(rough=0.6), rot=tilt, blend=0.004)
    P('Bloom %d' % (k + 1), 'sphere', top, (0.045,)*3, col, M(rough=0.75), blend=0.01)
OBJ[0] = 'Bowl'
P('Bowl', 'sphere', (TX + 0.18, 0.74, TZ + 0.14), (0.12,)*3, '#e3b45f', M(rough=0.15, metal=1))
P('Bowl hollow', 'sphere', (TX + 0.18, 0.76, TZ + 0.14), (0.11,)*3, '#e3b45f', op='subtract')
P('Bowl cut', 'box', (TX + 0.18, 0.9, TZ + 0.14), (0.2, 0.12, 0.2), '#e3b45f', op='subtract')
CX, CZ = 0.3, 0.0
OBJ[0] = 'Chair'
P('Chair seat', 'box', (CX, 0.46, CZ), (0.21, 0.025, 0.2), '#4a2e1c', WALNUT, round=0.012, rot=(0, 60, 0))
bk = (CX + 0.19 * math.sin(math.radians(60)), 0.64, CZ + 0.19 * math.cos(math.radians(60)))   # sits on the seat's back edge
P('Chair back', 'box', bk, (0.2, 0.15, 0.016), '#4a2e1c', WALNUT, round=0.01, rot=(-6, 60, 0), blend=0.025)
for k, (dx, dz) in enumerate([(-0.16, -0.15), (0.16, -0.15), (-0.16, 0.15), (0.16, 0.15)]):
    t = math.radians(60)
    lx, lz = dx * math.cos(t) + dz * math.sin(t), -dx * math.sin(t) + dz * math.cos(t)
    P('Chair leg %d' % (k + 1), 'capsule', (CX + lx, 0.23, CZ + lz), (0.017, 0.21, 0.017), '#4a2e1c', WALNUT, blend=0.02)
atelier = dict(format='chimera-sdf', version=1, name='atelier',
               settings=dict(floor=True, floorY=0, floorColor='#c4ab88', grid=False, shadows=True, ao=True, lightAz=100, lightEl=28, bg=1, res=1,
                             env='sky', sunSize=0.6, sunPower=2.4, skyPower=0.8, exposure=1.55, bounces=8, aperture=0.006, maxSamples=2048),
               camera=dict(pos=[-2.15, 1.3, 2.05], target=[0.2, 0.95, -1.0]), parts=a)
json.dump(atelier, open('atelier.json', 'w'), indent=1)
print(len(a), 'parts')
