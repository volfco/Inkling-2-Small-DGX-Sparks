#!/usr/bin/env python3
"""POST_ARM for run.sh: save the container's whole log (stdout+stderr) to <arm>/container.log. Run last in POST_ARM
so lines produced by earlier POST_ARM scripts (splitcheck.py) are included. Run from the recipe root."""
import os, re, subprocess, sys
arm = sys.argv[1]
env = dict(re.findall(r"^([A-Z0-9_]+)=(.*)$", open(".env").read(), re.M))
c = env.get("CONTAINER_NAME", "inkling2-small-tf")
r = subprocess.run(["docker", "logs", c], capture_output=True, text=True)
open(os.path.join(arm, "container.log"), "w").write(r.stdout + r.stderr)
print(f"fulllog: {len((r.stdout + r.stderr).splitlines())} lines")
