# More showpieces: a Cornell box lit through a skylight, and a sunlit atelier. Writes cornell.json and atelier.json.
import json, math
def M(**kw):
    m = dict(rough=0.9, metal=0, glass=0, ior=1.5, coat=0, glow=0, waves=0, waveSize=1); m.update(kw); return m
OBJ = ['']
def P(parts, name, type, pos, size, color, mat=None, op='add', rot=(0,0,0), blend=0.0, style='smooth', round=0.0, mirror=(False,False,False)):
    parts.append(dict(name=name, type=type, op=op, pos=list(pos), rot=list(rot), size=list(size), round=round, blend=blend, style=style,
                      color=color, mirror=list(mirror), hidden=False, mat=mat or M(), group=OBJ[0]))
GLASS = M(rough=0, glass=1, ior=1.5); CHROME = M(rough=0.03, metal=1); WHITE = '#e8e5df'
ORANGE, BLUE = '#d9772b', '#2f63c8'          # radiosity colours without a red/green pair (he's red-green colour-blind)

# ---------------------------------------------------------------- the Cornell box, lit by the sun through a skylight
c = []
OBJ[0] = 'Room'
P(c, 'Back wall', 'box', (0, 1.05, -1.05), (1.1, 1.1, 0.05), WHITE)
P(c, 'Left wall', 'box', (-1.05, 1.05, 0), (0.05, 1.1, 1.1), ORANGE)
P(c, 'Right wall', 'box', (1.05, 1.05, 0), (0.05, 1.1, 1.1), BLUE)
P(c, 'Ceiling', 'box', (0, 2.1, 0), (1.1, 0.05, 1.1), WHITE)
P(c, 'Skylight', 'box', (0.05, 2.1, -0.2), (0.32, 0.2, 0.32), WHITE, op='subtract')
OBJ[0] = 'Block'
P(c, 'Tall block', 'box', (-0.42, 0.62, -0.38), (0.27, 0.62, 0.27), WHITE, rot=(0, 18, 0), round=0.01)
# a smooth-blended sculpture on the block: three lobes and a ring, flowing into each other
top = 1.24
OBJ[0] = 'Sculpture'
P(c, 'Sculpt foot', 'cylinder', (-0.42, top + 0.025, -0.38), (0.09, 0.025, 0.09), WHITE, M(rough=0.55), round=0.01, blend=0.012)
P(c, 'Sculpt ring', 'torus', (-0.42, top + 0.23, -0.38), (0.17, 0.035, 0), WHITE, M(rough=0.55), rot=(90, 0, 0), blend=0.012)
P(c, 'Sculpt sphere', 'sphere', (-0.42, top + 0.23, -0.38), (0.075,)*3, WHITE, M(rough=0.55), blend=0.006)
P(c, 'Sculpt spoke', 'capsule', (-0.42, top + 0.23, -0.38), (0.016, 0.17, 0.016), WHITE, M(rough=0.55), rot=(0, 0, 35), blend=0.01)
OBJ[0] = 'Glass ball'
P(c, 'Glass ball', 'sphere', (0.22, 0.3, 0.22), (0.3,)*3, '#ffffff', GLASS)
OBJ[0] = 'Chrome ball'
P(c, 'Chrome ball', 'sphere', (0.66, 0.16, -0.32), (0.16,)*3, '#e6e8ec', CHROME)
cornell = dict(format='chimera-sdf', version=1, name='cornell',
               settings=dict(floor=True, floorY=0, floorColor=WHITE, grid=False, shadows=True, ao=True, lightAz=195, lightEl=79, bg=1, res=1,
                             env='sky', sunSize=0.6, sunPower=1.6, skyPower=1.0, exposure=1.35, bounces=8, aperture=0, maxSamples=2048),
               camera=dict(pos=[0, 1.08, 3.3], target=[0, 1.02, 0]), parts=c)
json.dump(cornell, open('cornell.json', 'w'), indent=1)

