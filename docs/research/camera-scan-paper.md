# Camera-only room scanning — evaluation of arXiv:2412.11258, and a survey of what would actually work

Status: research note. No code written. Written against `Ledge/Core/Model/RoomModel.swift`,
`Ledge/Features/Scan/`, `Ledge/Core/Understanding/`, and `docs/research/api-roomplan.md`.

---

## 0. Verdict in one paragraph

**The paper is not usable for this.** arXiv:2412.11258 is *GaussianProperty: Integrating Physical
Properties to 3D Gaussians with LMMs*. It does not reconstruct rooms and it does not estimate
geometry. It **assumes** you have already reconstructed the scene — it takes ~30 posed images of a
single, isolated, turntable-style object, runs 3D Gaussian Splatting on them, and then paints
*material labels* (density, Young's modulus, Poisson's ratio) onto the resulting Gaussians using
SAM + GPT-4V and a multi-view voting scheme. Its output is exactly the thing Ledge already has —
per-object density and mass priors — and it gets there with an offline GPU pipeline that could not
run on a phone. It solves the second half of a problem we already solved, and none of the first
half, which is the half we're stuck on. There is one genuinely useful idea in it (§2.5), worth
about forty lines of code, and it is not a scanning idea.

**What to build instead:** ARKit's `ARWorldTrackingConfiguration` — which runs on *every* iPhone
back to the 6s, with no LiDAR — already gives metric scale, gravity alignment, and vertical/horizontal
plane detection for free, because visual-inertial odometry resolves scale from the accelerometer.
That is the entire hard problem, solved, in a first-party API, in metres. Everything else is a
matter of turning ARKit's planes and feature points into a closed room polygon and turning 2D object
detections into gravity-aligned cuboids. A learned monocular metric-depth model (Depth Anything V2
Small, Core ML, 49.8 MB, ~31 ms/frame, Apache-2.0) is worth adding as a *densifier*, but it must be
**scale-corrected against ARKit's VIO**, never trusted for absolute scale on its own. Details in §7.

---

## 1. The paper, identified precisely

| Field | Value |
|---|---|
| Title | **GaussianProperty: Integrating Physical Properties to 3D Gaussians with LMMs** |
| arXiv | 2412.11258 |
| Authors | Xinli Xu, Wenhang Ge, Dicong Qiu, ZhiFei Chen, Dongyu Yan, Zhuoyun Liu, Haoyu Zhao, Hanfeng Zhao, Shunsi Zhang, Junwei Liang, Ying-Cong Chen |
| Affiliations | HKUST(GZ) / HKUST, with Quwan (Guangzhou) — inferred from author list; not printed on the abs page |
| Submitted | 15 December 2024 |
| Primary category | **cs.RO** (Robotics), cross-listed cs.AI, cs.CV |
| Length | 17 pages, 17 figures |
| Venue | arXiv preprint at time of writing; presented as a robotics/grasping contribution |
| Project page | https://Gaussian-Property.github.io |
| Code | https://github.com/xxlbigbrother/Gaussian-Property |
| Licence | **Not stated** on the project page. No licence quoted in the paper. Treat as all-rights-reserved until proven otherwise. |

### 1.1 The problem it solves

Given multi-view images of **one object**, assign a *physical material* (and therefore density,
Young's modulus, Poisson's ratio, hardness) to every point of its 3D representation, so that (a) a
Material Point Method simulator can deform it plausibly and (b) a robot gripper can pick a squeeze
force that neither drops nor crushes it.

It is a **physical-property annotation** paper. Geometry is an input, not an output.

### 1.2 Method

Training-free. Five stages:

1. **Part-level segmentation.** SAM with a 32×32 point-prompt grid over each view, masks filtered by
   predicted IoU, stability score and overlap rate.
2. **2D property matching.** GPT-4V, prompted with a *global* view (whole object) and a *local* view
   (one segmented part in spatial context). Candidate space: 15 material families, >600 named
   materials. Outputs ρ, E, P, material type per mask.
