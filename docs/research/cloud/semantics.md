# Semantics: finding and understanding objects in a cloud-reconstructed room

Scope: given a video (plus, ideally, metric camera poses) and a reconstructed 3D scene on a GPU
server, produce for every piece of furniture an **oriented 3D box in metres**, an **object type**, a
**material**, and a **mass estimate** — the four things RoomPlan + `Core/Understanding` supply today.

Companion documents in `docs/research/cloud/` cover reconstruction, infrastructure and physics. This
one covers only the semantic layer: detection, segmentation, 2D→3D lifting, and property estimation.

---

## 0. Epistemic status — read this before quoting anything below

**What I actually did.** I read the Ledge Swift source directly. I fetched the GaussianProperty
repository's complete file tree and source files via the GitHub API and `raw.githubusercontent.com`.
I fetched the SAM License text verbatim. I read paper abstracts, HTML full texts, and extracted
text from two PDFs (MaskClustering, ConceptGraphs) for algorithm details and hyperparameters.

**What I did not do.** I ran no models. I measured no latency, no VRAM, and no accuracy. I did not
test SAM 3 on a single frame of an actual room. **Nothing in this document is a measurement of this
pipeline on this app's data.** Where I give a number it is either (a) quoted from a paper or a
licence file, (b) read out of the Ledge source, or (c) an arithmetic projection from (a) or (b),
labelled as such.

| Claim | Status |
|---|---|
| The contents of `Core/Understanding` and `Core/Physics` described in §1 | **Verified** — read from source in this session |
| GaussianProperty's repo contains 9 Python files, no 3DGS, no voting, no density table, no LICENSE | **Verified** — file tree and file contents fetched in this session |
| SAM License grants royalty-free commercial use with no MAU cap | **Verified** — full licence text fetched and read |
| SpatialLM's point encoder is CC-BY-NC-4.0 | **Verified** — quoted from the HF model card |
| SAM 3 = 30 ms/image on an H200; SA-Co/Gold cgF1 54.1; LVIS mask AP 48.5 | **Read, not measured** — from the paper |
| SAM 3 ≈ 848 M / 0.9 B params, ~3.4 GB on disk | **Read** — 0.9 B from the HF model card; 848 M and 3.4 GB from a third-party blog. Treat as approximate |
| SAM 3 VRAM ≈ 10–12 GB idle, 18–22 GB at batch 16 | **Weak** — from a vendor blog, not a primary source. **Must be measured before sizing a VM** |
| The lifting algorithm in §3 | **Synthesised** from ConceptGraphs + MaskClustering + standard computational geometry. The *components* are published and cited; the *combination* is my design and has never been run |
| Cost projections in §5.4 | **Arithmetic** from published token prices. Not a bill |
| Anchoring base rate 27% (US) / 37.1% (Japan) | **Read** — survey figures, cited in §6 |

**Confidence in the overall recommendation: high on architecture, medium on the detection layer,
low on any specific accuracy number.** The architecture recommendation (SAM 3 concept prompts →
3D fusion → gravity-aligned OBB → existing clamped classifier) is well supported. The claim that it
will hit any particular box-accuracy target is not supported by anything I did, and the closest
published proxy (SpatialLM 1.1: F1@0.5 IoU = 52.6 on 3D object detection from point clouds) suggests
the honest expectation is "roughly half the objects get a box you'd defend at 50% IoU."

---

## 1. The contract this layer must satisfy — from the code, not from imagination

This section is the most load-bearing in the document, because it changes what is worth building.
Everything here was read out of the Swift source.

### 1.1 What the downstream physics actually consumes

`RawObject` → `CapturedRoomConverter` → `ScannedObject`, and then:

| Field | Consumed by | Sensitivity |
|---|---|---|
| `Extents` (w, d, h in metres) | `slenderness` → rocking-block tipping threshold; `volume` → mass | **Extreme.** Established in `camera-scan-paper.md` §3: a 15% linear error is a 52% mass error *and* a 15% slenderness error, compounding in the same direction |
| `baseHeightAboveFloor` | `GeometryPrior.resolveMounting` | **Extreme and discontinuous.** Thresholds at 0.05 m and 0.40 m. A 6 cm error flips `freestanding` → `wallMounted`, which changes the failure mode from tipping to fixing pull-out |
| `depth` | `resolveMounting` (`wallMountedMaximumDepth = 0.25`), `storageShortlist` (wardrobe/bookcase split at 0.45–0.50 m) | **Extreme.** The 0.05 m band between "bookcase" (ρ = 200 kg/m³) and "wardrobe" (ρ = 110) is decided by one number |
| `distanceToNearestWall` | `resolveMounting` (`wallProximity = 0.15`) | High |
| `ObjectType` | `densityPrior`, `massRange`, `footing`, `centreOfMassFraction`, `breakage` | High, but **bounded** — the clamp in `ObjectClassifier.mergeMass` makes a wrong type produce a wrong-but-plausible mass, never an absurd one |
| `Mounting` / `isAnchored` | whether the object is simulated at all | **Extreme and binary.** §6 |
| `MaterialClass` | **nothing in the physics** | See §1.2 |

### 1.2 The finding that reframes the material question

I grepped for every downstream use of `ClassificationResult.material`. **There is none in
`Core/Physics`, `Core/Seismic`, `Core/Risk` or `Core/Advice`.** The only `material:` references
outside `Core/Understanding` are a SwiftUI button style and a RealityKit `PhysicsMaterialResource`
that is constructed from friction, not from `MaterialClass`.

Friction — the thing a "material" ought to determine — comes from a different pair entirely:

```
FrictionDatabase.coefficient(footing: Footing, on: FloorSurface) -> FrictionPair
        ▲                                    ▲
        │                                    └── room-level, user-settable (RoomModel.building.floorSurface)
        └── ObjectType.footing, a hard-coded catalogue lookup (ObjectCatalog.swift:431)
```

The spread in that table is enormous and it is entirely in `Footing` × `FloorSurface`, never in
`MaterialClass`:

| Footing | μs on hardwood | μs on carpet |
|---|---|---|
| PTFE glide | **0.15** | 0.45 |
| Felt pad | 0.22 | 0.55 |
| Plastic glide | 0.30 | 0.65 |
| Wood | 0.35 | 0.70 |
| Rubber | **0.85** | 0.90 |
| Castor | (effectively frictionless in translation) | — |

**PTFE glides on hardwood vs rubber feet on carpet is a 6× swing in static friction.** Whether the
cabinet is "engineered wood" or "solid wood" is a 0× swing. A cloud VLM pass that improves
`MaterialClass` improves the object-detail copy. A cloud VLM pass that determines *footing* and
*floor surface* changes the verdict.

This is the single most actionable conclusion in this document, and it costs nothing to act on: it
is a change to a JSON schema and a prompt, not a change to an architecture.

### 1.3 The vocabulary we already own

