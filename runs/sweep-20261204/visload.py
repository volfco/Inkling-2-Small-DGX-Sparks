#!/usr/bin/env python3
"""POST_ARM for run.sh (patch 0133, TF_INKLING2_VISION_SCRATCH_GROW): the largest image under text load, to <arm>/visload.txt.

Alone first: a 2,560-pixel square image (4,096 visual tokens on the 40-pixel grid, the per-request cap). Then three
text streams (greedy, 384 tokens, distinct cold salts) run while a fourth request sends, one after another: a small
image, the 2,560-pixel image, two 1,792-pixel images in one request (4,050 visual tokens), then plain text. Records
errors, image latency and reply shas, each text stream's tok/s, and MemAvailable on both ranks before and after.
Shas must match the controls'; errors must be 0. Run from the recipe root; not -I (imports tools/).
"""
import base64
import io
import os
import re
import subprocess
import sys
import time
from concurrent.futures import ThreadPoolExecutor

sys.dont_write_bytecode = True
sys.path.insert(0, "tools")
import client  # noqa: E402
from exact import text_sha  # noqa: E402
from PIL import Image, ImageDraw  # noqa: E402

arm = sys.argv[1]
env = dict(re.findall(r"^([A-Z0-9_]+)=(.*)$", open(".env").read(), re.M))
worker = env.get("WORKER1", "")
out = []


def memavail():
    def kb(text):
        m = re.search(r"MemAvailable:\s+(\d+)", text)
        return int(m.group(1)) // 1024 if m else -1
    r0 = kb(open("/proc/meminfo").read())
    r1 = -1
    if worker:
        try:
            r1 = kb(subprocess.run(["ssh", "-o", "BatchMode=yes", worker, "cat /proc/meminfo"], capture_output=True,
                                   text=True, timeout=20).stdout)
        except Exception:  # noqa: BLE001
            pass
    return f"rank0 {r0} MiB, rank1 {r1} MiB"


def img_url(w, h, seed):
    im = Image.new("RGB", (w, h), (240, 240, 230))
    d = ImageDraw.Draw(im)
    for k in range(16):
        x, y = (seed * 97 + k * 131) % w, (seed * 53 + k * 71) % h
        d.rectangle([x, y, x + w // 6, y + h // 8], fill=((k * 40) % 256, (k * 90) % 256, (k * 150) % 256))
        d.text((10 + k * 7 % (w - 60), 10 + k * 23 % (h - 20)), f"BOX {k}", fill=(0, 0, 0))
    b = io.BytesIO()
    im.save(b, "PNG")
    return "data:image/png;base64," + base64.b64encode(b.getvalue()).decode()


def image_req(name, sizes, salt):
    content = [{"type": "image_url", "image_url": {"url": img_url(w, h, 7 + i)}} for i, (w, h) in enumerate(sizes)]
    content.append({"type": "text", "text": "Describe the colours and labels you see, briefly."})
    t0 = time.perf_counter()
    try:
        r = client.chat([{"role": "user", "content": content}], max_tokens=48, thinking=False, temperature=0.0,
                        seed=4321, draft=False, cache_salt=salt)
        return (f"{name:<14} text={text_sha(r)} tok={r.token_sha} prompt={r.prompt_tokens} "
                f"ttft={(r.tensorfold or {}).get('time_to_first_token', 0):.2f}s total={time.perf_counter() - t0:.2f}s")
    except Exception as e:  # noqa: BLE001
        return f"{name:<14} ERROR {e}"


TEXTS = ["Write a long, detailed history of lighthouses, section by section.",
         "Explain, step by step and at length, how a compiler turns source code into machine code.",
         "Describe in detail a week-long walking route through mountain villages, day by day."]


def text_stream(k):
    t0 = time.perf_counter()
    try:
        r = client.chat([{"role": "user", "content": TEXTS[k]}], max_tokens=384, thinking=False, temperature=0.0,
                        seed=4321, cache_salt=f"visload-text-{k}")
        dt = time.perf_counter() - t0
        n = (r.usage or {}).get("completion_tokens", 0)
        return f"text #{k} tok={r.token_sha} n={n} {dt:.2f}s {n / dt:.1f} tok/s"
    except Exception as e:  # noqa: BLE001
        return f"text #{k} ERROR {e}"


client.model_id()
out.append(f"mem before: {memavail()}")
out.append("alone: " + image_req("img-2560", [(2560, 2560)], "visload-alone"))
out.append(f"mem after alone: {memavail()}")
with ThreadPoolExecutor(max_workers=4) as pool:
    texts = [pool.submit(text_stream, k) for k in range(3)]
    time.sleep(2)
    seq = pool.submit(lambda: [image_req("load-small", [(256, 256)], "visload-small"),
                               image_req("load-2560", [(2560, 2560)], "visload-2560"),
                               image_req("load-2x1792", [(1792, 1792), (1792, 1792)], "visload-2x1792"),
                               text_stream(0).replace("text #0", "after-images")])
    for line in seq.result():
        out.append(line)
    for f in texts:
        out.append(f.result())
out.append(f"mem after load: {memavail()}")
out.append(f"errors: {sum('ERROR' in x for x in out)}")
open(os.path.join(arm, "visload.txt"), "w").write("\n".join(out) + "\n")
print("\n".join(out))