3. **3D reconstruction.** Vanilla 3D Gaussian Splatting over 30 views with known intrinsics `K` and
   extrinsics `[R|t]`.
4. **2D→3D lift.** Project each Gaussian into every view it is visible in, then take a
   **frequency-based majority vote** over the 2D material labels it lands on. This is the paper's
   actual technical contribution and it is a good one — cheap, training-free, and it fixes the
   view-to-view inconsistency that GPT-4V alone produces (ablation: 51.28 → 55.83 mIoU).
5. **Downstream.** Either PhysGaussian/MPM simulation, or a grasp-force band
   `F_min = ½ρVg(cosθ/μ − sinθ)`, `F_max = min[Aσ_y, ½AEdκ_max]`.

### 1.3 Inputs and outputs

**Inputs:** 30 RGB views on a hemisphere around a *single object segmented from its background*,
with camera intrinsics and extrinsics. Metric scale is **assumed, not recovered** — the grasp-force
maths is in newtons, which requires volume in m³, which requires that the reconstruction was already
metric. Nothing in the paper recovers absolute scale.

**Outputs:** per-Gaussian material label, ρ, E, P; object mass (kg); Shore hardness; a grasp force
band (N); an MPM-ready asset.

### 1.4 Reported accuracy

| Task | Metric | NeRF2Physics | GaussianProperty |
|---|---|---|---|
| Material segmentation (ABO) | mean mIoU % | 25.59 | **55.83** |
| Material segmentation (MVImgNet) | mean mIoU % | 4.02 | **34.83** |
| Hardness (10 objects) | ADE ↓ | 35.917 | **28.583** |
| Hardness | APE ↓ | 0.294 | **0.198** |
| **Mass (ABO)** | **ADE ↓ (kg)** | 12.761 | **5.960** |
| **Mass (ABO)** | **APE ↓** | **0.589** | 1.609 |
| Robot grasping (16 objects) | success % | 50–75 (fixed-force baselines) | **100** |

Read the mass row carefully, because it is the only row that bears on Ledge. Absolute error improves
(12.8 → 6.0 kg) but **absolute *percentage* error gets nearly three times worse (0.589 → 1.609)**.
An APE of 1.609 means the typical mass estimate is off by ~160% of the true mass. The method wins on
heavy objects and loses badly on light ones. Ledge's catalogue-clamped density priors — which bracket
a bookcase at 35/140/210 kg across the empty/typical/packed range — are a *better* mass estimator
than this, and they already carry an explicit ±30% uncertainty band rather than an implicit 160% one.

### 1.5 Runtime and cost

- 3DGS reconstruction: **~5 minutes on an NVIDIA RTX A6000** (48 GB), per object.
- SAM with a 32×32 prompt grid: ~1–3 s per view on an A6000; ×30 views.
- GPT-4V: one or more cloud calls per mask per selected view (10 views used). Dozens to hundreds of
  VLM calls per object. Paper reports no timing for this at all.
- **No end-to-end runtime is reported anywhere in the paper.** Realistically: single-digit minutes of
  A6000 time plus minutes of cloud VLM latency, **per object**.

### 1.6 Limitations the authors state

> "Despite the promising result of our method on 2D material segmentation, our method struggles to
> distinguish surface with ambiguous materials."

> "when the surface texture of an object is ambiguous, it can lead to incorrect classification of
> material categories."

Plus an acknowledged failure mode where `F_min ≥ F_max`, i.e. the object cannot be grasped without
damage under its own estimates.

---

## 2. Can it run on an iPhone?

**No — and the more important answer is that it would not help if it could.**

### 2.1 It does not solve our problem

We need: *walls, floor, and furniture cuboids, in metres, from a handheld sweep of a whole room.*
GaussianProperty needs walls, floor and furniture to **already exist in 3D, posed, and metrically
scaled**, before stage 3 begins. It is downstream of the gap we are trying to close. Handing it a
non-LiDAR iPhone gets you nothing, because the input it demands is precisely what the phone cannot
produce.

