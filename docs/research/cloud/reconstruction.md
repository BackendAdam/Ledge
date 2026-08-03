# Server-side reconstruction from a phone video

**Question this document answers:** what is the best available pipeline, in August 2026, for turning a
15–60 second handheld room video (plus whatever the phone can ship alongside it) into a
**photorealistic, metrically scaled** 3D scene on a cloud GPU?

Companion documents: `docs/research/camera-scan-arkit.md` (what a non-LiDAR iPhone gives you —
**read §2 of that document before this one**), `docs/research/camera-scan-paper.md` (why
GaussianProperty is not a reconstruction method), `docs/research/camera-scan-guidance.md` (capture UX).

---

## 0. Epistemic status — read this first

**Nothing in this document was measured by me.** No GPU was provisioned, no model was run, no video
was reconstructed. This is a literature and documentation survey. Every number below is either
(a) quoted from a paper/repo/vendor doc, or (b) arithmetic I did on such numbers, or (c) my judgement.
They are labelled accordingly and it matters which is which.

| Tag | Meaning |
|---|---|
| **[quoted]** | Copied from a primary source (paper table, repo README, Apple docs). URL in §13. |
| **[derived]** | My arithmetic on top of a **[quoted]** number. The inputs are stated so you can check it. |
| **[judgement]** | My inference. Not measured, not published. Treat as a hypothesis with a test attached. |
| **[unverified]** | I could not confirm this from a primary source and it needs checking before you build on it. |

### What is proven

- **VGGT's output is up to an unknown scale.** It is trained against ground truth normalised so the
  mean point-to-origin distance is 1, with the first camera at the identity. **[quoted]** Three
  independent follow-up papers (LiDAR-VGGT, HyVGGT-VO, SwiftVGGT) exist specifically to bolt a Sim(3)
  Umeyama alignment onto it to recover metric scale. **[quoted]** π³ is explicitly "scale-invariant".
  **[quoted]**
  *Caveat on a misleading sentence:* the VGGT paper says "unlike DUSt3R, we do not apply such
  normalization to the predictions … we force it to learn the normalization we choose from the
  training data." Read carelessly that sounds like "metric". It is the opposite — the model is trained
  to emit the *normalised* frame. The follow-up literature settles it.
- **ARKit VIO pose is metric on a non-LiDAR iPhone.** Established in `camera-scan-arkit.md` §2 from
  Apple's own statements plus the Li et al. Sensors 2022 benchmark. This is the single fact the whole
  cloud design rests on.
- **COLMAP can be given known poses and told not to move them** (`point_triangulator`), and can
  Sim(3)-align a finished model to known camera centres (`model_aligner`). Both are documented,
  first-class, shipping commands. **[quoted]**
- **3DGS training consumes camera extrinsics as fixed input.** Therefore *if the poses you hand it are
  in metres, the splat it produces is in metres.* This is definitional, not a claim.
- **RealityKit gained a native Gaussian-splat renderer at WWDC26** (`GaussianSplatComponent`,
  `GaussianSplatResource.BufferResource`). **[quoted]** — with an important availability caveat, §7.4.

### What is assumed

- That a 15–60 s handheld walk of a domestic room produces enough parallax and coverage for a
  feed-forward model or COLMAP to succeed. Plausible, standard practice, **not tested here.**
- That the residual metric scale error after anchoring to ARKit poses lands at 1–3 %. This is
  **[derived]** from ARKit's published drift figures and the statistics of fitting one scale parameter
  to hundreds of pose samples. **It is the most important number in this document and it is not a
  measurement.** §4.6 gives the experiment that would turn it into one.
- That splat training for a room fits in 2–8 minutes on an A100-class GPU. **[judgement]** extrapolated
  from published Mip-NeRF 360 timings at different image counts and resolutions.

### Confidence

| Claim | Confidence |
|---|---|
| VGGT/π³/DUSt3R family are up-to-scale and need external anchoring | **Very high** |
| Anchoring to ARKit metric poses is the correct architecture | **High** |
| Residual scale error 1–3 % | **Medium** — plausible, unmeasured |
| gsplat is the right splat trainer | **High** |
| Splat training 2–8 min on A100-class for a room | **Medium** |
| `GaussianSplatComponent` is usable on iPhone this year | **Low** — see §7.4 |
| End-to-end job cost $0.15–0.60 of GPU time per scan | **Medium** — arithmetic on list prices |

---

## 1. Recommendation, in one page

**Pipeline (the "anchored" pipeline):**

```
PHONE
  ARKit session (worldAlignment = .gravity, 30 fps)
    ├─ HEVC video, ~12–16 Mbps                        30 s ≈ 45–60 MB
    ├─ per-frame metric pose track (quat+trans, K)    30 s ≈ 50 KB binary
    ├─ ARKit rawFeaturePoints, deduplicated by id     ≈ 20–200 KB   ← metric sparse cloud
    ├─ [LiDAR only] sceneDepth at 2 Hz, 16-bit mm     ≈ 2–5 MB
    └─ [LiDAR only] RoomPlan CapturedRoom JSON        ≈ 50–150 KB   ← metric parametric geometry
                                        ↓ upload
CLOUD GPU
  1. Frame selection            → 60–150 keyframes, blur- and baseline-scored
  2. Geometry
       primary  : COLMAP/glomap SfM, then Sim(3)-anchor to ARKit centres (model_aligner)
       fallback : MapAnything with ARKit poses + intrinsics supplied as INPUT (metric by design)
       reject   : VGGT/π³ alone — up-to-scale, and superseded (§3, §4)
  3. Scale gate                 → Sim(3) residual, floor-height check, door-width check.
                                  FAIL ⇒ do not simulate, tell the user. (§4.5)
  4. Appearance                 → gsplat, MCMC strategy, poses FIXED at the metric solution
  5. Export                     → SOG (mobile) + .ply (archive) + metric transform JSON
                                        ↓ download
PHONE  renders SOG; simulation runs on the metric geometry, not on the splat.
```

**Expected metric scale error: ±2–3 % (1σ) on room-scale dimensions when tracking was clean, with a
hard gate that refuses the scan when the Sim(3) fit says otherwise.** **[judgement]** On a LiDAR phone
where RoomPlan supplies the geometry, that drops to RoomPlan's own ±1–3 cm envelope (`api-roomplan.md`
§9.2) and the cloud's job reduces to appearance only — which is the **strongly preferred** architecture
where it is available (§8).

**The single most important design decision:** *do not let the neural reconstruction define the metric
frame.* Let ARKit define it, and make the reconstruction conform. Every alternative — trusting a
"metric" monocular model, trusting a learned scale head, solving scale from object-size priors — puts a
statistical guess underneath a safety verdict. Ledge's whole product is that a bookcase either tips or
does not, and `Extents.governingHalfWidth` enters the rocking threshold linearly while volume enters
mass cubed. A 15 % linear error is a 52 % mass error *and* a 15 % slenderness error, in the same
direction. That is `camera-scan-paper.md` §3's argument and it survives the move to the cloud unchanged.

---

## 2. VGGT — the facts

**Paper:** *VGGT: Visual Geometry Grounded Transformer*, Wang, Leroy, Cabon, Revaud, Rupprecht;
arXiv:2503.11651; CVPR 2025 **Best Paper**. Repo `facebookresearch/vggt`.

### 2.1 What it does

One feed-forward pass over N images → camera intrinsics + extrinsics, per-view depth maps, per-view
point maps, and 3D point tracks, all in one coordinate frame. ~**1.2 B parameters**. **[quoted]** No
optimisation loop, no matching, no bundle adjustment (BA is optional and bolted on afterwards).

