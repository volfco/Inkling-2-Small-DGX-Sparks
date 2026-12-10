import sqlite3, sys, statistics as st
from collections import defaultdict
db=sys.argv[1]; Rsel=[int(x) for x in sys.argv[2].split(",")]
con=sqlite3.connect(f"file:{db}?mode=ro",uri=True)
ks=con.execute("SELECT k.start,k.end,k.streamId,s.value,k.gridX,k.gridY FROM CUPTI_ACTIVITY_KIND_KERNEL k JOIN StringIds s ON s.id=k.shortName WHERE s.value LIKE 'tf_exl3_grouped%' ORDER BY k.start").fetchall()
def R(nx):
    for p in range(8,513,8):
        if min(p,385)+p//16==nx: return p//8
seq=[0]; last=[0]
gu=defaultdict(list); dn=defaultdict(list)
for s,e,sid,n,gx,gy in ks:
    if n.endswith("_si"):
        r=R(gy if "1t" in n else gx); l=seq[0]%48; seq[0]+=1; last[0]=l
        if r in Rsel: gu[l].append(e-s)
    elif n in("tf_exl3_grouped_dec_1t","tf_exl3_grouped_dec_1","tf_exl3_grouped_1"):
        r=R(gy if n.endswith("1t") else gx)
        if r in Rsel: dn[last[0]].append(e-s)
GU="322222222222222222222222222222333333222233222222";DN="344434333334333334333334333334333333444433433333"
print("layer gub dnb  gu_us  dn_us  gu/dn")
for l in range(48):
    g=st.mean(gu[l])/1e3 if gu[l] else 0; d=st.mean(dn[l])/1e3 if dn[l] else 0
    print(f"{l:5d} {GU[l]:>3} {DN[l]:>3} {g:6.1f} {d:6.1f} {g/d if d else 0:5.2f}")