### 2.2 The compute, if we tried anyway

| Component | On-device feasibility |
|---|---|
| SAM (ViT-H, 636 M params, 2.4 GB fp32) | SAM has been Core ML-converted (image encoder ~1–2 s/frame on A17 ANE at 1024²). 30 views × 32×32 prompt grid = tens of thousands of mask decodes. Minutes per object, thermally fatal. MobileSAM/EfficientSAM cut this ~10× but degrade part-level masks, which is where the paper's accuracy comes from. |
| GPT-4V / any frontier VLM | Cloud only. Ledge already calls gpt-5-mini once per object crop in `OpenAIClassifier`; this paper wants **tens of calls per object**. At 15 objects/room that is 300–600 VLM calls per scan. Cost and latency both unacceptable, and it duplicates a pipeline we already have. |
| 3D Gaussian Splatting optimisation | 5 min A6000 per object. There are mobile 3DGS *renderers*; there is no mobile 3DGS *trainer* that finishes in phone-appropriate time and thermal budget for 15 objects. Not Core ML-convertible — it is an iterative optimisation loop, not a feed-forward graph. |
| MPM simulation | Irrelevant. Ledge's physics is a rigid-body rocking-block model, deliberately, because that is what the seismic literature validates for furniture tip-over. Deformable MPM would be a regression, not an upgrade. |

**Core ML convertibility:** stages 1 and 2 are partly convertible (SAM has known conversions; the VLM
is not). Stage 3, the part that produces geometry, is a per-scene gradient-descent optimisation —
there is no static graph to convert. So even the optimistic reading is "convert the parts that don't
give us geometry."

### 2.3 Real-time?

Not remotely. Per object: minutes of GPU + tens of cloud round-trips. Ledge's scan budget is a
~2-minute walk followed by a report the user waits <15 s for. Off by two to three orders of magnitude.

### 2.4 Where the paper *is* good

Genuinely: the multi-view voting idea (stage 4) is clean, and the SAM+VLM global/local prompt pairing
is a sensible prompt-engineering result — the ablation showing 22.17 → 51.28 mIoU from adding global
context alone is a real finding about how to prompt a VLM for material.

### 2.5 The one thing worth stealing

**Multi-view voting over per-frame VLM classifications, weighted by view quality.**

`ObjectClassifier` currently classifies each object from a *single* best crop chosen by
`FrameCapture.score(_:)`. `FrameCapture` already ranks candidate frames and already keeps geometry
alongside the bytes. Keeping the top *k* (k = 3) crops per object, classifying each, and taking a
confidence-weighted vote — with agreement across views raising the recorded confidence and
disagreement lowering it — is a direct transplant of the paper's stage-4 insight into a pipeline that
already has all the machinery. It costs 3× the VLM calls for one object and it would make
`IdentificationProvenance.confidence` mean something measured rather than something asserted.

This is a small, well-motivated follow-up. **It is not a camera-scanning feature**, and it should not
be confused with one.

---

## 3. The constraint that decides everything: metric scale

Every method below gets sorted by one question. A monocular camera cannot recover absolute scale.
A photograph of a dollhouse and a photograph of a room are the same photograph. Scale must come from
one of exactly four places:

1. **Inertial measurement** — integrate the accelerometer against observed parallax. This is what
   ARKit's VIO does, on every iPhone, and it is the reason ARKit's `ARAnchor` transforms are in real
   metres on a phone with no depth sensor at all.
2. **A learned prior over object size** — "sofas are about this big." This is what monocular *metric*
   depth models do. It is a statistical guess and it fails on unusual rooms.
3. **A known measurement supplied by the user** — camera height above the floor, or a door width.
4. **An actual depth sensor** — LiDAR, which is the path we are trying to replace.

