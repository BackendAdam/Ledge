#!/usr/bin/env python3
"""Round 3: final production request shape. Dumps exact request+response JSON."""
import json, os, time, urllib.error
from concurrent.futures import ThreadPoolExecutor
from test_vision import SYSTEM, post, HERE, b64
from test_batch import OBJS, one

SCHEMA = json.load(open(os.path.join(HERE, "schema.json"))) if os.path.exists(os.path.join(HERE, "schema.json")) else None

from test_vision import OBJECT_SCHEMA
# refine: drop the "none" sentinel from secondary materials
OBJECT_SCHEMA["properties"]["material_secondary"]["items"]["enum"] = [
    "solid_wood", "engineered_wood", "metal", "plastic", "glass",
    "upholstered_fabric", "leather", "stone_or_ceramic", "composite"]
OBJECT_SCHEMA["properties"]["material_secondary"]["description"] = "Other materials present; empty array if none."
OBJECT_SCHEMA["properties"]["center_of_mass_height_fraction"].update({"minimum": 0.0, "maximum": 1.0})
OBJECT_SCHEMA["properties"]["confidence"].update({"minimum": 0.0, "maximum": 1.0})

shelf = os.path.join(HERE, "crop_bookshelf.jpg")

REQ = {
    "model": "gpt-5-mini",
    "input": [
        {"role": "system", "content": [{"type": "input_text", "text": SYSTEM}]},
        {"role": "user", "content": [
            {"type": "input_text", "text": "id=obj_1 | roomplan_category=storage | roomplan_attributes=StorageType.shelf | dimensions_m: width=0.80 depth=0.28 height=2.02 (volume=0.453 m^3) | floor_contact=true"},
            {"type": "input_image", "image_url": f"data:image/jpeg;base64,{b64(shelf)}", "detail": "low"},
        ]},
    ],
    "text": {"format": {"type": "json_schema", "name": "ledge_object_properties", "strict": True, "schema": OBJECT_SCHEMA}},
    "reasoning": {"effort": "low"},
    "max_output_tokens": 1200,
    "store": False,
}

if __name__ == "__main__":
    r, dt = post("https://api.openai.com/v1/responses", REQ, timeout=45)
    redacted = json.loads(json.dumps(REQ))
    redacted["input"][1]["content"][1]["image_url"] = "data:image/jpeg;base64,<BASE64_JPEG>"
    open(os.path.join(HERE, "final_request.json"), "w").write(json.dumps(redacted, indent=2))
    open(os.path.join(HERE, "final_response.json"), "w").write(json.dumps(r, indent=2))
    print(f"### FINAL latency={dt:.2f}s status={r['status']} usage={json.dumps(r['usage'])}")
    print(json.dumps(json.loads([o for o in r['output'] if o['type']=='message'][0]['content'][0]['text']), indent=2))

    # minimal-effort parallel-12 latency
    for eff in ("minimal",):
        t0 = time.time()
        with ThreadPoolExecutor(12) as ex:
            res = list(ex.map(lambda o: one(o, "gpt-5-mini", eff), OBJS))
        print(f"[PARALLEL-12 gpt-5-mini effort={eff}] wall={time.time()-t0:.2f}s "
              f"in={sum(x[2]['input_tokens'] for x in res)} out={sum(x[2]['output_tokens'] for x in res)}")

    # newer model sanity check
    for m in ("gpt-5.4-mini", "gpt-5-nano"):
        try:
            p, dt2, u = one(OBJS[0], m, "low")
            print(f"[{m}] {dt2:.2f}s mass={p['mass_kg_estimate']} range=({p['mass_kg_min']},{p['mass_kg_max']}) type={p['object_type']} conf={p['confidence']}")
        except urllib.error.HTTPError as e:
            print(f"[{m}] FAILED {e.code} {e.read().decode()[:200]}")
