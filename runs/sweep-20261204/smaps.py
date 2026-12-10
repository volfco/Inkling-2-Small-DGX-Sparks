#!/usr/bin/env python3
"""POST_ARM (2026-12-08, 0121 memory root cause; per-mapping Swap since b121r): on both ranks, the engine process's smaps_rollup, status, anonymous
memory grouped by mapping and every mapping with >= 1 MiB anonymous (smaps.txt), and the container's loaddiag /
read-ahead / load-time log lines with any malloc_info XML (loaddiag.txt). Run from the recipe root."""
import os, subprocess, sys
arm = sys.argv[1]
C = os.environ.get("CONTAINER_NAME", "inkling2-small-tf")
W = os.environ.get("LC_WORKER", "colum@10.50.0.11")
AWK = r'''/^[0-9a-f]+-[0-9a-f]+ /{ if (h != "") emit(); h = $0; n = (NF >= 6) ? $6 : "[anon]"; sz = 0; an = 0; rss = 0; sw = 0; next }
/^Size:/ {sz = $2} /^Rss:/ {rss = $2} /^Anonymous:/ {an = $2} /^Swap:/ {sw = $2}
function emit() { g[n] += an; r[n] += rss; w[n] += sw; c[n]++; if (an + sw >= 1024) print "MAP anon_kB", an, "swap_kB", sw, "size_kB", sz, "|", h }
END { emit(); for (k in g) print "GROUP anon_kB", g[k], "swap_kB", w[k], "rss_kB", r[k], "maps", c[k], k }'''
inner = ("p=; for d in /proc/[0-9]*; do case \"$(cat $d/comm 2>/dev/null)\" in tensorfold*) p=${d#/proc/};; esac; done; "
         "echo pid $p; cat /proc/$p/smaps_rollup; grep -E 'Rss|Vm(Data|RSS|Swap)|Threads' /proc/$p/status; "
         f"awk '{AWK}' /proc/$p/smaps | sort -k1,1 -k3,3nr")
smaps_cmd = ["docker", "exec", C, "sh", "-c", inner]
logs_cmd = (f"docker logs {C} 2>&1 | grep -E 'loaddiag|readers read|checkpoint digest|loaded in'; echo '-- malloc_info'; "
            f"docker logs {C} 2>&1 | sed -n '/loaddiag malloc_info begin/,/loaddiag malloc_info end/p'")
s_out, l_out = [], []
for rank, pre in (("0", []), ("1", ["ssh", "-o", "BatchMode=yes", W])):
    import shlex
    sc = pre + [" ".join(shlex.quote(x) for x in smaps_cmd)] if pre else smaps_cmd
    r = subprocess.run(sc, capture_output=True, text=True, timeout=120)
    s_out.append(f"== rank {rank}\n{r.stdout}{r.stderr}")
    lc = pre + [logs_cmd] if pre else ["bash", "-c", logs_cmd]
    r = subprocess.run(lc, capture_output=True, text=True, timeout=120)
    l_out.append(f"== rank {rank}\n{r.stdout}{r.stderr}")
open(os.path.join(arm, "smaps.txt"), "w").write("\n".join(s_out))
open(os.path.join(arm, "loaddiag.txt"), "w").write("\n".join(l_out))