### 2.2 Runtime and VRAM — Table 9, verbatim **[quoted]**

Single **NVIDIA H100**, flash-attention v3, input images 336×518.

| Input frames | 1 | 2 | 4 | 8 | **10** | **20** | **50** | **100** | **200** |
|---|---|---|---|---|---|---|---|---|---|
| Time (s) | 0.04 | 0.05 | 0.07 | 0.11 | **0.14** | **0.31** | **1.04** | **3.12** | **8.75** |
| Peak GPU mem (GB) | 1.88 | 2.07 | 2.45 | 3.23 | **3.63** | **5.58** | **11.41** | **21.15** | **40.63** |

Notes that materially change these numbers:

- **The resolution is small.** 336×518 is ~0.17 MP. If you want the point maps at anything like the
  resolution a splat wants, memory rises roughly with pixel count. VGGT-Omega's README benchmarks at
  624×416 and reports **6.02 GB at 1 frame, 13.37 GB at 100 frames, 43.15 GB at 500 frames on an
  A100** **[quoted]** — note the much higher floor, which is the resolution and the architecture.
- **A memory fix landed 15 May 2026** that removed redundant intermediate tensors, letting VGGT run on
  "roughly 2–3× more input frames" at the same budget. **[quoted]** So the table above is pessimistic
  against current `main`.
- 40 frames is not in the table. Interpolating between 20 (5.58 GB) and 50 (11.41 GB) gives
  **≈ 9 GB, ≈ 0.7 s** at 336×518 on an H100. **[derived]** At a splat-useful 1024-ish resolution,
  budget 3–5× that. **[judgement]**

### 2.3 Frames supported

No hard architectural cap — the README says "one, a few, or hundreds of its views." **[quoted]**
The practical cap is VRAM, because global self-attention across all frames is quadratic in total
tokens. Beyond ~200 frames at 80 GB you need chunking (VGGT-Long, SwiftVGGT) or VGGT-Omega.

### 2.4 Metric or not — **not metric**

Settled in §0. VGGT outputs a self-consistent reconstruction in a normalised frame with the first
camera at the origin/identity. **[quoted]** Nothing in the model knows what a metre is.

### 2.5 COLMAP export

`demo_colmap.py` writes a COLMAP-format sparse model (cameras/images/points3D) directly, with
`--use_ba` to run optional bundle adjustment over VGGT's point tracks. **[quoted]** This is genuinely
useful: it is the standard on-ramp from VGGT into gsplat/nerfstudio, both of which read COLMAP.

### 2.6 Licence — **the part that will bite you**

| Artefact | Licence |
|---|---|
| Code | Commercial-use-friendly (the repo was relicensed; check `LICENSE.txt` at the commit you vendor). **[quoted]** |
| **Original `VGGT-1B` weights** | **Non-commercial only.** **[quoted]** |
| `VGGT-1B-Commercial` weights | Commercial use permitted, **excluding military applications**, behind an application form processed by a LLaMA-style automated approval workflow. Reported parity with the original: AUC@30 90.37 vs 89.98 on Co3D. **[quoted]** |
| VGGT-Long | Inherits VGGT's licence; the repo explicitly says use the commercial weights for commercial use. **[quoted]** |

**Action if you ever ship VGGT: apply for `VGGT-1B-Commercial` now**, and never let the non-commercial
checkpoint into a container image. This is exactly the kind of thing that is invisible until a
diligence process finds it.

---

## 3. Successors and competitors

### 3.1 The table

| Model | Date | Metric? | Takes known poses as **input**? | Licence (code / weights) | Verdict for Ledge |
|---|---|---|---|---|---|
| DUSt3R | CVPR 2024 | No (normalised) | No | CC-BY-NC (weights) | **Superseded.** Pairwise + global alignment optimisation. Historical interest. |
| MASt3R / MASt3R-SfM | 2024 | No | No | CC-BY-NC (weights) | Better matching head than DUSt3R; MASt3R-SfM adds a real SfM front-end. Still up-to-scale, still NC weights. **No.** |
| Spann3R | 2024 | No | No | Research | Incremental spatial memory. Drifts on long sequences. **No.** |
| Fast3R | CVPR 2025 | No | No | Research | 1000+ views in one pass, lower accuracy than VGGT. Interesting for scale-out, not for accuracy. **No.** |
| CUT3R | CVPR 2025 | No | No | Research | Online/streaming recurrent state. Right shape for a *phone*, wrong shape for a batch cloud job. **No.** |
| **VGGT** | CVPR 2025 (Best Paper) | **No** | No | Commercial-friendly code / **NC weights unless you apply** | Strong baseline, superseded by its own successor. §2. |
| VGGT-Long | Jul 2025 | No | No | Inherits VGGT | Chunk → loop-close → Sim(3)-align, for kilometre-scale driving sequences. **Irrelevant at room scale** (a room is ~100 frames). |
| **π³ (Pi3)** | ICLR 2026 | **No** ("scale-invariant") | No (π³X: yes, optional) | **BSD-3 code / CC-BY-NC-4.0 weights** | Beats VGGT on pose (Sintel ATE 0.074 vs 0.167) and depth (AbsRel 0.233 vs 0.299) by removing the reference-frame dependence. **Blocked on weight licence.** |
| π³X | Dec 2025 | "approximate metric" | **Yes** — optional pose/intrinsics/depth injection | Inherits π³ (NC) | The conditioning story is right; the licence is not, and "approximate" is undefined. **Blocked.** |
| **MapAnything** | 3DV 2026, arXiv:2509.13414 | **YES, by design** | **YES** — images + intrinsics + poses + depth + a metric-scale flag | **Apache-2.0 code**; **two weight sets: `facebook/map-anything` (CC-BY-NC-4.0) and `facebook/map-anything-apache` (Apache-2.0)** | **The most interesting model in this table for us.** §3.2. |
| VGGT-Omega | May 2026, CVPR 2026 Oral | Not stated | Not stated | Weights gated behind automated HF approval | Newer, more memory-efficient, higher input resolution. **[unverified]** on metric scale and pose conditioning — check before relying on it. |

### 3.2 MapAnything is the one to look at

Abstract, verbatim: **[quoted]**

> "We introduce MapAnything, a unified transformer-based feed-forward model that ingests one or more
> images along with optional geometric inputs such as camera intrinsics, poses, depth, or partial
> reconstructions, and then directly regresses the metric 3D scene geometry and cameras. MapAnything
> leverages a factored representation of multi-view scene geometry, i.e., a collection of depth maps,
> local ray maps, camera poses, and a metric scale factor that effectively upgrades local
> reconstructions into a globally consistent metric frame."

Why this matters more than any accuracy delta: **it is the only model in the family whose API accepts
exactly what our phone can send.** Its per-view input dict takes `camera_poses` (4×4 cam2world,
OpenCV convention: +X right, +Y down, +Z forward), `intrinsics` **or** ray directions (not both),
`depth_z`, and an `is_metric_scale` boolean. **[quoted]** That is a literal one-to-one match with
`ARCamera.transform` (after a basis flip), `ARCamera.intrinsics`, `ARFrame.sceneDepth`, and "yes, this
is metres". The constraint to know: **if any view supplies poses, the first (reference) view must
too.** **[quoted]**

Scaling: profiling documented "up to 2000 views on 140 GB" in memory-efficient mode. **[quoted]** For a
100-frame room that is not a constraint.

**Licence is the win.** Apache-2.0 code *and* an Apache-2.0 weight release
(`facebook/map-anything-apache`) means no approval form, no non-commercial clause, no diligence
problem. That alone would push me to prototype MapAnything before VGGT.