Ledge's whole verdict rests on real dimensions. `Extents.governingHalfWidth` feeds `slenderness`,
which feeds the rocking-block tipping threshold; mass comes from `Extents.volume × density prior`,
so a **15% linear error is a 52% mass error** (1.15³ = 1.52) *and* a 15% slenderness error at the
same time — the two compound in the same direction. A room scaled 15% wrong does not produce a
slightly-wrong verdict; it moves objects across risk bands. `GeometryPrior.evaluate` also keys off
dimensions, so scale error propagates into *identity*, then into density, then into mass again.

**Therefore: source (1) is mandatory and non-negotiable. Sources (2) and (3) are refinements layered
on top of it. Source (2) alone is disqualifying.**

For calibration, from `docs/research/api-roomplan.md` §9.2, the bar we are being compared against:
RoomPlan's own typical dimensional error is **1–3 cm** within 3 m, degrading past 4–5 m, with a
documented **+5.7% (37 cm on a 6.45 m wall)** drift case. LiDAR is not survey-grade either. A
camera-only path landing at 5–8% linear error is roughly "RoomPlan on a bad day", which is a
defensible product if — and only if — it is labelled as such.

---

## 4. Monocular / multi-view metric depth on device

| Model | Metric? | Size | On-device | Licence | Verdict |
|---|---|---|---|---|---|
| **Apple Depth Pro** (ICLR 2025, arXiv 2410.02073) | **Yes**, absolute metric, no intrinsics needed | 1.9 GB fp32 checkpoint (≈475 M params) | 0.3 s for 2.25 MP **on a datacentre GPU**; fixed 1536×1536 input. Community Core ML conversions exist (a 1024², fp16 PR against apple/ml-depth-pro). Expect **~1–3 s/frame** on A18 ANE at reduced resolution, ~500 MB–1 GB resident. | **Apple Sample Code License** — grants use/reproduce/modify/redistribute, no research-only clause. Commercially usable; no trademark use. | Best-in-class metric quality, but too heavy for a live scan loop. Viable as a **one-shot post-process on 5–10 keyframes**, not per-frame. |
| **Depth Anything V2 Small** | **Relative only** in the base checkpoint (inverse relative depth). Metric variants exist as separate Hypersim (indoor) / VKITTI fine-tunes. | **49.8 MB** fp16 Core ML (25 M params) | **31.1 ms on iPhone 12 Pro Max, 33.9 ms on iPhone 15 Pro Max**, ANE-optimised. Apple publishes the conversion: `apple/coreml-depth-anything-v2-small`. | **Apache-2.0** for the Small model and its Core ML conversion. (Base/Large/Giant are **CC-BY-NC-4.0** — unusable commercially. Metric fine-tune checkpoint licensing is inherited from the backbone and must be checked per-file before shipping.) | **The right choice**, precisely because it is relative. Fit its relative depth to ARKit's sparse metric feature points per frame (a 2-parameter scale+shift least-squares fit) and you get metric depth whose scale comes from the IMU, not from a prior. Real-time, tiny, Apache-2.0. |
| **Metric3D v2** (arXiv 2404.15506) | **Yes**, metric, canonical-camera trick | ViT-L/ViT-g class, hundreds of MB–GB | Not converted; no mobile story | **BSD-2-Clause "for non-commercial usage"** per the model card — a contradictory pairing that a lawyer would have to resolve. Treat as blocked. | Excluded on licence. |
| **UniDepth / UniDepthV2** (CVPR 2024 / arXiv 2502.20110) | **Yes**, metric, predicts camera + 3D points jointly | ViT-L class | Not converted; no mobile story | CC-BY-NC-4.0 in the released repo | Excluded on licence. |

**Conclusion for this section:** do **not** use a learned model as the source of metric scale. Use
Depth Anything V2 Small (Apache-2.0, 50 MB, 30 ms) for *shape*, and let ARKit's VIO supply the
*scale*, by least-squares fitting the predicted inverse depth to the ARKit point cloud each frame.
That combination is metric-by-construction, ships legally, and runs at frame rate. Depth Pro is the
premium fallback for a small set of keyframes if the sparse fit proves unstable in texture-poor rooms.

---

## 5. Learned room-layout estimation

