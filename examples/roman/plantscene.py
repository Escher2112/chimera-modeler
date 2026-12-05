# helpers: place an OBJ (Y up, base at y=0) as a mesh part standing on the floor at (x, z)
import json
def bounds(path):
    lo = [1e30] * 3; hi = [-1e30] * 3
    for line in open(path):
        if line.startswith('v '):
            p = [float(v) for v in line.split()[1:4]]
            for i in range(3): lo[i] = min(lo[i], p[i]); hi[i] = max(hi[i], p[i])
    return lo, hi
def M(**k):
    m = dict(rough=0.4, metal=0, glass=0, ior=1.5, coat=0, glow=0, waves=0, waveSize=1); m.update(k); return m
def place(meshes, parts, path, mid, x, z, color, mat, group, y0=0.0, scale=1.0, res=1024, rot=(0, 0, 0)):
    lo, hi = bounds(path)
    c = [(lo[i] + hi[i]) / 2 for i in range(3)]; h = [(hi[i] - lo[i]) / 2 for i in range(3)]
    meshes.append(dict(id=mid, name=mid, file=path, resolution=res))
    parts.append(dict(name=mid, type='mesh', mesh=mid, op='add', pos=[x + c[0] * scale, y0 + c[1] * scale, z + c[2] * scale], rot=list(rot),
                      size=[v * scale for v in h], round=0, blend=0, style='smooth', color=color, mirror=[False] * 3, hidden=False, mat=mat, group=group))
