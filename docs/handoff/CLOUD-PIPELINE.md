# Ledge cloud pipeline — the decided architecture

**Audience:** an engineer starting in a fresh session with no memory of the conversation that
produced this. You have the shipping iOS app (688 tests, LiDAR-only, untextured boxes) and a mandate
to make it work on any iPhone, look photorealistic, and shake the whole room — with the heavy work
on a cloud GPU.

**This document decides.** Where the research notes in `../research/cloud/` present options, this
picks one and says why. If you disagree with a choice, the reasoning is here and the underlying
research is one link away — but do not silently re-litigate. Every rejected option was rejected for a
stated reason.

**Companion documents.** `00-START-HERE.md` (the six rules), `01-CURRENT-STATE.md` (the codebase and
its ten already-fixed silent bugs), `../CAMERA-SCAN.md` (the on-device LiDAR-free design), and the
seven research notes in `../research/cloud/`:
`reconstruction.md`, `semantics.md`, `simulation.md`, `rendering-delivery.md`,
`azure-infrastructure.md`, `capture-and-guidance.md`, `ios-integration.md`.

---

## 0. Epistemic status — read this before quoting any number

**Nothing in this pipeline has been built or measured.** No GPU was provisioned, no splat was
trained, no video was reconstructed, no Azure resource was created, no frame was rendered on a phone.
Every runtime, accuracy and cost figure below is one of:

| Tag | Meaning |
|---|---|
| **[code]** | Read from this repository's Swift source. Ground truth about what the app does today. |
| **[priced]** | Queried live from the Azure Retail Prices API on 2026-08-02. A real list price, not what you will pay with credits. |
| **[quoted]** | From a paper, repo README, vendor doc or SDK header, cited. Someone else measured it, not us, and not on our data. |
| **[derived]** | Arithmetic on a **[quoted]** or **[code]** number. The inputs are always stated. |
| **[judgement]** | An inference. Not measured, not published. A hypothesis with a test attached. |

**The three numbers most likely to be wrong, in order:**

1. **GPU-minutes per room** (§6). The anchor is gsplat's published 19.39 min for 30k iterations on an
   A100 **[quoted]**; everything downstream is arithmetic on a guess. If a room takes 40 minutes
   instead of 12, every cost figure here is 3× too low. **Measure this on day one.**
2. **Metric scale error of ±2–3 %** (§3). **[derived]** from ARKit's published drift figures. It is
   the number the whole product's honesty rests on and it is not a measurement. §8 Gate A turns it
   into one.
3. **Whether the Azure Container Apps consumption-GPU replica bills the full 24 vCPU / 220 GiB slab
   or the requested CPU/RAM.** Two sources say the slab **[quoted]**; it is a 2.6× swing on the
   largest line in the bill. Settle it with the first invoice.

**Confidence in the headline architecture:**

| Claim | Confidence |
|---|---|
| Ship geometry to the phone, render on device, keep the seismic engine where it is | **Very high** |
| ARKit poses define the metric frame; the reconstruction conforms to them, never the reverse | **Very high** |
| gsplat + SPZ + per-object segmentation is the right appearance stack | **High** |
| SAM 3.1 concept prompts → 3D fusion → gravity-aligned OBB is the right semantics stack | **Medium-high** (architecture), **low** (any accuracy number) |
| Residual metric scale error 2–3 % on a clean non-LiDAR capture | **Medium** |
| $1.43/room on Azure at 12 min pipeline | **Medium** — unit prices solid, quantities guessed |
| Object detection recall on real furniture | **Unknown.** There is no published indoor/furniture number for SAM 3. |

---

## 1. The decision, in one page

### 1.1 The pipeline

```
┌── PHONE (any iPhone, iOS 18+) ────────────────────────────────────────────────────┐
│  ARKit ARWorldTrackingConfiguration, worldAlignment = .gravity                     │
│  Guided capture, 90–150 s, live coaching + coverage dial + keyframe tick ring      │
│                                                                                    │
│  Uploads a CAPTURE PACKAGE — not a video:                                          │
│    250 HEIC keyframes, 1920×1440, native sensor landscape        ~75 MB            │
│    poses.jsonl — EVERY frame at 30 Hz, per-frame K, metric       ~180 KB gz        │
│    plane sidecar — ARPlaneAnchor set, floor height, gravity      ~50 KB            │
│    person masks (RLE) + specular-region hints                    ~2 MB             │
│    [LiDAR devices] RoomPlan CapturedRoom JSON + sceneDepth @2 Hz  ~4 MB            │
└────────────────────────────────┬───────────────────────────────────────────────────┘
                                 │  Azure Blob, Put Block, background URLSession
┌── AZURE (Container Apps Job, Consumption-GPU-NC24-A100, West US 3) ───────────────┐
│  0  PREFLIGHT (CPU, ~30 s)  pose-triangulation smoke test. Reject before GPU.      │
│  1  GEOMETRY                                                                       │
│       LiDAR path : RoomPlan JSON IS the geometry. No SfM. No scale problem.        │
│       Base path  : COLMAP 3.x `point_triangulator`, ARKit poses FIXED,             │
│                    per-image PINHOLE intrinsics, sequential_matcher.                │
│       Fallback   : MapAnything (arXiv:2509.13414) with poses + intrinsics +        │
│                    is_metric_scale=True. Apache-2.0 weights.                        │
│       SCALE GATE — five checks (§3.4). Fail ⇒ no verdict, tell the user.           │
│  2  APPEARANCE  gsplat v1.5+ (Apache-2.0), MCMC densification, Mip-Splatting        │
│                 filters, PhysGaussian anisotropy regulariser (r=4), 1 M cap,        │
│                 SH degree 1, poses FROZEN at the metric solution.                   │
│  3  SEMANTICS   SAM 3.1 image-PCS on 60 keyframes, prompted with the 176 noun       │
│                 phrases already in ObjectTypeMatcher.keywords. Depth RENDERED       │
│                 FROM the trained splat. 3D fusion → gravity-aligned OBB via         │
│                 rotating calipers → 10° wall snap → RoomPlan-convention room.json.  │
│  4  PACKAGING   per-splat objectID; interior filling; boundary erosion 1.5 cm;      │
│                 static shell + per-object clusters as SPZ; LOD0; crops; manifest.   │
└────────────────────────────────┬───────────────────────────────────────────────────┘
                                 │  ~20 MB reconstruction bundle, Blob + SAS
┌── PHONE ──────────────────────────────────────────────────────────────────────────┐
│  CloudRoomImporter → RawCapturedRoom → CapturedRoomConverter (UNCHANGED)           │
│                    → ScanResult → S-10 review → the entire existing app            │
│                                                                                    │
│  SIMULATION RUNS ON THE PHONE, EXACTLY AS IT DOES TODAY.                           │
│  Splat clusters are a SKIN slaved to the RealityKit bodies. Zero authority.        │
│  Whole-room shake = camera offset of −x_g(t) in SimulationView.applyCamera().      │
└────────────────────────────────────────────────────────────────────────────────────┘
```

### 1.2 Named and versioned

| Stage | Choice | Version / identifier | Licence |
|---|---|---|---|
| Capture | ARKit `ARWorldTrackingConfiguration`, `.gravity` | iOS 18.0 floor | — |
| Ingest | Azure Blob Block Blob + Storage Queue | — | — |
| Preflight | COLMAP triangulation-only smoke test | COLMAP 3.11+ | BSD-3 |
| Geometry (LiDAR) | Apple RoomPlan `CapturedRoom` | iOS 18 | — |
| Geometry (base) | COLMAP `point_triangulator` + `model_aligner` | COLMAP 3.11+ | BSD-3 |
| Geometry (fallback) | **MapAnything** | arXiv:2509.13414, 3DV 2026, weights `facebook/map-anything-apache` | **Apache-2.0** |
| Splatting | **gsplat** | nerfstudio-project/gsplat ≥ v1.5.3, MCMC strategy | **Apache-2.0** |
| Splat filters | Mip-Splatting 3D smoothing + 2D Mip filter | CVPR 2024 | — |
| Regulariser | PhysGaussian `L_aniso`, r = 4 | arXiv:2311.12198 §appendix | idea only, ~5 lines |
| Segmentation | **SAM 3.1** | `facebook/sam3.1`, release 27 Mar 2026 | SAM License — commercial OK, gated download |
| Wire format | **SPZ** | Niantic `spz` v4 | MIT |
| Compression tool | `playcanvas/splat-transform` | v3+ | MIT |
| Client decode | MetalSplatter `SplatIO` `SPZSceneReader` | v1.0.1 | MIT |
| Client render | `LowLevelMesh` + custom Metal compute + global radix sort, inside `RealityView` | iOS 18+ | — |
| Client render (later) | RealityKit `GaussianSplatComponent` | iOS 27.0 | — |
| Physics | **Unchanged.** `RigidBlockSolver` + `RiskEngine` on device | — | — |
| Compute | Azure Container Apps **Job**, `Consumption-GPU-NC24-A100` | West US 3 | — |
| Registry | Azure Container Registry, Basic | — | — |
| Auth | Apple App Attest → API managed identity → user-delegation SAS | — | — |

### 1.3 The five sentences that matter

