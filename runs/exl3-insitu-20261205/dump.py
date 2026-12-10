import sqlite3, sys
db=sys.argv[1]; fw=int(sys.argv[2]); l0,l1=int(sys.argv[3]),int(sys.argv[4])
con=sqlite3.connect(f"file:{db}?mode=ro",uri=True)
ks=con.execute("SELECT k.start,k.end,k.streamId,s.value,k.gridX,k.gridY,k.gridZ,k.graphNodeId FROM CUPTI_ACTIVITY_KIND_KERNEL k JOIN StringIds s ON s.id=k.shortName ORDER BY k.start").fetchall()
# find the gate/up calls; forward fw layer l0 .. l1
gi=[i for i,k in enumerate(ks) if k[3].endswith("_si")]
a=gi[fw*48+l0]-12; b=gi[fw*48+l1]+6
t0=ks[a][0]
for k in ks[a:b]:
    print(f"{(k[0]-t0)/1e3:9.1f} {(k[1]-k[0])/1e3:7.1f} s{k[2]:<3} {k[3][:34]:34} {k[4]}x{k[5]}x{k[6]}")