**What I could not verify [unverified]:** parameter count; wall-clock runtime in seconds; the
quantitative accuracy delta when poses are supplied versus not; and whether supplying metric poses
*pins* the output to that scale or merely biases it. The last one is the load-bearing question and
**the first thing to test** (§4.6, experiment 2).

### 3.3 Which is state of the art *now*, and which is most robust indoors

**State of the art on published benchmarks:** π³/π³X for pure geometry accuracy; MapAnything for
generality and metric output; VGGT-Omega for scale-out. VGGT itself is a year old and is no longer the
frontier — the HazardTwin spec treating it as the obvious choice is a mid-2025 view.

**Most robust in a real living room — a different question, and the honest answer is "none of them,
reliably."**

- **Blank walls.** Feed-forward models are genuinely *better* than COLMAP here: the survey literature
  is consistent that transformer-based methods "outperform traditional pipelines … wide baselines and
  textureless surfaces, due to robust, non-local context aggregation." **[quoted]** COLMAP on a matte
  white wall produces nothing, because there is nothing to match. This is the strongest argument for
  the neural path.
- **Mirrors and repeated structure.** Feed-forward models are *worse*. Documented failure mode: "in
  symmetric scenes, feedforward methods often have difficulty distinguishing visually similar
  structures, resulting in collapsed reconstructions where distinct parts of the scene are incorrectly
  merged." **[quoted]** A mirror is the pathological case — it presents a geometrically consistent
  *virtual* room behind the wall. COLMAP fails on mirrors too (it triangulates the virtual scene), but
  it fails *sparsely and visibly*, whereas a transformer fails *confidently and densely*.
- **The mitigation is not a better model, it is the pose prior.** A reconstruction anchored to ARKit
  poses cannot collapse two rooms into one, because the poses say the camera was in two different
  places. This is a second, independent reason to feed poses in rather than fit them afterwards.

**[judgement] Ranking for this product, today:**
1. COLMAP/glomap with ARKit poses supplied (most trustworthy scale, fails loudly)
2. MapAnything with ARKit poses supplied (best coverage of blank walls, Apache-2.0)
3. VGGT-Omega / VGGT-1B-Commercial + post-hoc Sim(3) (fallback)
4. π³ (blocked on licence)

Build 1 and 2 as interchangeable backends behind one interface, and pick per-scan on a quality signal.
They fail on different scenes, which is the whole reason to have two.

---

## 4. The scale problem — the most important section

### 4.1 Restating it precisely

A monocular reconstruction has 7 unknown degrees of freedom relative to the world: 3 translation,
3 rotation, **1 scale**. Rotation is partly solved for free (ARKit is gravity-aligned, so is the
simulation frame). Translation is a nuisance. **Scale is the one that decides whether the app is
honest.**

We have something nearly every monocular pipeline does not: a **metric, gravity-aligned, per-frame
camera trajectory from the device itself**. There are three distinct ways to exploit it, in
increasing order of strength.

### 4.2 Method A — post-hoc Sim(3) (Umeyama) alignment

Reconstruct freely, then solve the single similarity transform that best maps predicted camera
centres onto ARKit camera centres.

Given predicted centres `p_i` and ARKit centres `q_i` for the same N frames, Umeyama (1991) gives the
closed-form least-squares `s, R, t` minimising `Σ‖ s·R·p_i + t − q_i ‖²`. This is precisely what
LiDAR-VGGT does against LIO poses and HyVGGT-VO does against sparse-VO poses. **[quoted]**

Properties:

- **Trivially cheap.** N is 60–150; the SVD is microseconds.
- **Extremely well-conditioned for scale.** One scale parameter fitted to 60–150 3-vectors spread over
  a 5–20 m trajectory. The *statistical* uncertainty in `s` is negligible; the error is entirely
  systematic.
- **It only fixes global scale.** If the reconstruction is *warped* — drifting scale along the
  trajectory, which VGGT does over long sequences and which is the entire reason VGGT-Long exists —
  a single `s` cannot fix it, and the residual is where the damage hides.
- **Therefore the residual is the product.** Report `RMS residual / trajectory extent`. That ratio is
  a direct, honest, per-scan estimate of local geometric error. **This is the quality gate.** (§4.5)

Also available as a first-class COLMAP command:

```bash
# ref.txt:  <image_name> <X> <Y> <Z>   ← ARKit camera centres, metres
colmap model_aligner \
    --input_path       /model/sparse/0 \
    --output_path      /model/sparse/metric \
    --ref_images_path  /model/ref.txt \
    --ref_is_gps       0 \
    --alignment_type   custom \
    --alignment_max_error 0.05      # metres; RANSAC threshold — also your gate
```
**[quoted]** — `model_aligner` needs ≥3 correspondences and is RANSAC-robust to outliers.

### 4.3 Method B — constrain the reconstruction with the poses (**preferred**)

Do not let the solver choose the trajectory at all.

**COLMAP, poses fixed:**

```bash
colmap feature_extractor --database_path db.db --image_path images \
    --ImageReader.single_camera 1 --ImageReader.camera_model PINHOLE \
    --ImageReader.camera_params "fx,fy,cx,cy"        # from ARCamera.intrinsics
colmap sequential_matcher --database_path db.db      # video → sequential, not exhaustive
colmap point_triangulator \
    --database_path db.db --image_path images \
    --input_path  sparse/arkit_poses \               # hand-written cameras/images/points3D
    --output_path sparse/metric
```
**[quoted]** — this is COLMAP's documented "I already know the poses" path. `images.txt` carries the
ARKit poses with empty feature lines; `points3D.txt` starts empty. The output is metric **by
construction**, because the extrinsics were metric and were never optimised.

Two calibration traps, both documented: **[quoted]**
- COLMAP's principal point convention is top-left-origin, OpenCV's is pixel-centre. Add 0.5:
  `cx_colmap = cx_opencv + 0.5`. Getting this wrong is a sub-pixel systematic bias that shows up as
  slightly wrong wall lengths — invisible and directional, the worst kind.
- ARKit's intrinsics describe `capturedImage` in the **camera's native sensor orientation**, not the
  rotated display buffer (`camera-scan-arkit.md` §8.2). If the phone re-encodes rotated video, `K` must
  be rotated to match or everything is wrong by a transpose.

**Softer variant — pose priors rather than hard constraints:** `colmap pose_prior_mapper` with
`--prior_position_std_x/y/z` (default 1.0 m each) runs the incremental mapper with position priors in
the cost. **[quoted]** For ARKit poses, set the std to something like **0.02–0.05 m** — a real
expression of ARKit's accuracy, not a placeholder. This is the right middle ground: the poses dominate
but bundle adjustment can still correct a genuinely bad one.

**MapAnything, poses supplied:** pass `camera_poses` + `intrinsics` + `is_metric_scale=True` per view.
**[quoted]** Whether that *pins* the output scale or merely conditions it is **[unverified]** and must
be tested.

### 4.4 Method C — independent metric witnesses (belt and braces)

Cheap, orthogonal checks that do not depend on the reconstruction at all:

| Witness | Source | Strength |
|---|---|---|
| **ARKit sparse cloud** | `rawFeaturePoints`, already metric and already in the world frame | Fit the reconstruction's points to these (scale + rigid). Independent of the *pose* channel, so it catches a pose-track bug. |
| **Camera height above floor** | ARKit floor plane + camera Y | ~1.2–1.6 m held, ~0.1 m if the user puts the phone down. Weak but free. |
| **Door width** | `DetectRectanglesRequest` + wall plane (`camera-scan-arkit.md` §7.1) | Interior doors cluster hard at 0.76/0.81/0.86 m (UK/US). A 10 % scale error is visible against this. |
| **LiDAR depth** | `sceneDepth`, Pro devices only | An actual ruler. On these devices scale is not in question at all. |