1. **ARKit VIO pose is metric on a non-LiDAR iPhone** (established in `../research/camera-scan-arkit.md`
   §2, from Apple's own statements plus the Li et al. Sensors 2022 benchmark). The phone therefore
   ships a metrically-scaled camera trajectory. **The server's job is to honour that frame, never to
   re-solve it.** This single fact removes the hardest problem in monocular reconstruction and it is
   why this architecture works at all.
2. **The simulation stays on the phone.** It is 688-tests-validated, it is the most valuable code in
   the product, and shipping geometry instead of pixels means the user can orbit, scrub and re-run at
   a different magnitude offline, for free.
3. **The server must return a *segmented* scene** — a static shell with movable furniture removed,
   plus one splat cluster per object. A monolithic splat bakes the bookcase into the room, and a grey
   box would topple through a photoreal ghost of itself. This is a hard server requirement that comes
   from a client rendering constraint.
4. **The cloud's output is converted into `RawCapturedRoom` and run through the existing, tested
   `CapturedRoomConverter`.** Nothing downstream of that type changes. Not the physics, not the risk
   engine, not the report, not one of the 688 tests.
5. **Never gate the risk report on the photorealism.** The phone runs its full existing pipeline from
   plane anchors and detected objects while the server works, and shows a provisional verdict in
   under 30 seconds. The failure mode of the entire cloud investment becomes "the app works but looks
   like it does today", which is survivable.

---

## 2. Why — and what was rejected

### 2.1 The four decisions with real alternatives

**A. Ship geometry, not pixels.**
Rejected: cloud pixel streaming over WebRTC. Not on cost — a 3-minute interactive session is
$0.02–0.11 of GPU **[derived]** — but because it forces `EarthquakeSimulator`, `SimulationScenario`,
`MassEstimator`, `FrictionDatabase` and the RealityKit physics contract onto a Linux GPU box. That is
a permanent fork of the best-tested code in the app, in a second language, with a second set of bugs.
It also adds a signalling server, a matchmaker, a TURN server, a VMSS with a warm pool, and a native
WebRTC iOS client — and Microsoft's own `Azure/Unreal-Pixel-Streaming` reference solution is
**archived**, last pushed 2024-06-17 **[quoted, verified via GitHub API]**. The feasibility is not in
doubt either way: PlayCanvas measured an iPhone 13 Pro Max (A15, 2021) at **77.6 fps for 1 M
Gaussians** in a *browser* via WebGPU **[quoted]**. A native Metal renderer on an A17+ has room.

**B. ARKit poses define the frame; the neural model conforms.**
Rejected: letting VGGT (or any DUSt3R-family model) define the coordinate frame. **VGGT's output is
up to an unknown scale** — it is trained against ground truth normalised so the mean point-to-origin
distance is 1 **[quoted]**, and three follow-up papers (LiDAR-VGGT, HyVGGT-VO, SwiftVGGT) exist
purely to bolt Umeyama Sim(3) alignment onto it **[quoted]**. There is a sentence in the VGGT paper
("unlike DUSt3R, we do not apply such normalization to the predictions") that reads the opposite way
at a glance; it is a trap, and the follow-up literature settles it. VGGT's default weights are also
**non-commercial** — the commercial checkpoint needs an application form **[quoted]**.
A wrongly-scaled room is the most dangerous failure this app can have, because **nothing about it
looks wrong**: `Extents.governingHalfWidth` enters the rocking threshold linearly, volume enters mass
cubed, so a 15 % linear error is a 15 % slenderness error *and* a 52 % mass error, in the same
direction **[derived, from `RigidBlockSolver`]**.

**C. The analytic solver keeps the verdict. Always.**
Rejected: Rapier, or any rigid-body engine, as the source of truth. Not because Rapier is bad — its
determinism story is the best available — but because **Dimforge's own published 2026 roadmap says
the solver is not yet accuracy-grade for robotics** and 2025 shipped two explicit accuracy-for-speed
trades (manifold reduction to 4 contacts, a "simplified 3D friction model") **[quoted]**. More
fundamentally, the earthquake-engineering literature that benchmarks physics engines against
Housner's closed-form rocking solution finds that matching it needs **10³–10⁴ solver iterations**
versus the 4–20 game engines use **[quoted]**. Ledge already discovered this empirically:
`OutcomeReconciler.swift:9-12` states as a fact about the shipping app that *"the engine is known to
over-damp rocking and therefore under-predict overturning"* **[code]**. That is not a RealityKit
defect; it is the generic behaviour of a regularised contact solver on a corner-pivot problem.
A better engine improves the *visuals*. It does not license moving the verdict.

**D. Rigid proxies drive splat groups. Not particle physics on the Gaussians.**
Rejected: PhysGaussian / MPM-on-splats, and the whole "what you see is what you simulate" family.
Five independent reasons, any two sufficient: (i) MPM resolves contact through a background Eulerian
grid and **smears the corner pivot that *is* the physics**; (ii) the authors state
*"material parameters are manually set"* **[quoted]**, and the automation story is GaussianProperty,
whose mass **absolute percentage error is 1.609 — typically ~160 % off** **[quoted]**, against
Ledge's catalogue-clamped priors with an explicit ±30 % band; (iii) the published FPS numbers
(25–36 fps) are for **one object in a unit cube on a 3090**, and no room-scale number is published
anywhere; (iv) there is no analogue of `DisplayContract.maxAllowedAssistFraction = 0.35` **[code]**
for a continuum particle cloud, so you lose the legitimacy argument; (v) even CVPR-Findings-2026 RAF,
the most scene-level attempt, publishes **no runtime at all**, which is itself informative.

### 2.2 The peer proposal, scored

HazardTwin proposes **VGGT → gsplat → SAM 3 → GaussianProperty → Rapier**. The overall *shape* —
video → splats → segment → proxy physics → render — is correct, and credit is due for that.

| Stage | Verdict |
|---|---|
| **VGGT** | **Dated, and the critical gap is unaddressed.** Up-to-scale (§2.1B); default weights non-commercial; superseded by MapAnything (metric by design, accepts our poses, Apache-2.0 weights) and π³ (better accuracy, but CC-BY-NC weights — blocked). A pipeline that puts VGGT under a safety verdict about metres, with no metric-anchoring stage, has a hole in it. **Replaced.** |
| **gsplat** | **Right, and the best-argued item in the proposal.** Adopted verbatim, plus Mip-Splatting filters and a hard 1 M Gaussian cap for cost predictability. Note the trap the proposal avoids by luck: the original INRIA 3DGS licence is **non-commercial** and people vendor it without noticing. |
| **SAM 3** | **Right.** Licence fetched and read in full: royalty-free commercial use, no MAU cap, no branding requirement **[quoted]**. Adopted as SAM 3.1. Two things the proposal is silent on: the weights are HF-gated (bake them into the image), and **lifting 2D masks to 3D is an entirely separate unstated problem** — §4 of `semantics.md` writes that algorithm out. |
| **GaussianProperty** | **Rejected.** The repo was fetched and inspected: 9 Python files, **no 3DGS code, no multi-view voting code, no material property tables, and no LICENSE file** (= all rights reserved) **[quoted]**. The one released prompt asks for Shore hardness over 10 materials. Adopting it would be a measurable regression in the app's core number. The *idea* of multi-view voting is worth ~40 lines and is adopted in §7 WP-11. |
| **Rapier** | **Rejected.** §2.1C. |

**What HazardTwin is missing entirely,** and these are the parts that make it a product rather than a
demo: the metric scale question, the reference-frame question, the verdict-consistency contract,
determinism, per-splat covariance and spherical-harmonic transformation under rotation, the
moving/static boundary artefacts, and any statement of what the simulation is *for*.

---

## 3. The honest accuracy statement

This section is not optional and its numbers must not be softened. The app's existing character is
that it publishes its friction variance, its mass ranges and its reasoning. This path must do the
same, and it starts from a *worse* position than the LiDAR path, not a better one.

### 3.1 Expected metric scale error

| Path | Room dimension error (1σ) | Basis |
|---|---|---|
| **LiDAR hybrid** — RoomPlan geometry, cloud appearance only | **±1–3 cm typical**, one documented +5.7 % worst case | **[quoted]**, RoomPlan's own envelope (`../research/api-roomplan.md` §9.2). Unchanged from today. |
| **Guided non-LiDAR**, poses supplied as *fixed extrinsics* (COLMAP `point_triangulator`) | **±2–3 %** | **[derived]** — see budget below. **NOT MEASURED.** |
| **Guided non-LiDAR**, post-hoc Sim(3) alignment only (`model_aligner`) | **±3–5 %** | **[derived]** |
| **Bring-your-own video**, user confirms room width | **±12 %** | **[judgement]**, from monocular metric-depth model accuracy (±10–20 % indoor **[quoted]**) tightened by one user-confirmed dimension |
| **Bring-your-own video**, user skips the confirmation | **±20 %, and mass figures are suppressed** | **[judgement]** |

The error budget behind ±2–3 % **[derived]**, with ARKit final drift of 0.02–0.26 m over 50–70 m
paths **[quoted, Li et al. 2022]** against a room walk of 8–20 m:

| Source | Contribution to a wall length |
|---|---|
| ARKit VIO scale bias | 0.5–1 % (the Li benchmark found no *systematic* scale error) |
| Sim(3) statistical error in `s` | < 0.1 % (one parameter, 250 observations, 10 m baseline) |
| Reconstruction warp not absorbed by one global `s` | 1–2 % (fixed extrinsics mostly removes this) |
| Intrinsics / principal-point convention error | **0–2 %** — zero if correct, systematic if not. §4.6. |
| Where a wall "is" behind furniture | 2–5 %. **Dominates once scale is right.** |

### 3.2 Expected object dimension error

Worse, and less certain, than the room.

| Quantity | Expectation | Basis |
|---|---|---|
| Object axis **directly observed from ≥ 4 azimuth sectors** | ±5–10 % | **[judgement]** |
| Object axis **observed from < 90° of azimuth** | **±25 % linear ⇒ ±95 % mass** | **[derived]**, mass ∝ linear³ |
| `baseHeightAboveFloor` | **The dangerous one.** Step thresholds at 0.05 m and 0.40 m **[code]** — a 6 cm error flips `freestanding` → `wallMounted`, which changes the failure mode entirely | **[code]** |
| Object **detection recall** on real domestic furniture | **Unknown. There is no published number.** | SAM 3's paper reports no indoor/furniture breakdown. The nearest proxy is SpatialLM 1.1 at **F1@0.5 IoU = 52.6** **[quoted]** — read that as "roughly half the objects get a box you'd defend at 50 % IoU". |
| Mass | **Unchanged: catalogue-clamped ±30 %** | **[code]**. The cloud does **not** estimate mass. Best published VLM mass APE is 0.767 (~77 % typical error) **[quoted]**; the app's measured-volume × bounded-density approach is structurally better. |

**The specific silent failure to guard against:** a wardrobe seen only frontally gets a tight box
whose depth is the depth of the visible *shell*, ~0.15 m. `GeometryPrior.storageShortlist` then
classifies it as a bookcase (depth < 0.45 m), which changes its density prior from 110 to
200 kg/m³ and its mass by ~4× **[code]**. The lifter must never let a tight fit on a partial
observation pass as a measurement — §4.4 requires per-axis observability tracking.

### 3.3 How the app must communicate this

Six rules. Each is enforceable and each has a test.

1. **Badge the source at every surface** — library row, room header, findings, PDF, share card.
   `LiDAR` / `Photo` / `Video` / `Demo`. `../CAMERA-SCAN.md` §5.3 already established this rule; apply
   it with the same seriousness here.
2. **Publish a band range, not a point verdict**, for any non-LiDAR room. A ±12 % dimensional error
   moves objects across risk bands; run the existing sensitivity sweep and publish the range.
3. **A cloud room publishes no tighter an uncertainty than the on-device camera path until it has
   been measured** — on the synthetic harness *and* against a tape measure. Writing "±5 %" into
   `provenance.json` because it feels right is exactly the failure mode this document exists to
   prevent. `manifest.metrics.estimated*ErrorPct` is the server's **self-report**: telemetry, not
   truth.
4. **Suppress absolute mass figures on the BYO-video path.** A 20 % scale error changes *nothing*
   about whether an object tips (`aspectRatio = halfWidth/comHeight` is scale-invariant **[code]**)
   but shifts mass by **+73 %** **[derived]**. Show the verdict; band or hide the kilograms.
5. **Say what we could not see.** "I only ever saw the front of this wardrobe" is worth more to a
   user than another centimetre of accuracy on the ones we did see. Feed per-axis observability into
   the existing Monte Carlo machinery as a *third* uncertainty input alongside friction (±25 %) and
   mass (±30 %) **[code]** — not as a special case.
6. **`isAnchored` is never set by a model.** Ever. Base rate is 27 % of US households / 37.1 % in a
   Japanese survey **[quoted]**, and the *per-object* rate is lower — the correct prior is "not
   anchored", at 4:1 or worse. `RoomModel.swift:247` already defaults it to `false` **[code]**; that
   default must never be softened. A false "anchored" silently deletes the top hazard from the report
   and the user never learns it existed. Anti-tip brackets and straps sit at the **top rear of the
   unit, against the wall** — occluded in essentially every handheld sweep. **This is an occlusion,
   not a recognition problem.** No model fixes it, photorealism does not fix it. Ask the user about
   the top 3–5 by `rankedByRisk`, with their own photoreal render beside the question.

### 3.4 The scale gate — refuse rather than guess

If any of these trips, **do not produce a safety verdict**. Return the splat if you have one, mark the
room `scaleUnverified`, and tell the user plainly. **[judgement]**, thresholds from
`reconstruction.md` §4.5:

```
sim3_rms_residual / trajectory_extent            > 0.02   → warped reconstruction
|scale_from_pose_fit − scale_from_point_fit|     > 3 %    → inconsistent channels
fraction of kept frames with trackingState != .normal > 15 %  → poses untrustworthy
model_aligner RANSAC inlier fraction             < 0.80   → outlier poses
estimated ceiling height outside 2.0–3.5 m                → sanity
reconstructed wall plane vs ARKit ARPlaneAnchor  > 0.20 m → disagreement with the free witness
```

**A gate that has never been seen to fire is not a gate.** Gate C in §8 requires injecting a
synthetic 5 % pose scale error and confirming it trips.

---

## 4. The data contract

Two directions. Both versioned, both rejecting unknown majors.

### 4.1 Upward — the capture package, `ledge.capture/1`

```
capture-<uuid>.ledgecap/
  manifest.json          ~8 KB    conventions, device, planes, coverage, consent
  poses.jsonl.gz         ~180 KB  one line per ARFrame at 30 Hz — EVERY frame, not just keyframes
  frames/000000.heic …   ~75 MB   250 keyframes, 1920×1440, q0.85, native sensor landscape
  masks/000000.rle …     ~2 MB    person segmentation, if supported (A12+)
  thumb.jpg              ~40 KB
```

**Why keyframes and not video.** Three independent reasons **[derived + judgement]**: 250 HEIC stills
are ~75 MB versus 100–175 MB for equivalent-quality HEVC; inter-frame compression is *spatially
structured noise that changes between views*, which is precisely the signal 3DGS explains by inventing
floating Gaussians; and frame selection belongs where the pose, tracking state, exposure and coverage
metadata live — on the phone. The BYO-video path is the exception and uploads the original file,
because there the server has no metadata the phone withheld.

`poses.jsonl`, one object per ARFrame:

```jsonc
{"i":42,"t":18234.5613,"kf":1,"img":"frames/000042.heic",
 "T":[16 floats, COLUMN-major, camera→world, metres],
 "K":[fx,fy,px,py],"res":[1920,1440],
 "ts":0,"tsr":0,"wms":3,
 "exp":0.0083,"eoff":-0.1,"amb":742,"cct":3900,
 "blur":1.9,"sharp":0.71,"person":0.0}
```

Non-negotiable conventions, each of which is silent and catastrophic if wrong:

1. **`i` is the join key. Never the timestamp, never `index × 1/fps`** — ARKit drops frames under
   thermal pressure. Frames and poses come from the *same* `ARFrame`, so association is by identity
   and the synchronisation problem does not exist.
2. **Column-major `simd_float4x4`**, camera→world, ARKit convention (+Y up, −Z forward).
   Server-side: `worldToCamera_OpenCV = F · C⁻¹` where `F = diag(1, −1, −1, 1)`.
   Sanity check: with `C = I`, a world point at `(0,0,−1)` maps to `(0,0,+1)` — in front of the
   OpenCV camera. Correct.
3. **Per-image intrinsics are mandatory.** Autofocus stays enabled (disabling it costs tracking
   quality) and focusing changes the effective focal length. A pipeline that assumes one shared `K`
   is subtly wrong everywhere and looks like "the splat is a bit soft". **This is the single most
   likely silent failure in the whole design.**
4. **COLMAP's principal point is top-left-origin; ARKit's and OpenCV's is pixel-centre.**
   `cx_colmap = cx_arkit + 0.5` **[quoted]**. Getting this wrong is a sub-pixel systematic bias that
   surfaces as slightly wrong wall lengths.
5. **Save frames in native sensor landscape (1920 wide × 1440 tall). Do not rotate. Do not write an
   EXIF orientation tag.** `intrinsics` describe *that* buffer. The repo's `FrameCapture.swift`
   already depends on this **[code]**.
6. **ARKit exposes no distortion coefficients** **[SDK]**. Model as pinhole, or let the
   reconstruction refine `SIMPLE_RADIAL` with extrinsics held fixed. The second is better.

`manifest.json` must declare `"scaleIsAuthoritative": true`. That is not decoration — it is the
instruction that the server aligns rigidly to the supplied poses rather than scale-solving
independently. If the server ever needs to disagree it must say so with a `scaleCorrection` factor
and a reason, and the client surfaces it as a quality warning.

### 4.2 Downward — the reconstruction bundle, `ai.skarmy.ledge.reconstruction` v1

```
reconstruction-<jobId>/
├── manifest.json                 the versioned index; validate before trusting anything else
├── room.json                     geometry in RoomPlan conventions → RawCapturedRoom
├── scene/
│   ├── scene_lod0.spz            ~150–250 k splats, SH0    →  ~2–3 MB   (shows in ~1 s)
│   ├── scene.spz                 static shell, furniture REMOVED, SH1
│   └── objects/<objectId>.spz    one cluster per movable object, room space
├── crops/<objectId>.jpg          best view of each object, for Core/Understanding
├── thumbnail.heic
└── diagnostics.json              never parsed for behaviour; debug screen only
```

`manifest.json`:

```json
{
  "schema": "ai.skarmy.ledge.reconstruction",
  "version": 1,
  "jobId": "5f0f…", "captureId": "9ab2…",
  "createdAt": "2026-08-02T09:41:13Z",
  "pipeline": { "name": "ledge-recon", "version": "0.4.1", "commit": "a1b2c3d" },

  "frame": {
    "convention": "roomplan",
    "unit": "m", "up": "+Y", "handedness": "right",
    "gravityAligned": true,
    "origin": "capture-session-origin",
    "scaleSource": "arkit-vio | roomplan | mono-depth | user-confirmed",
    "scaleCorrection": 1.0,
    "scaleCorrectionReason": null
  },

  "geometry": { "path": "room.json", "sha256": "…" },

  "splat": {
    "format": "spz/4",
    "shDegree": 1,
    "lod0":   { "path": "scene/scene_lod0.spz", "gaussians": 214000, "bytes": 2_640_000, "sha256": "…" },
    "static": { "path": "scene/scene.spz",      "gaussians": 486210, "bytes": 21_884_112, "sha256": "…" },
    "splatToRoom": [16 floats, column-major],
    "clusters": [
      { "objectId": "…", "path": "scene/objects/….spz",
        "gaussians": 38400, "bytes": 1_740_221, "sha256": "…",
        "centroid": [1.24, 0.88, -2.05], "extents": [0.82, 1.90, 0.34],
        "interiorFilled": true }
    ],
    "captureEnvelope": [[x,y,z], …]
  },

  "crops": [ { "objectId": "…", "path": "crops/….jpg", "sha256": "…" } ],
  "thumbnail": { "path": "thumbnail.heic", "sha256": "…" },

  "scale": {
    "gatePassed": true,
    "sim3RmsResidualM": 0.019,
    "trajectoryExtentM": 11.4,
    "residualRatio": 0.0017,
    "poseVsPointScaleDeltaPct": 0.8,
    "ransacInlierFraction": 0.94,
    "normalTrackingFraction": 0.97,
    "planeAgreementMaxM": 0.06
  },

  "metrics": {
    "framesUsed": 214, "reconstructionSeconds": 187.4,
    "coverageFraction": 0.86,
    "estimatedRoomDimensionErrorPct": 3.0,
    "estimatedObjectDimensionErrorPct": 14.0
  },

  "objectObservability": [
    { "objectId": "…", "azimuthSectorsSeen": 2, "azimuthSpanDeg": 74,
      "underDeterminedAxis": "depth", "keyframeCount": 11,
      "baseObserved": false, "leaningDeg": 0.0 }
  ],

  "warnings": [
    { "code": "wall_low_coverage", "severity": "warn",
      "surfaceId": "…", "message": "One wall was only partly visible." }
  ]
}
```

`room.json` — deliberately RoomPlan's exact shape, because it decodes into `RawCapturedRoom`:

```json
{ "identifier": "b0f1…",
  "walls": [Surface…], "doors": [Surface…], "windows": [Surface…],
  "openings": [Surface…], "floors": [Surface…], "objects": [Object…] }
```

```json
Surface {
  "identifier": "uuid",
  "kind": "wall|door|window|opening|floor|ceiling",
  "isOpen": false,
  "confidence": "high|medium|low",
  "transform": [16 floats, COLUMN-major],
  "dimensions": [width, height, depth],
  "parentIdentifier": null,
  "completedEdgeCount": 4,
  "polygonCorners": [[x,y,z], …]
}
Object {
  "identifier": "uuid",
  "category": "storage|refrigerator|stove|bed|sink|washerDryer|toilet|bathtub|
               oven|dishwasher|table|sofa|chair|fireplace|television|stairs|unknown",
  "confidence": "high|medium|low",
  "transform": [16 floats, COLUMN-major],
  "dimensions": [width, height, depth],
  "parentIdentifier": null
}
```

**The thirteen conventions.** Each is stated in `CapturedRoomConverter.swift:8-33` as a property of
RoomPlan that the converter depends on **[code]**. Getting any one wrong is silent.

1. Column-major, 16 floats, matching `simd_float4x4(SIMD4, SIMD4, SIMD4, SIMD4)`.
2. **Transforms are centred** — `columns.3` is the bounding-box **centroid**, not a corner and not
   the base. Off-by-half-height doubles every object's centre-of-mass height and therefore every
   slenderness ratio and every risk band.
3. Transforms are **orthonormal with no scale**. Size lives only in `dimensions`.
4. `dimensions` are **full extents**, not half-extents. `x = width, y = height, z = depth`, metres.
5. **Vertical planes**: local +X is width in the world XZ plane, +Y is world up, +Z is the normal,
   and `dimensions.z ≈ 0`. The converter substitutes a nominal 1 cm thickness; do not invent one.
6. **Floors use a rotated local frame**: local **+Z is the vertical normal**, +X/+Y span the floor
   plane, so a floor's `dimensions.y` is a *horizontal* extent. Sending a floor in the wall
   convention produces a two-metre-thick floor.
7. Y-up, right-handed, metres, gravity-aligned. Yaw is the only informative rotation for objects.
8. **The origin can be anywhere** — the converter rebases the floor to `y = 0` and centres the
   footprint. Do not pre-rebase. But *do* declare the origin, because the splat must be in the same
   frame.
9. `parentIdentifier` is a **semantic hint, not a support relation**. The converter resolves support
   geometrically and will override you.
10. `category` must be one of the **16 strings** at `ObjectCatalog.swift:543-563` plus `unknown`.
    Anything else silently becomes `.unknown` — a real object with a generic mass prior, which is
    worse than a typo because it looks like it worked. The SAM 3 concept label → RoomPlan category
    map is ~52 lines and is the inverse of the one already in `ObjectTypeMatcher` **[code]**.
11. `confidence` is the three-valued RoomPlan scale, which the converter turns into 1.0 / 0.7 / 0.3
    and then uses as a **drop threshold at 0.5**. So `low` means **"this object will be deleted"**.
    Use it deliberately.
12. `completedEdgeCount` (0…4) drives a real safety gate — the converter fails the scan if fewer than
    80 % of walls report 4 **[code]**. A server that always sends 4 disables the check; one that
    always sends 0 fails every scan. Send the honest count of observed edges.
13. `polygonCorners` are in the element's **local** frame and drive the shoelace floor-area
    calculation, which matters for L-shaped rooms. Send them for floors at minimum.

### 4.3 The field-by-field map onto `ScannedRoom`

The client never constructs `ScannedRoom` directly. It constructs `RawCapturedRoom` and calls the
existing converter.

| `room.json` | `RawCapturedRoom` | What the **unchanged** `CapturedRoomConverter` produces |
|---|---|---|
| `identifier` | `.identifier` | `ScannedRoom.id = ScanIdentity.derive(id, salt:"room")` — deterministic, so re-import yields the same room id |
| `walls[]` / `doors[]` / … | `.walls` / `.doors` / … (kept disjoint) | one `RoomSurface` each |
| `Surface.transform` | `RawSurface.transform` | `placement.centre` = translation, **rebased**; `placement.yaw = atan2(c0.z, c0.x)` |
| `Surface.dimensions` | `RawSurface.dimensions` | `Extents`; floors/ceilings map `(x, nominal, y)`, vertical planes `(x, y, max(z, nominal))` |
| `Surface.confidence` | `RawSurface.confidence` | `RoomSurface.confidence` = 1.0/0.7/0.3. **Surfaces are never dropped by confidence** |
| `Surface.completedEdgeCount` | `RawSurface.completedEdgeCount` | `ScanQualityReport.completeWallFraction` → `.wallCompleteness` issue |
| `Surface.polygonCorners` | `RawSurface.polygonCorners` | `ScanQualityReport.floorArea` → `.roomShape` issue |
| `Object.identifier` | `RawObject.identifier` | `ScannedObject.id = derive(…, salt:"object")`, plus `sourceIdentifiers` for crop re-keying |
| `Object.category` | `RawObject.category` | `ObjectType` via `candidates(forRoomPlanCategory:)` + `GeometryPrior`; recorded in `IdentificationProvenance.scannerCategory` |
| `Object.confidence` | `RawObject.confidence` | `IdentificationProvenance.confidence`; **< 0.5 ⇒ dropped**, counted in `droppedObjectCount` |
| `Object.transform` | `RawObject.transform` | `placement.centre` (rebased, then **re-seated** onto the resolved support), `placement.yaw` |
| `Object.dimensions` | `RawObject.dimensions` | `Extents`; any dimension < 0.02 m ⇒ dropped |
| `Object.parentIdentifier` | `RawObject.parentIdentifier` | a hint to `supportHost`; real support resolved geometrically, bottom-up |
| — | — | `ScannedObject.mass` from `MassEstimator.mass(type:extents:)` — **server never sends mass** |
| — | — | `mounting` from `ObjectType.defaultMounting`; `loading = .partial`; `centreOfMassHeight` from the type prior |
| `manifest.metrics` / `warnings` / `objectObservability` | — | **not part of the room.** Stored in `provenance.json`, a sidecar |

**The server must not send:** `mass`, `centreOfMassHeight`, `loading`, `mounting`, `isAnchored`,
`supportedBy`, `supportHeight`, `note`, `RoomKind`, `BuildingContext`. The app owns these and would
have to ignore them.

### 4.4 Client-side validation, before import

`ReconstructionValidator` rejects the **whole bundle** rather than importing a broken room. It is a
pure function over decoded values and should have the densest unit tests in this work, including a
corpus of deliberately-corrupt fixtures. It is the only thing between a server regression and a
physics engine confidently reporting nonsense.

- `schema` matches; `version ≤ client max` (greater ⇒ "Update Ledge to open this room", mirroring
  `RoomStoreError.schemaTooNew`); unknown *fields* ignored; unknown `warnings[].code` renders its
  `message` and nothing else.
- Every asset present, size and **sha256** match. A mismatch is `malformedReconstruction`, never a
  partial import.
- ≥ 1 floor. Fewer than 3 walls is *allowed* and will fail the quality gate as `.roomShape`, which is
  correct behaviour, not an import error.
- Every `transform` orthonormal to 1e-3 and free of scale.
- Vertical planes: `|columns.1 − (0,1,0)| < 1e-2`, `dimensions.z < 0.05`. Floors:
  `|columns.2 − (0,1,0)| < 1e-2`. Objects: `columns.1 ≈ +Y`; all dimensions finite and > 0.
- All identifiers unique; every `parentIdentifier` resolves.
- Every `category` in the allowed 17; unknown ⇒ warn, coerce to `"unknown"`, do not fail.
- Every `splat.clusters[].objectId` resolves to an object in `room.json`. A cluster for a
  non-existent object is a pipeline bug and **must fail loudly**.
- `scaleCorrection` within [0.9, 1.1] unless `scaleCorrectionReason` is present.
- `splat` may be **absent entirely**. Geometry with no splat is valid and useful. Handle it as the
  normal case, not an error.

### 4.5 Where it lands on disk

Additions marked ★. Everything else is exactly as `RoomStore.swift:176-188` documents today **[code]**.

```
Rooms/<roomID>.ledgeroom/
├── room.json                     RoomEnvelope { version, isSample, room }   ← unchanged, still v1
├── room.usdz                     (RoomPlan rooms only)
├── thumbnail.heic
├── crops/<objectID>.jpg
├── assessments/<runID>.json
├── provenance.json           ★   source, uncertainty, warnings, observability
└── scene/                    ★   cloud rooms only
    ├── scene_lod0.spz        ★
    ├── scene.spz             ★
    ├── objects/<objectID>.spz ★
    └── scene.manifest.json   ★   the server manifest, stored verbatim for support
```

**No change to `ScannedRoom` and no schema bump.** `ScannedRoom` is `Hashable`/`Equatable` and the app
**diffs it** — `RoomStore.swift:266-269` documents that even the date encoding strategy was chosen to
keep round-tripped rooms equal to in-memory ones **[code]**. A new stored property changes `==`,
changes the encoded JSON, and forces a migration. `RoomStore` already addresses assets by fixed path
(`usdzFileName` / `thumbnailFileName` are vestigial — only a test reads them **[code]**), so the
sidecar follows the pattern the code already uses. An absent `provenance.json` reads as
`source: roomplan`, which is true of every room that exists today: **no migration is required**.

**One export bug to fix before it ships.** `RoomArchive` flattens a package into one JSON document
with base64 binaries **[code]**. Do nothing and exporting a cloud room silently drops the splat and
the provenance, producing an archive that claims to be a RoomPlan scan. Add `provenance: Data?`
(optional ⇒ old archives still decode), and **do not** base64 a 24 MB splat — omit the scene by
default with honest copy: *"Photorealistic scene not included (24 MB). The room, the report and the
fix-it plan are."*

---

## 5. The infrastructure

### 5.1 The honest note first: is Azure right?

**If you have Azure credits, a Microsoft partnership, or customers whose procurement requires a named
Azure tenant and region — yes, and this section is your shopping list.**

**If none of those apply, Azure is roughly 2.4× more expensive per room and about 5× the setup work
than the alternatives**, and that is a finding, not a dodge:

| Provider | Best-fit hardware | $/hr all-in | Est. min/room | **$/room** | Setup |
|---|---|---|---|---|---|
| Modal | A100-40GB | ~$2.73 | 13 | **$0.59** | **Hours.** Python decorators, no Docker, no YAML |
| RunPod Serverless | L40S flex | $1.75 | 16 | **$0.47** | Half a day |
| GCP Cloud Run (GPU) | **L4 24 GB** | ~$1.16 | 24 | **$0.46** | **Half a day.** Architecturally identical to ACA, with the card this workload actually wants, and a documented ~5 s instance start |
| **Azure ACA (recommended)** | A100 80 GB | **$6.354** | 13.5 | **$1.43** | 2–5 days |
| AWS Batch | g6e.xlarge spot (L40S) | $1.38 | 16 | $0.37 | Days |
| Lambda Labs | whole box by the hour | $1.99–3.29 | — | bad fit | no per-job billing |
| Fly.io | — | — | — | **dead** | GPUs deprecated, unavailable after Aug 1 **[quoted]** |

All non-Azure prices **[quoted]** from vendor pricing pages 2026-08-02; Azure **[priced]** from the
Retail Prices API the same day.

**The recommendation that respects both facts: run the §8 feasibility gate on Modal or a rented GPU
(hours of setup, ~$50 total), then provision Azure for production with real numbers in hand.** The
port is a day's work; the knowledge is worth weeks, and Gate A must not be blocked behind a quota
ticket.

**Why A100 and not something sensible.** This workload wants a **24 GB L4/L40S/A10-class card**.
Azure's serverless GPU menu is exactly two options — T4 (16 GB, Turing, 2018) and A100 (80 GB) — with
no L4, L40S or A10. Given that binary, A100 wins: the T4 saves nothing (it is ~4× slower and the
fixed vCPU/RAM tax dominates either way, so $1.43 vs $1.40) and 16 GB is a real OOM risk on a
room-scale splat. You are buying the A100 for latency, not for value.

**Worth knowing:** Azure now ships `NCadsxl RTX PRO 6000 BSE v6` — a ¼ slice is 24 GB Blackwell,
24 vCPU, **$1.13/hr on-demand, $0.209/hr spot** **[priced]**. Best price/fit on Azure by a distance.
It is **VM-only** (no serverless profile), so it is the right Azure Batch pool SKU once you cross
~290 rooms/month, not a day-one choice.

### 5.2 The resources, in order, with the commands

```bash
RG=ledge-rg
LOC=westus3          # same GPU price as East US, cheaper blob, and the only region
                     # with BOTH serverless GPU and Dedicated GPU profiles [priced+quoted]
ENV=ledge-env
ACR=ledgeacr
SA=ledgestorage
KV=ledge-kv
```

**1. A real pay-as-you-go subscription with a card on it.**
Not a trial, not sponsorship, not MSDN, not Microsoft-for-Startups credit. There are multiple
documented cases of GPU quota being refused *specifically because of subscription type* **[quoted]**.
This is the single highest-leverage five minutes in the whole build.

**2. Resource group.**
```bash
az group create -n $RG -l $LOC
```

**3. Storage account, containers, queue, lifecycle rule.**
```bash
az storage account create -n $SA -g $RG -l $LOC \
  --sku Standard_LRS --kind StorageV2 --access-tier Hot \
  --min-tls-version TLS1_2 --allow-blob-public-access false

az storage container create --account-name $SA -n uploads --auth-mode login
az storage container create --account-name $SA -n results --auth-mode login
az storage container create --account-name $SA -n weights --auth-mode login
az storage queue     create --account-name $SA -n jobs    --auth-mode login
```
Add a lifecycle rule deleting `uploads/` blobs after **7 days** — source captures are the bulk of
storage and you almost never need them again. Use **LRS, not ZRS** (cross-AZ transfer is $0.01/GB
each way **[priced]**).

**4. Container registry.**
```bash
az acr create -n $ACR -g $RG --sku Basic          # $5/mo [priced]
```
Premium ($50/mo) buys artifact streaming — adopt it **only** after measuring that image pull is your
cold-start bottleneck. For a 4 GB image it probably is not.

**5. Key Vault** (APNs `.p8`, OpenAI key, any third-party token).
```bash
az keyvault create -n $KV -g $RG -l $LOC --enable-rbac-authorization true
```

**6. Container Apps environment — workload-profiles type.**
Serverless GPU is **unsupported** on a Consumption-only environment.
```bash
az containerapp env create -n $ENV -g $RG -l $LOC --enable-workload-profiles
```

**7. The GPU workload profile. This is the step that fails if you lack quota.**
```bash
az containerapp env workload-profile add \
  -n $ENV -g $RG \
  --workload-profile-name gpu-a100 \
  --workload-profile-type Consumption-GPU-NC24-A100

az containerapp env list-usages -n $ENV -g $RG -o table
```

**8. The worker job — event-driven, queue-triggered, scale-to-zero.**
```bash
az containerapp job create \
  -n reconstruct -g $RG --environment $ENV \
  --workload-profile-name gpu-a100 \
  --trigger-type Event \
  --replica-timeout 3600 \
  --replica-retry-limit 1 \
  --parallelism 1 --replica-completion-count 1 \
  --min-executions 0 --max-executions 4 \
  --polling-interval 20 \
  --scale-rule-name jobqueue \
  --scale-rule-type azure-queue \
  --scale-rule-metadata "accountName=$SA" "queueName=jobs" "queueLength=1" \
  --scale-rule-auth "connection=queue-conn" \
  --secrets "queue-conn=<CONNECTION_STRING>" \
  --image $ACR.azurecr.io/ledge-worker:1 \
  --cpu 24 --memory 220Gi \
  --registry-server $ACR.azurecr.io --registry-identity system
```
- `--max-executions 4` caps concurrent GPUs and therefore your worst-case burn at 4 × $6.35/hr.
  **Set this deliberately before pointing anything real at the queue.** It is your circuit breaker
  against a bug that enqueues 10,000 messages.
- `--replica-timeout 3600`: the default is 1800 s. No documented hard ceiling was found; confirm
  empirically before relying on jobs longer than an hour.
- **Never `minReplicas: 1` on a GPU app.** That is ~$4,600/month to avoid a two-minute wait.

**9. The API app — consumption profile, scale to zero.**
```bash
az containerapp create -n api -g $RG --environment $ENV \
  --image $ACR.azurecr.io/ledge-api:1 \
  --min-replicas 0 --max-replicas 3 \
  --ingress external --target-port 8080 \
  --system-assigned \
  --registry-server $ACR.azurecr.io --registry-identity system
```

**10. Identity and the removal of all long-lived credentials.**
```bash
API_MI=$(az containerapp show -n api -g $RG --query identity.principalId -o tsv)
SA_ID=$(az storage account show -n $SA -g $RG --query id -o tsv)
az role assignment create --assignee $API_MI --role "Storage Blob Data Contributor" --scope $SA_ID
az role assignment create --assignee $API_MI --role "Storage Queue Data Contributor" --scope $SA_ID
# …the same for the job's managed identity, plus "Key Vault Secrets User" on $KV

az storage account update -n $SA -g $RG --allow-shared-key-access false
```
Auth chain: **Apple App Attest** (hardware key in the Secure Enclave, nothing secret in the binary) →
your API verifies the assertion → API mints a **user-delegation SAS** signed with a key from Entra ID
via its managed identity, scoped to **one blob**, permissions `"cw"` only, 15-minute expiry, HTTPS
only. Then account keys are disabled entirely. There is no long-lived credential anywhere in the
system that could leak.
Add a per-device quota in the API (**5 jobs/day, 20/month**) — each job is ~$1.43 of real money.

**11. Guardrails, before you have users.**
```bash
az monitor action-group create -n ledge-alerts -g $RG --short-name ledge
az consumption budget create --budget-name ledge-monthly --amount 300 \
  --category Cost --time-grain Monthly --resource-group $RG
```
**Set the ACA log destination away from the default.** Container Apps sends stdout/stderr to Log
Analytics at ~$2.30/GB **[quoted]**. A PyTorch training loop writing one line per iteration across
15k iterations × 1,000 rooms will quietly cost more than the GPUs. Use `azure-monitor` with a Basic
tier table, or `none` plus your own structured logging to Blob, and turn training verbosity down.

**12. Quota — test before you file.**
Microsoft Learn states that *"customers with enterprise agreements and pay-as-you-go customers have
A100 and T4 quota enabled by default"* **[quoted]** — while the same page also says a support case is
required. The two statements contradict each other. **Step 7 costs nothing to attempt: run it.** If
it provisions, you have skipped the entire quota gauntlet. If not, file:

| Quota | Scope | Request type |
|---|---|---|
| `Managed Environment Consumption NCA100 Gpus` | Environment | Manual (support ticket) |
| `Subscription NCA 100 GPUs` | Region | Integrated (portal) |
| `Managed Environment Consumption Cores` | Environment | Manual |

Ask for **one GPU's worth**. The second request from a subscription with real usage history is far
easier than the first. Do **not** request H100 or ND-series: `ND96isr_H100_v5` is $98/hr for eight
GPUs and InfiniBand, you would use 1/8 of one, and it is frequently refused outright to new
subscriptions.

**13. Later, at scale: Azure Batch on spot.** The service itself is free; you pay only for the VMs
**[quoted]**. A pool of `NC24lds_xl_RTXPRO6000BSE_v6` at $0.209/hr spot or `NC24ads_A100_v4` at
$0.679/hr spot autoscaling to zero. §6 gives the crossover.

### 5.3 The container image, and the biggest cold-start win

```dockerfile
FROM nvidia/cuda:12.8.1-cudnn-devel-ubuntu22.04 AS build
RUN apt-get update && apt-get install -y --no-install-recommends \
      python3.11 python3.11-dev python3-pip git build-essential ninja-build \
 && rm -rf /var/lib/apt/lists/*
ENV TORCH_CUDA_ARCH_LIST="8.0"      # A100 = 8.0. ONE arch. This is the whole point.
ENV MAX_JOBS=8
RUN pip install --no-cache-dir torch==2.8.* --index-url https://download.pytorch.org/whl/cu128
RUN pip wheel --no-cache-dir --wheel-dir /wheels gsplat <deps>

FROM nvidia/cuda:12.8.1-cudnn-runtime-ubuntu22.04
RUN apt-get update && apt-get install -y --no-install-recommends \
      python3.11 python3-pip ffmpeg colmap ca-certificates && rm -rf /var/lib/apt/lists/*
COPY --from=build /wheels /wheels
RUN pip install --no-cache-dir torch==2.8.* --index-url https://download.pytorch.org/whl/cu128 \
 && pip install --no-cache-dir /wheels/*.whl && rm -rf /wheels
ENV TORCH_HOME=/weights HF_HOME=/weights/hf HF_HUB_OFFLINE=1 \
    TRANSFORMERS_OFFLINE=1 XDG_CACHE_HOME=/weights/cache PYTHONUNBUFFERED=1
COPY app/ /app/
WORKDIR /app
ENTRYPOINT ["/app/entrypoint.sh"]
```

- **`TORCH_CUDA_ARCH_LIST="8.0"` at build time is the single largest cold-start win available.**
  gsplat JIT-compiles CUDA kernels on first use if no matching prebuilt exists, and that JIT is
  **90–300 seconds on *every* cold start**, because the container filesystem is ephemeral **[quoted]**.
- `-runtime` not `-devel` at the end (7–9 GB → ~2 GB). Target **under 4 GB total**.
- **`HF_HUB_OFFLINE=1`.** Prevents a silent 30 s stall or hard failure when `huggingface_hub` phones
  home. **SAM 3.1's checkpoints are HF-gated** — the token becomes a deploy secret and a build-time
  dependency, and a container that pulls from HF at boot will fail when the token rotates.
  **Bake the weights into Blob (`weights/v1/…`) or the image, never a runtime HF pull.**
- Weights (SAM 3.1 ~3.4 GB, MapAnything, a depth model) live in the `weights` Blob container and are
  fetched at start with `azcopy login --identity`. In-region blob→container throughput lands a few GB
  in well under a minute.
- **Pin the SAM licence text alongside the checkpoint and record the date.** §8 of that licence lets
  Meta modify the agreement unilaterally, with continued use constituting acceptance.

**Cold start: no measured number exists.** Microsoft publishes none. Estimate **60–180 s** for a 4 GB
image with weights on Blob and no CUDA JIT **[judgement]**. Measure it on day one — and note the
product answer is better than the infrastructure answer: a 13-minute job with a Live Activity saying
"Rebuilding your room — about 6 minutes left" makes a 2-minute cold start 13 % of a wait the user
already knows about.

### 5.4 Delivery needs no GPU

Blob Storage (hot) + a read-only user-delegation SAS. **Do not add a CDN yet** — the first 100 GB/mo
of egress is free **[priced]**, which at 20 MB/room covers 5,000 downloads. Azure Front Door Standard
is ~$35/mo base to save $0. Add it when egress exceeds ~500 GB/mo or international users complain.

---

## 6. The cost model

**Planning assumption, and it is the weakest number in this document:** 12 minutes of pipeline +
1.5 minutes of cold start = **810 billed seconds** on `Consumption-GPU-NC24-A100` **[judgement]**.
Unit prices **[priced]** 2026-08-02, `westus3`.

### 6.1 Per room

| Component | Quantity | Rate | Cost |
|---|---|---|---|
| GPU-seconds | 810 | $0.000529 | **$0.428** |
| vCPU-seconds | 810 × 24 = 19,440 | $0.000024 | **$0.467** |
| GiB-seconds | 810 × 220 = 178,200 | $0.000003 | **$0.535** |
| Blob ops (chunked upload ~50, reads ~100) | 150 | $0.05 / 10k | $0.0003 |
| Storage (75 MB capture × 7 days + 25 MB result) | ~0.05 GB-mo | $0.0184/GB-mo | $0.001 |
| Egress (25 MB × 2 downloads) | 0.05 GB | free < 100 GB/mo | $0.000 |
| **Total** | | | **≈ $1.43** |

**Two thirds of that bill is CPU and RAM you will not use.** The consumption-GPU profile allocates a
fixed 24 vCPU / 220 GiB slab per replica and (per two independent sources **[quoted]**) bills the
whole slab, not the smaller `cpu`/`memory` you request. **If that turns out to be wrong** and you are
billed for 4 vCPU / 16 GiB, the all-in rate drops from $6.354/hr to ~$2.42/hr and the per-room cost
falls to **$0.55**. Settle it on the first invoice: filter Cost Management to
`Standard vCPU Active Usage` and `Standard Memory Active Usage` and divide by seconds run.

**Sensitivity — cost is almost purely GPU-time, so it is linear in pipeline duration:**

| Wall clock | Billed s | $/room |
|---|---|---|
| 6 min (LiDAR hybrid, splat only) | 450 | $0.79 |
| 8 min | 570 | $1.01 |
| **12 min (planning figure)** | **810** | **$1.43** |
| 20 min | 1,290 | $2.28 |
| 40 min | 2,490 | $4.39 |

### 6.2 Monthly

Free grant applied: 180,000 vCPU-s and 360,000 GiB-s per month, subscription-wide **[quoted]**.

| | **10 rooms** | **100 rooms** | **1,000 rooms** | **10,000 rooms** |
|---|---|---|---|---|
| Billed GPU-seconds | 8,100 | 81,000 | 810,000 | 8,100,000 |
| GPU meter | $4.28 | $42.85 | $428.49 | $4,284.90 |
| vCPU meter (post-grant) | $0.35 | $42.34 | $462.24 | $4,661.28 |
| Memory meter (post-grant) | $4.27 | $52.38 | $533.52 | $5,344.92 |
| **Compute subtotal** | **$8.90** | **$137.57** | **$1,424.25** | **$14,291.10** |
| Blob storage | $0.05 | $0.35 | $3.20 | $32.00 |
| Blob + queue ops | $0.01 | $0.10 | $1.00 | $10.00 |
| Egress (25 MB × 2/room; 100 GB free) | $0 | $0 | $0 | $34.80 |
| Container Registry | $5.00 | $5.00 | $5.00 | $50.00 (Premium) |
| Logs (disciplined) | $3.00 | $10.00 | $50.00 | $200.00 |
| API + Key Vault + misc | $0.15 | $2.00 | $10.00 | $30.00 |
| **TOTAL / month** | **≈ $17** | **≈ $155** | **≈ $1,493** | **≈ $14,630** |
| **Per room** | $1.72 | $1.55 | $1.49 | $1.46 |

**Add ~$0.04/room for the 3-view VLM voting pass** (WP-11, gpt-5-mini class at $0.25/$2.00 per 1M
**[quoted]**) once it ships. Negligible against GPU time; cost is not a reason to skip it.

**Read the 10,000-room column as a signal, not a plan.** That is 2,250 GPU-hours — 3.1 A100s running
24/7. You would be paying serverless prices for a dedicated fleet. **The crossover is ~290
rooms/month:** above it, move to Azure Batch on spot `NC24ads_A100_v4` ($0.679/hr) or
`NC24lds_xl_RTXPRO6000BSE_v6` ($0.209/hr) autoscaling to zero and the compute line falls from
$14,291 to roughly **$2,000–3,000** including eviction waste. A ~5× saving that justifies real
engineering; below 290 rooms/month it saves under $150/month and is not worth your week.

**What is *not* a cost:** delivery. 25 MB of SPZ per room means egress stays inside the free tier
until ~2,000 rooms/month. **SOG/SPZ compression is a cost decision as well as a UX decision** — the
same scene as an uncompressed PLY would be 300–600 MB and egress would dominate the bill.

---

## 7. The build plan

Every package ends somewhere shippable and testable. **Nothing here starts until §8's Gate A, B and C
have passed.** Acceptance criteria are numeric where a number is possible.

**Legend:** 🚦 = prerequisite for a credible demo · ✨ = polish, ship after.

### Phase 0 — capture, no server required

| WP | What | Depends on | Done when (measurable) |
|---|---|---|---|
| 🚦 **WP-1** | `CaptureReadiness` value type + extended `ScanQualityReport` issues. Pure function, no I/O. Session gates, per-frame gates, inter-keyframe caps, `rung` computation. | — | Unit tests pass against four synthetic trajectories (a spin, a perimeter walk, a half-walk, a walk in the dark) and each returns the expected `rung` and ordered `blockers`. |
| 🚦 **WP-2** | The seven device verifications in `capture-and-guidance.md` §4.7. **Do this before writing capture code.** | — | (a) an `ARAnchor` at a known world point projects to within **2 px** of its screen location in the raw `capturedImage` using `F·C⁻¹` and per-frame `K`; (b) `fx` logged over 60 s — variation > 0.5 % ⇒ per-frame `K` is mandatory and the server contract is fixed; (c) 100 real frames HEIC-encoded at 1920×1440 q0.85 → a **measured** mean byte count replacing the ±40 % estimate. |
| 🚦 **WP-3** | Pose recorder: `ARSessionDelegate` → `poses.jsonl` + `manifest.json` + the `ARPlaneAnchor` sidecar. No images yet. | WP-2 | The walked path reconstructed from `poses.jsonl` matches a tape-measured 10 m path to **< 3 %**. |
| 🚦 **WP-4** | Keyframe selector + HEIC writer, with the blur budget `β = ω·t_exp·f + (v⊥/Z)·t_exp·f`. | WP-3 | A 120 s capture in a normally-lit room yields **≥ 150 and ≤ 400** accepted keyframes with median β **≤ 2.5 px**; peak `thermalState` on the oldest supported device stays below `.serious` for 240 s. |
| ✨ **WP-5** | Guidance layers: the keyframe tick ring, the blur meter, and the 17-cue table. Additive; the LiDAR path is untouched. | WP-4 | Every cue fires and clears at its stated threshold in a scripted replay session; no two cues ever visible at once. |
| 🚦 **WP-6** | **The provisional verdict.** Run the entire existing on-device pipeline from plane anchors + detected objects while the upload runs. | WP-3 | A real report — three named hazards — is on screen **within 30 s** of tapping Done, before the upload finishes. **This is arguably WP-1; it is what makes a slow cloud acceptable and it de-risks the entire investment.** |

### Phase 1 — the seam, no server required

| WP | What | Depends on | Done when |
|---|---|---|---|
| 🚦 **WP-7** | `ReconstructionManifest` DTOs + `ReconstructionValidator` + `CloudRoomImporter`. Pure, offline, no network, no UI. | — | A fixture bundle imports to a `ScanResult` that opens on S-12 and shakes; a corpus of **≥ 20 deliberately-corrupt fixtures** all reject cleanly with no partial import; a fixture whose floor is at y = −1.4 produces a `splatToRoom` that puts the splat floor at y = 0. |
| 🚦 **WP-8** | `CloudScanJob` + `CloudScanStore` + `CloudScanCoordinator`, backed by a **fake** service walking the state machine on a timer. | WP-7 | Jobs survive app kill and relaunch; S-06 pending rows and S-23 render every state; cancel and retry work; no `ScanEvent` or `ScanError` case was added. |
| 🚦 **WP-9** | **Camera shake.** `SimulationView.applyCamera()` gains a `−x_g(t)` offset; `x_g(t)` from a band-passed, baseline-corrected double integral computed once at scenario build time, in `Features/Simulate/`, **never** in frozen `Core/Seismic/`. | — | Walls visibly shake; `divergences` on the fixture rooms is **unchanged**; `accessibilityReduceMotion` disables it. **Ship this first — it is a day's work, needs no server, and demonstrates "the whole room shakes" to the owner immediately.** |

**The trap WP-9 exists to avoid, stated precisely so nobody finds it the hard way:**
`EarthquakeSimulator.observe()` computes displacement as
`entity.position(relativeTo: nil) − runtime.startPosition`, where `startPosition` was captured as the
body's **local** `entity.position` **[code, `EarthquakeSimulator.swift:113, 428`]**. Translate
`stage.anchor`, `simulationRoot`, or any ancestor of the bodies and every body appears to have moved
by the ground displacement: the reconciler pushes against a phantom offset, `isSatisfied` fails for
`.stays` objects, and `didDiverge` lights up "Playback simplified" on a run that was fine.
**Move the camera, not the world.**

### Phase 2 — the server

| WP | What | Depends on | Done when |
|---|---|---|---|
| 🚦 **WP-10** | Azure resources 1–12 from §5.2, plus the worker image. | Gate 0 | An `nvidia-smi` job runs on the GPU profile; **cold start is measured**, not estimated; the first invoice's three ACA meters are reconciled against seconds run. |
| 🚦 **WP-11** | **The LiDAR hybrid pipeline** — RoomPlan JSON is the geometry, the cloud trains the splat only. No SfM, no scale gate, no lifter. | WP-10, Gate B | A real iPhone Pro capture returns a bundle in **< 8 min wall clock** whose splat and geometry are registered to within **2 cm** by construction, and which imports through WP-7 and renders. |
| 🚦 **WP-12** | **The base-phone geometry pipeline** — COLMAP `point_triangulator` with fixed extrinsics, MapAnything fallback, the five-check scale gate, the SAM 3.1 lifter. | WP-11, Gate A + C | Gate A's numbers are met on the 15-scan corpus; the gate fires on the injected-error case and never on a clean one. |
| 🚦 **WP-13** | `CloudScanService`: background `URLSession` upload (8 MB Put Block parts), poll + APNs push on three events, background download, reconcile-on-foreground. | WP-8, WP-10 | A backgrounded, airplane-moded, force-quit upload recovers and completes; end-to-end against staging. |
| 🚦 **WP-14** | Splat packaging: per-splat `objectID`, 1.5 cm boundary erosion, interior filling, SPZ export, LOD0. | WP-12 | Every cluster's `objectId` resolves; a rotated object shows no hollow interior; total bundle **12–30 MB**. |

### Phase 3 — the render

| WP | What | Depends on | Done when |
|---|---|---|---|
| 🚦 **WP-15** | Splat rendering: SPZ decode (MetalSplatter `SplatIO`, MIT), **one global buffer** + per-splat `objectID` + a `[objectID → float4x4]` table + **one global GPU radix sort**, inside `RealityView` via `LowLevelMesh`. `SplatSkinComponent` attaches clusters to the bodies `SceneBuilder` already creates. | WP-14 | **≥ 55 fps sustained** at 1.5 M splats on the oldest supported device during a 30 s simulation; no popping when a toppling object interpenetrates a static one; `RoomAssessment`, `DisplayContract` and `FailureMarker` values **bit-identical** with skins on and off. |
| 🚦 **WP-16** | The three-rung fallback ladder (§9), gated on asset presence → user setting → `os_proc_available_memory()` → `thermalState` → measured frame time. Risk tinting becomes an outline/halo, not a colour wash. | WP-15 | Rung 1 on a modern iPhone, rung 3 always; forcing each rung produces a working stage; the risk channel is still legible at rung 1. |
| ✨ **WP-17** | Provenance sidecar, source badges at every surface, band-range verdicts, S-05/S-08 copy rewrite, the Method (S-20) section, PDF provenance line. | WP-7 | A mixed library reads honestly at every surface; **S-05 no longer says "Nothing is recorded or uploaded"** — that sentence becomes false on this path. |
| ✨ **WP-18** | Storage management: per-room scene size, "Delete photorealistic scenes", `RoomArchive.provenance`, export/import round trip. | WP-15 | A cloud room exports and re-imports with provenance intact and no silent splat loss. |

### Phase 4 — polish, all ✨

| WP | What | Done when |
|---|---|---|
| **WP-19** | 3-view VLM voting for `object_type`, **`footing`**, **`floor_surface`**, `loading_state`. Returned as `hints.json`, merged through the existing clamped merge — never as raw values. | 3/3 agreement → confidence cap 0.90, 2/3 → 0.65, 0 → 0.40. `IdentificationProvenance.confidence` carries a **measured** agreement instead of an asserted number. |
| **WP-20** | BYO-video ingest: PHPicker, Tier 0 container checks, Tier 1 on-device sampled analysis, server SfM, scale via mono-depth → door prior → user-confirmed width slider. | The honesty screen appears before upload; mass figures are suppressed; `DimensionalProvenance` records `.cameraApprox`. |
| **WP-21** | Live Activity with the five plain-English stages, APNs on three events, progressive preview upgrading the on-device isometric room. | The lock screen shows real stage names and a determinate bar for the whole job. |
| **WP-22** | Disocclusion mitigation: low-opacity fill of occluded volumes, screen-space contact shadows under moved objects, per-frame motion blur. | Judged **as video at 30 fps on a phone**, not as stills on a desktop. |
| **WP-23** | Mesh extraction (2DGS + TSDF fusion, **not SuGaR** — SuGaR is documented to struggle with exactly the flat walls and floors a room is made of **[quoted]**) as a second, off-critical-path output for USDZ export and sub-splat-bar devices. | A `.usdz` shares out of the app and opens in Quick Look. |

### The new-code map

```
Ledge/Features/CloudScan/
├── Capture/    RoomCapturing.swift · CaptureBundle.swift · VideoRoomCapturer.swift
│               ReplayCapturer.swift · VideoImportCapturer.swift
├── Job/        CloudScanJob.swift · CloudScanStore.swift · CloudScanService.swift
│               CloudScanCoordinator.swift
├── Import/     ReconstructionManifest.swift · ReconstructionValidator.swift
│               CloudRoomImporter.swift
└── UI/         CloudCaptureView.swift (S-22) · CloudJobView.swift (S-23) · PendingRoomRow.swift

Ledge/Features/Splat/    SPZDecoder.swift · SplatBuffer.swift · SplatSortPass.swift
                         SplatSkinComponent.swift · SplatSkinSystem.swift
```

**Reuse, do not rewrite.** `docs/handoff/wip-camera-scan/` contains ~30 carefully-written Swift files
from a stopped on-device implementation. Its *capture* half — `Session/CameraScanPorts.swift`
(`CameraScanPose` is already the right value type), `Session/KeyframeSelector.swift`, `Coverage/*`,
`TrackingMonitor`, `ThermalGovernor`, `DegradationLadder`, `CameraScanCoaching`, `TrajectoryTracker` —
is precisely what the cloud path needs, largely verbatim. Its *reconstruction* half is what the cloud
replaces; keep it as the offline fallback (§9).

---

## 8. The feasibility gate

**Nobody writes a frontend until Gates A, B and C pass.** The expensive failure mode here is building
a product on a reconstruction pipeline that turns out not to work on real rooms, and the whole point
of this section is to find that out for a few hundred dollars and a fortnight instead of a quarter.

Run the gate on **Modal or a rented GPU** (hours of setup) rather than blocking it behind an Azure
quota ticket. Gate 0 below is the only Azure-specific item and it runs in parallel.

### The test corpus — build this first, it is the long pole

**15 captures, 3 rooms × 5 repeats**, on **two devices** (one iPhone Pro with LiDAR, one base iPhone
without), all with a **laser-measured ground truth of 6 distances per room (±1 mm)**:

| Room | Why it is in the corpus |
|---|---|
| **A — furnished living room** | Textured, books, rugs, patterned upholstery. The easy case; COLMAP should excel. |
| **B — white-walled bedroom** | Matte walls, minimal texture. The case where classical SfM produces nothing and feed-forward models are supposed to win. |
| **C — room with a large mirror** | The confident-wrong-answer case. |

Plus **5 adversarial clips** for the reject path: a pure spin, a too-fast walk, a dark room, a screen
recording, a video of a person.

### Gate 0 — Azure works at all (parallel, 1 day, no dependency)

| Check | Pass |
|---|---|
| `az containerapp env workload-profile add --workload-profile-type Consumption-GPU-NC24-A100` | Provisions. If it fails, file the quota ticket and continue on Modal. |
| A 30-line `nvidia-smi` ACA **Job** on the GPU profile | Runs. This proves ACA *Jobs* (not Apps) accept a GPU workload profile — the largest unverified infrastructure assumption. |
| Cold start | **Measured**, not estimated. Record the number. |
| First invoice, three ACA meters ÷ seconds run | Settles the full-slab vs requested-CPU billing question. |

### Gate A — video → **metric** 3D (the one that decides whether this ships)

Run the corpus through: keyframe selection → COLMAP `point_triangulator` with ARKit poses fixed →
scale gate → gsplat.

| Criterion | Pass |
|---|---|
| **Room dimension error, base iPhone, rooms A and B** | Median **≤ 3 %**, 90th percentile **≤ 5 %**, against the laser measure. Report the **distribution**, not the mean. |
| **Repeatability** | Standard deviation across the 5 repeats of one room **≤ 1.5 %**. |
| **Room C (mirror)** | Produces either a correct reconstruction **or a failed one**. **Never a confident wrong one.** A single confidently-wrong mirror room fails this gate outright. |
| **Room B (white walls)** | COLMAP registers **≥ 85 %** of keyframes, **or** the MapAnything fallback produces geometry within the same 3 %/5 % envelope. Whichever wins sets the default backend for textureless rooms. |
| **Does MapAnything's `is_metric_scale` *pin* the scale or merely bias it?** | Run one scan three ways — images only; + intrinsics; + metric poses + `is_metric_scale`. If (3) is not within 3 % of ground truth **without** post-hoc alignment, MapAnything's "metric" is a prior and every path needs `model_aligner` on top. **This changes the pipeline; know it before building it.** |
| **The synthetic 1 m cube test** | A reconstruction of a synthetic 1 m cube exports a splat whose bounding box is **1.000 ± 0.005 m**. This catches the nerfstudio trap: its dataparsers apply `auto_orient_and_center_poses` and `auto_scale_poses` **by default** **[quoted]**, which destroys the metric frame **invisibly** — the splat will look perfect. Disable both, persist `dataparser_transforms.json`, and keep this as a permanent CI test. |

### Gate B — 3D → objects

| Criterion | Pass |
|---|---|
| **SAM 3.1 marginal cost per extra concept on an already-encoded image** | Measured for 1 / 5 / 20 / 176 concepts on one image. This decides fixed-vocabulary vs propose-then-segment and is **the single biggest unknown in the cost model**. The stock HF `Sam3Processor` pairs images and texts **1:1**, so N concepts means N backbone runs unless the native predictor exposes embedding reuse. |
| **SAM 3.1 VRAM at realistic batch size** | Measured. The 10–12 GB idle / 18–22 GB batch-16 figures in circulation come from a **vendor blog**, not a primary source, and **must not be used to size a VM**. |
| **Recall on real furniture** | Hand-scored across the 15 captures. There is no published indoor/furniture number for SAM 3; everything downstream inherits this. **≥ 80 % of objects that RoomPlan finds in the same room** is the bar. |
| **Box accuracy against RoomPlan** | The same room captured with RoomPlan *and* with plain video: dimension-by-dimension comparison. **Median object dimension error ≤ 15 %** on directly-observed axes. RoomPlan is not ground truth (1–3 cm typical) but it is the bar the product is measured against. |
| **Two identical adjacent instances** | Two matching nightstands flanking a bed. Greedy label-gated association will merge them into one 2 m "nightstand" unless the post-association DBSCAN split at `eps = 15 cm` fires. **Must split.** If it does not, MaskClustering's view-consensus machinery is needed on day one rather than later. |

### Gate C — objects → **stable** simulation, and the gate fires

| Criterion | Pass |
|---|---|
| **The scale gate fires** | Inject a synthetic ×1.05 scale error into the ARKit poses of a good scan, rerun, and confirm the §3.4 gate trips. **A gate that has never been seen to fire is not a gate.** |
| **Physics unchanged** | A cloud-imported room produces `RoomAssessment` values **bit-identical** to the same `ScannedRoom` built any other way. The risk engine never sees provenance. |
| **Simulation stability** | A 30 s run on each of the 15 imported rooms completes with **zero NaN transforms, zero objects escaping the room shell, and a `saturationCount` no higher than the fixture rooms'**. |
| **On-device render throughput** | Convert one existing public 1.5 M-splat room scene to SPZ, load it in MetalSplatter on the **oldest supported iPhone**, and hold **≥ 55 fps for 5 minutes** while logging `thermalState`. Half a day, and it either confirms or kills the whole delivery recommendation. |
| **Disocclusion, photographed** | Delete one object's splats from a scene and orbit around the hole. **Take the screenshot.** Nobody has. This decides whether the pre-rendered hero clip (§9, rung 0) is needed. Half a day. |
| **Cross-object blending** | Two hand-segmented groups, transformed independently until they interpenetrate, rendered with the single-buffer + global radix sort architecture. No popping. |

### Gate D — the reject path (cheap, run alongside)

The 5 adversarial clips are rejected by the three-tier preflight **before any GPU is allocated**, and
the 15 good captures are **not**. Tier 2 (the cheap-CPU SfM smoke test) costs a fifth of a cent
against a GPU job that costs 100× that; the cost ratio is the argument and it survives being wrong by
an order of magnitude. For guided captures, use the pose-triangulation variant — it catches a
coordinate-convention bug in **seconds** instead of producing a plausible-looking but wrong splat ten
minutes later. **That test is worth building for that reason alone.**

### If a gate fails

- **Gate A on room dimensions** → the non-LiDAR path does not ship as a *measured* room. Ship the
  LiDAR hybrid (which has no scale problem by construction) and the BYO-video path at its honest
  rung-2 accuracy, and say so.
- **Gate A on the mirror** → do not ship non-LiDAR geometry until the mirror produces a *failure*
  rather than a confident answer. This is not negotiable; it is the failure mode that would put
  "your bookcase is safe" on a room the model hallucinated.
- **Gate B on recall** → ship the shell-only rung: photoreal room, boxed furniture from RoomPlan or
  from the on-device path. Still a large visual upgrade, and the client design already supports it.
- **Gate C on fps** → drop to SH degree 0, halve the splat budget, and if that fails, ship the
  pre-rendered hero clip as the primary and the boxes as the interactive view.

---

## 9. The fallback ladder

Every stage degrades. Nothing dead-ends.

### Capture
1. Guided ARKit capture with poses (rung 1, metric).
2. Guided capture that fails a session gate → offer "Build it anyway (less accurate)" with the
   Matterport-style honest picture: the room with the unseen parts genuinely **absent**.
3. BYO video → rung 2–3, scale from mono-depth + door prior + user-confirmed width, mass suppressed.
4. Guided manual entry (rung 4) — the existing path, and the correct route for a blind user, who
   cannot do this capture unaided and should not be pretended at.
5. Demo rooms.

### Geometry
1. **LiDAR present → RoomPlan owns the geometry.** No SfM, no scale gate, no lifter. Splat and
   collision geometry land in the same frame *by construction*. GPU time roughly halves.
2. COLMAP `point_triangulator`, poses fixed. Fails loudly, gives per-point reprojection errors.
3. **Trigger:** COLMAP registers < 85 % of keyframes, or the sparse cloud is too thin to initialise a
   splat (a number COLMAP hands you for free) → **MapAnything** with the same poses.
4. Both fail → return geometry from the ARKit plane sidecar alone: a room shell with no furniture.
   Honest, and better than nothing.
5. Scale gate fails → **no safety verdict.** Return the splat if it trained, mark the room
   `scaleUnverified`, and say so in one sentence.

### Appearance
1. Full splat: static shell + per-object clusters, SH1, 1.2–1.8 M Gaussians, 12–30 MB.
2. LOD0 only (~2–3 MB, SH0) — a complete blurry room in ~1 second while the rest downloads.
3. **Segmentation fails** → static shell splat + today's boxes for the furniture. The room looks
   real, the furniture is obviously a model. Honest, still striking, and the single most likely
   fallback to actually be used.
4. No splat at all → today's stage, unchanged.

### Rendering (gate in this order: asset present → user setting → `os_proc_available_memory()` → `thermalState` → measured frame time)
- **Rung 1** — full photoreal, clusters slaved to the bodies, box meshes hidden (keep the colliders
  and `InputTargetComponent` so taps still hit).
- **Rung 2** — shell only.
- **Rung 3** — boxes. Exactly today's stage, `SceneBuilder` unchanged. **This is the default and it
  must always work.**
- Drop a rung at `.serious`, go to rung 3 at `.critical`, drop after N consecutive frames over budget.
- **Rung 0, in reserve:** a pre-rendered 15–25 s hero MP4 along a hand-authored camera path that
  never looks at the un-reconstructed void. ~10–20 MB, ~$0.02 of GPU. **This is the only delivery
  mode where reconstruction failures can be hidden rather than exhibited.** Build it only if Gate C's
  disocclusion screenshot looks bad.

### Job lifecycle
- Upload fails → resumes per 8 MB part. Background `URLSession` cannot resume mid-file, which is
  exactly why parts exist.
- No signal for hours → the package sits on disk with a library row: *"Bedroom — waiting to send
  (78 MB)"*. Tapping retries. **A capture that cost the user two minutes of walking must never be
  destroyed by a networking decision.**
- Job fails → never charge, never lose the capture. Keep it 7 days, offer one retry, and say what
  happened in the vocabulary of §6.5 of `capture-and-guidance.md` — *"we couldn't work out where the
  camera was"*, not *"job 4f3a failed"*.
- User quits mid-job → server orphans on a TTL. Nothing to do client-side.
- **Offline, always** → the provisional verdict (WP-6) already gave them a real report. The cloud is
  an upgrade, not a dependency.

### The one that matters most
**The user always gets a verdict.** The on-device pipeline runs from plane anchors and detected
objects while the server works, and produces a real report in under 30 seconds. Everything above is a
question of how good the *picture* is.

---

## 10. Explicitly out of scope

| Not doing | Why |
|---|---|
| **GaussianProperty (arXiv:2412.11258)** | Repo inspected: no 3DGS, no voting code, no material tables, **no LICENSE file** ⇒ all rights reserved. Released prompt asks for Shore hardness over 10 materials. Mass APE 1.609 (~160 % error) vs the app's ±30 % — adopting it is a measurable regression in the core number. The multi-view voting *idea* is ~40 lines and is adopted in WP-19. |
| **Rapier, or any engine as the source of truth** | Dimforge's own 2026 roadmap says the solver is not yet accuracy-grade; 2025 shipped two accuracy-for-speed trades. Matching Housner needs 10³–10⁴ solver iterations. The verdict stays analytic. |
| **PhysGaussian / MPM on Gaussians / RAF** | Wrong physical model (MPM smears the corner pivot that *is* the physics); authors admit manual material parameters; published FPS is one object in a unit cube; no analogue of the 35 % assist cap. §2.1D. |
| **Server-side physics and server-side rendering, in v1** | The simulation is on the phone and stays there. MuJoCo 3.x is the right engine *if* this is ever revisited (Apache-2.0, base excitation is one line via `opt.gravity = g − a(t)`, elliptic friction cone, best Python) — but it must first pass a Housner free-rocking benchmark (`r = 1 − 1.5 sin²α`, within ±10 % across three consecutive impacts) that nobody has run. |
| **Cloud pixel streaming (WebRTC)** | §2.1A. Not on cost. On operability, on the permanent fork of the seismic engine, and on delivering a worse-feeling interaction than the thing it replaces. |
| **π³ / π³X** | Better than VGGT on pose and depth, but **CC-BY-NC-4.0 weights**. Blocked. |
| **VGGT default weights** | Non-commercial. The commercial checkpoint exists behind an application form; apply for it if you ever want the fallback, and never let the NC checkpoint into a container image. |
| **SpatialLM 1.1** | Would have been a near drop-in — emits OBBs and categories directly, F1@0.5 = 52.6 — but its Sonata point encoder weights are **CC-BY-NC-4.0**. Commercially blocked. The most disappointing finding in the research. |
| **YOLO-World (GPL-3.0), YOLOE / YOLO26 (AGPL-3.0)** | Copyleft. AGPL over a network service is exactly the case AGPL was written for. |
| **Grounding DINO 1.6 Pro / DINO-X** | API-only. An external dependency in the critical path, and every frame of a customer's home leaves our infrastructure. Rejected on architecture and privacy, not on quality. |
| **INRIA 3DGS reference implementation, `laanlabs/metal-splats`** | Both carry the **non-commercial** INRIA research licence. A real trap — people vendor them without noticing. |
| **Cloth, curtains, fluids, real-time fracture, deformables** | Curtains are not a hazard, contribute nothing to the report, and in a splat reconstruction are baked into the static scene — separating them is a hard segmentation problem of its own. Fluids: a boiler's hazard is that it topples and breaks its gas line, which is already a rigid-body event the app models. |
| **Breaking glass as splat shards** | Shattering a splat cloud produces **confetti, not glass**. Options are a particle burst under motion blur, or CG meshes dropped into a photo. Both are compromises. **State this limitation in any product copy about "watch your mirror break."** |
| **3D inpainting of disoccluded regions** | A whole pipeline stage and a research project. Do the cheap version (low-opacity fill coloured by surrounding splats) first; only build real inpainting if the Gate C screenshot demands it. |
| **Mesh extraction on the critical path** | 2DGS + TSDF is 10–30 min of extra GPU, roughly doubling the job. Ship it as a second, gated output for USDZ export and sub-splat-bar devices. Not SuGaR. |
| **Ceiling reconstruction** | Large, flat, textureless, evenly lit — the worst possible 3DGS input, and splat ceilings come out as noisy grey soup. Take one 8 s tilt-up to establish *height* and light-fixture positions, then synthesise a flat plane textured from the median ceiling colour. Say nothing about this to the user. |
| **Detecting anchoring** | §3.3 rule 6. It is an occlusion, not a recognition problem. A cheap bounded experiment (prompt SAM 3.1 with "furniture anti-tip strap", "metal L-bracket attaching furniture to wall", "water heater strap") is worth running once — but a hit may **only** raise the priority of asking the user, never set the bit. |
| **Cloud-estimated mass, material, or any physical property** | Best published VLM mass APE is 0.767. The app measures a metric volume and multiplies by a bounded archetype density, so — quoting the source comment, which is correct — *"a hallucinated 800 kg bookshelf is not merely unlikely, it is unrepresentable."* Also: `ClassificationResult.material` **feeds nothing in the physics** (verified by grep). Friction comes from `Footing × FloorSurface`, a 5.7× swing (PTFE glide on hardwood μs = 0.15 vs rubber 0.85). **Ask the cloud about footing and floor surface, not about material.** |
| **visionOS** | RealityKit's `CustomMaterial` (needed for WP-15) is available on iOS and macOS but not visionOS. Ledge is iPhone-only. If visionOS ever appears, WP-15 must be revisited. |
| **Any edit to `Core/Seismic`, `Core/Risk`, `Core/Physics`, `Core/Advice`, `Core/Report`, `RoomModel.swift`, `RoomFixtures.swift`, `DisplayContract.swift`, `OutcomeReconciler.swift`, `CapturedRoomConverter.swift`, `ScanTypes.swift`** | These are frozen and pinned by hundreds of tests. Extend by constructing new *inputs*, never by editing the conversion. Adding a `ScanEvent` or `ScanError` case breaks exhaustive switches in `AppState` and `ScanView`. **If an existing test needs changing, stop and ask why.** |

### The invariants, as testable assertions

1. A room imported from a cloud bundle produces **byte-identical** `RoomAssessment` values to the same
   `ScannedRoom` produced any other way.
2. Splat rendering on or off changes **no** value in `RoomAssessment`, `DisplayContract`,
   `FailureMarker` or the PDF.
3. `EarthquakeSimulator` with skins attached produces the **same `divergences` set** as without.
4. `DisplayContract.maxAllowedAssistFraction = 0.35` may be **lowered on evidence, never raised**. No
   righting torque, ever — the reconciler helps a fall along; it never prevents one.
5. Every existing test still passes, unmodified.
6. A `.ledgeroom` written by today's build still opens; one written by the new build with no cloud
   room in it is byte-identical to what today's build would write.

---

## 11. The seven things to check before you trust this document

1. **Does `RealityKit.GaussianSplatComponent` exist on iOS 27, and is iOS 27 a plausible deployment
   floor?** Apple's docs list iOS/iPadOS/macOS/Mac Catalyst/visionOS **27.0, beta** **[quoted,
   verified 2026-08-02]**. If it ships and Ledge can raise its floor, WP-15's renderer collapses into
   "use the Apple thing" while the SPZ wire format survives unchanged. Check
   `RealityFoundation.swiftinterface` in the current SDK before writing a line of it.
