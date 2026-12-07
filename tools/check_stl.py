# an independent check of a written STL: weld by exact position, count edge uses, pieces, Euler number, volume, size
import struct, sys
from collections import defaultdict
b=open(sys.argv[1],"rb").read(); n=struct.unpack_from("<I",b,80)[0]
assert len(b)==84+50*n, "size mismatch"
vid={}; E=defaultdict(int); T=[]; vol=0.0; lo=[1e9]*3; hi=[-1e9]*3
def V(t):
    if t not in vid: vid[t]=len(vid)
    return vid[t]
for i in range(n):
    o=84+50*i+12
    a=struct.unpack_from("<3f",b,o); c=struct.unpack_from("<3f",b,o+12); d=struct.unpack_from("<3f",b,o+24)
    t=(V(a),V(c),V(d)); T.append(t)
    for x,y in ((t[0],t[1]),(t[1],t[2]),(t[2],t[0])): E[(min(x,y),max(x,y))]+=1
    vol+=(a[0]*(c[1]*d[2]-c[2]*d[1])-a[1]*(c[0]*d[2]-c[2]*d[0])+a[2]*(c[0]*d[1]-c[1]*d[0]))/6
    for v in (a,c,d):
        for k in range(3): lo[k]=min(lo[k],v[k]); hi[k]=max(hi[k],v[k])
parent=list(range(len(vid)))
def find(x):
    while parent[x]!=x: parent[x]=parent[parent[x]]; x=parent[x]
    return x
for t in T:
    for x in t[1:]: parent[find(x)]=find(t[0])
sizes=defaultdict(int)
for t in T: sizes[find(t[0])]+=1
bad=sum(1 for c in E.values() if c!=2); degen=sum(1 for t in T if len(set(t))<3)
print(f"{n} triangles, {len(vid)} vertices, {len(E)} edges; edges not used exactly twice: {bad}; degenerate triangles: {degen}; pieces: {len(sizes)} (triangles each: {sorted(sizes.values(), reverse=True)[:6]}); Euler {len(vid)-len(E)+n}; volume {vol/1000:.2f} cm3; size {[round(hi[k]-lo[k],2) for k in range(3)]} mm")
