#!/usr/bin/env python3
"""POST_ARM (2026-12-08, 0121 memory question): full /proc/meminfo, container memory (cgroup memory.stat/current) and
slab top on both ranks, to <arm>/memfull.txt. Run from the recipe root."""
import os, subprocess, sys
arm = sys.argv[1]
C = os.environ.get("CONTAINER_NAME", "inkling2-small-tf")
W = os.environ.get("LC_WORKER", "colum@10.50.0.11")
cmd = (f"cat /proc/meminfo; echo '-- cgroup memory.current'; docker exec {C} cat /sys/fs/cgroup/memory.current; "
       f"echo '-- cgroup memory.stat'; docker exec {C} cat /sys/fs/cgroup/memory.stat | head -30; "
       f"echo '-- docker stats'; docker stats --no-stream --format '{{{{.MemUsage}}}}' {C}")
out = []
for rank, pre in (("0", []), ("1", ["ssh", "-o", "BatchMode=yes", W])):
    r = subprocess.run(pre + ["bash", "-c", cmd] if not pre else pre + [cmd], capture_output=True, text=True, timeout=60)
    out.append(f"== rank {rank}\n{r.stdout}{r.stderr}")
open(os.path.join(arm, "memfull.txt"), "w").write("\n".join(out))
