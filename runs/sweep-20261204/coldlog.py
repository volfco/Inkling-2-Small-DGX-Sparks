#!/usr/bin/env python3
"""POST_ARM (2026-12-09, cold startup anon): both ranks' coldanon phase lines (RssAnon/VmSwap at startup phases,
side image bench-adopt6m), the boot "GiB left" / prompt-cache / load-time lines, and /proc/meminfo (coldlog.txt).
Run from the recipe root."""
import os, subprocess, sys
arm = sys.argv[1]
C = os.environ.get("CONTAINER_NAME", "inkling2-small-tf")
W = os.environ.get("LC_WORKER", "colum@10.50.0.11")
cmd = (f"docker logs {C} 2>&1 | grep -E 'coldanon|GiB left|prompt cache|checkpoint digest|loaded in|readers read' | head -60; "
       "echo '-- meminfo'; grep -E 'MemTotal|MemAvailable|Cached|AnonPages|SwapTotal|SwapFree' /proc/meminfo")
out = []
for rank, pre in (("0", []), ("1", ["ssh", "-o", "BatchMode=yes", W])):
    r = subprocess.run(pre + [cmd] if pre else ["bash", "-c", cmd], capture_output=True, text=True, timeout=120)
    out.append(f"== rank {rank}\n{r.stdout}{r.stderr}")
open(os.path.join(arm, "coldlog.txt"), "w").write("\n".join(out))
print("\n".join(out))
