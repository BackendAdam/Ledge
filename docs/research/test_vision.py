#!/usr/bin/env python3
"""Ledge object-property vision test against OpenAI. Real calls, real image."""
import base64, json, os, sys, time, urllib.request

KEY = open("/Users/adam/Documents/Projects/Ledge/.secrets/openai_key").read().strip()
HERE = os.path.dirname(os.path.abspath(__file__))

def b64(p):
    return base64.b64encode(open(p, "rb").read()).decode()

OBJECT_SCHEMA = {
    "type": "object",
    "additionalProperties": False,
    "required": [
        "object_id", "object_type", "material_primary", "material_secondary",
        "mass_kg_estimate", "mass_kg_min", "mass_kg_max",
        "center_of_mass_height_fraction", "mounting", "fragility",
        "contains_glass", "contents_can_fall_out", "tip_over_risk",
        "confidence", "notes",
    ],
    "properties": {
        "object_id": {"type": "string", "description": "Echo of the id given in the prompt."},
        "object_type": {"type": "string", "description": "Specific everyday name, e.g. 'tall open bookshelf', 'chest of drawers', 'flat-screen TV on stand'."},
        "material_primary": {"type": "string", "enum": [
            "solid_wood", "engineered_wood", "metal", "plastic", "glass",
            "upholstered_fabric", "leather", "stone_or_ceramic", "composite", "unknown"]},
        "material_secondary": {"type": "array", "items": {"type": "string", "enum": [
            "solid_wood", "engineered_wood", "metal", "plastic", "glass",
            "upholstered_fabric", "leather", "stone_or_ceramic", "composite", "none"]}},
        "mass_kg_estimate": {"type": "number", "description": "Best point estimate of total mass in kg INCLUDING typical contents."},
        "mass_kg_min": {"type": "number", "description": "Low end of a plausible range in kg."},
        "mass_kg_max": {"type": "number", "description": "High end of a plausible range in kg."},
        "center_of_mass_height_fraction": {"type": "number", "description": "Height of centre of mass as a fraction of object height, 0.0 (floor) to 1.0 (top). Typical: 0.5 uniform, 0.35 bottom-heavy dresser, 0.6+ top-heavy loaded shelf."},
        "mounting": {"type": "string", "enum": [
            "freestanding_floor", "wall_mounted", "on_top_of_furniture",
            "ceiling_suspended", "built_in_fixed", "countertop", "unknown"]},
        "fragility": {"type": "string", "enum": ["robust", "moderate", "fragile", "very_fragile"]},
        "contains_glass": {"type": "boolean"},
        "contents_can_fall_out": {"type": "boolean", "description": "True if open shelves / unlatched drawers / loose items on top can spill during shaking."},
        "tip_over_risk": {"type": "string", "enum": ["low", "medium", "high"]},
        "confidence": {"type": "number", "description": "0.0-1.0 confidence in the overall classification."},
        "notes": {"type": "string", "description": "<=140 chars, what drove the estimate."},
    },
}

BATCH_SCHEMA = {
    "type": "object",
    "additionalProperties": False,
    "required": ["objects"],
    "properties": {"objects": {"type": "array", "items": OBJECT_SCHEMA}},
}

SYSTEM = (
    "You are a physical-properties estimator for a home earthquake/child safety app. "
    "For each object you are given: a cropped photo, the RoomPlan category the device assigned, "
    "and exact 3D dimensions in metres (width x depth x height) measured by LiDAR. "
    "The dimensions are ground truth - trust them over your visual size impression. "
    "Estimate mass from plausible material density and construction for the observed volume, "
    "including typical contents (books on shelves, clothes in a dresser). "
    "Prefer the specific real-world product archetype the photo most resembles. "
    "If the photo is ambiguous, lower `confidence` and widen the mass range rather than guessing narrowly. "
    "Answer only with the JSON object required by the schema."
)

def post(url, body, timeout=60):
    req = urllib.request.Request(
        url, data=json.dumps(body).encode(),
        headers={"Authorization": f"Bearer {KEY}", "Content-Type": "application/json"})
    t0 = time.time()
    with urllib.request.urlopen(req, timeout=timeout) as r:
        return json.loads(r.read()), time.time() - t0