2. **Is the consumption-GPU replica billed for the full 24 vCPU / 220 GiB slab?** A 2.6× swing on the
   largest line in the bill.
3. **How many GPU-minutes does one real room actually take?** Run gsplat once, by hand, on any GPU
   you can get. Record wall clock and peak VRAM. If peak VRAM is under 14 GB the T4 tier opens up; if
   over 24 GB the L4-class alternatives in §5.1 stop working and the A100 becomes genuinely necessary
   rather than incidental.
4. **What is SAM 3.1's marginal cost per extra concept?** Gate B. It is the difference between 27
   seconds and 5.3 minutes of H200 time per room.
5. **Does `ARCamera.intrinsics` actually vary frame to frame?** One log line over a 60 s walk. If it
   is constant, the per-frame-`K` requirement relaxes and the server contract simplifies. If it
   varies by > 0.5 %, it is mandatory and a shared-`K` pipeline is silently wrong.
6. **Is `gpt-5-mini-2025-08-07` still resolving?** The codebase pins it **[code]**, and the whole
   merge design in `OpenAIClassifier` rests on *that model's* calibration — it answers "80 kg
   (60–120) at confidence 0.70" where gpt-4o answered "40 kg (35–45) at 0.95". A model swap
   invalidates the calibration and must re-run the harness.