**[judgement]** Ship at least the sparse-cloud check and the floor-height check. They cost nothing and
they catch the class of bug (unit confusion, a rotation applied to a translation, a dropped frame
offset) that a Sim(3) residual will not, because the Sim(3) will happily absorb a systematic error into
`s`.

### 4.5 What residual error to expect, and the gate

**Error budget [derived + judgement].** Inputs: ARKit final drift 0.02–0.26 m over 50–70 m paths and
0.14–0.79 m over 84–145 m (Li et al. 2022, quoted in `camera-scan-arkit.md` §2.2); a room walk is a
5–20 m path; RoomPlan itself is 1–3 cm typical with a documented +5.7 % worst case.

| Source | Contribution to a wall length | Notes |
|---|---|---|
| ARKit VIO scale bias | **0.5–1 %** | The Li benchmark found no *systematic* scale error (floor heights matched blueprints); this is drift, not bias. |
| Sim(3) statistical error in `s` | **< 0.1 %** | 1 parameter, 100 observations, 10 m baseline. Negligible. |
| Reconstruction warp not absorbed by one `s` | **1–2 %** | The real cost of Method A. Method B mostly removes it. |
| Intrinsics / principal-point convention error | **0–2 %** | Zero if you get it right, systematic if you do not. Test it. |
| Where a wall "is" behind furniture | **2–5 %** | Unchanged from the on-device analysis. This dominates once scale is right. |
| **Room dimensions, Method A (post-hoc)** | **±3–5 %** | |
| **Room dimensions, Method B (constrained)** | **±2–3 %** | |
| **Room dimensions, LiDAR + RoomPlan geometry** | **±1–3 %** | i.e. RoomPlan's own envelope. |

**The gate.** Refuse to produce a safety verdict when any of these trips: **[judgement]**

```
sim3_rms_residual / trajectory_extent   >  0.02      → warped reconstruction
scale_from_pose_fit vs scale_from_point_fit differ by > 3 %  → inconsistent channels
ARKit tracking was .limited for > 15 % of kept frames        → poses untrustworthy
inlier fraction from model_aligner RANSAC   < 0.8            → outlier poses
estimated ceiling height outside 2.0–3.5 m                   → sanity
```

Ledge already has the vocabulary for this — `ScanQualityReport.Issue`, `RawConfidence`,
`ScanResult` — and the on-device analysis already concluded the camera path should *widen the
uncertainty band* rather than shift the point estimate. Same rule here. The cloud path must return a
scale-confidence number that the Monte Carlo machinery consumes alongside friction (±25 %) and mass
(±30 %), not a bare mesh.

### 4.6 How to validate it — the experiments that must actually be run

Nothing above is a measurement. These four experiments turn it into one. **[judgement]** on the design;
they are cheap and they are the difference between a research note and an engineering decision.

1. **Tape-measure ground truth.** Three rooms (textured / white-walled / mirrored), five repeat scans
   each, one LiDAR phone and one non-LiDAR phone. Measure 6 distances per room with a laser measure
   (±1 mm). Compare against the reconstruction under Method A and Method B. **This is the number that
   decides whether the feature ships.** Report the distribution, not the mean.
2. **Does supplying poses to MapAnything actually pin the scale?** Same scan, run three ways:
   images only; images + intrinsics; images + intrinsics + metric poses + `is_metric_scale`. Measure
   the scale factor of each output against tape ground truth. If (3) is not within a couple of percent
   without post-hoc alignment, MapAnything's "metric" is a prior, not a constraint, and you must use
   Method A on top of it anyway.
3. **Synthetic warp injection.** Take a good scan, artificially scale the ARKit poses by 1.05, rerun,
   and confirm the gate in §4.5 fires. A gate that has never been seen to fire is not a gate.
4. **The mirror test.** Confirm that a mirrored room produces either a correct reconstruction or a
   *failed* one, and never a confident wrong one. This is the failure mode that would put a "your
   bookcase is safe" verdict on a room the model hallucinated.

---

## 5. Classical COLMAP / glomap — when is it still right?

### 5.1 Where it stands

- **COLMAP** — incremental SfM, the reference implementation, BSD-licensed, battle-tested since 2016.
- **GLOMAP** (*Global Structure-from-Motion Revisited*, ECCV 2024) — global SfM with rotation averaging
  + a single global positioning step. Reported **~3.5× faster than COLMAP in general, ~8× on IMC2023**,
  and on a 29,000-image indoor CAMPUS dataset **580 min vs ~1588 min**. **[quoted]** Same output
  format, so it is a drop-in.

Neither is metric. Both are trivially *made* metric by §4.2/§4.3, and both have the documented
first-class commands for it, which no neural model does.

### 5.2 When it is still the right answer

**[judgement]**

- **When the room has texture.** A typical furnished living room — books, rugs, pictures, patterned
  sofa, skirting boards — is a good SfM scene. COLMAP will beat any feed-forward model on *accuracy*
  there, and its failures are legible.
- **When you have the poses.** `point_triangulator` with fixed extrinsics skips the hard, slow,
  fragile part of SfM (incremental registration and repeated global BA). You are left with feature
  extraction + sequential matching + triangulation, which for 100 frames is **fast** — order of
  1–3 minutes on CPU with GPU SIFT, **[judgement]**, not the 20–60 minutes people associate with
  COLMAP. Most published COLMAP timings are for unordered internet photo collections; a posed video is
  the easy case.
- **When the answer must be auditable.** COLMAP gives you reprojection errors, track lengths, inlier
  counts — per point. A safety product benefits from that enormously. VGGT gives you a confidence map
  and a shrug.
- **When licensing must be clean.** BSD. No forms.

### 5.3 When it is the wrong answer

- **Blank white walls / minimalist rooms.** Nothing to match, no points, no splat initialisation, and
  the walls that matter most for the earthquake sim are precisely the empty ones.
- **Low light, motion blur, rolling shutter.** A handheld 30 s walk is not a photogrammetry survey.
- **Latency-critical paths.** If a scan must return in under 60 s of GPU time, feed-forward wins.

**[judgement] Conclusion: run both.** Try COLMAP/glomap with poses first (fast, accurate, auditable);
if it registers fewer than ~85 % of keyframes or the point cloud is too sparse to initialise a splat,
fall back to MapAnything with the same poses. The fallback trigger is a number COLMAP hands you for
free.

---

## 6. Gaussian splatting

### 6.1 The trainers

| Implementation | Licence | Status |
|---|---|---|
| INRIA 3DGS (original) | Custom **non-commercial research** licence | **Do not ship.** Reference only. This is a real trap — the original 3DGS licence is restrictive and people vendor it without noticing. |
| **gsplat (nerfstudio)** | **Apache-2.0** **[quoted]** | **The default choice.** CUDA rasteriser; "up to 4× less GPU memory, up to 15 % less time than the official implementation" on Mip-NeRF 360. **[quoted]** Supports absgrad, antialiasing, **3DGS-MCMC** with native CUDA noise injection, sparse gradients, bilateral grid. **[quoted]** Latest tagged release seen: v1.5.3. |
| Splatfacto (nerfstudio) | Apache-2.0 | gsplat wrapped in nerfstudio's training/data machinery. Convenient; adds the coordinate-normalisation trap in §6.4. |
| Taming-3DGS / DashGaussian / FastGS | Research | Speed-ups, §6.3. |

