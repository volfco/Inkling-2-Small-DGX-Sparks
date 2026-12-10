#!/usr/bin/env python3
"""POST_ARM for run.sh (night chain stage n138, arm n138au): save the container's `dspark audit` lines to
<arm>/auditlog.txt. 0138's TF_INKLING2_DSPARK_AUDIT=1 (rank 0 only) logs absorb shapes/tap hashes and hold
walks; PI-0138-FIX.md's Spark check diffs cold vs resumed lines for the splitcheck case. Must run AFTER
splitcheck.py in POST_ARM (the audit lines splitcheck generates are the ones that matter; run.sh's LOGGREP
trace.log is saved before POST_ARM and would miss them). On arms without the audit flag this file records
that there were no audit lines. Run from the recipe root."""
import os
import re
import subprocess
import sys

arm = sys.argv[1]
env = dict(re.findall(r"^([A-Z0-9_]+)=(.*)$", open(".env").read(), re.M))
c = env.get("CONTAINER_NAME", "inkling2-small-tf")
log = subprocess.run(["docker", "logs", c], capture_output=True, text=True).stdout.splitlines()
log += subprocess.run(["docker", "logs", c], capture_output=True, text=True).stderr.splitlines()
keep = [x for x in log if "dspark audit" in x]
head = f"# {len(keep)} dspark audit lines from container {c} (TF_INKLING2_DSPARK_AUDIT=1 arms only; 0 = flag unset on this arm)\n"
open(os.path.join(arm, "auditlog.txt"), "w").write(head + "\n".join(keep) + ("\n" if keep else ""))
print(f"auditlog: {len(keep)} dspark audit lines")