`ObjectType` has **52 cases**. `ObjectTypeMatcher.keywords(for:)` already contains **176 English noun
phrases** mapped onto them ("bookcase", "chest of drawers", "tallboy", "china hutch", "cheval
mirror", …). That list was written to parse free-text VLM output. It is, without a single edit, a
ready-made **concept-prompt list for SAM 3**. This is a large amount of free work already done.

---

## 2. SAM 3 / SAM 3.1

### 2.1 What it actually is

| Field | Value |
|---|---|
| Title | *SAM 3: Segment Anything with Concepts* |
| arXiv | 2511.16719 (submitted 20 Nov 2025; v2 28 Mar 2026) |
| Code | https://github.com/facebookresearch/sam3 |
| Weights | https://huggingface.co/facebook/sam3 and `facebook/sam3.1` — **gated**; you must accept terms and share contact info, then authenticate with an HF token to download |
| Licence | **SAM License**, dated 19 Nov 2025 (see §2.3) |
| Size | 0.9 B params (HF model card). ~848 M / ~3.4 GB on disk per third-party reporting — approximate |
| Task | **Promptable Concept Segmentation (PCS)**: given a short noun phrase and/or image exemplars, return masks *and stable identities* for **every** matching instance in an image or video |
| Architecture | Shared Perception Encoder backbone → DETR-style detector conditioned on text/geometry/exemplars, plus a SAM 2-lineage memory-based video tracker. A **presence head** decouples "is this concept here at all" from "where is it", which is what makes hard negatives work |
| SAM 3.1 (27 Mar 2026) | *Object Multiplex*: shared-memory joint multi-object tracking. **~7× faster at 128 objects on a single H100**; +2.1 cgF1 on YT-Temporal-1B; MOSEv2 78.4 → 79.6 J&F. Strictly better; use 3.1 |

### 2.2 Reported accuracy (read from the paper, not measured)

| Benchmark | SAM 3 | Best baseline |
|---|---|---|
| SA-Co/Gold, cgF1 | **54.1** | OWLv2* 24.6 · DINO-X 21.3 · OWLv2 17.3 · APE-D* 16.4 · Gemini 2.5 13.0 · LLMDet-L 6.5 · GroundingDINO-T 3.3 |
| SA-Co/Gold vs human | **74%** of estimated human performance (72.8 cgF1) | — |
| LVIS zero-shot mask AP | **48.5** | DINO-X 38.5 |
| COCO AP / COCO-O APo | 56.4 / 55.7 | — |
| Latency | 30 ms for one image with 100+ detected objects, **on an H200**. Video "near real-time for ~5 concurrent objects" (SAM 3.1 improves this dramatically) | — |

The GroundingDINO-T number (3.3) deserves a caveat: SA-Co is deliberately built with hard negatives
and a 270 K-concept vocabulary, which is adversarial to a detector that was never trained to say "no".
Do not read it as "Grounding DINO is 16× worse at finding sofas". It is not. But the *ranking* is
robust and the LVIS mask-AP gap (48.5 vs 38.5) is on a conventional benchmark.

**The paper reports no indoor/furniture breakdown.** There is no published number for "how well does
SAM 3 segment a wardrobe from a handheld phone sweep". That is the number we need and it does not
exist. §8 makes measuring it the first experiment.

### 2.3 Licence — the good news, stated precisely

I fetched the licence text. The operative grant:

> "You are granted a non-exclusive, worldwide, non-transferable and royalty-free limited license
> under Meta's intellectual property or other rights owned by Meta embodied in the SAM Materials to
> use, reproduce, distribute, copy, create derivative works of, and make modifications to the SAM
> Materials."

What is **absent**, and matters:

- **No non-commercial clause.** Commercial use is permitted.
- **No monthly-active-user threshold.** (Contrast Llama's 700 M MAU clause.)
- **No "Built with SAM" branding requirement.** Attribution is required only "if you submit for
  publication the results of research you perform on" the materials.
- **No acceptable-use policy** beyond trade controls, ITAR, weapons, espionage, and no
  reverse-engineering. A domestic earthquake-safety app is nowhere near any of these.

What to actually flag to a lawyer:

1. **It is not OSI open source.** SAM 1 and SAM 2 were Apache-2.0; SAM 3 is not. This is a
   deliberate step back by Meta.
2. **§8 lets Meta unilaterally modify the agreement**, effective immediately, with continued use
   constituting acceptance. Pin a checkpoint, archive the licence text alongside it, and record the
   date.
3. **Patent-retaliation clause (§5b):** suing Meta over IP terminates the licence.
4. **Redistribution carries the agreement.** If the model weights ever end up inside a distributed
   artefact (they will not — this is server-side), the licence must travel with them.
5. **The checkpoint repo is gated.** Downloading requires accepting terms under a named account and
   an HF token. That token becomes a **deployment secret** and a **build-time dependency**: an Azure
   VM image or container build that pulls from HF at boot will fail if the token rotates. Bake the
   weights into a container image or an Azure Blob container you control, not a runtime HF pull.

**Verdict: usable. Not a blocker. Get it read, pin it, and archive it.**

### 2.4 Comparison against the alternatives

| Model | Licence | Open vocab | Masks | Video IDs | Fit for this job |
|---|---|---|---|---|---|
| **SAM 3.1** | SAM License (commercial OK, gated) | Yes, noun phrases + exemplars | Yes | Yes | **Recommended.** Only model that does open-vocab *and* instance masks *and* identities in one pass, at SOTA |
| SAM 2.1 | **Apache-2.0** | **No** — needs points/boxes/masks | Yes | Yes | Excellent tracker, zero semantics. Only viable paired with a separate detector. Its "everything mode" (SAM 1 lineage) over-segments into *parts*, which is exactly the wrong granularity for furniture |
| Grounding DINO (v1, open) | Apache-2.0 | Yes | **Boxes only** | No | Needs SAM to make masks; then you have two models and worse accuracy than one. Repo untouched since Aug 2024 |
| Grounding DINO 1.5/1.6 Pro, DINO-X | **API-only**, commercial licence from IDEA/DeepDataSpace | Yes | 1.6 Pro: boxes; DINO-X: masks | No | Genuinely strong (GD-1.6 Pro: 57.7 AP LVIS-minival). But per-call pricing on top of our own GPU, an external dependency in the critical path, and every frame of a customer's home leaves our infrastructure. **Rejected on privacy and architecture, not on quality** |
| OWLv2 | Apache-2.0 (google-research/scenic) | Yes | Boxes only | No | The strongest *permissively licensed* open-vocab detector, and the best baseline on SA-Co (24.6 cgF1) — which is less than half of SAM 3. Keep as the licence-escape-hatch fallback |
| YOLO-World | **GPL-3.0** | Yes | Boxes only | No | Copyleft. Server-side use is arguably fine, but it is a needless conversation |
| YOLOE / YOLO26 (Ultralytics) | **AGPL-3.0** | Yes | Yes | No | AGPL over a network service is exactly the case AGPL was written for. **Rejected on licence** unless a commercial Ultralytics licence is bought |
| RF-DETR-Seg (Roboflow) | Apache-2.0 for the base family; PML-1.0 for XL/2XL "Plus" | Closed-set, designed for **fine-tuning** | Yes | No | Interesting later: if we ever label a few thousand rooms, a fine-tuned RF-DETR-Seg-Nano would be far cheaper per frame than SAM 3. Not a day-one choice — we have no labels |
| SpatialLM 1.1 | **Point encoder weights are CC-BY-NC-4.0** | 59 fixed categories | — (emits OBBs directly) | — | **Commercially blocked.** See §4.2 |
| Cubify Anything (CuTR) | Apple Sample Code License | ~CA-1M categories | Emits 3D OBBs directly | No | See §4.2 — worth it as a *cross-check*, not the primary |

### 2.5 How to prompt it, and the cost question that decides the design

PCS needs a noun list. Two ways to get one:

**(a) Fixed vocabulary.** Feed all 176 phrases from `ObjectTypeMatcher.keywords`. Deterministic,
offline, zero extra dependencies, and the presence head is *designed* to reject absent concepts. But
the decoder runs once per concept.

**(b) Two-stage: propose, then segment.** One cheap pass per keyframe to list which nouns are present
(a VLM call, or RAM++ image tagging), union them across the room, then prompt SAM 3 with only the
~10–20 nouns actually present. This is exactly the ConceptGraphs-Detector pattern (RAM → Grounding
DINO), and it is what the ConceptGraphs authors chose.

The cost difference, **as arithmetic, not as a measurement**: at 60 keyframes,

- (a) 176 × 60 = 10,560 detector passes
- (b) 15 × 60 = 900 detector passes

If the marginal cost of an extra concept on an already-encoded image were the full 30 ms, (a) is
5.3 minutes of H200 time per room and (b) is 27 seconds. **That is the difference between viable
and not, and it hinges on a number nobody has measured for us.**

The architecture says the backbone runs once per image and text enters only via cross-attention in
the fusion encoder and DETR decoder, so the marginal concept *should* be much cheaper than 30 ms —
and third-party work reports stacking N class prompts along the batch axis for a single forward pass
(one report claims 2.1× at 3 classes from backbone reuse alone). **But the stock HuggingFace
`Sam3Processor` pairs images and texts 1:1** (`processor(images=[im1, im2], text=["ear", "dial"])`),
so getting N concepts on one image through that API means repeating the image in the batch, which
re-runs the backbone N times. Whether the native `facebookresearch/sam3` predictor exposes
embedding reuse is **unverified and is experiment #1 in §8**.

**Recommendation: build (b), and structure the code so (a) is a config flag.** (b) is cheap under
either answer. If the measurement comes back favourable, (a) is strictly more thorough and you can
switch with one line. Note that a fixed vocabulary also gives you *reproducibility*, which matters
for a safety app: the same video must produce the same report.

### 2.6 Do we need the video tracker?

**No, and I recommend not using it as the primary association mechanism.** We have metric camera
poses. Association in 3D (§3) is strictly more robust than association in 2D:

- It survives an object leaving frame and coming back from a different angle — the normal case in a
  room sweep, and the case where a 2D tracker's memory decays.
- It survives full occlusion behind another object.
- We need the fused 3D point set *anyway*, to fit the box. A 2D track that doesn't produce 3D points
  is half a solution.

Run SAM 3 in **image PCS mode on selected keyframes** and fuse geometrically. Keep the video tracker
as a fallback: if 3D fusion proves fragile on real data (most likely on two identical nightstands
either side of a bed), the tracker's identity output becomes a strong extra association cue, and
SAM 3.1's Object Multiplex makes many-object tracking cheap enough to add.

---

## 3. Lifting 2D masks to 3D oriented boxes

This is the part of the pipeline nobody hands you. Below is a complete algorithm. **It is
synthesised** — the components are published (cited inline) but the combination is my design and has
never been executed. Hyperparameters marked ⚑ are transplanted from published work; the rest are
starting values that must be tuned against real rooms.

### 3.0 Inputs

| Input | Source | Note |
|---|---|---|
| Keyframes `I₁…I_F`, `F ≈ 40–80` | selected from the video for coverage, not every frame | 60 s at 30 fps is 1800 frames; you want ~60 |
| Metric poses `T_wc^i`, intrinsics `K` | ARKit VIO on device (metric — see `camera-scan-arkit.md`), or SfM refined server-side | If the video was uploaded rather than captured in-app, there are no ARKit poses and **scale must come from somewhere else**. That is the reconstruction document's problem, but this layer inherits it |
| Gravity `u` (unit up) and floor plane | ARKit, or RANSAC on the fused cloud | Gravity alignment is what makes the OBB problem 1-DoF instead of 3-DoF. Do not skip it |
| Per-keyframe depth `D_i` | **Render it from the trained gsplat scene at the keyframe pose** | See §3.1 — this is a real advantage of doing semantics *after* reconstruction |
| Per-keyframe instance masks + concept labels + scores | SAM 3.1 PCS | |
| A global scene point cloud `P` | Gaussian centres, or a TSDF fusion | MaskClustering-style consensus needs a shared index space |

### 3.1 Stage A — mask → metric point set

For each mask `m` in keyframe `i`:

1. **Erode the mask by ~3 px.** Silhouette bleed is the dominant error mode in this whole pipeline:
   a mask that is one pixel too wide at the object's edge back-projects onto the *wall behind it*,
   putting points metres away from the object. Erosion is the cheapest 80% fix.
2. **Back-project.** `p_cam = D_i(u,v) · K⁻¹[u,v,1]ᵀ`, `p_world = T_wc^i · p_cam`.
3. **Use splat-rendered depth, not monocular depth.** Rendering depth from the already-trained
   Gaussian scene at the exact keyframe pose gives depth that is *multi-view consistent by
   construction*, because it came from a single optimised scene. Monocular depth is consistent with
   nothing, including itself between frames. Reject any pixel whose rendered alpha/accumulated
   opacity is below ~0.5: that is a region the reconstruction never resolved, and its depth is
   fiction.
4. **Reject depth outliers within the mask.** Compute the median depth `d̃` and the median absolute
   deviation; drop points with `|d − d̃| > 3·MAD + 0.10 m`. This catches the residual bleed that
   erosion missed and the "mask includes a sliver of floor" case.
5. **Voxel downsample at 2.5 cm.** ⚑ (ConceptGraphs' value.)
6. **DBSCAN**, `eps = 5 cm`, `minPts = 10`; keep the largest cluster. ⚑ (ConceptGraphs denoises this
   way; MaskClustering uses DBSCAN in post-processing per OVIR-3D.)
7. **Discard the mask** if fewer than 50 points survive, or its SAM 3 score is below threshold
   (start at 0.5, the HF `post_process_instance_segmentation` default).
8. **Snap to the global cloud.** Ball-query `P` at radius 3 cm ⚑ (MaskClustering's value) and record
   the *indices* hit. Working in a shared index space is what makes §3.2's set operations cheap.

Output per mask: an index set `S(m) ⊂ P`, a concept label, a score, and the source keyframe.

### 3.2 Stage B — associate masks across views into objects

Two published options. **Start with the cheap one; the expensive one is the escalation path.**

#### B1 (recommended first): label-gated greedy 3D association

Because SAM 3 gives **object-level masks that already carry a concept label**, the association
problem is far easier than the one ConceptGraphs and MaskClustering solve (they consume
*class-agnostic, part-level* masks from SAM/CropFormer, which over-segment badly). Exploit that.

Following ConceptGraphs (formulas verbatim from the paper):

- Geometric similarity `φ_geo(i,j) = nnratio(p_i, p_j)` — the proportion of points in the new
  detection's cloud having a nearest neighbour in the mapped object's cloud within `δ_nn = 2.5 cm`. ⚑
- Semantic similarity `φ_sem(i,j) = (fᵢᵀ f_j)/2 + 1/2` — normalised cosine of unit CLIP/DINO
  descriptors. **Replace this** with a label term: `φ_lab = 1` if the concept labels are identical,
  `0.5` if they map to the same `ObjectType` via `ObjectTypeMatcher`, `0` otherwise.
- Total `φ = φ_geo + φ_lab`; greedy assignment to the highest-scoring existing object; instantiate a
  new object if the best `φ < δ_sim = 1.1`. ⚑ (ConceptGraphs measured greedy assignment as faster
  than and essentially equivalent to Hungarian.)
- Fusion: union the index sets; running-mean the descriptor,
  `f_o ← (n_o f_o + f_new)/(n_o + 1)`. ⚑

**The known failure case is two identical adjacent instances** — two nightstands flanking a bed, four
matching dining chairs. Same label, high geometric proximity, and greedy association will happily
merge them into one 2 m-wide "nightstand". Detect it: after association, run DBSCAN on each object's
fused cloud at `eps = 15 cm` and split any object that yields multiple clusters each above the
minimum point count. This one check is worth more than any amount of tuning.

#### B2 (escalation): MaskClustering view consensus

Training-free, global rather than incremental, and explicitly built to fix the over/under-segmentation
that B1 will hit. Formulas and thresholds are quoted from the paper:

- Mask `m_{t',i}` is **visible** at frame `t` if at least `τ_vis = 0.3` of its points are in `P_t`.
  `F(m)` = the set of frames where `m` is visible.
- `P_i ⊏ P_j` ("approximately contained") if at least `τ_contain = 0.8` of `P_i`'s points lie in `P_j`.
- `M(m_{t',i}) = { m_{t,k} : t ∈ F(m_{t',i}) and P^t_{t',i} ⊏ P_{t,k} }` — the masks that contain it.
- **View consensus rate**, computed as pure set intersection:
  `c(m_a, m_b) = |M(m_a) ∩ M(m_b)| / |F(m_a) ∩ F(m_b)|`
- Connect an edge when `c ≥ τ_rate = 0.9`.
- **Under-segmentation filter:** if the fraction of frames where a mask's point-cloud mask-ID
  distribution is *diverse* (i.e. it straddles several instances) exceeds `τ_filter = 0.2`, drop the
  mask from the graph and from every `M(·)` and `F(·)`.
- **Iterative clustering:** in iteration `k`, disconnect edges with fewer than `n_k` observers, take
  connected components, merge them into new nodes, approximate `F(m_new) = ⋃F(mᵢ)` and
  `M(m_new) = ⋃M(mᵢ)`, repeat. The observer threshold `n_k` decreases across iterations from the
  top 5% to the top 95% of observer counts, so well-observed objects merge first and small objects
  visible in few frames are not lost.

Reported (paper, zero-shot, class-agnostic AP / AP50 / AP25): ScanNet++ **27.9 / 42.8 / 54.7** vs
OVIR-3D 19.4 / 34.1 / 46.5; MatterPort3D **9.1 / 19.5 / 35.3** vs OVIR-3D 5.9 / 13.9 / 24.6.

Read those numbers soberly. **A class-agnostic AP of 27.9 on the best case is what state of the art
looks like at this task.** It is a research result on curated scans, not a promise about a phone
video of somebody's bedroom. Plan for a substantial miss rate and make the product honest about it —
which is the same conclusion `camera-scan-paper.md` §8.1 reached about coverage.

### 3.3 Stage C — gravity-aligned oriented bounding box

With gravity known, an OBB has **one** rotational degree of freedom (yaw). This makes the problem
exactly solvable rather than approximately optimised — do not reach for PCA, which will happily tilt
the box, and do not reach for a learned box regressor.

```
INPUT   P_o  : fused metric point cloud for object o
        u    : unit gravity-up vector
        W    : set of wall planes (normal, offset), from the reconstruction layer
OUTPUT  centre (3), yaw (1), extents (w, d, h)

1.  Basis. Pick e1 ⟂ u arbitrarily; e2 = u × e1. Project every point:
        (x, y) = (p·e1, p·e2),   z = p·u

2.  Robustify the plan view. Drop the 2% of points furthest from the 2D
    median (a single stray point inflates a minimum-area rectangle without
    bound). Optionally re-run DBSCAN in 2D and keep the dominant cluster.

3.  Convex hull of the surviving (x, y) — Andrew's monotone chain, O(n log n).

4.  Minimum-area enclosing rectangle by rotating calipers, O(h).
    Justification: Freeman & Shapira (1975) — the minimum-area rectangle
    enclosing a convex polygon has a side collinear with one of its edges.
    So: for each hull edge, rotate to axis-align it, take the axis-aligned
    bounding box, keep the smallest area. Yaw θ = that edge's direction.

5.  Wall snap. If |θ − θ_wall| < 10° for any wall in W (modulo 90°), set
    θ = θ_wall. Domestic furniture is overwhelmingly wall-parallel, the
    residual yaw noise from a partial point cloud is larger than 10°, and
    snapping is what makes the rendered room look right rather than drunk.
    Record that the snap fired.

6.  Vertical extent.
        z_max = 98th percentile of z          (99th if coverage is poor)
        z_min = §3.4
    Guard: a 98th percentile on a *complete* object clips ~2 cm off the top.
    Prefer max(z) when the point count is high and the top surface was
    directly observed from above; percentile only when it was not.

7.  Centre = (rect centre in-plane, (z_min + z_max)/2 along u).
    Extents = (rect width, rect depth, z_max − z_min).
    Assign width/depth to Ledge's w/d convention by the wall-facing rule:
    the axis more nearly parallel to the nearest wall is `width`.
```

**Why not just take the axis-aligned box in room coordinates?** Because `slenderness` uses
`governingHalfWidth`, and an axis-aligned box around a 30°-rotated bookcase over-reports both
horizontal dimensions — which under-reports slenderness and *under-reports the hazard*. Wrong in the
dangerous direction.

### 3.4 Stage D — ground contact, by RANSAC and by pessimism

`baseHeightAboveFloor` has step-function thresholds at 0.05 m and 0.40 m, so this number decides
`Mounting`. It deserves its own algorithm.

1. **Fit the floor once, globally.** RANSAC plane fit over the whole scene cloud, constrained to
   `|n · u| > 0.98`, inlier distance 2 cm, taking the lowest large plane. This is far more stable
   than fitting per object.
2. **Per object, take the bottom decile of `z`.** If it contains > 20 points and their spread is
   < 3 cm, `z_min` = their 10th percentile. That is a real, observed contact.
3. **If not** — the base is occluded, which is the *normal* case for anything behind a sofa — do not
   average across views. Take the **minimum** robustly observed `z` over all frames, because an
   average over frames that could not see the base is biased upward, and upward bias means the object
   floats, and a floating object gets classified as wall-mounted, and a wall-mounted bookcase is
   never flagged as a tip-over hazard. **Bias toward the floor.**
4. **Support hierarchy.** For each pair (A, B), if A's plan-view rectangle overlaps B's by > 50% of
   A's area and `A.z_min ≈ B.z_max ± 5 cm`, then A sits on B: set `hasHostBelow = true` and
   `supportHeight = B.z_max`. This reproduces `ClassificationRequest.hasHostBelow`, which
   `GeometryPrior` already depends on.
5. **If step 2 failed and step 4 found no host, set `z_min` to the floor and lower the confidence.**
   Say so in the provenance. Do not invent a gap.

### 3.5 Stage E — occlusion and partial views, handled honestly

The single most damaging silent failure in this pipeline: an object seen from one side only gets a
tight box whose *depth is the depth of the visible shell*, not of the object. A wardrobe seen only
frontally becomes 0.15 m deep. `GeometryPrior.storageShortlist` then classifies it as a bookcase
(depth < 0.45), which changes its density prior from 110 to 200 kg/m³ and its mass by ~4×.

**Do not let a tight fit on a partial observation pass as a measurement.**

1. **Track azimuth coverage.** For each object, bucket every contributing camera into one of 8
   45°-sectors of azimuth around the object's centre. Record `sectors_seen`.
2. **Track face observability.** For each of the OBB's 4 vertical faces, was it ever front-facing
   (face normal · view direction < 0) in a frame contributing points? Record the count.
3. **Under-determined axis rule.** If `sectors_seen` spans < 90°, the axis perpendicular to the mean
   view direction is measured but the axis *along* it is not. Replace the unobserved extent with the
   catalogue's typical value for the shortlisted `ObjectType`, and set a
   `dimensionalUncertainty`-class flag.
4. **Feed it into the existing uncertainty machinery.** `camera-scan-paper.md` §8.1 already
   establishes that the app models ±25% friction and ±30% mass through a Monte Carlo / interval
   pass. A partially-observed object should contribute a **wider** linear-dimension interval than a
   fully-observed one — a third input to the same machinery, not a special case. An object seen from
   one sector should carry perhaps ±25% linear (≈ ±95% mass); one seen from four sectors, ±5%.
5. **Surface it.** The report should be able to say "I only ever saw the front of this wardrobe."
   That sentence is more valuable to a user than another centimetre of accuracy on the ones we did
   see, and it is the same argument the coverage-map work already made.

### 3.6 Stage F — emit `RawObject`, change nothing downstream

The whole point. `CapturedRoomConverter` is tested and handles axis conventions, floor rebasing,
parent resolution and confidence-based dropping. Fill `RawObject` honestly and every one of those
behaviours is inherited.

- **Category string.** Map the SAM 3 concept label to a RoomPlan-style category (`storage`, `table`,
  `chair`, `sofa`, `bed`, `television`, `washerDryer`, `stove`, `oven`, `sink`, `toilet`, `bathtub`,
  `refrigerator`, `dishwasher`, `fireplace`, `stairs`) so `GeometryPrior.resolveShortlist` and
  `ObjectType.candidates(forRoomPlanCategory:)` work **unmodified**. This mapping is ~52 lines and
  the inverse of the one already in `ObjectTypeMatcher`.
- **Attributes.** RoomPlan emits `shelf` / `cabinet` sub-attributes that `storageShortlist` uses as a
  tie-break. SAM 3 can supply the equivalent directly: prompt both "open shelving unit" and
  "cabinet with doors" and set the attribute from whichever wins.
- **Quality gates before emitting.** Discard any object whose minimum dimension is below
  `GeometryPrior.minimumSimulableDimension = 0.02 m`; discard boxes whose 3D IoU with a
  higher-scoring box exceeds 0.5 (3D NMS); discard objects supported by fewer than 3 keyframes.
- **New capability, new risk.** RoomPlan never detected books, vases, or picture frames. SAM 3 will,
  and the 52-type catalogue already has entries for them (`vaseCeramic`, `books`, `framedPicture`,
  `plantPotSmall`). This is a genuine upgrade — falling objects at head height are a real FEMA E-74
  hazard class — but it will also produce an object explosion. Gate on volume and on whether the
  object type has a meaningful hazard, and expect to need a "show small objects" toggle.

---

## 4. GaussianProperty, for the cloud case

`camera-scan-paper.md` §2 rejected this paper for the on-device case. The constraint is now
different: a GPU server, not a phone. **The verdict is unchanged, and for a stronger reason.**

### 4.1 What is actually in the repository

I fetched the file tree and the source. The canonical repo is
`EnVision-Research/Gaussian-Property` (the `xxlbigbrother` URL in the paper 404s via the API).
Created 16 Dec 2024, last pushed **7 Jul 2025**, 79 stars, 4 commits. Accepted to ICCV 2025.

Complete contents, excluding assets and `__pycache__`:

```
README.md
app.py                                  Gradio demo
folder_organizer.py
sam_preprocess.py                       SAM ViT-H, SamAutomaticMaskGenerator
vlm_predict.py                          one text prompt, sent to Qwen-VL-MAX or gpt-4o-mini
visualize_material_segmentation.py
utils/sam_utils.py  utils/vis_utils.py  utils/vlm_utils.py
```

That is the whole thing. Specifically:

- **No 3D Gaussian Splatting code.** Stage 3 of the paper is absent.
- **No multi-view voting code.** Stage 4 — the paper's actual technical contribution — is absent.
  `visualize_material_segmentation.py` calls `parse_material()`, which I read: it assigns each
  distinct material *string* an integer for **colouring a legend**. It is a palette allocator.
- **No material property tables.** No density, no Young's modulus, no Poisson ratio, anywhere in the
  repo, in any form. The README's TODO — "Release physical-based simulation models and
  configurations" — has been open since December 2024.
- **No LICENSE file.** The GitHub API reports `"license": null`. Under the Berne Convention, absent a
  licence the default is **all rights reserved**. You may not use this code in a commercial product.
  This is not a technicality you can wave through; it is a hard stop.

### 4.2 What the released prompt actually asks for

The single prompt in `vlm_predict.py`, read verbatim from source:

```
material_list = "wood, metal, plastic, glass, fabric, foam, food, ceramic, paper, leather"
...
"You must provide your answer as a (brief caption of the part, material of the part,
 hardness, Shore A/D) pair. ... Your answer must look like:
 caption, material, hardness low-high, <Shore A or Shore D>."
```

**Ten materials, not "15 families and >600 named materials". Shore hardness, not density.** The
released artefact is a Shore-hardness estimator for robot gripping. It does not compute the thing
Ledge needs, and the paper's own material library — which is what would have been worth having — is
not in the paper's appendix either; §3.3.1 gives a handful of illustrative values (aluminium 2700
kg/m³, steel 7750–8050, polyethylene 930–970) with **no cited source** for any of them.

Compare to Ledge's inline density table in `OpenAIClassifier.systemPrompt`: 21 furniture archetypes
with *effective bulk densities including typical contents* — "bookshelf open loaded 200", "wardrobe
110", "filing cabinet loaded 320". Those are the numbers that predict the mass of a real bookcase.
GaussianProperty's aluminium density is not, because a wardrobe is 90% air.

### 4.3 Does its multi-view voting work on an arbitrary gsplat scene?

**In principle yes; in practice you would be writing it yourself.** The idea — project each Gaussian
into every view it is visible in, take a frequency-based majority vote over the 2D labels it lands
on, `â = argmax_a Σᵢ 𝟙(aᵢ = a)` — is scene-agnostic and about forty lines. The paper's own ablation
(51.28 → 55.83 mIoU) shows it is worth having. But:

- Their setting is ~30 hemispherical views of **one background-removed object on a turntable**. Ours
  is an interior where the camera is *inside* the convex hull, objects mutually occlude, and
  visibility must be tested against depth rather than assumed. The visibility test is the hard part
  and it is not in the released code.
- Voting over *Gaussians* is the wrong granularity for us anyway. We do not need a per-primitive
  material field; we need one label per object. Voting over **objects** — which is what §5.3
  recommends — is cheaper and directly answers the question.

**Is integrating it faster than reimplementing the idea? No.** There is nothing to integrate: the
voting stage does not exist in the repo. Reimplementing "segment → VLM vote → constrained taxonomy"
is roughly a day, and Ledge already has three of the four pieces (`ObjectTypeMatcher` is the
constrained taxonomy, `OpenAIClassifier` is the VLM call, `FrameCapture.score(_:)` already ranks
crops). The missing piece is the vote itself.

### 4.4 The peer proposal (HazardTwin: VGGT → gsplat → SAM 3 → GaussianProperty → Rapier)

Honest scoring of the semantic half:

| Component | Verdict |
|---|---|
| **SAM 3** | **Right, and the best-supported choice in the spec.** Endorsed without reservation, subject to §2.3's licence caveats and §2.5's cost measurement |
| **gsplat** | Right, and it helps *this* layer more than the spec claims: rendered depth from a trained scene is multi-view consistent by construction (§3.1), which is worth more to mask lifting than photorealism is |
| **VGGT for pose** | Right for the "upload a video you already have" case, where there are no ARKit poses. **Wrong for the in-app capture case**, where ARKit VIO already gives *metric* poses and VGGT gives up-to-scale ones. Reconstruction's problem, but it lands here: an up-to-scale room produces plausible-looking boxes with wrong metres, which is the most dangerous failure this app can have because nothing about it looks wrong |
| **GaussianProperty** | **Wrong.** No licence, no voting code, no tables, ten materials, Shore hardness. §4.1–4.3 |
| **Rapier** | Out of scope here. Flag for the physics document: Ledge's Housner rocking-block solver is validated against closed-form solutions and is the *verdict* path. A general rigid-body engine is the *visual* path. Do not let a spec quietly promote the renderer's physics to the safety authority |

### 4.5 The two 3D-native alternatives that skip lifting entirely

Worth naming, because if either worked, §3 would be unnecessary.

- **SpatialLM 1.1** (NeurIPS 2025) emits walls, doors, windows *and* oriented object boxes with
  categories from a point cloud — nearly the exact shape of `RawCapturedRoom`. Reported 3D detection
  F1@0.25 IoU **65.6** / F1@0.5 **52.6**, beating fine-tuned SceneScript (49.1 / 36.8) and close to
  V-DETR (65.1 / 56.8). **But the model card states: "SpatialLM1.1 are built upon Sonata point cloud
  encoder, model weight is licensed under the CC-BY-NC-4.0 License"** (and 1.0 the same, via
  SceneScript). **Commercially blocked.** This is the most disappointing finding in the document:
  the closest thing to a drop-in answer is unusable, and the blocker is a licence, not a capability.
- **Cubify Anything / CuTR** (Apple, CVPR 2025, `apple/ml-cubifyanything`, Apple Sample Code License —
  commercially usable) predicts 3D oriented boxes directly from RGB-D. Already flagged in
  `camera-scan-paper.md` §7 as the most promising learned component for the objects half. In the
  cloud, its strong RGB-D configuration is easy to feed: splat-rendered depth is exactly the D
  channel it wants. **Recommendation: use it as a cross-check, not the primary.** Its category
  vocabulary (CA-1M) will not map onto our 52 types as cleanly as an open-vocabulary prompt list
  drawn from our own keyword table. But an object SAM 3 found and CuTR did not — or a box the two
  disagree about by 30% — is exactly the signal that should lower confidence, and that is worth the
  extra inference.

---

## 5. VLM material and mass estimation

### 5.1 The existing pipeline is better than the literature, and the reason is structural

Ledge's chain: geometry shortlist → on-device Vision → **catalogue prior** `m = ρ_eff · V_bbox`,
clamped to `ObjectType.massRange` → gpt-5-mini supplies a *type* and a mass opinion → merged under
four guards (hard clamp to [0.40·low, 2.50·high], confidence floor 0.35, inverse-variance blend with
a σ floor of 15% and a weight cap of 2×, then a final clamp into the archetype envelope).

Published mass-estimation results on ABO-500, the standard benchmark:

| Method | ADE ↓ | ALDE ↓ | **APE ↓** | MnRE ↑ |
|---|---|---|---|---|
| NeRF2Physics (CVPR 2024) | 12.725 | 0.736 | **1.040** | 0.564 |
| PUGS (2025) | 9.461 | 0.661 | **0.767** | 0.576 |

GaussianProperty's own table (different ABO subset, so not directly comparable) reports mass ADE
improving 12.761 → 5.960 while **APE degrades 0.589 → 1.609**.

An APE of 0.767 means the typical estimate is off by ~77% of the true mass. **That is the state of
the art for VLM-driven mass estimation from images.** Ledge's approach is structurally different and
structurally better: **it does not estimate mass from an image at all.** It measures a metric volume
and multiplies by a density that is bounded by a curated archetype. The model only ever picks a
*type*, and the type caps the mass, so — quoting the source comment, which is correct — "a
hallucinated 800 kg bookshelf is not merely unlikely, it is unrepresentable."

A cloud pass does not change that arithmetic. **Do not replace the clamp architecture. Do not let a
cloud VLM emit an unbounded mass.** PhysQuantAgent (2026), which studies exactly this, concludes
that "current VLMs lack reliable mass reasoning capabilities" and that the wins come from *visual
prompting* — feeding the model detections, scale estimates, cross-sections — which is precisely what
`LLMObjectRequest.promptLine` already does when it tells the model "the dimensions are ground truth,
trust them over your visual size impression."

### 5.2 So what should the cloud actually ask? Change the questions, not the mechanism.

From §1.2: the physics reads `Footing` × `FloorSurface`, and never reads `MaterialClass`. Add fields
in the order of how much they move the verdict.

| Ask for | Why | Physics effect |
|---|---|---|
| **`floor_surface`** (9-case `FloorSurface` enum) | Trivially visible in any wide frame. Currently a room-level user setting defaulting to `.hardwood` | Wood footing: μs 0.35 hardwood → 0.70 carpet. **2×** |
| **`footing`** (13-case `Footing` enum) | Visible in a close crop of the object's base: castors, felt pads, plastic glides, rubber feet, an anti-slip mat | PTFE 0.15 → rubber 0.85. **Up to 5.7×**. Castors are effectively frictionless |
| **`loading_state`** (empty / partial / full) | The existing schema infers it *backwards* from the merged mass (`inferLoading`). Ask directly instead — a photo of a packed bookcase is unambiguous | `loading.multiplier`; the catalogue brackets a bookcase across 35/140/210 kg. **~6×** |
| `contents_can_fall_out` | Already asked. Keep | Drives spill hazards |
| `object_type` (free text) | Already asked. Keep — it is the bounded corrector, and `ObjectTypeMatcher.match` restricts it to the geometry-vetted shortlist | Bounded by construction |
| `mass_kg_*` | Already asked. Keep as the clamped nudge it is | Bounded by four guards |
| `material_primary` | Keep, demote. It is display copy | **None** |
| **`anchoring_evidence_visible`** | See §6 — a *flag to ask the user*, never an answer | Gates the question |

**Every new field must be a closed enum matching an existing Swift enum, under
`strict: true`, and clamped client-side.** `OpenAIClassifier.responseSchema` documents three traps
found the hard way — `additionalProperties: false` plus a full `required` list are both mandatory;
never put a sentinel like `"none"` in an enum (the model emitted `["metal", "none"]`); `minimum` and
`maximum` steer but are not enforced. Those lessons cost real debugging time. Do not relearn them.

There is one asymmetry to encode: **`floor_surface` and `footing` may only move friction in the
"less safe" direction without corroboration.** If the model says "carpet" (safer) on an object the
geometry can't corroborate, take the more conservative of model and default. If it says "castors"
(less safe), take it. The app's job is to not miss hazards.

### 5.3 Multi-view voting — the one idea worth taking from GaussianProperty, now nearly free

`camera-scan-paper.md` §2.5 identified this as worth ~40 lines and blocked it on cost: on-device it
means 3× the VLM calls. **In the cloud that objection evaporates**, because we already have every
object segmented in every keyframe it appears in, with a quality score attached.

```
For each object o:
  candidates = frames where o's mask survived §3.1
  rank by  0.5·(mask area / image area)
         + 0.3·(1 − occlusion, from depth discontinuity along the mask boundary)
         + 0.2·(azimuth diversity vs already-selected views)
  take top k = 3, crop, EXIF-strip, downscale to ~0.2 MP
  issue 3 independent calls (never batch — 12 objects in one request measured
    33.8 s vs 6.7 s for 12 parallel requests, and batching degraded quality
    through cross-item anchoring)
  categoricals (type, footing, floor_surface, loading, fragility):
      frequency-weighted majority vote, weight = confidence × view score
  scalars (mass, centre-of-mass fraction):
      weighted median, not mean — one bad view should not move the answer
  agreement → confidence:
      3/3 agree → cap 0.90;  2/3 → cap 0.65;  0 agreement → cap 0.40
```

That last line is the real prize. `IdentificationProvenance.confidence` currently carries an asserted
number. After this it carries a **measured** inter-view agreement, and everything that reads
confidence — the quality gate, the "we're not sure about this one" copy, the decision to ask the
user — becomes grounded. This is worth more than any accuracy improvement in the model itself.

### 5.4 Cost (arithmetic, not a bill)

gpt-5-mini is listed on OpenAI's pricing page at **$0.25 / 1M input, $0.025 / 1M cached input,
$2.00 / 1M output**. Per call: the shared system prompt is measured at 1056 input tokens (deliberately
pushed past the 1024-token automatic-caching threshold), plus `detail: "low"` image tokens, plus
~250 output tokens including low-effort reasoning.

- Single view, ~1300 in / 250 out ≈ **$0.0008 per object**
- 15 objects × 3 views (§5.3) ≈ **$0.04 per room**

Negligible against GPU time. **Cost is not a reason to skip 3-view voting.** It is, however, a reason
to keep the per-object call and not to "helpfully" send full frames.

**Two model-availability warnings:**

1. The codebase pins `gpt-5-mini-2025-08-07`. As of mid-2026 the frontier line has moved (GPT-5.4 /
   5.5 class models are current). Verify the pin still resolves before assuming any of the
   calibration in `OpenAIClassifier`'s comments still holds. **That calibration is model-specific**:
   the whole merge design rests on gpt-5-mini answering "80 kg (60–120) at confidence 0.70" where
   gpt-4o answered "40 kg (35–45) at 0.95". A model swap invalidates it and must re-run the harness.
2. Once the pipeline is server-side, the key stops being a client secret and this becomes a
   straightforward server-to-server call — which removes the `SecretStore` / proxy problem noted in
   `OpenAIKeyProviding`'s docstring. Small, real win.

---

## 6. "Attached to the wall" — what can and cannot be inferred

`ScannedObject.isAnchored` gates `willBeSimulated`. An object marked anchored is removed from the
hazard list. It is the highest-leverage bit in the whole model and the easiest to get catastrophically
wrong in the unsafe direction.

### 6.1 The base rate, which sets the prior

- **27% of Americans have anchored any furniture in their home** (Consumer Reports survey). Among
  those with children under 6, 40%.
- **37.1% reported furniture anchoring** in a survey of 1,729 valid responses across two Japanese
  cities (Kishimoto et al., 2014).
- Context: the US averaged **25,500 ED-treated injuries and 571 deaths per year** from furniture and
  appliance tip-overs, 2000–2019.

Those are *household* rates ("anchored at least one thing"). The *per-object* rate is lower. **The
correct prior is: this object is not anchored, at maybe 4:1 or worse.** `RoomModel.swift:247` already
defaults `isAnchored: Bool = false`. That default is right and should never be softened.

### 6.2 What is visible, honestly, in three tiers

**Tier A — geometrically inferable, and already implemented.** These need no new model; they need the
fused geometry from §3 to be accurate.

| Condition | Signal | Where |
|---|---|---|
| Wall-mounted | `base ≥ 0.40 m` ∧ `depth < 0.25 m` ∧ `distanceToNearestWall < 0.15 m` | `GeometryPrior.resolveMounting` — works today, transplants directly |
| On a host | plan-overlap + z-adjacency | §3.4 step 4 |
| Built-in / fixed | flush against wall planes on ≥ 2 sides **and** top flush with a continuous run of cabinetry | New; cheap once wall planes exist |
| **Leaning** | angle between the object's own vertical axis and gravity > ~5°, with the top nearer the wall than the base | New, and **genuinely new capability** — RoomPlan's axis-aligned boxes cannot express a lean at all. `Mounting.leaning` exists in the enum and a leaning full-length mirror is called out in `MitigationAdvice` as "a square metre of unlaminated glass falling at head height". Worth building |
| Plumbed fixture | category ∈ `fixtureCategories` (sink, toilet, bathtub, dishwasher, oven, fireplace, stairs) | Already implemented |

**Tier B — visually inferable, unreliably.**

| Thing | Why it might work | Why it might not |
|---|---|---|
| Water-heater seismic straps | Wrap the **front** of the tank; high-contrast metal or nylon bands; visually distinctive; the tank is usually in an open space | Often in a closet nobody films |
| TV wall mount | Inferable from *absence of a stand* + base off floor + flush + a cable dropping vertically | Already covered by Tier A geometry; the VLM adds little |
| Anti-slip mat / museum putty under an object | Sometimes a visible coloured edge at a foot | Usually invisible; putty always is |
| Appliance anti-tip bracket (range) | Legally mandated on gas ranges | Under the **rear** foot, behind the appliance. Effectively never visible |

**Tier C — not inferable at all, for a reason no model can fix.**

L-brackets, nylon straps, and anti-tip cables on bookcases, dressers, and wardrobes are fitted to the
**top rear** of the unit, against the wall. In a handheld room sweep the object's own body occludes
them in essentially every frame. **This is an occlusion, not a recognition problem.** SAM 4 will not
solve it. A better VLM will not solve it. GaussianProperty will not solve it. Photorealism will not
solve it — a perfect photoreal reconstruction of a bookcase reconstructs the front of the bookcase.

And Tier C covers the objects that matter most: `rankedByRisk` sorts by slenderness first, and tall
slender storage is exactly the class whose anchoring is behind it.

### 6.3 Therefore: ask. But ask well, and ask about the right things.

The app already has the mechanism — `isAnchored` is a user toggle in `ObjectDetailSheet`. The cloud's
job is not to answer the question. It is to **decide who to ask about, and to make the question
answerable.**

1. **Never let a model set `isAnchored = true`.** The cost is asymmetric and severe. A false
   "anchored" silently deletes the top hazard from the report and the user never learns it existed. A
   false "not anchored" produces one redundant recommendation to fix something already fixed. There is
   no confidence threshold at which the first error becomes acceptable in a safety app.
2. **Ask about at most 3–5 objects.** `ObjectClassifier.rankedByRisk` already produces the ordering
   (slenderness, then mass, then televisions, then `storage`). Ask about the top few, in the report,
   as a one-tap toggle with the object's own render next to it. Not a form. Not a checklist of 15.
3. **Use the reconstruction to make the question concrete.** "This 1.9 m bookcase would tip at
   MMI VI. Is it screwed to the wall?" — with the photoreal render of *their* bookcase beside it —
   is a question a person can answer in two seconds. That is the payoff of photorealism for this
   layer, and it is a bigger payoff than anything it does for detection.
4. **Convert unanswerable to answerable during capture.** If an object is a top-3 hazard *and* §3.5
   reports that its rear was never observed, that is a capture-guidance prompt: "step to the side of
   the tall shelf." This is the same coverage machinery `camera-scan-guidance.md` specifies, pointed
   at a new purpose.
5. **A cheap, bounded experiment worth running once.** Prompt SAM 3 with four extra concepts:
   `"furniture anti-tip strap"`, `"metal L-bracket attaching furniture to wall"`,
   `"water heater strap"`, `"television wall mount arm"`. This is precisely what promptable-concept
   segmentation is for and it costs four extra prompts per keyframe. **But the paper's own stated
   limitation is that SAM 3 "struggles to generalize to out-of-domain terms", and these are about as
   out-of-domain as it gets.** So: run it, measure it, and if it fires, use the hit **only** to
   *raise the priority of asking the user about that object*. Never to set the bit.

---

## 7. Recommended stack, and what is rejected

### 7.1 Recommended

```
keyframe selection (40–80 frames, coverage-driven)
  │
  ├─ noun proposal: one cheap VLM/tagger pass per keyframe → union of present nouns
  │      (fallback: the fixed 176-phrase list already in ObjectTypeMatcher.keywords)
  │
  ├─ SAM 3.1 image PCS per keyframe × proposed nouns  → instance masks + labels + scores
  │
  ├─ depth rendered from the trained gsplat scene at each keyframe pose  (NOT monocular depth)
  │
  ├─ §3.1 mask → metric point set   (erode 3 px · alpha > 0.5 · MAD reject · 2.5 cm voxel · DBSCAN)
  ├─ §3.2 label-gated greedy 3D association  (δ_nn 2.5 cm, δ_sim 1.1; MaskClustering as escalation)
  ├─ §3.3 gravity-aligned OBB       (convex hull → rotating calipers → 10° wall snap)
  ├─ §3.4 ground contact            (global floor RANSAC; bias toward the floor when occluded)
  ├─ §3.5 azimuth coverage → per-axis dimensional uncertainty → existing Monte Carlo machinery
  └─ §3.6 emit RawObject → CapturedRoomConverter  (UNCHANGED)
        │
        └─ existing Core/Understanding pipeline, UNCHANGED in mechanism:
             GeometryPrior → catalogue prior ρ·V → clamped VLM merge
             + §5.2 new schema fields: floor_surface, footing, loading_state
             + §5.3 3-view voting → measured confidence
        │
        └─ §6 top-3 anchoring questions to the user, with their own room rendered
        
   [cross-check, optional] Cubify Anything CuTR on RGB-D keyframes → disagreement lowers confidence
```

### 7.2 Rejected, with reasons

| Option | Why not |
|---|---|
| **GaussianProperty** (integrate) | No LICENSE file → all rights reserved. No 3DGS, no voting, no tables in the repo. Released prompt asks for Shore hardness over 10 materials. §4 |
| **SpatialLM 1.1** | Point-cloud encoder weights CC-BY-NC-4.0. Commercially blocked. Painful, because the output shape is nearly perfect. §4.5 |
| **YOLOE / YOLO26 (Ultralytics)** | AGPL-3.0 over a network service. §2.4 |
| **YOLO-World** | GPL-3.0. §2.4 |
| **Grounding DINO 1.6 Pro / DINO-X** | API-only, external dependency in the critical path, and every frame of a customer's home leaves our infrastructure. Rejected on architecture and privacy, not on quality. §2.4 |
| **SAM 2 as the detector** | Not open-vocabulary; needs prompts it cannot generate. Its "everything mode" segments *parts*, the wrong granularity. Keep as a licence-escape tracker only |
| **Per-Gaussian material fields** (Gaussian Grouping / SAGA / OpenGaussian) | Elegant, and irrelevant: we need one label per *object*, and we get objects from §3.2 for free. A per-primitive semantic field is a strictly harder problem whose extra output we would discard |
| **Unbounded VLM mass estimation** | Best published APE on ABO-500 is 0.767 (~77% typical error). The measured-volume × clamped-density approach is structurally better. §5.1 |
| **A model setting `isAnchored = true`** | Asymmetric, severe, and unfixable failure mode. §6.3 |
| **SAM 3's video tracker as the primary association** | 3D fusion is more robust to re-entry and occlusion, and produces the point sets we need anyway. Keep as a fallback cue. §2.6 |

---

## 8. What to measure first — in order, before writing pipeline code

Each of these is a day or less and each can kill or reshape a design decision above.

1. **SAM 3's marginal cost per extra concept on an already-encoded image.** One image, 1 vs 5 vs 20
   vs 176 concepts, wall-clock and VRAM, on the actual Azure GPU SKU. This decides fixed-vocabulary
   vs propose-then-segment (§2.5), and it is the single biggest unknown in the cost model.
2. **SAM 3 on ten real phone videos of real rooms.** Prompt with the 176-phrase list. Score recall
   per object, by hand. **There is no published furniture/indoor number** — the paper does not report
   one. Everything downstream inherits this recall.
3. **VRAM at realistic batch sizes.** The 10–12 GB idle / 18–22 GB at batch-16 figures in §0 come
   from a vendor blog and must not be used to size a VM. Measure them.
4. **End-to-end box accuracy on one LiDAR-scanned room**, using RoomPlan's own output as the
   reference. This is the only honest accuracy experiment available: capture the same room with
   RoomPlan *and* with plain video, run the cloud pipeline, and compare dimension by dimension.
   RoomPlan is not ground truth (1–3 cm typical, one documented +5.7% drift case per
   `api-roomplan.md` §9.2) but it is the bar the product is measured against.
5. **Two-identical-adjacent-objects.** Two matching nightstands, four matching dining chairs. This is
   the predicted failure of greedy association (§3.2 B1) and it determines whether MaskClustering's
   view-consensus machinery is needed on day one or can wait.
6. **`floor_surface` and `footing` VLM accuracy on 50 hand-labelled crops.** These are the two new
   fields with real physics leverage (§5.2). If a VLM can't reliably tell felt pads from castors in a
   base crop, the field is worthless and the honest move is to ask the user or keep the catalogue
   default.
7. **The anchoring-concept probe** (§6.3 item 5), on ten rooms with known anchoring. Cheap; likely to
   fail; worth knowing definitively rather than assuming.

---

## 9. References

**Segmentation and detection**
- Meta AI, *SAM 3: Segment Anything with Concepts*, arXiv:2511.16719 (v1 20 Nov 2025, v2 28 Mar 2026) — https://arxiv.org/abs/2511.16719
- `facebookresearch/sam3` — https://github.com/facebookresearch/sam3 · SAM License (19 Nov 2025) https://github.com/facebookresearch/sam3/blob/main/LICENSE · SAM 3.1 release notes https://github.com/facebookresearch/sam3/blob/main/RELEASE_SAM3p1.md
- Weights (gated): https://huggingface.co/facebook/sam3 · https://huggingface.co/facebook/sam3.1
- HF Transformers SAM3 docs — https://huggingface.co/docs/transformers/main/en/model_doc/sam3
- Ravi et al., *SAM 2: Segment Anything in Images and Videos*, arXiv:2408.00714 — Apache-2.0
- Liu et al., *Grounding DINO*, `IDEA-Research/GroundingDINO` — Apache-2.0 · *Grounding DINO 1.5*, arXiv:2405.10300 — API-only
- Minderer et al., *OWLv2* (`google-research/scenic`) — Apache-2.0
- Cheng et al., *YOLO-World*, CVPR 2024 — GPL-3.0 · *YOLOE* (`THU-MIG/yoloe`) — AGPL-3.0
- Roboflow, *RF-DETR / RF-DETR-Seg*, ICLR 2026 — Apache-2.0 (base family); PML-1.0 (Plus/XL/2XL)

**2D → 3D lifting**
- Gu, Kuwajerwala, Morin et al., *ConceptGraphs: Open-Vocabulary 3D Scene Graphs for Perception and Planning*, ICRA 2024, arXiv:2309.16650 — https://concept-graphs.github.io/ (δ_nn = 2.5 cm, voxel 2.5 cm, δ_sim = 1.1, greedy assignment, DBSCAN denoise, running-mean feature fusion)
- Yan, Zhang, Zhu, Wang, *MaskClustering: View Consensus based Mask Graph Clustering for Open-Vocabulary 3D Instance Segmentation*, CVPR 2024, arXiv:2401.07745 — https://pku-epic.github.io/MaskClustering/ (τ_vis = 0.3, τ_contain = 0.8, τ_rate = 0.9, τ_filter = 0.2, ball radius 3 cm, observer schedule 5%→95%)
- Nguyen et al., *Open3DIS*, arXiv:2312.10671 · Yin et al., *SAI3D*, arXiv:2404.02157 · Lu et al., *OVIR-3D*
- Freeman & Shapira (1975), minimum-area enclosing rectangle; Toussaint (1983), rotating calipers
- Ye et al., *Gaussian Grouping*, ECCV 2024 · *SAGA / Segment Any 3D Gaussians* · *OpenGaussian* — per-Gaussian semantics; noted and not adopted (§7.2)

**Physical properties**
- Xu et al., *GaussianProperty: Integrating Physical Properties to 3D Gaussians with LMMs*, ICCV 2025, arXiv:2412.11258 — https://arxiv.org/abs/2412.11258 · code https://github.com/EnVision-Research/Gaussian-Property (**no LICENSE file**; file tree and sources inspected 2 Aug 2026)
- Zhai et al., *NeRF2Physics: Physical Property Understanding from Language-Embedded Feature Fields*, CVPR 2024 — ABO-500 benchmark and ADE/ALDE/APE/MnRE metrics
- *PUGS: Zero-shot Physical Understanding with Gaussian Splatting*, arXiv:2502.12231 — ABO-500 APE 0.767 vs NeRF2Physics 1.040
- *PhysQuantAgent: An Inference Pipeline of Mass Estimation for Vision-Language Models*, arXiv:2603.16958 — "current VLMs lack reliable mass reasoning capabilities"

**3D-native alternatives**
- *SpatialLM: Training LLMs for Structured Indoor Modeling*, NeurIPS 2025, arXiv:2506.07491 — https://github.com/manycore-research/SpatialLM · **encoder weights CC-BY-NC-4.0**; F1@0.25 = 65.6, F1@0.5 = 52.6
- Lazarow et al., *Cubify Anything: Scaling Indoor 3D Object Detection*, CVPR 2025, arXiv:2412.04458 — https://github.com/apple/ml-cubifyanything (Apple Sample Code License)

**Anchoring**
- Consumer Reports, *Furniture Anchors Not an Easy Fix, as Child Tip-Over Deaths Persist* — 27% of Americans have anchored furniture; 40% among those with children under 6
- Kishimoto et al., *Factors related to furniture anchoring: a method for reducing harm during earthquakes*, PMID 24618138 — 37.1% of 1,729 valid responses, two Japanese cities
- US CPSC, *Anchor It!* — https://www.anchorit.gov/ · 25,500 ED-treated injuries and 571 deaths per year, 2000–2019; STURDY Act mandatory standard in force since Sept 2023

**Pricing**
- OpenAI API pricing — https://developers.openai.com/api/docs/pricing (gpt-5-mini: $0.25 / $0.025 cached / $2.00 per 1M, read 2 Aug 2026)

**Internal**
- `docs/research/camera-scan-paper.md` — prior GaussianProperty verdict; §3 scale sensitivity (15% linear → 52% mass); §7 Cubify Anything; §8.1 honest-accuracy machinery
- `docs/research/camera-scan-arkit.md` — ARKit VIO poses are metric without LiDAR
- `docs/research/camera-scan-guidance.md` — coverage models and capture guidance
- `docs/research/api-roomplan.md` §9.2 — RoomPlan accuracy envelope (1–3 cm typical, +5.7% documented drift)
- Source read in this session: `Ledge/Core/Understanding/{ObjectClassifier,GeometryPrior,OpenAIClassifier,ClassificationResult}.swift`, `Ledge/Core/Physics/{FrictionDatabase,ObjectCatalog}.swift`, `Ledge/Core/Model/RoomModel.swift`