**Use gsplat directly, not nerfstudio**, for a server pipeline. **[judgement]** You do not want
nerfstudio's dataparser silently transforming your carefully-established metric frame (§6.4), and you
do want deterministic control over iterations, densification, and the Gaussian cap for cost predictability.

### 6.2 The variants — 3DGS vs 2DGS vs Mip-Splatting vs Scaffold-GS

For an indoor room, on published numbers **[quoted]** from a comparison across scenes including indoor:

| Method | PSNR | LPIPS | Character |
|---|---|---|---|
| **Mip-Splatting** | **29.25** | **0.135** | Best raw novel-view quality. Fixes 3DGS's scale-dependent aliasing with a 3D smoothing filter + 2D Mip filter — which matters here because the user will view the room from *inside*, at scales the training views did not cover. |
| Scaffold-GS | 27.50 | 0.201 | Anchor-based, view-adaptive. Reported strongest on "fine details, texture-less regions, and complex lighting" and on ScanNet++/ScanNetv2 indoor surface quality. **[quoted]** |
| 2DGS | 26.67 | 0.242 | Flat disc primitives → better *surfaces*, worse appearance; "bending artifacts due to missing geometric constraints." **[quoted]** |

**[judgement] Pick Mip-Splatting's filters on top of gsplat + MCMC densification.** Reasoning: the
product is a photorealistic *walkthrough that shakes*, i.e. the camera will move to viewpoints far from
any training view, and aliasing/zoom artefacts are exactly what Mip-Splatting fixes. 2DGS's advantage
is mesh extraction, which we do not need — geometry comes from the metric channel (§4), not from the
splat. Also worth knowing about: **PlanarGS** and **2DGS-Room**, both explicitly targeting indoor
reconstruction with planar/geometric priors — relevant if blank walls turn out to be the dominant
failure. **[unverified]** on licence and maturity.

### 6.3 Training time and VRAM for an indoor room

Published anchors **[quoted]**:

| Datum | Value |
|---|---|
| 200-photo room scene, Nerfstudio splatfacto, RTX 3060 | 25–30 min |
| Same, Tesla T4 16 GB | ~20 min |
| Same, RTX 4090 | ~12 min |
| Scenes up to 3 M Gaussians | 40 GB A100 sufficient |
| DashGaussian (CVPR 2025) | 3DGS with millions of primitives in **200 s** on a consumer GPU; +45.7 % average training speed-up, plug-in |
| DashGaussian + Taming-3DGS | **3.23 min** Mip-NeRF 360, **2.20 min** Deep Blending, **2.62 min** Tanks & Temples |
| FastGS (Nov 2025) | **3.29× faster than DashGaussian**; 15.45× vs vanilla 3DGS on Deep Blending → order **100 s** |

**[derived + judgement] For our workload** — 60–150 keyframes (not 200–300), ~1600 px long edge, capped
at ~1 M Gaussians, MCMC strategy, 15–30 k iterations:

| GPU | Vanilla gsplat | With DashGaussian/Taming-class speed-ups |
|---|---|---|
| A100 80 GB / H100 | **3–6 min** | **1–2 min** |
| L40S / A10G 24 GB | **6–12 min** | **2–4 min** |
| T4 16 GB | 20–35 min | 8–12 min |

VRAM: **8–16 GB** at 1 M Gaussians and this image count. **[derived]** The Gaussian cap is your cost
dial — MCMC's fixed-budget densification makes cost *predictable*, which matters far more for a
consumer product than the last 0.5 dB of PSNR. **Set a hard cap (e.g. 1 M) and never let a scan run
away.**

**Sensitivity to pose error is the risk.** "Slight pose inaccuracies can be amplified during dense
rendering, leading to structural blur and color artifacts." **[quoted]** So: train with poses fixed at
the §4 metric solution, but **enable gsplat's camera-pose refinement with a tight trust region** — let
it correct sub-centimetre, not metres — and then **discard the refinement** when converting the splat
back to the metric frame, or re-fit the Sim(3) afterwards. If pose refinement is allowed to move freely
it will silently eat your metric anchoring, which is a subtle and very expensive bug. **[judgement]**

### 6.4 The coordinate-frame trap (read this twice)

Nerfstudio's dataparsers apply `auto_orient_and_center_poses` (orientation `pca`/`up`/`vertical`) and
`auto_scale_poses` (fit poses into a ±1 box) **by default**, writing the transform to
`dataparser_transforms.json`, with `transform_poses_to_original_space` to undo it. **[quoted]**

**If you use nerfstudio and forget this, your splat is not in metres and nothing will tell you.** It
will look perfect. Either:
- set `orientation_method="none"`, `center_method="none"`, `auto_scale_poses=False`; or
- persist `dataparser_transforms.json` alongside the splat and apply its inverse on export.

Do both. Then add a unit test that reconstructs a synthetic 1 m cube and asserts the exported splat's
bounding box is 1.000 ± 0.005 m. **[judgement]**

### 6.5 Output formats and what a phone can render

| Format | What it is | Size for a room | Mobile? |
|---|---|---|---|
| `.ply` | The de-facto interchange format. Uncompressed float32 per Gaussian. | **80–600 MB** typical for a 1–3 M-Gaussian interior; one survey saw a 147 MB average. **[quoted]** | **No.** Do not send this to a phone. Archive/server format. |
| `.splat` | Simple 32-byte-per-splat binary (antimatter15). No SH beyond DC. | ~32 MB @ 1 M | Loads fast; loses view-dependent colour. |
| `.ksplat` | Compressed, from the three.js viewer ecosystem. | ~5–10× smaller than PLY | Web-oriented. |
| **`.spz`** | Niantic/Scaniverse, open-sourced. Quantised, gzipped. **Median ~11.2× compression — a 150 MB PLY → 13.4 MB SPZ.** **[quoted]** | **10–40 MB** | **Yes** — and `MetalSplatter` reads and writes it natively since v1.0. **[quoted]** |
| **`.sog`** | PlayCanvas "Spatially Ordered Gaussians" — the successor to SOGS. Morton-ordered, **GPU-ready with no load-time processing**, single-file. **15–20× smaller than PLY.** **[quoted]** | **10–40 MB** | **Yes**, and the zero-processing load is the decisive property on a phone. |

**[judgement] Ship SOG as the primary mobile payload, SPZ as the compatibility fallback, PLY only to
blob storage for reprocessing.** A 15–30 MB download for a photorealistic room is a defensible product
number; 300 MB is not. Convert with `playcanvas/splat-transform` (v3 streams in chunks and builds LODs
for scenes larger than memory). **[quoted]**

### 6.6 Rendering on the client

Three options, in order of preference:

1. **RealityKit `GaussianSplatComponent`** (WWDC26). The API, verbatim from the session: **[quoted]**
   ```swift
   let resource = try GaussianSplatResource.BufferResource(
       count: splatCount,
       position: positionBuffer,
       scale: scaleBuffer,
       rotation: rotationBuffer,
       opacity: opacityBuffer,
       sphericalHarmonics: (sphericalHarmonicsBuffer, degree))
   let splatComponent = GaussianSplatComponent(GaussianSplatResource(resource))
   splatEntity.components.set(splatComponent)
   ```
   Note it is **format-agnostic** — you supply raw buffers, so SOG/SPZ decoding is *your* job, which is
   fine and actually preferable. Being a RealityKit `Component` on an `Entity` means the splat sits in
   the same scene graph as the simulation, so **shaking the room is `entity.transform`** — exactly what
   the owner wants (§9).
   **⚠️ Availability is the open question.** Confirmed for **visionOS 27**. **[quoted]** Apple's own docs
   page is titled "Gaussian splats on **visionOS**", and one report says the component API is "available
   in an upcoming release". Whether it exists on **iOS 27**, and what the deployment target is, is
   **[unverified]** and is the **highest-priority thing to check in Xcode before committing the client
   architecture.** Check `RealityFoundation.swiftinterface` in the iOS SDK for
   `GaussianSplatComponent`, exactly as `camera-scan-arkit.md` verified its claims.