| Method | Input | Metric? | Fit for Ledge |
|---|---|---|---|
| **LayoutNet** (CVPR 2018) | single 360° panorama | No — outputs a layout **up to scale**; metric only if camera height is supplied | Assumes a **cuboid, Manhattan** room. Real bedrooms with alcoves and wardrobes break it. |
| **HorizonNet** (CVPR 2019) | single 360° panorama | No — 1D per-column boundary encoding; scale from assumed camera height | Handles non-cuboid Manhattan layouts. Still needs a panorama. |
| **LGT-Net, DOPNet, U2RLE, iBARLE** (2022–2023) | 360° panorama | Same — camera height gives scale | Incremental accuracy on the same formulation. Same blocker. |
| **Atlanta-world methods** | panorama | Same | Relaxes Manhattan to multiple vertical vanishing directions. Better for L-shaped rooms. |
| **RoomFormer** (CVPR 2023) | **point cloud density map**, top-down | Inherits the point cloud's scale | Two-level queries, one-shot polygonal floorplan, handles non-Manhattan. **Downstream of reconstruction** — needs a point cloud first. |
| **SceneScript** (Meta, 2024) | posed video → point cloud | Inherits input scale | Autoregressive "structured language" of `make_wall` / `make_door` commands. Trained on Aria data. Research licence, Aria-flavoured. |
| **SpatialLM** (NeurIPS 2025, arXiv 2506.07491) | **point cloud from monocular video**, RGB-D, or LiDAR | Inherits input scale | Closest in *spirit* to what we want: emits walls, doors, windows **and oriented object boxes with categories** — nearly an exact match for `RawCapturedRoom`. But it is a 0.5–1 B-parameter LLM over a SceneScript point encoder, and it still needs a metric point cloud as input. Checkpoints at `manycore-research/SpatialLM-Llama-1B` and `SpatialLM1.1-Qwen-0.5B`; licences are inherited from Llama/Qwen and must be checked. **Too big for a phone today; the right thing to re-evaluate in 12 months.** |

**Two conclusions.**

First, the entire panorama-layout literature is scale-free. Every one of these papers reports results
in a "no-scale" (normalised by camera height) regime, and gets metres only when you hand it the
camera height. That is fine — ARKit *knows* the camera height, continuously, because it detects the
floor plane and tracks the device against it. So the assumption these methods need is one we can
satisfy for free. But it also means these methods add nothing on the scale question; they are
geometry-shape estimators only.

Second, the newer structured-output work (RoomFormer, SceneScript, SpatialLM) all consumes a metric
point cloud and emits something shaped almost exactly like `RawCapturedRoom`. That is the shape of
the eventual answer. It is not runnable on-device yet. A hand-written geometric equivalent —
RANSAC vertical planes → Manhattan/Atlanta snap → close the polygon — gets most of the way there
today, in a few hundred lines, with no model to ship or license.

---

## 6. On-device SLAM and dense reconstruction without LiDAR

**ARKit `ARWorldTrackingConfiguration` is the answer, and it is already in the codebase.**
`FrameCapture.swift` already imports ARKit and already reads an `ARSession` (currently one owned by
RoomPlan). What it gives us on a LiDAR-free iPhone:

- **Metric, gravity-aligned 6-DoF pose at 60 Hz** from visual-inertial odometry. This is the scale
  source. Apple's world-tracking documentation is explicit that motion-sensor fusion is what makes
  the pose model high-precision — the IMU is what disambiguates scale.
- **`planeDetection = [.horizontal, .vertical]`** — works without LiDAR (vertical since ARKit 1.5,
  iOS 11.3). Yields `ARPlaneAnchor` with a centre, an extent, **and a `geometry.boundaryVertices`
  polygon**, all in metres. Floors and walls, directly. The known weakness: blank white walls have
  too little texture, so vertical planes come in late and small. That is a *coaching* problem —
  "point at the corner", "sweep along the skirting board" — and `ScanCoach` is exactly the place to
  solve it.
