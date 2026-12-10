#!/usr/bin/env python3
"""nsys-vs-events calibration: dec_insitu run under `nsys profile --trace=cuda` (cal2.txt has its event-timed us/call,
cal2.sqlite the traced kernel durations). Cells run one after another, so the expert launches split into runs of one
(kernel, grid); each run is 24 warm-up + 3 x 192 timed launches. Prints traced mean/min-trial vs event-timed."""
import sqlite3, re, statistics as st
con = sqlite3.connect("file:cal2.sqlite?mode=ro", uri=True)
ks = con.execute("SELECT k.start,k.end,s.value,k.gridX,k.gridY,k.gridZ FROM CUPTI_ACTIVITY_KIND_KERNEL k JOIN StringIds s ON s.id=k.shortName "
                 "WHERE s.value LIKE 'tf_exl3%' ORDER BY k.start").fetchall()
runs = []
for s, e, n, gx, gy, gz in ks:
    key = (n, gx, gy, gz)
    if not runs or runs[-1][0] != key or len(runs[-1][1]) >= 24 + 576: runs.append((key, []))
    runs[-1][1].append(e - s)
ev = [l.split() for l in open("cal2.txt") if re.match(r"^(gate/up|down)\s", l)]
print("| cell | kernel | event us (min of 3 trials) | nsys mean us (timed launches) | nsys/event |\n| --- | --- | ---: | ---: | ---: |")
for (key, d), e in zip(runs, ev):
    t = d[24:]; trials = [st.mean(t[i * 192:(i + 1) * 192]) / 1e3 for i in range(3)]
    print(f"| {e[0]} k2={e[1]} {e[2]}:{e[3]} | {key[0]} | {float(e[7]):.1f} | {st.mean(t) / 1e3:.1f} (best trial {min(trials):.1f}) | {min(trials) / float(e[7]):.3f} |")
