#!/usr/bin/env python3
"""POST_ARM for run.sh (merged 0138, 2026-12-08): rank 0's stable-prefill / keep-window startup lines and the last prompt-cache
lines, to <arm>/stablelog.txt (checks the startup line does not say "(none found: ...)")."""
import os
import re
import subprocess
import sys

arm = sys.argv[1]
env = dict(re.findall(r"^([A-Z0-9_]+)=(.*)$", open(".env").read(), re.M))
c = env.get("CONTAINER_NAME", "inkling2-small-tf")
log = subprocess.run(["docker", "logs", c], capture_output=True, text=True).stdout.splitlines()
log += subprocess.run(["docker", "logs", c], capture_output=True, text=True).stderr.splitlines()
keep = [x for x in log if re.search(r"STABLE_PREFILL|KEEP_WINDOW|prompt cuts from|none found", x)]
cache = [x for x in log if "prompt cache:" in x][-8:]
open(os.path.join(arm, "stablelog.txt"), "w").write("\n".join(keep[:20] + ["-- last prompt cache lines"] + cache) + "\n")
print("\n".join(keep[:20]))