- **`ARFrame.rawFeaturePoints`** — a sparse metric point cloud, a few hundred to a few thousand
  points. Too sparse to reconstruct from, perfect for **fitting the monocular depth model's relative
  output to metric scale**.
- **`raycast(_:allowing:alignment:)`** against estimated planes — turns a 2D detection into a metric
  3D position on the floor.
- **Not available without LiDAR:** `ARWorldTrackingConfiguration.sceneReconstruction` /
  `ARMeshAnchor` (mesh), and `ARFrame.sceneDepth`. So no dense mesh for free.

**Research SLAM systems are not an option.** MASt3R-SLAM (CVPR 2025) is the current state of the art
for real-time dense monocular SLAM and it runs at **15 FPS on a desktop RTX-class GPU** with a
~1 GB transformer in the loop; it is also scale-ambiguous by construction (monocular, no IMU).
VGGT and the DUSt3R/MASt3R family are feed-forward and impressive but are hundreds of millions to
billions of parameters and produce **up-to-scale** point maps. DROID-SLAM likewise. None of these are
phone-deployable in 2026, and none of them solve scale, which is the only thing we actually need
solving. **ARKit already beats all of them on the axis that matters, because it has an IMU and they
do not.**

---

## 7. Apple's Object Capture / PhotogrammetrySession

Not applicable, for three separate reasons, any one of which is fatal:

1. **It reconstructs objects, not rooms.** The whole API is built around orbiting a single object on
   a table. Apple's own guidance points room-scale users at `RoomCaptureSession` instead. Interiors —
   where the camera is *inside* the convex hull looking out — are the failure case for
   object-centric photogrammetry, not the use case.
2. **Scale.** Accurate scale in Object Capture comes from the LiDAR-derived depth channel. Without
   it you get a shape with an arbitrary scale factor, which is disqualifying per §3.
3. **Device support and cost.** On-device `PhotogrammetrySession` requires high-end hardware (the
   practical gate is a LiDAR-class SoC/GPU, which correlates exactly with the Pro models we are
   trying to stop depending on), and a reconstruction takes minutes, not seconds.

**Cubify Anything (Apple, CVPR 2025, arXiv 2412.04458) is far more interesting** and deserves its own
line. The Cubify Transformer (CuTR) predicts **3D oriented bounding boxes directly from 2D features
of a single RGB(-D) frame** — i.e. it outputs, natively, almost exactly `RawObject`
(transform + full extents + category). It recalls >62% of objects in 3D with depth, and the authors
report "promising RGB-only performance without architecture changes". The `apple/ml-cubifyanything`
repo is under the **Apple Sample Code License** (no research-only clause; commercially usable,
subject to the trademark restriction) — though the CA-1M *dataset* licence is separate and must be
checked independently if we ever fine-tune.