2. **MetalSplatter** (`scier/MetalSplatter`) — Swift/Metal, iOS/macOS/visionOS, reads PLY/SPZ/SOG/.splat,
   v1.0 added SH0–SH3. **[quoted]** Mature, permissive, works today, no OS-version gamble. **This is the
   safe answer and probably what you should build first.** Practical note from its own docs: build in
   Release and detach the debugger, or load times are >10× worse. **[quoted]**
3. **PlayCanvas / WebGPU in a `WKWebView`** — SuperSplat streams SOG with LOD and a leaner budget on
   mobile. **[quoted]** Fastest to prototype, worst integration with a native physics scene. Fallback only.

**[judgement] Budget:** a phone can comfortably render **300 k–1 M splats** at 60 fps; 5–15 M (what an
unconstrained capture produces **[quoted]**) will "struggle or fail entirely" **[quoted]**. So the
server must decimate/LOD to a mobile budget as an explicit pipeline stage, not hope for the best.

---

## 7. What the phone should upload

### 7.1 The payload

| Item | Encoding | 30 s | 60 s | Worth it? |
|---|---|---|---|---|
| **Video** | HEVC (`.hvc1`), 1920×1440, 30 fps, **12–16 Mbps** | **45–60 MB** **[derived]** | 90–120 MB | **Yes.** The main payload. |
| **Pose track** | Binary: `float64 t, float32[4] quat, float32[3] pos, float32[4] fxfycxcy, uint8 trackingState, float32 exposure` ≈ **57 B/frame** | 900 frames ≈ **51 KB** **[derived]** | 103 KB | **Yes.** This is the whole architecture. Free. |
| **Sparse cloud** | `rawFeaturePoints` unioned by stable `identifier`, voxel-decimated to 20 k points × 12 B | **240 KB** **[derived]** | 240 KB | **Yes.** Splat initialisation *and* an independent scale witness (§4.4). |
| **Plane anchors** | Wall/floor/ceiling planes + `boundaryVertices` + classification, JSON | **10–50 KB** | | **Yes.** Free room-shell prior; catches mirror planes. |
| **[Pro] Depth** | `sceneDepth` 256×192, quantised to uint16 mm + uint8 confidence, at **2 Hz keyframes**, zstd | 60 frames ≈ **2–4 MB** **[derived]** | 4–8 MB | **Yes.** §7.3. |
| **[Pro] RoomPlan** | `CapturedRoom` JSON | **50–150 KB** | | **Emphatically yes.** §8. |

**Total: ~50 MB (base phone, 30 s) to ~130 MB (Pro, 60 s).** **[derived]**

Working: 14 Mbps × 30 s = 420 Mbit = 52.5 MB. Depth: 256×192×2 B = 96 KB + 48 KB confidence = 144 KB
raw/frame; zstd on quantised depth realistically 3–4× → ~40 KB/frame; × 60 = 2.4 MB.

Upload time at a 5 Mbps LTE uplink: 50 MB ≈ **80 s**. **[derived]** That is a long time to stare at a
spinner, and it argues for (a) uploading *during* the scan in chunks, and (b) Wi-Fi-preferred with an
explicit warning on cellular.

### 7.2 H.264 vs HEVC vs stills

- **HEVC**, hardware-encoded on every device since the A10. Roughly 40 % smaller than H.264 at equal
  quality. Use `.hvc1` (not `.hev1`) for Apple-ecosystem compatibility.
- **Compression artefacts hurt splats.** Inter-frame prediction smears exactly the high-frequency
  texture that 3DGS fits. **[judgement]** Two mitigations: raise the bitrate (cheap, do this), or force
  a short GOP / all-intra (expensive: all-I 1080p30 is ~50 Mbps → 190 MB for 30 s **[derived]**, too
  big). **Recommended compromise:** normal GOP at a generous bitrate, **plus** 30–60 high-resolution
  stills captured with `session.captureHighResolutionFrame(…)` (12 MP, does not interrupt the ARKit
  session — `camera-scan-arkit.md` §1.2). At ~600 KB HEIF each that is 18–36 MB and gives the splat
  clean, artefact-free detail at the frames that matter. **[judgement] Test whether this is worth the
  bytes** — it might be the single biggest lever on perceived photorealism, or it might be noise.
- **Do not upload only stills.** The video is what lets the server pick its own keyframes and recover
  from a bad selection.

### 7.3 Is ARKit depth on Pro devices worth sending? — **Yes**

Three uses, in descending value:

1. **It ends the scale argument.** LiDAR depth is an absolute metric measurement. Feed it to
   MapAnything as `depth_z` with `is_metric_scale=True` **[quoted]**, or use it to validate the Sim(3).
2. **It initialises the splat far better than SfM points**, especially on blank walls where SfM has
   nothing. Dense, metric, correctly-placed initial Gaussians are worth a lot of training iterations.
3. **It gives free depth supervision** during splat training (a depth loss term), which is the standard
   fix for floaters in low-texture indoor scenes. **[judgement]**

Send it at **2 Hz on keyframes**, not 30 Hz. 256×192 is low enough that the marginal value of more
frames drops fast, and 2–4 MB is affordable where 72 MB (raw, 10 Hz) is not.

### 7.4 Ship the ARKit *quality* signals too

`ARCamera.trackingState`, `.trackingStateReason`, `ARFrame.worldMappingStatus`, `exposureDuration`.
All tiny, all already computed. The server needs them to *drop* frames from before
`trackingState == .normal` and around relocalisation events — because a pose jump after relocalisation
is precisely the thing that would warp the Sim(3) and poison the scale. `camera-scan-arkit.md` §2.3
lists the failure modes; the server-side consequence is "discard, do not down-weight."

---

## 8. The hybrid: device geometry + cloud appearance

**This is the strongest architecture available and it should be the default on LiDAR devices.**

On an iPhone Pro, RoomPlan already produces exactly the parametric, metric, semantically-labelled
geometry Ledge's simulation consumes: `RawCapturedRoom` → `CapturedRoomConverter` → `ScannedRoom`.
It is 1–3 cm accurate, it is free, it is Apple's, it is tested, and the app already ships 688 passing
tests built on top of it. **Nothing in the cloud beats it.**

So on those devices, the cloud's job collapses to one thing: **make it look real.** Split of concerns:

| Concern | Owner | Why |
|---|---|---|
| Room shell, dimensions, openings | **Device (RoomPlan)** | Metric, accurate, semantic, free. |
| Object cuboids, categories, mass | **Device + existing `Core/Understanding`** | Already built, already tested, already honest about uncertainty. |
| The seismic verdict | **Device** | It must be reproducible and auditable, and it must work offline once the scan is done. |
| **Photorealistic appearance** | **Cloud (gsplat)** | The only thing the phone genuinely cannot do. |
| Metric frame for the splat | **Device poses**, applied in the cloud | The splat inherits RoomPlan's frame exactly. |

### What the hybrid buys

- **Scale becomes a non-issue.** RoomPlan's poses come from the same ARKit session; the splat trains on
  those poses; the splat and the geometry are in the same frame **by construction**, with no Sim(3)
  fit, no residual, no gate. The hardest problem in this document simply does not arise.
