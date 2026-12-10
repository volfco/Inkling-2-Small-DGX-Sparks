#!/usr/bin/env python3
"""POST_ARM for run.sh (patch 0138, TF_INKLING2_KEEP_WINDOW): prompt-cache resume past the sliding window, to <arm>/resume.txt.

A conversation whose turns resume from cached checkpoints well past the 5,120-position sliding ring (the actual restore positions
determine whether the live window straddles the wrap): a ~7K-token first turn, a growing second and third turn,
and a divergent second turn from the same cut. Greedy, nodraft, fixed seed, one fixed cache_salt (turns must hit each
other; nothing else shares the namespace). Records each reply's text/token sha and the rank-0 'prompt cache:' line it
produced ("resumed at N"): compare both across arms (KEEP_WINDOW=0 vs 1). Equal N and equal shas = pass. Run from the
recipe root; not -I (imports tools/).
"""
import json
import os
from pathlib import Path
import re
import subprocess
import sys

sys.dont_write_bytecode = True
sys.path.insert(0, "tools")
import client  # noqa: E402
from exact import text_sha  # noqa: E402
from bench import prose  # noqa: E402

arm = sys.argv[1]
matched = os.environ.get("MATCHED_REPLAY") == "1"
env = dict(re.findall(r"^([A-Z0-9_]+)=(.*)$", open(".env").read(), re.M))
c = env.get("CONTAINER_NAME", "inkling2-small-tf")
SALT = "resume-1207"


def cache_lines():
    o = subprocess.run(f"docker logs {c} 2>&1 | grep 'prompt cache:'", shell=True, capture_output=True, text=True).stdout
    return o.splitlines()


def ask(msgs):
    before = len(cache_lines())
    r = client.chat(msgs, max_tokens=96, thinking=False, temperature=0.0, seed=4321, draft=False, cache_salt=SALT,
                    stream=matched, return_token_ids=matched)
    new = cache_lines()[before:]
    m = [re.search(r"(\d+) tokens, resumed at (\d+)", x) for x in new]
    hit = ";".join(f"{a.group(1)}@{a.group(2)}" for a in m if a)
    return r, hit


target_tokens = int(os.environ.get("RESUME_TARGET_TOKENS", "7000"))
doc = prose(int(target_tokens / 0.82), "resume-1207-doc")
u1 = {"role": "user", "content": "Here is a long field report:\n\n" + doc + "\n\nSummarise its three main themes in one line each."}
out = []
client.model_id()
r1, h1 = ask([u1])
a1 = {"role": "assistant", "content": "The report covers three themes." if matched else r1.content}
f2 = {"role": "user", "content": "Now list five words from the report that appear most often, comma separated."}
r2, h2 = ask([u1, a1, f2])
a2 = {"role": "assistant", "content": "time, work, number, place, day" if matched else r2.content}
f3 = {"role": "user", "content": "Write one sentence using all five of those words."}
r3, h3 = ask([u1, a1, f2, a2, f3])
d2 = {"role": "user", "content": "Instead, give the report a short title of at most six words."}
rd, hd = ask([u1, a1, d2])
r2b, h2b = ask([u1, a1, f2])  # the same turn 2 again: must resume at the deepest kept state and reply identically
records = []
for name, r, h in (("turn1", r1, h1), ("turn2", r2, h2), ("turn3", r3, h3), ("diverge2", rd, hd), ("turn2-again", r2b, h2b)):
    records.append({"turn": name, "cached": r.cached_tokens, "cut_log": h, "sha": r.token_sha,
                    "widths": r.tensorfold.get("prefill_widths"), "token_ids": r.tensorfold.get("token_ids"),
                    "ttft_s": r.first_token_s, "prefill_s": r.prefill_seconds})
    n = (r.usage or {}).get("prompt_tokens")
    out.append(f"{name:<12} text={text_sha(r)} tok={r.token_sha} prompt={n} cache={h}")
if matched:
    Path(arm, "resume.json").write_text(json.dumps(records, indent=2) + "\n")
open(os.path.join(arm, "resume.txt"), "w").write("\n".join(out) + "\n")
print("\n".join(out))

# --- 0133 (TF_INKLING2_VISION_SCRATCH_GROW) image check, appended 2026-12-07: a small and a large generated image
# (deterministic pixels), greedy nodraft, each its own fixed cache_salt (cold). Reply shas must equal the controls'.
import base64  # noqa: E402
import io  # noqa: E402
try:
    from PIL import Image, ImageDraw  # noqa: E402

    def img_url(w, h, seed):
        im = Image.new("RGB", (w, h), (240, 240, 230))
        d = ImageDraw.Draw(im)
        for k in range(12):
            x, y = (seed * 97 + k * 131) % w, (seed * 53 + k * 71) % h
            d.rectangle([x, y, x + w // 6, y + h // 8], fill=((k * 40) % 256, (k * 90) % 256, (k * 150) % 256))
            d.text((10 + k * 7 % (w - 60), 10 + k * 23 % (h - 20)), f"BOX {k}", fill=(0, 0, 0))
        b = io.BytesIO()
        im.save(b, "PNG")
        return "data:image/png;base64," + base64.b64encode(b.getvalue()).decode()

    img = []
    for name, (w, h) in (("img-small", (256, 256)), ("img-large", (1792, 1792))):
        msgs = [{"role": "user", "content": [{"type": "image_url", "image_url": {"url": img_url(w, h, 7)}},
                                             {"type": "text", "text": "Describe the colours and labels you see, briefly."}]}]
        try:
            r = client.chat(msgs, max_tokens=64, thinking=False, temperature=0.0, seed=4321, draft=False,
                            cache_salt=f"img-1207-{name}")
            img.append(f"{name:<12} text={text_sha(r)} tok={r.token_sha} prompt={(r.usage or {}).get('prompt_tokens')} "
                       f"s={r.seconds:.2f}")
        except Exception as e:  # noqa: BLE001
            img.append(f"{name:<12} ERROR {e}")
    open(os.path.join(arm, "vision.txt"), "w").write("\n".join(img) + "\n")
    print("\n".join(img))
except ImportError as e:
    open(os.path.join(arm, "vision.txt"), "w").write(f"no PIL: {e}\n")