Caveats before anyone gets excited: it is a ViT-based detector at ~1024² input, not converted to
Core ML, not benchmarked on-device, and RGB-only 3D box *depth placement* is exactly where a
monocular model's scale ambiguity bites hardest. But if we feed it **ARKit-scaled depth** as the D
channel (from §4's depth model, metric-corrected against VIO), it becomes an RGB-D detector, which is
its strong configuration. **This is the single most promising learned component in the entire survey
for producing the `objects` half of `RawCapturedRoom`.** Worth a spike: convert CuTR to Core ML,
measure latency on an A18, and evaluate whether one inference per keyframe (not per frame) is
affordable.

---

## 8. Recommended architecture

A `CameraRoomScanner` conforming to `RoomScanning`, emitting the same `ScanEvent` stream, producing a
`RawCapturedRoom` that goes through the **existing, tested** `CapturedRoomConverter`. That last point
matters more than any model choice: every axis convention, floor rebasing, parent resolution and
confidence-based dropping is already written and tested against `RawCapturedRoom`. The new scanner's
only job is to fill that struct honestly.

```
ARWorldTrackingConfiguration           ← metric scale, gravity, 60 Hz pose. The foundation.
  ├─ ARPlaneAnchor (.vertical)         → wall candidates (centre, extent, boundaryVertices)
  ├─ ARPlaneAnchor (.horizontal)       → floor plane, and support surfaces for supportHeight
  ├─ rawFeaturePoints                  → sparse metric anchors
  │
  ├─ DepthAnythingV2-Small.mlpackage   → per-frame relative inverse depth (31 ms, ANE)
  │     └─ scale+shift least-squares fit to rawFeaturePoints  ⇒ METRIC dense depth
  │           └─ accumulate into a coarse voxel occupancy grid (room-space, ~5 cm)
  │                 ├─ vertical-plane RANSAC over occupied voxels → wall planes
  │                 │     └─ Atlanta-world snap + polygon closure → RawSurface(.wall/.floor)
  │                 └─ coverage/occupancy → ScanProgress + ScanCoach ("you haven't seen this corner")
  │
  └─ Vision (VNRecognizedObjectObservation / VNGenerateObjectnessBasedSaliency)
        └─ raycast + depth-backed 3D extent fit → gravity-aligned cuboid → RawObject
              └─ [stretch] Cubify Anything CuTR on RGB-D keyframes, replacing the hand-rolled fit
                    └─ existing Core/Understanding pipeline: GeometryPrior → Vision → gpt-5-mini
```

Notes on the pieces:

- **Coverage tracking is the differentiating feature, and it is free.** The occupancy grid plus the
  set of camera frusta the user has swept gives you, exactly, "where have I looked and where have I
  not". That is the live map the brief asks for, and it drops straight into `ScanProgress`
  (`walls`/`floor`/`openings`/`objects`) and `ScanCoaching`. RoomPlan's own coaching is *worse* than
  this, because RoomPlan won't tell you which quadrant of the room you skipped.
- **Openings.** Doors and windows are the weakest part of a camera-only path — RoomPlan gets them
  from depth discontinuities in a wall plane. Camera-only, expect to detect door-shaped rectangles
  from Vision plus a hole in the wall's occupancy, and expect to miss some. `ScanQualityReport` has
  an `openingCount` and the `.roomShape` / `.wallCompleteness` issues already; the honest move is to
  let the quality gate fail loudly rather than invent openings. Missing a door is an *egress-hazard*
  false negative, which is the worst kind of error this app can make — it must be surfaced, not
  smoothed over.
- **Nothing in `Core/Model`, `Core/Physics`, `Core/Seismic` or `Core/Risk` needs to change.**

### 8.1 The honest-accuracy work, which is not optional

The brief says the scan must be *honest about its accuracy*, and the app already has the vocabulary
for it. Concretely:

- Carry a **per-element scale confidence** through the scan and land it in the existing
  `RoomSurface.confidence` and `IdentificationProvenance.confidence` fields — driven by real signals:
  how many VIO feature points backed this plane, how large the depth-fit residual was, how long the
  device tracked without relocalising, whether `ARCamera.TrackingState` degraded (which
  `FrameCapture.trackingQuality` already computes).
- Add a **camera-scan provenance** so the report can say so. `IdentificationProvenance.Source` is the
  precedent; the room itself needs the equivalent. A `ScanQualityReport` issue case such as
  `.dimensionalUncertainty` fits the existing shape and would render in the existing quality-gate UI
  with no new screens.
- **Propagate dimensional uncertainty into the verdict the way friction and mass already are.**
  The app models ±25% friction and ±30% mass. A camera scan should contribute roughly **±6–10% linear**,
  which is ±20–33% in mass and ±6–10% in slenderness — the same order as the priors already in the
  model, which is the whole reason this is defensible. The Monte Carlo / interval machinery that
  already handles friction and mass should take a third input rather than growing a special case.
- **Expected accuracy, stated plainly for the user:** wall lengths within ~5–10%, object dimensions
  within ~10–15%, versus RoomPlan's 1–3% (which itself degrades to 5.7% on long walls). Objects the
  scanner missed entirely are the dominant error mode, not objects it mis-measured — which is why the
  coverage map, and the ability to say "I never saw this corner", is worth more than another
  centimetre of depth accuracy.

### 8.2 Rejected, and why

| Option | Why not |
|---|---|
| GaussianProperty (the paper) | Solves material assignment, not geometry; needs a metric reconstruction as input; GPU-minutes per object. §2. |
| Metric3D v2, UniDepth | Non-commercial licences. §4. |
| Depth Anything V2 Base/Large/Giant | CC-BY-NC-4.0. §4. |
| Depth Pro per-frame | Excellent and correctly licensed, but ~475 M params / 1.9 GB fp32 at fixed 1536². Keyframe-only fallback, not the live loop. §4. |
| Panorama layout nets (HorizonNet et al.) | Need a stitched 360° panorama we don't have, and are scale-free anyway. §5. |
| SpatialLM / SceneScript | Right output shape; 0.5–1 B params and needs a metric point cloud first. Re-evaluate in a year. §5. |
| MASt3R-SLAM / VGGT / DUSt3R | Desktop-GPU-class, and up-to-scale — they don't solve the one problem that matters. §6. |
| Object Capture / PhotogrammetrySession | Object-centric, scale needs LiDAR, minutes per reconstruction, Pro-class hardware. §7. |

---

## 9. References

- Xu et al., *GaussianProperty: Integrating Physical Properties to 3D Gaussians with LMMs*, arXiv:2412.11258 (15 Dec 2024) — https://arxiv.org/abs/2412.11258 · https://gaussian-property.github.io · https://github.com/xxlbigbrother/Gaussian-Property
- Bochkovskii et al., *Depth Pro: Sharp Monocular Metric Depth in Less Than a Second*, ICLR 2025, arXiv:2410.02073 — https://github.com/apple/ml-depth-pro (Apple Sample Code License) · https://huggingface.co/apple/DepthPro (1.9 GB checkpoint)
- *Depth Anything V2* — https://github.com/DepthAnything/Depth-Anything-V2 (Small: Apache-2.0; Base/Large/Giant: CC-BY-NC-4.0) · Core ML: https://huggingface.co/apple/coreml-depth-anything-v2-small (49.8 MB fp16; 31.1 ms iPhone 12 Pro Max, 33.9 ms iPhone 15 Pro Max) · https://github.com/huggingface/coreml-examples/blob/main/depth-anything-example/README.md
- Yin et al., *Metric3D v2*, arXiv:2404.15506 — BSD-2-Clause, non-commercial per model card
- Piccinelli et al., *UniDepth* (CVPR 2024) / *UniDepthV2*, arXiv:2502.20110 — CC-BY-NC-4.0
- Lazarow et al., *Cubify Anything: Scaling Indoor 3D Object Detection*, CVPR 2025, arXiv:2412.04458 — https://github.com/apple/ml-cubifyanything (Apple Sample Code License) · https://machinelearning.apple.com/research/cubify-anything
- Zou et al., *LayoutNet* (CVPR 2018); Sun et al., *HorizonNet* (CVPR 2019); Jiang et al., *LGT-Net* arXiv:2203.01824; *Atlanta scaled layouts* arXiv:2401.17058
- Yue et al., *RoomFormer* (CVPR 2023)
- *SpatialLM: Training LLMs for Structured Indoor Modeling*, NeurIPS 2025, arXiv:2506.07491 — https://github.com/manycore-research/SpatialLM
- Murai et al., *MASt3R-SLAM: Real-Time Dense SLAM with 3D Reconstruction Priors*, CVPR 2025, arXiv:2412.12392 — 15 FPS on desktop GPU
- Apple, *Understanding World Tracking* — https://developer.apple.com/documentation/arkit/understanding-world-tracking
- Apple, *3D Parametric Room Representation with RoomPlan* — https://machinelearning.apple.com/research/roomplan
- Internal: `docs/research/api-roomplan.md` §9.2 (RoomPlan accuracy envelope: 1–3 cm typical, +5.7% documented drift)