- **The splat and the collision geometry are registered for free.** When the earthquake starts, the
  bookcase's rigid body and the bookcase's Gaussians are the same object at the same place. Without
  this you have a registration problem *and* it is the visually obvious kind.
- **Graceful degradation.** If the cloud job fails or the user is offline, the app is exactly the
  product it is today. The splat is a *skin*, not a dependency.
- **Cheaper.** No SfM, no feed-forward geometry model, no pose solve. Just gsplat. **Halves the GPU
  time** and removes the two most fragile stages. **[judgement]**

### What it costs

- **It does not solve the non-LiDAR case**, which is the owner's requirement #1. You still need the
  full §1 pipeline for base iPhones. So this is *two* pipelines, sharing the splat stage.
- **Splat–geometry disagreement is visible.** RoomPlan snaps walls to planes and boxes to cuboids; the
  splat shows the truth. Where they disagree (a wall that is not flat, a sofa that is not a box) the
  eye will see it. **[judgement]** Mitigation: render the splat and keep the boxy geometry *invisible*
  as collision proxies only — which is what the physics wants anyway.
- **Segmentation still has to happen.** To make one object fall you must know which Gaussians belong to
  it. RoomPlan gives you the cuboid, so a first cut is "Gaussians inside this OBB" — crude, but a
  *massively* better starting point than segmenting from scratch. Refine with SAM 3 masks projected and
  voted across views (that is GaussianProperty's stage-4 trick, and it is the one genuinely good idea
  in that paper — `camera-scan-paper.md` §2.5). Full treatment belongs in the simulation document.

**[judgement] Recommendation: build the hybrid first.** It is less work, it is lower risk, it delivers
the visual payoff (photorealism + whole-room shake) on the devices the owner already supports, and it
lets you validate the splat pipeline end-to-end before betting on cloud geometry. Then add the
non-LiDAR geometry path, where the §4 machinery earns its keep.

---

## 9. Note on "the whole room should shake"

Out of scope for this document (it belongs with the simulation design), but it constrains the output
format, so: **the splat must arrive as a transformable scene-graph node, and preferably as several.**

- Whole-room shake = one rigid transform on the room's splat entity plus a camera transform. Trivial
  with `GaussianSplatComponent` (it is a component on an `Entity`) and trivial with MetalSplatter
  (it is a Metal draw with a model matrix).
- Per-object toppling = **per-object splat groups**, each with its own transform. So the server should
  export **N+1 splats or one splat with a per-Gaussian object ID**, not one monolithic blob.
  **[judgement]** Decide this before building the exporter; retrofitting segmentation into a shipped
  format is painful.
- A per-Gaussian `uint16 objectID` channel is cheap (2 MB per 1 M Gaussians) and keeps everything in
  one file. Neither SOG nor SPZ has a standard slot for it, so it travels as a sidecar array.

---

## 10. Evaluating the HazardTwin proposal

Proposed: **VGGT → gsplat → SAM 3 → GaussianProperty → Rapier.**

| Stage | Verdict |
|---|---|
| **VGGT** | **Right family, dated choice, and the critical gap is unaddressed.** VGGT is up-to-scale (§2.4). A spec that puts VGGT under a *safety verdict about real dimensions in metres* without an explicit metric-anchoring stage is not a pipeline, it is a pipeline with a hole in it. Also: MapAnything and π³ both beat it, VGGT-Omega replaces it, and the default weights are non-commercial. **Replace with MapAnything (Apache weights, accepts our poses) and/or COLMAP-with-poses. If VGGT stays, add §4 and apply for the commercial checkpoint.** |
| **gsplat** | **Correct, and the best-argued item in the proposal.** Apache-2.0, memory-efficient, MCMC. I would add Mip-Splatting's filters (§6.2) and a hard Gaussian cap. |
| **SAM 3** | **Reasonable.** Released 19 Nov 2025; promptable *concept* segmentation — a noun phrase returns masks + IDs for every matching instance at once, and it tracks through video, which suits a walkthrough well. Custom "SAM License" permitting research **and commercial** use with restrictions **[quoted]** — read it, but it is not an obvious blocker. SAM 3.1 (May 2026) is faster. **Caveat: SAM 3 gives 2D masks. Lifting to 3D Gaussians is a separate, unstated problem**, and it is the multi-view-voting step the proposal implicitly borrows from the next stage. |
| **GaussianProperty** | **No.** Already analysed in `camera-scan-paper.md`: licence not stated (treat as all-rights-reserved), ~5 min of A6000 time *per object*, tens of GPT-4V calls per object, and — the killer — its mass **absolute percentage error is 1.609, i.e. typically ~160 % off**, nearly 3× *worse* than the NeRF2Physics baseline it beats on absolute error. Ledge's existing catalogue-clamped density priors with an explicit ±30 % band are a **better** mass estimator. **Adopting this would be a measurable regression in the app's core number.** Keep only the multi-view voting idea (~40 lines), applied to Ledge's existing VLM classifier. |
| **Rapier** | **No, and this is the most damaging suggestion.** Ledge's seismic physics is Housner rocking-block theory validated against closed-form solutions, with Worden 2012 GMICE, ASCE 7-22 floor amplification and FEMA E-74 risk scoring, and 688 passing tests. Replacing a validated, literature-grounded, domain-specific model with a general-purpose game physics engine trades scientific defensibility for visual plausibility. **If Rapier (or RealityKit physics) is wanted, it should drive the *rendering* of the topple while the *verdict* continues to come from the rocking-block model.** Two systems, one authoritative. |

**Summary:** the proposal is right about gsplat, defensible about SAM 3, dated about VGGT, silent about
the one thing that matters most (metric scale), and wrong about GaussianProperty and Rapier in ways
that would degrade the product's actual claim.

---

## 11. GPU sizing and cost

**[derived]** from the numbers above; Azure list prices are **[quoted]** but volatile — re-check.

Per-scan GPU time, 30 s video, 100 keyframes, hybrid (splat only) vs full (geometry + splat):

| Stage | A100 80 GB | L40S / A10 24 GB |
|---|---|---|
| Decode + keyframe selection (CPU) | 10–20 s | 10–20 s |
| COLMAP-with-poses (GPU SIFT + sequential match + triangulate) | 60–180 s | 90–240 s |
| *or* MapAnything feed-forward, 100 frames | 5–20 s | 20–60 s **[judgement]** |
| gsplat, 1 M cap, MCMC, 15–30 k iters | 180–360 s | 360–720 s |
| Export + SOG/SPZ compression + LOD | 20–60 s | 20–60 s |
| **Total (full pipeline)** | **4.5–10 min** | **8–18 min** |
| **Total (hybrid, splat only)** | **3.5–7 min** | **6.5–13 min** |

Cost, assuming Azure NC-series list rates: NC H100 v5 single-GPU ≈ **$6.98/hr** **[quoted]**; an
A100-class single-GPU SKU is roughly $3–4/hr; a 24 GB A10 SKU roughly $1–2/hr.

| Scenario | GPU-minutes | Cost/scan |
|---|---|---|
| Hybrid on A10-class @ $1.50/hr | ~10 | **$0.25** |
| Hybrid on A100-class @ $3.50/hr | ~5 | **$0.29** |
| Full on A100-class @ $3.50/hr | ~7 | **$0.41** |
| Full on H100 @ $6.98/hr | ~5 | **$0.58** |

