#!/usr/bin/env python3
"""Round 2: 12-object room. Batched single call vs N parallel calls. Also minimal effort + schema-keyword probe."""
import json, os, time, urllib.request, urllib.error
from concurrent.futures import ThreadPoolExecutor
from test_vision import OBJECT_SCHEMA, BATCH_SCHEMA, SYSTEM, post, responses_body, item, extract, HERE, KEY
from PIL import Image

shelf = os.path.join(HERE, "crop_bookshelf.jpg")
left = os.path.join(HERE, "crop_left.jpg")
room = os.path.join(HERE, "shelf.jpg")

# 12 pseudo-objects: reuse 3 crops with different roomplan categories/dims (latency/cost realism)
OBJS = [
    ("obj_1", "storage", (0.80, 0.28, 2.02), shelf),
    ("obj_2", "storage", (0.90, 0.30, 2.10), left),
    ("obj_3", "table", (1.20, 0.80, 0.74), room),
    ("obj_4", "chair", (0.45, 0.50, 0.85), room),
    ("obj_5", "storage", (0.75, 0.40, 1.10), shelf),
    ("obj_6", "television", (1.10, 0.08, 0.65), room),
    ("obj_7", "sofa", (2.05, 0.90, 0.80), room),
    ("obj_8", "bed", (1.60, 2.00, 0.55), room),
    ("obj_9", "refrigerator", (0.70, 0.70, 1.80), room),
    ("obj_10", "storage", (0.50, 0.45, 0.60), shelf),
    ("obj_11", "table", (0.55, 0.45, 0.52), room),
    ("obj_12", "chair", (0.48, 0.52, 0.92), left),
]

def batched(model, effort):
    content = []
    for o in OBJS:
        content += item(*o)
    content.append({"type": "input_text", "text": "Return exactly 12 entries, one per id, in the order given."})
    body = responses_body(model, content, BATCH_SCHEMA, "object_properties_batch", effort)
    body["max_output_tokens"] = 16000
    r, dt = post("https://api.openai.com/v1/responses", body, timeout=180)
    p = extract(r)
    print(f"[BATCH-12 {model} effort={effort}] {dt:.2f}s in={r['usage']['input_tokens']} out={r['usage']['output_tokens']} "
          f"reason={r['usage'].get('output_tokens_details',{}).get('reasoning_tokens')} n={len(p['objects']) if p else 0} status={r['status']}")
    return p, dt, r["usage"]

def one(o, model, effort):
    body = responses_body(model, item(*o), OBJECT_SCHEMA, "object_properties", effort)
    r, dt = post("https://api.openai.com/v1/responses", body, timeout=120)
    return extract(r), dt, r["usage"]

def parallel(model, effort, workers=12):
    t0 = time.time()
    with ThreadPoolExecutor(workers) as ex:
        res = list(ex.map(lambda o: one(o, model, effort), OBJS))
    wall = time.time() - t0
    ins = sum(r[2]["input_tokens"] for r in res); outs = sum(r[2]["output_tokens"] for r in res)
    print(f"[PARALLEL-12 {model} effort={effort}] wall={wall:.2f}s slowest={max(r[1] for r in res):.2f}s in={ins} out={outs}")
    return res, wall, (ins, outs)

if __name__ == "__main__":
    # schema keyword probe: does strict mode accept minimum/maximum?
    probe = {"type": "object", "additionalProperties": False, "required": ["x"],
             "properties": {"x": {"type": "number", "minimum": 0, "maximum": 1}}}
    try:
        post("https://api.openai.com/v1/responses", {
            "model": "gpt-5-mini", "input": "return x=0.5",
            "text": {"format": {"type": "json_schema", "name": "p", "strict": True, "schema": probe}},
            "reasoning": {"effort": "minimal"}, "max_output_tokens": 200})
        print("[PROBE] minimum/maximum ACCEPTED in strict mode")
    except urllib.error.HTTPError as e:
        print("[PROBE] minimum/maximum REJECTED:", json.loads(e.read())["error"]["message"][:300])

    for eff in ("minimal", "low"):
        try:
            b = batched("gpt-5-mini", eff)
            print(json.dumps(b[0]["objects"][5], indent=1))
        except urllib.error.HTTPError as e:
            print("batch fail", eff, e.read().decode()[:300])
    p = parallel("gpt-5-mini", "low")
    print(json.dumps(p[0][5][0], indent=1))
    parallel("gpt-5-nano", "low")