def responses_body(model, content, schema, name, effort="low"):
    b = {
        "model": model,
        "input": [
            {"role": "system", "content": [{"type": "input_text", "text": SYSTEM}]},
            {"role": "user", "content": content},
        ],
        "text": {"format": {"type": "json_schema", "name": name, "strict": True, "schema": schema}},
        "max_output_tokens": 4000,
    }
    if model.startswith(("gpt-5", "o3", "o4")):
        b["reasoning"] = {"effort": effort}
    return b

def item(obj_id, cat, dims, img, detail="low"):
    w, d, h = dims
    return [
        {"type": "input_text", "text": f"id={obj_id} | roomplan_category={cat} | dimensions_m: width={w} depth={d} height={h} (volume={w*d*h:.3f} m^3)"},
        {"type": "input_image", "image_url": f"data:image/jpeg;base64,{b64(img)}", "detail": detail},
    ]

def extract(resp):
    for o in resp["output"]:
        if o["type"] == "message":
            return json.loads(o["content"][0]["text"])
    return None

def run(tag, model, content, schema, name, effort="low"):
    body = responses_body(model, content, schema, name, effort)
    try:
        resp, dt = post("https://api.openai.com/v1/responses", body)
    except urllib.error.HTTPError as e:
        print(f"### {tag} FAILED {e.code}: {e.read().decode()[:800]}\n")
        return None
    u = resp["usage"]
    print(f"### {tag} model={model} effort={effort} latency={dt:.2f}s "
          f"in={u['input_tokens']} out={u['output_tokens']} "
          f"reasoning={u.get('output_tokens_details',{}).get('reasoning_tokens')} status={resp['status']}")
    parsed = extract(resp)
    print(json.dumps(parsed, indent=2))
    print()
    return parsed, dt, u

if __name__ == "__main__":
    shelf = os.path.join(HERE, "crop_bookshelf.jpg")
    left = os.path.join(HERE, "crop_left.jpg")
    room = os.path.join(HERE, "shelf.jpg")

    # 1. single object, gpt-5-mini
    run("T1 single/gpt-5-mini/low-detail", "gpt-5-mini",
        item("obj_1", "storage", (0.8, 0.28, 2.02), shelf), OBJECT_SCHEMA, "object_properties")

    # 2. same, high detail image
    run("T2 single/gpt-5-mini/high-detail", "gpt-5-mini",
        item("obj_1", "storage", (0.8, 0.28, 2.02), shelf, detail="high"), OBJECT_SCHEMA, "object_properties")

    # 3. batch of 3 in one request
    content = []
    content += item("obj_1", "storage", (0.8, 0.28, 2.02), shelf)
    content += item("obj_2", "storage", (0.9, 0.30, 2.10), left)
    content += item("obj_3", "table", (1.2, 0.8, 0.74), room)
    content.append({"type": "input_text", "text": "Return one entry per id, in order: obj_1, obj_2, obj_3."})
    run("T3 batch-3/gpt-5-mini", "gpt-5-mini", content, BATCH_SCHEMA, "object_properties_batch")

    # 4. gpt-4o comparison via chat/completions
    body = {
        "model": "gpt-4o",
        "messages": [
            {"role": "system", "content": SYSTEM},
            {"role": "user", "content": [
                {"type": "text", "text": "id=obj_1 | roomplan_category=storage | dimensions_m: width=0.8 depth=0.28 height=2.02"},
                {"type": "image_url", "image_url": {"url": f"data:image/jpeg;base64,{b64(shelf)}", "detail": "low"}},
            ]},
        ],
        "response_format": {"type": "json_schema", "json_schema": {
            "name": "object_properties", "strict": True, "schema": OBJECT_SCHEMA}},
    }
    try:
        resp, dt = post("https://api.openai.com/v1/chat/completions", body)
        print(f"### T4 chat/completions gpt-4o latency={dt:.2f}s usage={resp['usage']}")
        print(json.dumps(json.loads(resp["choices"][0]["message"]["content"]), indent=2), "\n")
    except urllib.error.HTTPError as e:
        print("### T4 FAILED", e.code, e.read().decode()[:800])
