# Roman Daydream: a remake of an IRTC entry from June 2002 (POV-Ray 3.5, radiosity and caustics). A statue in an Ionic
# portico at golden hour, a reflecting pool throwing rippled light up the columns, potted palms, a flowering urn on the
# ledge, L-system cypresses. The statue is De Espona's Athene (2000), which may not be redistributed: point ATHENE at your
# own copy (or any statue mesh). Grow the plants first with the app's --plant (palm 11, bush 5, fern 3, reeds 2, cypress 3 and 8).
import json, os, sys, math
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from plantscene import place, bounds, M
HERE = os.path.dirname(os.path.abspath(__file__))
ATHENE = os.environ.get('ATHENE', os.path.expanduser('~/Documents/Chimera Modeler/meshes/downloads/athene/athene.obj'))
P = lambda *a: os.path.join(HERE, *a)
meshes, parts = [], []
def part(name, type, pos, size, color, mat, op='add', rot=(0, 0, 0), blend=0.0, round=0.0, group='', mirror=(False, False, False), style='smooth'):
    parts.append(dict(name=name, type=type, op=op, pos=list(pos), rot=list(rot), size=list(size), round=round, blend=blend, style=style,
                      color=color, mirror=list(mirror), hidden=False, mat=mat, group=group))
STONE = M(rough=0.78); STONE_C = '#e9ddc3'
DECK_C = '#cbbd9d'
BRASS = M(rough=0.24, metal=1.0); BRASS_C = '#dcae58'
MARBLE = M(rough=0.32, coat=0.2)
LEAF = M(rough=0.55); LEAF_C = '#5a8a3c'
WATER = M(rough=0.0, glass=1.0, ior=1.33, waves=0.3, waveSize=2.2)

# the ground: a stone deck with the pool cut into it (the floor plane, tiled blue, is the pool's bottom)
part('Deck', 'box', (0, 0.25, -20), (90, 0.25, 90), DECK_C, M(rough=0.85), group='Deck')
part('Pool basin', 'box', (0, 0.3, 11.0), (7.6, 0.45, 9.4), DECK_C, M(rough=0.85), op='subtract', group='Deck')
part('Water', 'box', (0, 0.21, 11.0), (7.58, 0.21, 9.38), '#d4eef0', WATER, group='Water')
# the portico: stylobate, a step, the back wall with pilasters
part('Stylobate', 'box', (0, 0.62, -1.9), (7.0, 0.12, 2.7), STONE_C, STONE, round=0.01, group='Temple')
part('Step', 'box', (0, 0.55, 1.0), (7.0, 0.05, 0.25), STONE_C, STONE, round=0.005, group='Temple')
part('Back wall', 'box', (0, 2.74, -3.95), (5.6, 2.0, 0.25), STONE_C, STONE, group='Wall')
for x in (1.3, 2.95, 4.6):
    part('Pilaster %.2f' % x, 'box', (x, 2.74, -3.62), (0.3, 2.0, 0.09), STONE_C, STONE, group='Wall', mirror=(True, False, False))
# six Ionic columns (three parts, each mirrored across the middle)
for x in (1.3, 2.95, 4.6):
    place(meshes, parts, P('column.obj'), 'column', x, 0.2, STONE_C, STONE, 'Columns', y0=0.74, res=2048)
    parts[-1]['mirror'] = [True, False, False]; parts[-1]['name'] = 'Column %.2f' % x
top = 0.74 + bounds(P('column.obj'))[1][1]
# the entablature: architrave, frieze, cornice; then the pediment (a block with its two upper corners cut away)
part('Architrave', 'box', (0, top + 0.21, -1.75), (5.25, 0.21, 2.35), STONE_C, STONE, group='Entablature')
part('Frieze', 'box', (0, top + 0.62, -1.75), (5.2, 0.2, 2.3), STONE_C, STONE, group='Entablature')
part('Cornice', 'box', (0, top + 0.9, -1.75), (5.55, 0.08, 2.6), STONE_C, STONE, round=0.01, group='Entablature')
ped0, rise, halfw, th = top + 0.98, 1.65, 5.55, math.radians(16.5)
part('Pediment', 'box', (0, ped0 + rise / 2, -2.05), (halfw, rise / 2, 2.15), STONE_C, STONE, group='Pediment')
mx, my = halfw / 2, ped0 + rise / 2
part('Roof cut', 'box', (mx + math.sin(th) * 2.5, my + math.cos(th) * 2.5, -2.05), (7, 2.5, 3), STONE_C, STONE, op='subtract',
     rot=(0, 0, -math.degrees(th)), group='Pediment', mirror=(True, False, False))