**[judgement] Budget $0.30–0.60 of GPU time per scan, and 2–4× that once idle capacity, storage and
egress are counted.** Two consequences: (a) **spot/low-priority instances with a queue** are the right
shape, since a 5-minute job that can be retried is exactly the spot use case; (b) a 24 GB GPU is
sufficient and roughly cost-neutral versus an A100 for the splat stage — the A100 buys *latency*, not
throughput-per-dollar. Pick on user experience, not on cost.

Detailed Azure SKU selection belongs in the infrastructure document. The requirement this document
imposes: **≥ 24 GB VRAM, CUDA, and a driver new enough for the gsplat CUDA extensions.**

---

## 12. Open questions — what must actually be tested

Ranked by how much they would change the design.

1. **Does supplying ARKit poses to MapAnything pin the metric scale, or merely bias it?** (§4.6 exp. 2)
   If it pins it, MapAnything alone is the pipeline. If not, every path needs §4.2 on top.
2. **Tape-measure error, five repeats, three room types, both phone classes.** (§4.6 exp. 1) The number
   that decides whether the non-LiDAR path ships at all.
3. **Is `GaussianSplatComponent` available on iOS 27, and with what deployment target?** (§6.6) Decides
   whether the client is RealityKit-native or MetalSplatter.
4. **What does a mirror do?** (§4.6 exp. 4) The confident-wrong-answer failure mode.
5. **Splat quality from 12–16 Mbps HEVC vs from 12 MP stills.** (§7.2) Possibly the biggest lever on
   perceived realism, possibly nothing.
6. **How many Gaussians does a phone actually sustain at 60 fps while the room is shaking?** The
   physics and the renderer compete for the same GPU.
7. **COLMAP registration rate on a white-walled room with poses supplied.** Sets the fallback trigger
   in §5.3.
8. **VGGT-Omega:** metric or not, pose-conditionable or not, and what its weight licence actually says.
   **[unverified]** throughout.

---

## 13. References

**Feed-forward reconstruction**
- Wang et al., *VGGT: Visual Geometry Grounded Transformer*, CVPR 2025 Best Paper, arXiv:2503.11651 — <https://arxiv.org/abs/2503.11651> · <https://github.com/facebookresearch/vggt> (Table 9 runtime/memory; §3.2 normalisation; commercial checkpoint terms)
- *VGGT-Omega*, CVPR 2026 Oral (18 May 2026) — <https://github.com/facebookresearch/vggt-omega> · <https://vggt-omega.github.io/>
- Deng et al., *VGGT-Long: Chunk it, Loop it, Align it*, arXiv:2507.16443 — <https://github.com/DengKaiCQ/VGGT-Long>
- *SwiftVGGT: A Scalable Visual Geometry Grounded Transformer for Large-Scale Scenes*, arXiv:2511.18290
- Keetha et al., *MapAnything: Universal Feed-Forward Metric 3D Reconstruction*, 3DV 2026, arXiv:2509.13414 — <https://map-anything.github.io/> · <https://github.com/facebookresearch/map-anything> · weights `facebook/map-anything` (CC-BY-NC-4.0) and `facebook/map-anything-apache` (Apache-2.0)
- *π³: Scalable Permutation-Equivariant Visual Geometry Learning*, ICLR 2026, arXiv:2507.13347 — <https://github.com/yyfz/Pi3> (BSD-3 code, CC-BY-NC-4.0 weights); π³X released 28 Dec 2025
- *Review of Feed-forward 3D Reconstruction: From DUSt3R to VGGT*, arXiv:2507.08448
- *LiDAR-VGGT: Cross-Modal Coarse-to-Fine Fusion for Globally Consistent and Metric-Scale Dense Mapping* — Sim(3)/Umeyama alignment of VGGT to metric poses
- *HyVGGT-VO: Tightly Coupled Hybrid Dense Visual Odometry with Feed-Forward Models*, arXiv:2604.02107 — Umeyama alignment to metric VO

**Classical SfM**
- Schönberger & Frahm, *Structure-from-Motion Revisited*, CVPR 2016 — <https://colmap.github.io/>
- COLMAP FAQ — <https://colmap.github.io/faq.html> (`point_triangulator` with known poses; `model_aligner`; `pose_prior_mapper`; the `cx + 0.5` convention)
- Pan et al., *Global Structure-from-Motion Revisited* (GLOMAP), ECCV 2024, arXiv:2407.20219 — <https://github.com/colmap/glomap>
- Umeyama, *Least-squares estimation of transformation parameters between two point patterns*, IEEE TPAMI 13(4), 1991

**Gaussian splatting**
- Kerbl et al., *3D Gaussian Splatting for Real-Time Radiance Field Rendering*, SIGGRAPH 2023 — **non-commercial research licence**
- Ye et al., *gsplat: An Open-Source Library for Gaussian Splatting*, arXiv:2409.06765 — <https://github.com/nerfstudio-project/gsplat> (**Apache-2.0**) · <https://docs.gsplat.studio/>
- Yu et al., *Mip-Splatting: Alias-free 3D Gaussian Splatting*, CVPR 2024
- Huang et al., *2D Gaussian Splatting for Geometrically Accurate Radiance Fields*, SIGGRAPH 2024
- Lu et al., *Scaffold-GS: Structured 3D Gaussians for View-Adaptive Rendering*, CVPR 2024, arXiv:2312.00109
- Kheradmand et al., *3D Gaussian Splatting as Markov Chain Monte Carlo* (MCMC densification)
- Chen et al., *DashGaussian: Optimizing 3D Gaussian Splatting in 200 Seconds*, CVPR 2025, arXiv:2503.18402 — <https://dashgaussian.github.io/>
- *FastGS: Training 3D Gaussian Splatting in 100 Seconds*, arXiv:2511.04283
- Mallick et al., *Taming 3DGS*, SIGGRAPH Asia 2024
- *2DGS-Room*, arXiv:2412.03428; *PlanarGS*, arXiv:2510.23930 — indoor-specific priors
- *3DGS.zip: A survey on 3D Gaussian Splatting Compression Methods* — <https://w-m.github.io/3dgs-compression-survey/>

**Formats and rendering**
- PlayCanvas SOG — <https://developer.playcanvas.com/user-manual/gaussian-splatting/formats/sog/> · <https://github.com/playcanvas/sogs> · <https://github.com/playcanvas/splat-transform>
- Niantic/Scaniverse SPZ — <https://radiancefields.com/scaniverse-open-sources-spz-compression-for-3dgs>
- MetalSplatter — <https://github.com/scier/MetalSplatter> (PLY/SPZ/SOG/.splat on iOS/macOS/visionOS; v1.0 SH0–SH3)
- Apple, *Explore advances in RealityKit*, WWDC26 session 279 — <https://developer.apple.com/videos/play/wwdc2026/279/> (`GaussianSplatComponent`, `GaussianSplatResource.BufferResource`)
- Apple, *Gaussian splats on visionOS* — <https://developer.apple.com/documentation/visionos/gaussian-splats-on-visionos>

**Segmentation**
- Meta, *SAM 3: Segment Anything with Concepts* (19 Nov 2025), custom SAM License (research + commercial with restrictions); *SAM 3.1* (May 2026) — <https://ai.meta.com/blog/segment-anything-model-3/>

**Internal**
- `docs/research/camera-scan-arkit.md` — ARKit VIO is metric (§2); intrinsics conventions (§8); thermal envelope (§9)
- `docs/research/camera-scan-paper.md` — GaussianProperty evaluation (§1–2); the scale argument (§3); mass APE 1.609 (§1.4)
- `docs/research/camera-scan-guidance.md` — coverage models and capture guidance
- `docs/research/api-roomplan.md` §9.2 — RoomPlan accuracy: 1–3 cm typical, +5.7 % documented worst case
