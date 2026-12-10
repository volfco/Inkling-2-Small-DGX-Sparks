#!/usr/bin/env python3
"""POST_ARM for run.sh: record memory per rank for the arm in argv[1] (mem.txt).

Rank 0: /proc/meminfo here plus the container's allocation lines. Rank 1: the same over ssh to .env's WORKER1.
Used by the 0122-0140 batch (capacity levers 0129/0133/0135/0138/0131 must show their resident-byte change).
"""
import os
import re
import subprocess
import sys

arm = sys.argv[1]
env = {}
for line in open(".env"):
    m = re.match(r"^([A-Z0-9_]+)=(.*)$", line.strip())
    if m:
        env[m.group(1)] = m.group(2)
c = env.get("CONTAINER_NAME", "inkling2-small-tf")
w = env.get("WORKER1", "")
pat = r"GiB|MiB|streams at once|scratch|resident|pool"


def run(cmd):
    try:
        return subprocess.run(cmd, shell=True, capture_output=True, text=True, timeout=60).stdout
    except Exception as e:  # noqa: BLE001
        return f"# failed: {e}\n"


out = ["== rank 0 prompt cache (last 6)", run(f"docker logs {c} 2>&1 | grep 'prompt cache:' | tail -6"),
       "== rank 0 meminfo", run("grep -E '^(MemTotal|MemAvailable|MemFree|Cached):' /proc/meminfo"), "== rank 0 log"]
out.append(run(f"docker logs {c} 2>&1 | grep -E '{pat}' | grep -v 'prompt cache:' | head -60"))
if w:
    ssh = f"ssh -n -o BatchMode=yes {w} "
    out += ["== rank 1 meminfo", run(ssh + "\"grep -E '^(MemTotal|MemAvailable|MemFree|Cached):' /proc/meminfo\""),
            "== rank 1 log", run(ssh + f"\"docker logs {c} 2>&1 | grep -E '{pat}' | grep -v 'prompt cache:' | head -60\"")]
open(os.path.join(arm, "mem.txt"), "w").write("\n".join(out))
print("ok")