part('Raking cornice', 'box', (mx + math.sin(th) * 0.07, my + math.cos(th) * 0.07, -1.95), (halfw / math.cos(th) / 2 + 0.25, 0.08, 2.35),
     STONE_C, STONE, rot=(0, 0, -math.degrees(th)), group='Raking', mirror=(True, False, False))
# Athene on three round steps
for k, r in enumerate((1.05, 0.85, 0.65)):
    part('Statue step %d' % (k + 1), 'cylinder', (0, 0.74 + 0.08 + 0.16 * k, -1.3), (r, 0.08, r), STONE_C, STONE, round=0.01, group='Statue steps')
alo, ahi = bounds(ATHENE)
ah = [(ahi[i] - alo[i]) / 2 for i in range(3)]
AH = 2.5
s = AH / 2 / ah[2]
meshes.append(dict(id='athene', name='Athene (De Espona, 2000)', file=ATHENE, resolution=2048))
part('Athene', 'mesh', (0, 1.22 + AH / 2, -1.3), [v * s for v in ah], '#ece6dc', MARBLE, rot=(-90, 0, 0), group='Athene')
parts[-1]['mesh'] = 'athene'
# brass urns with palms in the bays beside her, and a flowering urn on the cornice
place(meshes, parts, P('urn.obj'), 'urn', 2.12, -0.75, BRASS_C, BRASS, 'Urns', y0=0.74, res=512)
parts[-1]['mirror'] = [True, False, False]
place(meshes, parts, P('plants', 'palm-11.obj'), 'palm', 2.12, -0.75, LEAF_C, LEAF, 'Palms', y0=0.74 + 0.55, scale=1.5, res=1024)
parts[-1]['mirror'] = [True, False, False]
place(meshes, parts, P('urn.obj'), 'urn-top', 0, 0.55, BRASS_C, BRASS, 'Roof urn', y0=top + 0.98, scale=0.8, res=512)
parts[-1]['mesh'] = 'urn'; meshes.pop()
place(meshes, parts, P('plants', 'bush-5.obj'), 'bush', 0, 0.55, LEAF_C, LEAF, 'Roof plant', y0=top + 0.98 + 0.42, scale=0.95, res=1024)
place(meshes, parts, P('plants', 'bush-5-blossoms.obj'), 'bush-b', 0, 0.55, '#e486b0', M(rough=0.5), 'Roof plant', y0=top + 0.98 + 0.42, scale=0.95, res=1024)
# ferns at the foot of the steps, reeds in the pool's far corners
place(meshes, parts, P('plants', 'fern-3.obj'), 'fern', 1.05, 0.05, LEAF_C, LEAF, 'Ferns', y0=0.74, scale=1.1, res=1024)
parts[-1]['mirror'] = [True, False, False]
place(meshes, parts, P('plants', 'reeds-2.obj'), 'reeds', 7.0, 2.1, '#6f8f3e', LEAF, 'Reeds', y0=0.0, scale=1.3, res=1024)
parts[-1]['mirror'] = [True, False, False]

# a Roman garden around it: L-system cypresses either side (two grown trees, each used twice, mirrored) and a hedge behind
CYP = M(rough=0.85); CYP_C = '#2e4a2b'
for i, (x, z, scale) in enumerate(((6.7, -4.6, 1.75), (8.6, -6.2, 1.95), (10.6, -5.0, 1.6), (12.8, -7.5, 1.85))):
    key = 'cypress-%d' % (3 if i % 2 == 0 else 8)
    place(meshes, parts, P('plants', key + '.obj'), key, x, z, CYP_C, CYP, 'Cypress %d' % i, y0=0.5, scale=scale, res=1024)
    parts[-1]['mirror'] = [True, False, False]
    if any(m['id'] == key for m in meshes[:-1]): meshes.pop()
part('Hedge', 'box', (0, 1.2, -9.0), (40, 0.7, 0.8), '#35532e', M(rough=0.9), round=0.25, group='Hedge')
scene = dict(format='chimera-sdf', version=1, name='roman-daydream-2026',
             settings=dict(floor=True, floorY=0, floorColor='#7fb2c1', grid=False, shadows=True, ao=True, lightAz=22, lightEl=13, bg=1, res=1,
                           env='sky', sunSize=1.2, sunPower=1.6, skyPower=0.75, exposure=1.0, bounces=8, aperture=0, maxSamples=1024,
                           sunColor='#ffb46c', clouds=0.42, cloudSize=1.3, cloudSeed=4),
             camera=dict(pos=[0.7, 0.95, 14.5], target=[0, 2.6, -0.8]), meshes=meshes, parts=parts)
json.dump(scene, open(P('roman-daydream.json'), 'w'), indent=1)
print(len(parts), 'parts,', len(meshes), 'meshes')