7. **What is the server's retention period, and does deleting a room delete the job?** The consent
   copy cannot be written until this is answered, and a video of someone's bedroom is the most
   sensitive artefact this app will ever handle. It needs its **own** consent flag
   (`cloudReconstructionEnabled`), not the existing `cloudIdentificationEnabled`, which was granted
   for something much smaller.

---

## 12. Where everything came from

| Topic | Document |
|---|---|
| Models, metric scale, gsplat, formats, the hybrid | `../research/cloud/reconstruction.md` |
| SAM 3.1, 2D→3D lifting, OBB fitting, VLM questions, anchoring | `../research/cloud/semantics.md` |
| MuJoCo, base excitation, splat transformation maths, camera SDOF, verdict consistency | `../research/cloud/simulation.md` |
| Delivery mode, on-device fps, SPZ/SOG, disocclusion, streaming rejected | `../research/cloud/rendering-delivery.md` |
| SKUs, live prices, quota, cold start, alternatives to Azure | `../research/cloud/azure-infrastructure.md` |
| Capture package, blur budget, coaching cues, preflight, the wait | `../research/cloud/capture-and-guidance.md` |
| The iOS seam, the schema, off-limits code, the camera-shake trap | `../research/cloud/ios-integration.md` |
| ARKit VIO is metric without LiDAR | `../research/camera-scan-arkit.md` §2 |
| Why GaussianProperty is not a reconstruction method | `../research/camera-scan-paper.md` |
| Coverage models and capture guidance | `../research/camera-scan-guidance.md` |
| RoomPlan's accuracy envelope (1–3 cm typical, +5.7 % worst case) | `../research/api-roomplan.md` §9.2 |
| The reference ground motion (31.18 s, PGA 0.3188 g, PGV 33.4 cm/s, PGD 10.9 cm) | `../research/science-seismic.md:229` |