# ---------------------------------------------------------------- the atelier: a room, a window, sun on the floor
a = []
H = 1.5                     # half the room height
P(a, 'Back wall', 'box', (0, H, -2.05), (2.6, H, 0.06), '#ece6dc')
P(a, 'Left wall', 'box', (-2.55, H, 0), (0.06, H, 2.1), '#c8643c')            # terracotta
P(a, 'Right wall', 'box', (2.55, H, 0), (0.06, H, 2.1), '#2f7fa6')            # deep teal-blue
P(a, 'Ceiling', 'box', (0, 2 * H + 0.05, 0), (2.6, 0.06, 2.1), '#f1ede6')
P(a, 'Window', 'box', (2.55, 1.55, -0.6), (0.2, 0.55, 0.45), '#2f7fa6', op='subtract')
P(a, 'Window 2', 'box', (2.55, 1.55, 0.7), (0.2, 0.55, 0.45), '#2f7fa6', op='subtract')
P(a, 'Mullion', 'box', (2.55, 1.55, 0.05), (0.06, 0.55, 0.035), '#f1ede6', blend=0.005)
P(a, 'Rug', 'box', (0.2, 0.012, -0.2), (1.25, 0.012, 0.85), '#6b3d8c', M(rough=1), round=0.01)
# a plinth and a white sculpture in the sun: three flowing forms
P(a, 'Plinth', 'box', (-0.6, 0.35, -0.9), (0.28, 0.35, 0.28), '#f2efe9', round=0.02)
# a reclining form with a hole through it (after Henry Moore): a long body, a raised head, the hollow carved through
P(a, 'Form body', 'ellipsoid', (-0.6, 0.86, -0.9), (0.34, 0.15, 0.16), '#f2efe9', M(rough=0.45), rot=(0, 20, 8), blend=0.04)
P(a, 'Form head', 'ellipsoid', (-0.86, 1.04, -0.98), (0.11, 0.15, 0.11), '#f2efe9', M(rough=0.45), rot=(0, 20, -25), blend=0.07)
P(a, 'Form knee', 'sphere', (-0.36, 0.98, -0.82), (0.11,)*3, '#f2efe9', M(rough=0.45), blend=0.08)
P(a, 'Form hollow', 'torus', (-0.58, 0.9, -0.9), (0.09, 0.05, 0), '#f2efe9', op='subtract', rot=(90, 20, 0), blend=0.04)
P(a, 'Form hole', 'cylinder', (-0.58, 0.9, -0.9), (0.075, 0.3, 0.075), '#f2efe9', op='subtract', rot=(90, 20, 0), blend=0.03)
# a small table with a glass vase and a brass bowl, in the sunbeam
P(a, 'Table top', 'cylinder', (0.75, 0.62, 0.15), (0.38, 0.025, 0.38), '#5a3a26', M(rough=0.3, coat=0.8), round=0.012)
P(a, 'Table leg', 'cylinder', (0.75, 0.31, 0.15), (0.04, 0.31, 0.04), '#5a3a26', M(rough=0.3, coat=0.8), blend=0.04)
P(a, 'Table foot', 'cylinder', (0.75, 0.02, 0.15), (0.2, 0.02, 0.2), '#5a3a26', M(rough=0.3, coat=0.8), round=0.015, blend=0.04)
P(a, 'Vase', 'capsule', (0.62, 0.86, 0.05), (0.1, 0.12, 0.1), '#e9f5f4', M(rough=0, glass=1, ior=1.5))
P(a, 'Vase hollow', 'capsule', (0.62, 0.9, 0.05), (0.088, 0.12, 0.088), '#e9f5f4', op='subtract')
P(a, 'Vase lip', 'box', (0.62, 1.12, 0.05), (0.2, 0.1, 0.2), '#e9f5f4', op='subtract')
P(a, 'Bowl', 'sphere', (0.95, 0.74, 0.32), (0.12,)*3, '#e3b45f', M(rough=0.2, metal=1))
P(a, 'Bowl hollow', 'sphere', (0.95, 0.76, 0.32), (0.11,)*3, '#e3b45f', op='subtract')
P(a, 'Bowl cut', 'box', (0.95, 0.9, 0.32), (0.2, 0.12, 0.2), '#e3b45f', op='subtract')
P(a, 'Chrome sphere', 'sphere', (-1.6, 0.18, 0.6), (0.18,)*3, '#e6e8ec', CHROME)
atelier = dict(format='chimera-sdf', version=1, name='atelier',
               settings=dict(floor=True, floorY=0, floorColor='#c9b79c', grid=False, shadows=True, ao=True, lightAz=100, lightEl=26, bg=1, res=1,
                             env='sky', sunSize=0.6, sunPower=2.2, skyPower=0.8, exposure=1.6, bounces=8, aperture=0.008, maxSamples=2048),
               camera=dict(pos=[-2.05, 1.55, 1.85], target=[0.45, 0.75, -0.75]), parts=a)
json.dump(atelier, open('atelier.json', 'w'), indent=1)
print(len(c), 'cornell parts,', len(a), 'atelier parts')
