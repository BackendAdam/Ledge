# CAMERA-SCAN — architecture for the LiDAR-free scanning path

Status: **decided**. This is the document parallel engineers build from. Where it disagrees with
`docs/research/camera-scan-*.md`, this document wins and says why.

Scope: a `RoomScanning` conformer that runs on any iPhone that can run iOS 18, produces the same
`ScannedRoom` the RoomPlan path produces, and is honest about how much less it knows.

Read first: `Ledge/Core/Model/RoomModel.swift`, `Ledge/Features/Scan/ScanTypes.swift`,
`Ledge/Features/Scan/CapturedRoomConverter.swift`, and the three research notes
(`camera-scan-paper.md`, `camera-scan-arkit.md`, `camera-scan-guidance.md`).

---

## 0. The decisions, in one table

| # | Question | Decision |
|---|---|---|
| 1 | What reconstructs the room? | **Hybrid, ARKit-first.** Shell (walls/floor/ceiling) from `ARPlaneAnchor` evidence fitted into a closed polygon. Openings from Vision rectangles raycast onto that shell. Objects from Vision instance masks lifted to metres by ground-contact raycast + multi-view plan-silhouette intersection. Feature-point triangulation is a **validator and gap-filler**, never the primary structure. |
| 2 | Bundled monocular depth model? | **No, not in v1.** Depth Anything V2 Small is designed in as WP-10 behind a flag and shipped only if §10's device measurements say the geometric shell fails. Reasons in §2.4. |
| 3 | Is the user's paper usable? | **No.** arXiv:2412.11258 is GaussianProperty — material labelling of an *already-reconstructed* 3D Gaussian scene. It builds no geometry and recovers no scale. One 40-line idea is worth stealing, and it is a classification idea, not a scanning one. §1. |
| 4 | Where does metric scale come from? | **ARKit VIO — the accelerometer.** Not from a learned prior, not from a size assumption, not from the user. Validated three ways: loop-closure residual, free rulers in the room (door leaf, ceiling height), and the synthetic harness. §3. |
| 5 | How are objects found? | Vision instance masks → ground-contact line → floor-plane raycast for footprint position; ≥2 azimuth-separated views → min-area plan rectangle for footprint size and yaw; top-edge triangulation for height. Category mapped into RoomPlan's 16-word vocabulary, then straight through the **existing** `CapturedRoomConverter` and `Core/Understanding`. §4. |
| 6 | Honest accuracy? | Room dimensions **±6 % (1σ)**, object width/height **±12 %**, object **depth ±20 %**, positions **±10 cm**. The dominant errors are *missed* objects and *missed doors*, and *object depth*, not overall scale. §5. |
| 7 | How is it labelled? | A camera-scanned room is labelled **everywhere it is shown** — library card, room viewer, findings, PDF — and its verdicts are published as a **band range from a sensitivity sweep**, not a point. §5.3. |
| 8 | Model changes? | **None to `Core/Model`, `Core/Physics`, `Core/Seismic`, `Core/Risk`.** Dimensional provenance lives in a **sidecar document** in the room package, not as a new property on `ScannedObject`. Reason in §5.2 — it is not stylistic, it is a `Codable` correctness issue. |
| 9 | Screen changes? | S-09 gains two additive HUD layers. S-10 gains detail copy, not new checks. S-08 stops being the destination for "no LiDAR" and its copy becomes false and must change. No new `ScanEvent` case, no new `ScanQualityReport.Issue` case. §6.5, §7.3. |
| 10 | How is it tested without a room? | A headless synthetic harness: known fixture room → analytic ray-cast "camera" → the same value types the ARKit adapter emits → measured reconstruction error against ground truth, with injected pose drift, pixel noise, blank walls, mirrors and plane merges. §9. |

---

## 1. The paper: not usable, and what we use instead

**arXiv:2412.11258 is _GaussianProperty: Integrating Physical Properties to 3D Gaussians with LMMs_**
(Xu et al., HKUST(GZ)/Quwan, 15 Dec 2024, cs.RO). It takes ~30 posed hemisphere views of **one
isolated object** plus **an already-trained 3D Gaussian Splatting reconstruction**, segments each view
with SAM, asks GPT-4V what material each segment is, and majority-votes those labels onto the
Gaussians. Output: density, Young's modulus, Poisson ratio, mass, a robot grasp-force band.

It is downstream of our gap, on every axis:

- **It produces no geometry.** Geometry is its *input*. The one thing we cannot get is the one thing
  it demands before stage 3 begins.
- **It recovers no scale.** Its grasp forces are in newtons, which needs volume in m³, which needs the
  input reconstruction to have already been metric. Nothing in the paper makes anything metric.
- **Its mass estimates are worse than ours.** Mass APE goes from 0.589 (NeRF2Physics) to **1.609** —
  ~160 % typical error. Ledge's catalogue-clamped density priors carry an explicit ±30 % and bracket a
  bookcase at 35 / 140 / 210 kg. We would be trading a ±30 % estimator for a ±160 % one.
- **It cannot run here.** ~5 min of RTX A6000 time per object for the 3DGS stage alone, plus tens of
  cloud GPT-4V calls per object. Stage 3 is a per-scene gradient-descent optimisation with no static
  graph, so it is not Core ML-convertible even in principle. Two to three orders of magnitude off a
  90-second scan budget.
- **Licence.** No licence is stated on the repo or the project page. Treat as all-rights-reserved.

**Say this plainly to whoever sent it:** the paper is a good paper about a different problem. It was
almost certainly pattern-matched on "images → physics simulation", which describes Ledge but not the
gap Ledge has.

**The one transferable idea** is stage 4, multi-view voting, and it belongs in `Core/Understanding`,
not in the scanner: classify the top *k* crops of an object rather than the single best one, and let
agreement across views raise `IdentificationProvenance.confidence` and disagreement lower it. That
makes a number we currently *assert* into a number we *measure*. A camera walk-around produces 5–20
good views of every object for free, so this idea gets cheaper on the very path this document builds.
It is **WP-7** and it is explicitly not a scanning feature.

**What we use instead:** `ARWorldTrackingConfiguration`. ARKit's VIO gives metric, gravity-aligned
6-DoF pose at 60 Hz on every non-LiDAR iPhone, because scale comes from the accelerometer, not from
depth hardware. Vertical and horizontal plane detection is not LiDAR-gated, and — the genuinely
surprising finding from `camera-scan-arkit.md` §1.2 — neither is **plane classification**, which is
A12-GPU-gated and hands us `.wall .floor .ceiling .window .door` labels from vision alone. That is
almost the entire `RoomSurface.Kind` vocabulary, free, first-party, in metres.

---

## 2. What actually reconstructs the room

### 2.1 The decision

Four sources, in a strict hierarchy of trust:

```
ARWorldTrackingConfiguration (.gravity, [.horizontal, .vertical], ≤30 fps)
│
├─ TIER 1  ARPlaneAnchor evidence  ──►  ShellBuilder  ──►  walls, floor, ceiling
│            classified (A12+), boundaryVertices, planeExtent
│            → project to XZ, fit 2D lines, cluster by angle,
│              Atlanta/Manhattan snap, intersect neighbours, close the polygon
│
├─ TIER 2  Vision rectangles       ──►  OpeningDetector  ──►  doors, windows
│            DetectRectanglesRequest corners × analytic wall-plane intersection
│            (single frame, no baseline needed — the most accurate measurement we take)
│
├─ TIER 3  Vision instance masks   ──►  ObjectLifter  ──►  furniture cuboids
│            ground-contact raycast (position) + multi-view plan hull (footprint, yaw)
│            + top-edge triangulation (height)
│
└─ TIER 4  rawFeaturePoints + MetricTriangulation  ──►  validator / gap-filler only
             seat a plane where no anchor exists; veto a mirror plane;
             bound the free-space extent for the coverage grid
             ↓
        RawCapturedRoom  ──►  CapturedRoomConverter.convert (EXISTING, TESTED)  ──►  ScannedRoom
```

The last arrow is the most important architectural constraint in this document. Every axis
convention, floor rebasing, support resolution, category refinement, confidence-based dropping and
quality computation is already written and already tested against `RawCapturedRoom`. **The camera
scanner's only job is to fill that struct honestly.** Nothing downstream of `RawCapturedRoom` changes.

### 2.2 Why plane anchors are Tier 1 and not feature points

Feature points are seductive and wrong for structure. Apple's own documentation is a warning label:
ARKit "does not guarantee that the number and arrangement of raw feature points will remain stable
between software releases, **or even between subsequent frames in the same session**", and offers them
for debugging. Their density is texture-biased, which is exactly the wrong distribution: hundreds of
points on the bookshelf, near zero on the blank wall we are trying to locate.

`ARPlaneAnchor`, by contrast, is ARKit's own fitted, temporally-filtered, classified estimate of the
same surface, produced by a system that sees more than the public point cloud does. Reimplementing
plane fitting on top of `rawFeaturePoints` means doing worse work with less data. Where ARKit has an
anchor, use it. Where it does not, that is a **coverage gap to coach the user out of**, and only after
that a gap to fill with triangulated points.

### 2.3 Why the shell fit is geometric and not learned

The panorama-layout literature (LayoutNet, HorizonNet, LGT-Net, Atlanta-world) is **entirely
scale-free** — every method gets metres only by being handed a camera height, which ARKit already
knows. So these models add shape estimation and contribute nothing on the only genuinely hard problem.
The structured-output work (RoomFormer, SceneScript, SpatialLM) emits almost exactly
`RawCapturedRoom` — and consumes a metric point cloud we do not have, at 0.5–1 B parameters. Right
shape, wrong decade. Re-evaluate SpatialLM in a year.

Meanwhile, "project plane evidence into XZ, fit lines, cluster by angle, snap to right angles when
within a few degrees, intersect adjacent lines, close the polygon" is a few hundred lines, has no
model to ship or license, is deterministic, and is **exactly what Apple describe RoomPlan itself
doing** (Apple ML Research, *3D Parametric Room Representation with RoomPlan*). It also degrades in a
way we can report: a room whose fourth wall was never seen can still be closed by the Manhattan prior,
and *that fact is recorded* rather than hidden — see §5.4.

### 2.4 Why no bundled depth model in v1 — the one place I disagree with the research

All three research notes recommend Depth Anything V2 Small (Core ML, Apache-2.0, 49.8 MB, ~31 ms on
ANE), scale-fitted per frame against `rawFeaturePoints`. The reasoning is sound and the model choice
is right. **Defer it anyway.** Four reasons:

1. **It contributes nothing to scale.** Scale comes from the IMU. The model only sharpens *shape*, and
   shape is not our dominant error — missed objects and missed doors are (§5.1).
2. **It competes with ARKit for the ANE and the thermal budget on the cheapest device in the lineup.**
   `camera-scan-arkit.md` §9 is blunt: a camera-only scan is *more* expensive than the LiDAR one, not
   less, and expects `.fair` by ~90 s and `.serious` by ~4 min. Spending that headroom before we have
   measured whether we need it is backwards.
3. **Its scale fit is least reliable exactly where we would want it most.** The per-frame scale+shift
   fit needs feature points, and blank matte walls have none. On a textured room the geometric path
   already works; on a blank room the depth model's scale fit degrades in the same breath.
4. **It puts a model asset, a licence audit and a conversion pipeline on the critical path of v1.**

**Design for it, do not ship it.** `ObjectLifter` and `ShellBuilder` both consume a
`DepthHint` protocol with a null implementation. WP-10 supplies a real one. The decision to enable it
is made by §10's device measurements, not by this document.

Also rejected, with reasons: **Cubify Anything** (Apple, CVPR 2025 — CuTR emits gravity-aligned 3D
boxes that are natively almost exactly `RawObject`; genuinely the best learned component in the
survey, but not Core ML-converted, not benchmarked on-device, and RGB-only depth placement is where
monocular scale ambiguity bites hardest — revisit as WP-11 *after* WP-10 gives it a depth channel);
**Object Capture / PhotogrammetrySession** (object-centric not room-centric, LiDAR + A14 gated on iOS,
minutes per reconstruction); **MASt3R-SLAM / VGGT / DUSt3R** (desktop-GPU class *and* up-to-scale —
they do not solve the one thing that matters); **Metric3D v2 / UniDepth / Depth Anything Base+**
(non-commercial licences); **dual-camera disparity on iPhone 16** (cannot run concurrently with
ARKit, `AVDepthDataAccuracyRelative`, ~1 cm baseline).

---

## 3. Metric scale: mechanism and validation

### 3.1 The mechanism

**ARKit visual-inertial odometry.** The accelerometer measures m/s²; double-integrating it between
camera frames yields a translation in metres; vision supplies direction and long-term stability.
Apple state it directly (WWDC18 §610): the fused pose "provides its information in correct scale in
meters". **LiDAR is not in that loop** — a base iPhone's `ARCamera.transform` is in the same units as
an iPhone 16 Pro's.

Published accuracy (Li et al., *Sensors* 22(24):9873, ARKit on iPhone 12 Pro Max vs OptiTrack): relative
pose error 0.02–0.04 m/s; final drift 0.02–0.26 m over 50–70 m paths, i.e. **0.04–0.45 % of path
length**; 0.14–0.79 m over 84–145 m indoor sequences. The authors specifically note that ARKit showed
no systematic scale error where the Intel T265 did. Independent studies put back-camera distance error
at **< ±2.5 cm at 1–3 m** in the image centre.

For a 3–6 m room walked in 60–180 s, budget **~1 % of dimension from pose**. That is not the error
that will dominate; where we decide the wall *is* dominates (§5.1).

Once the pose is metric, structure is metric with no further machinery:
`σ_z ≈ z²·σ_px /(f·B)`. With `f ≈ 1450 px` and 1 px matching error:

| Range | B = 0.1 m | B = 0.3 m | B = 1.0 m |
|---|---|---|---|
| 1 m | ±7 mm | ±2 mm | ±0.7 mm |
| 2 m | ±28 mm | ±9 mm | ±3 mm |
| 4 m | ±110 mm | ±37 mm | ±11 mm |

**The consequence that drives the entire UX: `B` is the user's translation.** A person standing still
and spinning has `B = 0` and reconstructs to nothing — and, worse, gives the VIO filter almost no
inertial excitation, so scale itself coasts on whatever it converged to at initialisation. The brief's
"sweep it like a panorama" framing describes exactly the motion that fails. **The coaching UI's real
job is to manufacture baseline**, not to tick off directions looked at. §6.

### 3.2 How scale is validated

Three independent checks, all implemented, none of them optional.

**(a) Loop-closure residual — in-session, free.** The scan requires the user to return within 1.0 m of
a previously visited pose at least once. When they do, the distance between the current pose and the
stored pose *after ARKit relocalises against its own map* is a direct measurement of accumulated
drift. Record it as `CameraScanDiagnostics.loopClosureResidual`. If it exceeds 0.25 m, the scan cannot
claim rung 1 (§5.4). If the loop never closes, the `.closeTheLoop` cue fires and the rung is capped.

**(b) Free rulers — in-session, weak but real.** Two objects of known population distribution are
present in nearly every room:

| Ruler | Population | Use |
|---|---|---|
| Interior door leaf width | 0.76–0.92 m (UK/US residential) | Consistency check |
| Interior door height | 1.98–2.04 m | Consistency check |
| Ceiling height | 2.3–2.7 m residential | Consistency check |

If the measured door leaf lands outside 0.65–1.05 m, or the ceiling outside 2.1–3.2 m, the scan's
scale is *suspect*. **This is a check, never a correction.** We do not rescale the room to make the
door 0.82 m — that would silently manufacture the very size prior §1 rejects, and it would be wrong in
every house with a wide doorway. It raises `ScanQualityReport.Issue.roomShape` with a note ("The
doorway measured 1.3 m across, which is unusual — the room's size may be off") and caps the rung.

**(c) The synthetic harness — off-device, numeric.** §9. Ground-truth geometry, simulated pose noise
at measured VIO drift rates, and an assertion that reconstructed wall lengths land inside budget. This
validates *our* code given ARKit-like input; it cannot validate ARKit. That gap is closed only by
§10's tape-measure protocol, which is the ship gate.

### 3.3 What breaks scale, and the mitigation

| Failure | Mitigation |
|---|---|
| Poor inertial excitation (standing and pivoting) | `.pureRotation` cue; parallax gate in the sufficiency criteria; rung cap |
| Pre-convergence frames | Discard everything before `trackingState == .normal`. Do not down-weight — discard. |
| Relocalisation pose jump after a blackout | Detect the `.limited(.relocalizing)` → `.normal` transition; re-fit affected walls, or invalidate |
| Thermal throttling starving the vision half of VIO | `ThermalGovernor` sheds *our* work before iOS sheds ARKit's frames |
| Lens distortion at frame edges | Restrict triangulation and rectangle-corner lifting to the central 70 % of the frame. ARKit exposes no distortion coefficients; a systematic 1–2 % wall-length error from edge distortion would otherwise be invisible. |

---

## 4. How objects are found

There are no RoomPlan object boxes without LiDAR, and there is no non-LiDAR equivalent. Furniture is
reconstructed from scratch. The pipeline, per object track:

### 4.1 The pipeline

1. **Detect.** `GenerateForegroundInstanceMaskRequest` (iOS 18) per keyframe gives per-instance
   silhouettes. `DetectContoursRequest` is the fallback for scenes where instance masking returns
   nothing. Both run at the governor's analysis rate (4–6 Hz nominal), never per frame.
2. **Associate.** A mask is joined to an existing `ObjectTrack` if its back-projected ground-contact
   point lands within 0.4 m of the track's current footprint centre. New tracks otherwise. Tracks that
   accumulate < 3 sightings by the end of the scan are discarded.
3. **Position, from the ground-contact line.** The lowest ~5 % of the mask, where the object meets the
   floor, is the highest-information part of the silhouette. Raycast those pixels analytically against
   the **fitted floor plane** (not `raycastQuery`, which needs a viewport — build the ray with
   `MetricTriangulation.ray` and intersect the plane, so it is testable and viewport-free). This gives
   a metric ground-contact segment **from a single frame**, no baseline required.
4. **Footprint and yaw, from the plan hull.** Each view contributes a wedge in the floor plane bounded
   by the mask's left and right silhouette rays and its ground-contact segment. Intersecting wedges
   from ≥ 2 views whose azimuths about the object differ by ≥ 30° gives a plan polygon; a rotating-
   calipers minimum-area rectangle over it gives `width`, `depth` and `yaw`.
5. **Snap yaw.** If the rectangle's yaw is within 10° of a dominant wall direction, snap to it.
   Furniture is overwhelmingly parallel to walls, and the shell already knows the wall directions.
6. **Height, from the top edge.** Triangulate the mask's top edge across two views with ≥ 15°
   parallax; fall back to raycasting the top edge against a vertical plane through the object's
   footprint centre.
7. **Categorise into RoomPlan's vocabulary.** `RawObject.category` **must** be one of the sixteen
   strings `ObjectType.candidates(forRoomPlanCategory:)` keys on — `storage refrigerator stove bed sink
   washerDryer toilet bathtub oven dishwasher table sofa chair fireplace television stairs` — because
   anything else returns `[.unknown]` and the object gets no usable density prior. `ObjectCategoryMapper`
   maps the on-device classifier's labels onto those sixteen, and where the classifier is unsure, a
   **shape router** picks the widest defensible bucket from the box alone (tall + shallow → `storage`,
   which `CapturedRoomConverter.classify` then disambiguates dimensionally into bookshelf / wardrobe /
   dresser, exactly as it already does for RoomPlan).
8. **Confidence, honestly.** `RawConfidence` from the number of contributing views, azimuth spread and
   silhouette stability. `.low` scores 0.3, and `CapturedRoomConverter.Options.minimumObjectConfidence`
   is 0.5 — **so genuinely unidentified objects are dropped by the existing converter and counted in
   `droppedObjectCount`**, which S-10 already surfaces. We do not invent a fake category to keep a box.
9. **Hand off unchanged.** `RawObject` → `CapturedRoomConverter` → `MassEstimator.mass` (catalogue
   clamp) → `Core/Understanding` (GeometryPrior → Vision → gpt-5-mini → clamped catalogue). Crops come
   from `ObjectTrack`, keyed by our own identifiers — unlike the RoomPlan path there is **no re-keying
   problem**, because nothing regenerates identifiers behind our back.

### 4.2 The dimension that will hurt us, named

`Extents.governingHalfWidth = min(width, depth)/2` feeds `slenderness = centreOfMassHeight /
governingHalfWidth`, which is the rocking threshold. **For most furniture, `depth` is the smaller
horizontal dimension** — a bookcase is 0.8 m wide and 0.3 m deep — so `depth` *is* the `b` that decides
whether the app says "this will fall on your child".

And `depth` is the dimension a single-view silhouette cannot see at all.

Two consequences, both binding:

- **Never assign a measured depth from fewer than two azimuth-separated views.** If a track has
  `popcount(azimuthMask) < 2` or the set bits are not separated by ≥ 1 unset 30° bin, the depth is
  marked `.catalogue`, set from `ObjectType`'s aspect prior, and the object carries a visible
  "we couldn't see the side of this" marker. Guessing silently here is the single most dangerous thing
  this feature could do.
- **Know the bias direction.** A silhouette-hull footprint is an *over*-estimate (it bounds the object,
  including the parts you cannot see behind it). Over-estimating `b` *under*-estimates slenderness,
  which makes an object look **more stable than it is**. That is the unsafe direction. Mitigations:
  use the ground-contact segment rather than the full silhouette; take the *minimum* plan rectangle
  across views rather than the union; and let the sensitivity sweep (§5.3) perturb depth
  **asymmetrically downward** so the reported band covers the unsafe side.

This — not overall scale — is the technically interesting problem in the object path, and it is the
reason the coverage model has to be direction-aware **per object**, not only per floor column.

### 4.3 Objects on objects

`CapturedRoomConverter.resolveSupport` already resolves "the TV rests on the dresser" from geometry,
bottom-up, with re-seating. It needs `baseHeight` to be right, which needs the object's bottom, which
the ground-contact line gives directly. Nothing new is required. Small objects on surfaces (a vase on
a nightstand) will mostly be missed by instance masking at room distance — accept that, and let
`droppedObjectCount` and the coverage report say so rather than pretending.

---

## 5. Honest accuracy, and how the app says it

### 5.1 The error budget

| Source | Contribution |
|---|---|
| VIO pose drift over a 1–3 min room walk | 0.5–1 % |
| Triangulation with ≥ 0.3 m baseline at 2–4 m | 1–2 % |
| Plane-fit ambiguity — where a wall "is" behind a sofa | 2–5 % |
| Silhouette-derived box inflation | 5–15 % |
| **Room dimensions, combined (1σ)** | **±6 %** (range ±3–7 %) |
| **Object width and height (1σ)** | **±12 %** |
| **Object depth (1σ)** | **±20 %** — the unobserved dimension, §4.2 |
| **Object positions** | **±10 cm** |
| RoomPlan, for comparison | 1–3 cm typical, with a documented +5.7 % (37 cm on a 6.45 m wall) drift case |

**The dominant error is not any of these.** It is an object the scanner never saw, and a door it never
found. A missed 1.9 m bookcase beside a bed is a total failure of the product's purpose; a bookcase
measured 12 % narrow is a widened uncertainty band. The architecture is therefore weighted towards
*coverage* (§6) rather than towards another centimetre of depth accuracy, and a missing egress opening
must **fail the quality gate loudly** rather than be smoothed over.

**A scale-invariance fact worth knowing before anyone panics about ±6 %:** a *uniform* scale error does
not move slenderness at all, because `centreOfMassHeight` and `governingHalfWidth` scale together, and
the static rocking threshold `tan α = b/h` is scale-free. Uniform error moves **mass** (cubically) and
the rocking size parameter `R`. What genuinely moves the verdict is **anisotropic** error — getting
depth wrong while height is right — which is precisely §4.2. Design and messaging should follow the
real sensitivity, not the intuitive one.

### 5.2 Where provenance lives — a sidecar, not a model property

`camera-scan-guidance.md` §7.2 proposes adding `DimensionalProvenance` as a defaulted property on
`ScannedObject` and `RoomSurface`. **Rejected**, for two reasons, one of them a hard correctness bug:

1. **Swift's synthesised `Codable` does not fall back to default values for missing keys.** A defaulted
   stored property still decodes with `decode(_:forKey:)`, which throws `keyNotFound`. Adding one to
   `ScannedObject` would make **every already-saved `room.json` fail to decode** — the user's whole
   library would present as damaged. It would have to ship with a hand-written `init(from:)` plus a
   schema-version bump plus a migration, inside `Core/Model`, which is frozen and which 688 tests
   depend on. (`RoomStore.RoomEnvelope` already writes this exact `decodeIfPresent` dance by hand, for
   exactly this reason.)
2. **`ScannedRoom` is the domain model and must not know how it was measured.** `RoomStore`'s own
   comment says it: *"`ScannedRoom` itself carries no version field — it is the domain model and
   belongs to the physics core, which must not know that a disk exists."* Measurement provenance is
   the same category of fact.

**Decision: a sidecar document, `provenance.json`, inside the existing room package**, beside the
thumbnail, crops, USDZ and assessments that already live there.

```swift
// Ledge/Core/Provenance/DimensionalProvenance.swift

/// Where a measurement came from, and how much to trust it. The dimensional
/// sibling of `IdentificationProvenance`.
public struct DimensionalProvenance: Codable, Hashable, Sendable {
    public enum Source: String, Codable, Sendable {
        case lidar          // RoomPlan.                              σ ≈ 0.02
        case camera         // Triangulated, ≥2 azimuth-separated views. σ ≈ 0.06
        case cameraApprox   // One direction only, or hull-bounded.   σ ≈ 0.20
        case catalogue      // Type prior. Not measured at all.       σ ≈ 0.20
        case user           // Entered or corrected by hand.          σ ≈ 0.08
    }
    public var source: Source
    /// 1σ relative uncertainty, per linear dimension.
    public var relativeUncertainty: Double
    /// Per-axis override, because depth is usually the worst-known axis (§4.2).
    public var widthSigma: Double?
    public var heightSigma: Double?
    public var depthSigma: Double?
}

// Ledge/Core/Provenance/ScanProvenance.swift

/// The sidecar. Absent ⇒ the room was measured by LiDAR or authored by hand,
/// which is exactly right for every room that exists today.
public struct ScanProvenance: Codable, Hashable, Sendable {
    public enum Method: String, Codable, Sendable { case lidar, camera, manual, fixture }
    public var roomID: UUID
    public var method: Method
    /// 1…5, §5.4. 1 is best.
    public var rung: Int
    public var objects: [UUID: DimensionalProvenance]
    public var surfaces: [UUID: DimensionalProvenance]
    public var diagnostics: CameraScanDiagnostics
    /// One sentence, already written for a human, for the report and the room card.
    public var disclosure: String
}
```

`RoomStore` gains `saveProvenance(_:for:)` / `loadProvenance(for:)`, mirroring `saveThumbnail` /
`loadThumbnail` exactly. No schema bump. No `Core/Model` edit. Every existing test keeps compiling and
keeps meaning what it meant.

### 5.3 How the verdict widens — without touching `Core/Risk`

`RiskEngine` already runs a 20-realisation ensemble with ±25 % friction variability, and it is a pure
struct over a `ScannedRoom`. So dimensional uncertainty is propagated **from outside**, by re-running
it, not by editing it:

```swift
// Ledge/Core/Provenance/DimensionalSensitivity.swift

public struct DimensionalSensitivity {
    /// Runs `RiskEngine.assess` over a small deterministic sweep of dimensionally
    /// perturbed rooms and reports how much the verdict actually moves.
    public func sweep(
        room: ScannedRoom,
        provenance: ScanProvenance,
        intensity: MercalliIntensity,
        engine: RiskEngine = RiskEngine(),
        seed: UInt64 = 0x1ED6E
    ) -> SensitivityResult
}

public struct SensitivityResult: Codable, Hashable, Sendable {
    /// Band at the nominal dimensions — the number the app leads with.
    public var nominal: RoomAssessment
    /// Per object: the band range observed across the sweep.
    public var bandRange: [UUID: ClosedRange<RiskBand>]
    /// Objects whose band did NOT move. This is the honesty win: most won't.
    public var robustObjectIDs: Set<UUID>
    public var roomBandRange: ClosedRange<RiskBand>
}
```

The sweep is **seven deterministic realisations**, not a Monte Carlo: nominal, ±1σ uniform scale,
−1σ depth only, +1σ depth only, −1σ height only, +1σ mass-side. Depth is swept asymmetrically towards
the unsafe side (§4.2). Seven runs × 20 realisations is well inside the S-11 budget.

**What the user sees.** If an object's band does not move across the sweep, the app says so — *"Severe,
and that holds even if our measurements are off"* — which is a stronger statement than a LiDAR scan
currently makes. If it does move, the app reports the range — *"High to Severe, depending on how deep
this bookcase really is"* — with the "measure it yourself" affordance that already exists for mass.

### 5.4 The rung ladder, and how it is labelled

The scan lands on the highest rung whose gates it passes. **The rung is recorded in the sidecar, not
only in the UI**, so the report can never overclaim.

| Rung | Gates | Produces | Claim |
|---|---|---|---|
| **1 Measured** | perimeter seen ≥ 85 %, triangulated ≥ 70 % of seen, high band ≥ 60 %, loop closed with residual ≤ 0.25 m, ≥ 1 object | Full `ScannedRoom` from triangulated geometry | ±6 % linear, ±10 cm positions |
| **2 Approximate** | perimeter ≥ 60 %, triangulated ≥ 50 % | Walls snapped to the two dominant normals (rectangle, or L); objects from detection + floor contact; unseen depth from the type's aspect prior | ±12 %; per-object flags where depth was inferred |
| **3 Plan only** | perimeter ≥ 40 %, or triangulated < 50 % | 2D layout + object footprints; **heights from the catalogue** | ±20 %, heights `.catalogue` |
| **4 Guided entry** | anything less, **or user choice** | Pick a room shape, pick furniture from the existing `ObjectType` catalogue, one size slider calibrated against a door in the camera | ±25 %, everything `.user` / `.catalogue` |
| **5 Demo room (S-08)** | explicit opt-out only | The existing fixture path, unchanged | Explicitly a demo |

Rung 3 is more useful than it looks: tip-over risk is dominated by slenderness and by distance to an
occupant zone, and *"the unanchored bookcase is within falling distance of the bed"* is correct and
actionable from a plan view plus catalogue heights. **Rung 4 is not defeat** — it is a first-class
60-second entry point that works on any phone, in the dark, for a user who does not want to walk
around waving a phone. Ship it as an alternative, not a failure sink.

**Rung 5 stops being where most iPhone owners land.** `ScanError.deviceNotSupported`'s copy —
*"This iPhone can't scan" / "Scanning needs the LiDAR scanner…"* — becomes false the day this ships and
**must change in the same PR**. So does the S-08 entry in `docs/SPEC.md` §1.4.

### 5.5 Where the label appears

Not a disclaimer nobody reads. Four places, all fed from `ScanProvenance.disclosure`:

| Surface | Treatment |
|---|---|
| S-10 review | The four checks are unchanged; the **detail line** under each states the camera-path finding ("3 walls closed, 1 inferred from the room's shape") |
| S-12 room viewer / library card | A quiet "Camera scan" chip beside the room name. Rung 2–4 add the qualifier ("Camera scan · approximate") |
| S-15 findings | Per object, where depth was inferred: "We couldn't see the side of this — depth is a typical value for a bookcase." Band ranges from §5.3 where they moved. |
| PDF report | A one-paragraph methods note: what measured it, the rung, the ±figure, the loop-closure residual, and the number of objects dropped for low confidence |

---

## 6. The coverage and guidance model

Adopted from `camera-scan-guidance.md` §3–§6, which is well-reasoned, with two additions and one
subtraction noted below.

### 6.1 The structure: a 2.5D column grid

```swift
/// One 10 cm × 10 cm column of the room, floor to ceiling. 8 bytes; the whole
/// grid is one contiguous POD array so it can be snapshotted verbatim.
struct CoverageColumn {
    /// Azimuth bins this column has been observed FROM. 12 bins × 30°.
    var directionMask: UInt16 = 0
    /// Height bands imaged: bit0 = 0–0.6 m, bit1 = 0.6–1.5 m, bit2 = 1.5 m–ceiling.
    var bandMask: UInt8 = 0
    var observations: UInt8 = 0      // saturating
    var bestQuality: UInt8 = 0       // sharpness × range × incidence, 0…255
    var occupancy: UInt8 = 0         // 0 unknown, 1 free, 2 surface, 3 interior
    var reserved: UInt16 = 0
}
```

120 × 120 columns over a 12 × 12 m extent = **115 KB**. Rooms beyond 12 m are `sceneTooLarge`, which is
also RoomPlan's limit and already has copy.

**Per-frame update at 15 Hz** (not 60 — coverage changes far slower than the display, and the halving
buys headroom the vision pass needs): project the frustum onto the floor as a fan clipped at 6 m;
scanline-fill it; per touched column run a 2D DDA from the camera column outward, stopping at the
first `occupancy ≥ 2` (approximate occlusion); set the azimuth bin of `(cameraPos − columnCentre)`, OR
in the height bands whose world-Y range falls inside the vertical FOV at that range, bump
`observations`, max in `bestQuality`. Fold plane extents and feature points into `occupancy` on a
slower 2 Hz loop. Budget: 0.2–0.6 ms/frame with an `UnsafeMutableBufferPointer` and no allocations.

**Why `directionMask` is the load-bearing field.** The same 16 bits answer both questions we need:
`popcount × 30°` is angular coverage, and *two set bits separated by ≥ 1 unset bin certifies ≥ 30° of
triangulation angle* — one instruction, `mask & rotate(mask, 2) != 0`, over the 12-bit ring. One
structure, no second pass. **A naive coverage counter reads 100 % on a spin that reconstructs to
nothing; this one reads 100 % seen and 0 % triangulated.** That is the honesty mechanism.

**Addition 1 (mine): object tracks carry their own azimuth mask.** The floor-column mask certifies
parallax on *the floor*; §4.2 needs parallax *about a specific object* before its depth may be called
measured. `ObjectTrack.azimuthMask` is the same 12-bit ring, binned on the bearing from the object's
footprint centre to the camera. This is the gate that decides `.camera` vs `.cameraApprox` provenance.

**Subtraction (mine): no `.insufficientParallax` / `.incompletePerimeter` / `.missingHeights` cases on
`ScanQualityReport.Issue`.** `Tests/ScanScreenTests.swift:99` asserts the S-10 checklist is **always
exactly four checks covering exactly `Issue.allCases`** — a deliberate design promise ("a checklist
that grows and shrinks tells the user nothing about what was measured"). New cases break a shipped
test and that promise. Camera-specific failures map onto the existing four and carry their specificity
in a new optional `ScanQualityReport.notes: [Issue: String]?`, which `ScanQualityCheck.checks(for:)`
prefers over the generic message. Optional properties decode with `decodeIfPresent`, so this is wire-
and source-compatible.

### 6.2 The derived summary the HUD consumes

```swift
public struct CoverageSummary: Codable, Hashable, Sendable {
    /// 72 arcs of 5° around the shell centroid. 0 unseen, 1 seen, 2 triangulated.
    public var perimeter: [UInt8]
    public var interior: Double        // fraction of in-shell columns observed
    public var parallax: Double        // triangulated ÷ seen
    public var highBand: Double        // fraction of seen arcs with bit2 set
    public var largestGapBearing: Double?   // radians, room space; nil under 15°
    public var pathLength: Double      // metres actually translated
    public var loopClosureResidual: Double?
    public var isReadyToFinish: Bool
}
```

Published at 6–10 Hz (faster makes the ring shimmer). Reaches the UI as **one new optional property on
the existing `ScanProgress`**:

```swift
public var coverage: CoverageSummary? = nil
```

No new `ScanEvent` case — that would break the exhaustive `switch` in every scan screen. The four
existing tracks map honestly: `walls` ← perimeter arcs ≥ 1 ÷ 72, `floor` ← `interior`, `openings` ←
doors/windows found, `objects` ← count ÷ 6 unchanged. `ScanProgress.overall` keeps working untouched.

### 6.3 Sufficiency numbers

| Gate | Threshold |
|---|---|
| Triangulation angle, target / hard floor | ≥ 15° / 5° (B/Z ≥ 0.26 / 0.087; 80 cm / 26 cm of walk at 3 m) |
| Perimeter seen | ≥ 85 % of 72 arcs |
| Perimeter triangulated | ≥ 70 % of seen |
| Interior floor | ≥ 60 % of in-shell columns |
| High band (1.5 m+) | ≥ 60 % of seen arcs |
| Path length | ≥ 6 m of translation |
| Loop closure | within 1.0 m of a prior pose, residual ≤ 0.25 m |
| Keyframes | ≥ 40, spaced ≥ 20 cm or ≥ 15° |
| Objects | ≥ 1 |
| Elapsed | ≥ 45 s, ≤ 240 s |
| Motion | ≤ 0.6 m/s, ≤ 30°/s, 1.0–4.0 m to the surface, ≥ 120 lux |

**The three height bands are not equally important, and this is Ledge-specific.** Band 2 (1.5 m+)
matters most: tall things fall, and `topHeight` feeds the strike zone. Band 0 (0–0.6 m) matters second:
it is the footprint, and hence `b`. Band 1 is the easy one and is the *only* one a phone held level for
90 seconds ever fills. A scan that is 100 % covered in band 1 is useless for the physics, so the app
routes attention accordingly.

### 6.4 What is drawn, and what is said

**Two layers only.**

1. **AR paint.** Covered geometry is tinted in place; uncovered geometry stays bare (Canvas /
   Scaniverse). *"You missed the corner behind you"* needs no map — when the user turns round, the
   corner is visibly unfinished. This is layer one, not a nice-to-have.
2. **A 64 pt heading-up coverage dial**, 72 arcs of 5° of room perimeter, **two-tone: pale = seen,
   solid = triangulated**. The two tones are the honesty mechanism — a spin fills pale to 100 % and
   solid to 0 %. No percentage is ever shown (Face ID's grammar: one ring, no numbers, corrective copy
   that names a physical action, a hard finish state).

**Escalation for a gap, in order; a competent user never sees 3 or 4:** (1) leave it bare; (2) the
ring's gap sits at a bearing, and the dial is heading-up so "behind you" is literal; (3) a screen-edge
chevron after 4 s of no coverage gain; (4) words naming a landmark — *"The corner past the bed hasn't
been scanned"* — using the object detector's own output for navigation copy, which is nearly free and
is what makes it sound like a person. Never a minimap, never a point cloud, never "cell 47,12".

**Choreography.** Phase 1 Anchor (0–20 s): *"Stand in a corner. Point at the far corner, near the
floor,"* then walk diagonally in — Polycam's opener, and it seeds baseline so the solid ring is not at
zero when phase 2 starts. Phase 2 The walk (20–90 s): perimeter loop, camera on the walls, gentle
up/down sweep, clockwise then (if they have time) counterclockwise, which doubles direction bins for
free. Phase 3 The gaps (90 s+): one Photo-Sphere-style target at a time. Ring closes = done, with a
haptic.

**Four new `ScanCoach.Cue` cases.** All additive; the existing six keep their copy verbatim.

| Cue | Fires when | Copy |
|---|---|---|
| `.pureRotation` | ≥ 60° yaw with < 15 cm translation in 3 s | "Take a step as you turn" / "Standing still doesn't give us depth — walk as you sweep." |
| `.tiltUp` | high band < 40 % while perimeter seen > 50 % | "Tilt up as you go" / "We're missing the tops of things — that's where the risk is." |
| `.tiltDown` | low band < 40 % while perimeter seen > 50 % | "Angle down a little" / "We need to see where the furniture meets the floor." |
| `.closeTheLoop` | perimeter ≥ 80 %, loop not closed | "Head back to where you started" / "Finishing the loop keeps everything lined up." |

`.pureRotation` is the highest-value single addition in this whole document: it is invisible to the
user, catastrophic for reconstruction, and it is the **default output of a naive "panorama"
interaction**. If we ship one new cue, ship that one.

### 6.5 Never lose the scan

Backgrounding, a phone call or a tracking loss must not discard the grid. `CoverageColumn` is a flat
POD array — snapshot it plus `ARWorldMap` on `scenePhase` change and restore on return. On tracking
loss: freeze the ring, dim the paint, say *"Point back at something you've already scanned"*, and
escalate to the existing `.trackingLost` screen only after **15 s** of failed relocalisation. ARKit
relocalises far more often than people expect, and a full-screen takeover turns a 3-second hiccup into
an abandoned session. Losing 90 seconds of a user's walk is the worst outcome in this feature and it is
entirely avoidable.

Thermal: camera-only is *hotter* than RoomPlan. Move the elapsed warning from 270 s to **210 s** and
auto-finish at 300 s. Never destroy the scan — auto-finish routes to S-10 with whatever exists.

---

## 7. The output contract and the integration surface

### 7.1 `RoomScanning` conformance

```swift
// Ledge/Features/CameraScan/CameraRoomScanner.swift

@MainActor
public final class CameraRoomScanner: NSObject, RoomScanning {

    public var isAvailable: Bool { ScanCapability.current.supportsCameraOnlyScan }
    public private(set) var isScanning = false

    public func start() -> AsyncStream<ScanEvent>
    public func stop()      // finalise: shell fit + object fit + quality, then .finished
    public func cancel()    // .failed(.cancelled)

    /// Set by S-07 before the scan, exactly as `RoomPlanScanner` does.
    public var roomName: String
    public var roomKind: RoomKind
    public var building: BuildingContext

    /// The session the AR view renders. Owned here, not by RoomPlan.
    public let arSession: ARSession

    /// Available after `.finished`. Persisted by the flow into the room package.
    public private(set) var provenance: ScanProvenance?
}
```

Emits exactly the existing `ScanEvent` cases, in the existing order: `.started`, `.coaching`,
`.geometry(partial ScannedRoom)` at ~4 Hz, `.capturedFrame(objectID:jpeg:)`, `.progress` (now carrying
`coverage`), terminating in exactly one `.finished(ScanResult)` or `.failed(ScanError)`.

Internals: takes the `ARSessionDelegate` slot for anchors and tracking state (we own the session, so
there is no contention as there is with RoomPlan) **and** reuses `ScanFramePump` for frame sampling.
**Never retain an `ARFrame` or its `capturedImage`.**

> **Known change needed to `ScanFramePump`:** it deep-copies the pixel buffer on every snapshot
> (~6 MB per 4 MP frame). At 15 Hz that is ~90 MB/s of memcpy for a coverage update that only needs
> the pose. Add a `copiesPixels: Bool = true` option (or a `poseOnly` pump) so the grid runs at 15 Hz
> pose-only and the vision pass at 3–6 Hz with pixels. Small, additive, and it belongs in WP-1.

### 7.2 Scanner selection

`makeRoomScanner` in `Ledge/Features/Scan/RoomScanner.swift` stops returning `ReplayScanner` on a
non-LiDAR device:

```
targetEnvironment(simulator)          → SyntheticCameraScanner (new; drives the real HUD, §9.5)
RoomCaptureSession.isSupported        → RoomPlanScanner            (unchanged)
ScanCapability.supportsCameraOnlyScan → CameraRoomScanner          (new)
otherwise                             → ReplayScanner              (unchanged)
```

The camera scanner's `ARWorldTrackingConfiguration` **opportunistically enables `.smoothedSceneDepth`
and `.meshWithClassification` where they exist** (guarded — inserting an unsupported frame semantic
*throws*). Writing it as *the* scanner that gets quietly better on better hardware is worth more than
writing a second scanner, and it gives the LiDAR path a tested fallback if RoomPlan ever fails on a
supported device.

### 7.3 Everything that changes outside `Features/CameraScan/`

Exhaustive list. Each is additive and defaulted. **Nothing in `Core/Model`, `Core/Physics`,
`Core/Seismic` or `Core/Risk`.**

| File | Change |
|---|---|
| `Features/Scan/ScanTypes.swift` | `ScanProgress.coverage: CoverageSummary? = nil`; `ScanQualityReport.notes: [Issue: String]? = nil`; `ScanResult.provenance: ScanProvenance? = nil`. All optional ⇒ `decodeIfPresent` ⇒ wire-safe. |
| `Features/Scan/ScanCoach.swift` | Four new `Cue` cases + copy. `coaching(for:)` is exhaustive and lives in the same file. |
| `Features/Scan/RoomScanner.swift` | `makeRoomScanner` routing (§7.2). |
| `Features/Scan/FrameCapture.swift` | `ScanFramePump` pose-only mode (§7.1). |
| `Features/ScanFlow/ScanFlowChrome.swift` | `ScanQualityCheck.checks(for:)` prefers `quality.notes?[issue]`. Still exactly four checks — the test at `ScanScreenTests.swift:99` must keep passing untouched. |
| `Features/ScanFlow/ScanView.swift` | Two HUD layers, both gated on `progress.coverage != nil`. |
| `Features/ScanFlow/…` (S-08) | Copy: "This iPhone can't scan" is now false. |
| `Core/Store/RoomStore.swift` | `saveProvenance` / `loadProvenance`, mirroring `saveThumbnail`. No schema bump. |
| `Core/Provenance/*` | New directory: `DimensionalProvenance`, `ScanProvenance`, `DimensionalSensitivity`. |
| `Core/Understanding/…` | WP-7 only (multi-view voting). Independent of everything else here. |
| `docs/SPEC.md` | S-08 and S-09 sections. |

---

## 8. Work packages

Files all under `Ledge/Features/CameraScan/` unless stated. WP-0 through WP-3 are pure value types
and pure functions — **headless, simulator-testable, no ARKit** — which is what lets four engineers
work at once. `⇒` means "blocks".

---

### WP-0 — Provenance and honesty primitives ⇒ everything

**Files:** `Ledge/Core/Provenance/DimensionalProvenance.swift`, `ScanProvenance.swift`,
`DimensionalSensitivity.swift`; `CameraScanDiagnostics.swift` (in `Features/CameraScan/`);
edits to `ScanTypes.swift` and `RoomStore.swift` per §7.3.

**Types:** `DimensionalProvenance`, `ScanProvenance`, `CameraScanDiagnostics`,
`DimensionalSensitivity`, `SensitivityResult`.

**Done when:** the sidecar round-trips through `RoomStore`; a rung-2 room re-run through
`DimensionalSensitivity` reports a wider `bandRange` than the same room at rung 1; **all 688 existing
tests still pass with no edits**; a saved `room.json` written before this change still decodes.

**Do this first.** It is the "honest about its accuracy" requirement in three files, it is the cheapest
package, and building it after the scanner guarantees the scanner overclaims for a sprint.

---

### WP-1 — Coverage grid ⇒ WP-4, WP-6

**Files:** `CoverageGrid.swift`, `CoverageTypes.swift` (`CoverageColumn`, `CoverageSummary`,
`CoverageGate`), `CoverageSnapshot.swift`.

**Types:** `CoverageColumn`, `CoverageGrid` (frustum rasteriser, 2D DDA, azimuth/band accumulation,
`summary()`), `CoverageGate` (the §6.3 thresholds as data), `CoverageSnapshot` (POD save/restore).

**Interface:** consumes `PoseSample { transform, intrinsics, imageSize, timestamp, trackingQuality,
sharpness }` and `PlaneObservation`. **Contains no ARKit import.**

**Done when:** the synthetic trajectory tests in §9 pass — a spin reports high `perimeter` and
`parallax ≈ 0`; a perimeter walk passes every gate; a half-walk names the correct
`largestGapBearing` within 10°; the update costs < 1 ms/frame on the test machine.

---

### WP-2 — Metric geometry ⇒ WP-4, WP-5

**Files:** `MetricTriangulation.swift`, `PlaneFitting.swift`, `AtlantaSnap.swift`,
`PolygonClosure.swift`.

**Types:** `MetricTriangulation` (`Sighting`, `Point`, `ray`, `triangulate` with a parallax gate — the
compiling implementation in `camera-scan-arkit.md` §2.4 is the starting point, copy it),
`PlaneFitting` (XZ line fit with RANSAC), `AtlantaSnap` (angle clustering + right-angle snap with a
recorded snap magnitude), `PolygonClosure` (line intersection, corner ordering, area, convexity).

**Note:** `simd_float4x4` is `Equatable` but **not** `Hashable`. Any type storing a pose is
`Sendable`-only unless you write `hash(into:)`. Found by compiling, not by reading.

**Done when:** synthetic-camera triangulation of a known point recovers it to < 5 mm at 3 m with a
0.5 m baseline; a rotated non-Manhattan room snaps correctly and records the snap magnitude; a room
with one missing wall still closes and reports which wall was inferred.

---

### WP-3 — Shell builder ⇒ WP-5

**Files:** `ShellBuilder.swift`, `PlaneAnchorBridge.swift`, `WallEvidence.swift`.

**Types:** `PlaneAnchorBridge` (`ARPlaneAnchor` → `RawSurface`; the compiling implementation in
`camera-scan-arkit.md` §3.4 is the starting point — including `completedEdgeCount: 0`, which is
deliberate and must not be "fixed"), `WallEvidence` (accumulated, merge-safe, keyed by anchor UUID with
`didRemove` handling — **ARKit merges planes by removing one anchor and extending the other; a UUID-
keyed list that ignores removal accumulates ghost walls**), `ShellBuilder` (evidence → `RawSurface`
set + floor polygon + ceiling height + a `ShellReport` naming inferred walls).

**Must handle:** mirrors and night windows seating a plane metres too deep — reject any plane whose
supporting points sit *behind* an already-confident wall plane, and cross-check against a Vision
rectangle frame where one exists.

**Done when:** a synthetic 4 × 3 m room with 2 of 4 walls observed closes to within 7 % on both
dimensions and marks 2 walls inferred; a mirror plane at 2× depth is rejected; plane-merge event
sequences produce no duplicate walls.

---

### WP-4 — Coaching and HUD ⇒ nothing

**Files:** `CoverageCoach.swift`, `HUD/CoverageDialView.swift`, `HUD/ARPaintOverlay.swift`,
`HUD/GapChevronView.swift`; edits to `ScanCoach.swift` and `ScanView.swift`.

**Types:** `CoverageCoach.cue(for: CoverageSummary, motion: MotionSummary) -> ScanCoach.Cue?` (pure,
hysteresis-damped so the pill does not flicker), `CoverageDialView` (72 arcs, two-tone, heading-up),
`ARPaintOverlay` (RealityKit tint on covered plane geometry), `GapChevronView`.

**Done when:** cue selection is unit-tested against synthetic `CoverageSummary` sequences (a spin must
produce `.pureRotation` within 3 s and must not produce `.normal`); snapshot tests for the dial at
0 %, 40 % pale / 0 % solid, and 100 % solid, at default and `.accessibility3` type.

---

### WP-5 — Object lifting ⇒ WP-6

**Files:** `ObjectLifter.swift`, `ObjectTrack.swift`, `SilhouetteHull.swift`,
`ObjectCategoryMapper.swift`, `DepthHint.swift`.

**Types:** `ObjectTrack` (sightings, azimuth mask, best crops, ground-contact segments),
`SilhouetteHull` (wedge intersection in the floor plane, rotating-calipers min-area rectangle),
`ObjectLifter` (tracks → `[RawObject]` + `[UUID: DimensionalProvenance]`), `ObjectCategoryMapper`
(classifier labels + shape router → the sixteen RoomPlan strings), `DepthHint` (protocol; `NullDepthHint`
is the v1 implementation).

**Hard requirement:** a track with insufficient azimuth spread emits `.cameraApprox` provenance and a
catalogue-prior depth, never a measured one (§4.2).

**Done when:** on the synthetic bedroom, ≥ 80 % of objects are recovered with centre error < 15 cm and
extent error < 20 %; depth error is reported separately and never silently claimed as measured;
`RawObject.category` is always one of the sixteen strings.

---

### WP-6 — The scanner ⇒ nothing

**Files:** `CameraRoomScanner.swift`, `CameraScanSession.swift`, `ScanCapability.swift`,
`ThermalGovernor.swift`, `KeyframeSelector.swift`, `OpeningDetector.swift`; edit to `RoomScanner.swift`.

**Types:** `ScanCapability` (the probe from `camera-scan-arkit.md` §1.3 — SDK checks only, never a
device allow-list), `CameraScanSession.configuration()` (§1.5 of that doc), `ThermalGovernor` (§9.4),
`KeyframeSelector` (≥ 20 cm or ≥ 15°), `OpeningDetector` (`DetectRectanglesRequest` tuned for
architecture, corners lifted analytically against the fitted wall plane — **not** via `raycastQuery`,
which needs a viewport and is untestable), `CameraRoomScanner`.

**Done when:** it conforms to `RoomScanning` with no change to S-09/S-10/S-11; the event stream
terminates with exactly one terminal event under every path including cancel-during-finalise;
finalisation completes in < 3 s; peak added resident memory < 60 MB; zero retained `ARFrame`s.

---

### WP-7 — Multi-view identity voting (the paper's one idea) ⇒ nothing

**Files:** edits to `Features/Scan/FrameCapture.swift` (`ScanCropIndex`: keep top *k* = 3 rather than
top 1) and `Core/Understanding/ObjectClassifier.swift` (confidence-weighted vote across crops).

**Done when:** agreement across views raises `IdentificationProvenance.confidence` and disagreement
lowers it, with the change asserted in `UnderstandingTests`. ~40 lines plus tests. Fully independent —
give it to whoever finishes first.

---

### WP-8 — The synthetic harness ⇒ WP-1, WP-2, WP-3, WP-5 (write it *with* them, not after)

**Files:** `Tests/CameraScan/SyntheticScene.swift`, `SyntheticTrajectory.swift`,
`SyntheticSensor.swift`, `ReconstructionMetrics.swift`, `CameraScanTests.swift`,
`CoverageGridTests.swift`, `ShellBuilderTests.swift`, `ObjectLifterTests.swift`.

Specified in full in §9.

---

### WP-9 — Rung 4, guided manual entry ⇒ nothing

**Files:** `Manual/ManualRoomEntryView.swift`, `ManualRoomModel.swift`, `DoorScaleReference.swift`.

Pick a shape, pick furniture from the existing `ObjectType` catalogue, one size slider calibrated
against a door in the camera. Produces a `ScannedRoom` with `.user`/`.catalogue` provenance. It is the
cheapest rung, it is useful on its own, and **having it done removes all the pressure to overclaim on
the rungs above it**. Independent of the entire scanner — start it on day one.

---

### WP-10 (conditional) — Depth Anything V2 Small behind `DepthHint`

Only if §10's device measurements show the geometric shell failing on white-walled rooms. Apache-2.0,
49.8 MB fp16, ~31 ms/frame ANE, `apple/coreml-depth-anything-v2-small`. **Relative** depth, least-
squares scale+shift fitted to `rawFeaturePoints` per frame, so scale still comes from the IMU. Base /
Large / Giant are CC-BY-NC and unusable.

### WP-11 (research spike) — Cubify Anything CuTR on RGB-D keyframes

Only after WP-10. Apple Sample Code License, emits gravity-aligned 3D boxes natively shaped like
`RawObject`. Needs Core ML conversion and A18 latency measurement first.

---

## 9. Test strategy — reconstruction error without a room

### 9.1 The principle that makes it possible

**The ARKit-facing boundary is a small set of value types.** Nothing in WP-1, WP-2, WP-3 or WP-5
imports ARKit; they consume `PoseSample`, `PlaneObservation`, `MaskObservation`, `RectangleObservation`
and `FeatureCloud`. The ARKit adapter that produces those from a real session is thin and contains no
arithmetic — exactly the discipline `CapturedRoomConverter` / `CapturedRoomConverter+RoomPlan` already
follows, and for the same reason.

So the harness produces those value types directly, from geometry whose answers we know to the
millimetre. **Every reconstruction claim in this document becomes a numeric assertion.**

### 9.2 Ground truth

Reuse `RoomFixtures` — `dangerousBedroom` and friends are already dimensionally realistic (drawn from
the same manufacturer-spec table as the mass catalogue), already deterministic (`stableID`), and
already the physics regression suite. A `ScannedRoom` converts trivially into an analytic scene:

```swift
struct SyntheticScene {
    struct Surface { var plane: (normal: SIMD3<Float>, d: Float); var polygon: [SIMD3<Float>]
                     var kind: RoomSurface.Kind; var texture: Float }   // 0…1 feature richness
    struct Box { var id: UUID; var centre: SIMD3<Float>; var extents: SIMD3<Float>; var yaw: Float }
    var surfaces: [Surface]; var boxes: [Box]
    static func from(_ room: ScannedRoom, wallTexture: Float = 0.7) -> SyntheticScene
    /// First hit along a ray: the point, and what it hit.
    func trace(origin: SIMD3<Float>, direction: SIMD3<Float>) -> (point: SIMD3<Float>, id: UUID)?
}
```

### 9.3 Trajectories

Named generators, sampled at 30 Hz, each returning `[PoseSample]`:

| Generator | Purpose |
|---|---|
| `.perimeterWalk(inset: 0.9, height: 1.4, sweep: ±15°)` | The happy path. Must reach rung 1. |
| `.perimeterWalkLevel` | Same, camera never tilted. Must fire `.tiltUp`, must NOT reach rung 1 (high band < 60 %). |
| `.spin(at: centre)` | **The trap.** High `perimeter`, `parallax ≈ 0`. Must fire `.pureRotation` within 3 s and must never reach rung 1. |
| `.halfWalk` | Two walls only. `largestGapBearing` must point at the unseen half within 10°. Rung 2. |
| `.diagonalEntry` | Phase 1. Must establish the floor plane and ≥ 2 m of path. |
| `.lattice` | Interior coverage for object depth. |
| `.perimeterWalkBothDirections` | CW + CCW. Must double direction-bin coverage. |

### 9.4 The sensor model, including its failures

`SyntheticSensor` turns `(scene, trajectory)` into the pipeline's input types, with injectable noise —
**the failure injection is the point; a clean simulator proves nothing.**

| Knob | Default | Models |
|---|---|---|
| `poseDrift` | 0.3 %/m random walk + 0.02 m/s relative | Measured ARKit VIO (§3.1) |
| `loopClosureSnap` | on | ARKit relocalising: pose jumps back toward truth on revisit |
| `pixelNoise` | σ = 0.7 px | Feature matching error |
| `planeLatency` | 1.5 s + 2 s / (texture) | Blank walls come in late and small |
| `planeDropout` | walls with `texture < 0.25` never produce an anchor | **The white-wall room** |
| `planeMerge` | 10 % of anchors removed and merged per scan | The ghost-wall bug |
| `mirrorPlane` | optional, one plane at 2× depth | The mirror failure |
| `maskNoise` | ±3 % silhouette dilation | Instance-mask sloppiness |
| `occlusion` | on (`trace` respects boxes) | A sofa hiding the wall behind it |
| `frameDropout` | thermal profile | Governor behaviour |

### 9.5 What is asserted

`ReconstructionMetrics.compare(reconstructed:truth:)` returns, and each has a budgeted assertion:

| Metric | Budget (perimeter walk, default noise) |
|---|---|
| Wall length error, per wall | ≤ 7 % |
| Floor area error | ≤ 10 % |
| Wall count | exact for a rectangular room; ≥ 4 for L-shaped |
| Object recall | ≥ 80 % of ground-truth boxes matched within 25 cm |
| Object centre error | ≤ 15 cm (95th percentile) |
| Object width / height error | ≤ 20 % |
| **Object depth error** | ≤ 30 %, **and never claimed `.camera` when azimuth spread < 30°** |
| Door recall | ≥ 1 of 1; **a missed door must produce a `.roomShape` issue** |
| Assigned rung | 1 |
| Verdict stability | the room's `RiskBand` from the reconstructed room equals the fixture's ground-truth band |

That last row is the one that matters most and the only one that is a *product* assertion rather than a
geometry one: **the fixture rooms already have known correct verdicts** ("dangerous bedroom must come
back Severe"), so the harness closes the loop from synthetic camera all the way to the safety answer.

Negative assertions, equally load-bearing:

- `.spin` must **not** reach rung 1, must report `parallax < 0.1`, and must fire `.pureRotation`.
- `.perimeterWalkLevel` must **not** reach rung 1 and must fire `.tiltUp`.
- The white-wall scene must fall to rung 2 or 3 and must **never** claim rung 1.
- The mirror scene must reject the false plane; if it does not, the room must fail `.roomShape`
  rather than ship a room 2 m too large.
- A scan with a missing door must fail the gate. **An egress false negative is the worst error this
  app can make** and must be loud.

### 9.6 The soak run

3 fixture rooms × 7 trajectories × 5 seeds = 105 runs, aggregate statistics asserted (median and 95th
percentile, not just mean), with the per-run table printed so a regression is visible in the diff
rather than only in a red X. Runs in the existing `scripts/test.sh` as part of `CameraScanTests`.

### 9.7 The simulator scanner

`SyntheticCameraScanner: RoomScanning` — the camera-path sibling of `ReplayScanner`. It runs the real
`CoverageGrid`, the real `CoverageCoach`, the real `ShellBuilder` and the real `ObjectLifter` against a
synthetic trajectory, in real time, so S-09's dial, AR paint, chevrons and cues are exercised for real
in the Simulator and in previews. This is not a stub; it is the same discipline `ReplayScanner`
already applies, and it is what makes the HUD reviewable without a device.

### 9.8 What the harness cannot tell us

It validates *our* reconstruction given ARKit-like input. It cannot validate ARKit's plane detection,
its drift on a real carpet, or whether a matte white bedroom yields any vertical planes at all. Saying
otherwise would be exactly the dishonesty this feature is supposed to avoid. §10 is the ship gate.

---

## 10. The device measurement protocol — the ship gate

A base iPhone (16 or SE 3) and three real rooms: one textured, one white-walled, one with a large
mirror. Five repeats each.

1. Time to first usable vertical plane, per wall, per room.
2. Fraction of walls ARKit ever finds at all in the white-walled room.
3. **Measured wall lengths against a tape measure**, over a 2-minute and a 4-minute scan. *This is the
   number that decides whether the feature ships.* Budget: within ±7 %.
4. Whether a mirror seats a false plane, and whether the rectangle-frame veto catches it.
5. `ProcessInfo.thermalState` timeline over 5 minutes and the frame rate ARKit actually sustains.
6. Battery delta for a 3-minute scan, measured.
7. `rawFeaturePoints.count` distribution per room type — decides whether the cloud is worth keeping.
8. Whether `ARFrame.worldMappingStatus == .mapped` is a usable proxy for "this scan is good", which
   would be a very cheap extra gate.

**Decision rule.** If (3) lands within ±7 % on the textured and mirror rooms and the white-walled room
lands consistently on rung 2 or 3 *without ever claiming rung 1*, ship. If the white-walled room
claims rung 1 and is wrong, that is a gate bug, not a depth-model problem — fix the gate first. Only if
(2) shows ARKit finding fewer than half the walls in a normal painted bedroom does WP-10 get funded.

---

## 11. Sequencing

```
day 0  ─┬─ WP-0 provenance ................ 1 engineer, ~2 days, blocks everything
        ├─ WP-9 rung 4 manual entry ....... 1 engineer, fully independent
        └─ WP-8 harness skeleton .......... written alongside WP-1/2/3, never after

then   ─┬─ WP-1 coverage grid ............. headless, no ARKit
        ├─ WP-2 metric geometry ........... headless, no ARKit
        └─ WP-3 shell builder ............. needs WP-2

then   ─┬─ WP-4 coaching + HUD ............ needs WP-1
        └─ WP-5 object lifting ............ needs WP-2

then   ─── WP-6 the scanner ............... needs WP-1,3,5. The only ARKit-heavy package.

any    ─── WP-7 multi-view voting ......... independent, 40 lines
```

Four engineers can work simultaneously from day 0 with no file conflicts: the packages touch disjoint
files, and the only shared edits (`ScanTypes.swift`, `ScanCoach.swift`, `RoomScanner.swift`) are single
additive lines owned by named packages (WP-0, WP-4, WP-6 respectively).

---

## 12. Open questions

1. **Ceiling height when no ceiling plane appears.** Currently: tallest wall extent, falling back to
   `ScannedRoom.ceilingHeight`'s 2.4 m. Probably fine; measure in §10.
2. **USDZ export.** The camera path produces no RoomPlan USDZ. `usdzFileName` stays nil; the 3D stage
   builds from the model anyway. Generating our own USDZ from the shell is a later nicety.
3. **Resuming a scan across app launches** via `ARWorldMap` — the plumbing is specified (§6.5) but the
   *product* question of whether to offer "continue yesterday's scan" is not decided.
4. **Rooms larger than 12 m** stay `sceneTooLarge`, matching RoomPlan. Revisit only with evidence.
5. **`worldMappingStatus == .mapped` as a free quality gate** — cheap and promising; §10 item 8.

---

## 13. Sources

Internal: `docs/research/camera-scan-paper.md`, `camera-scan-arkit.md` (SDK-verified against iOS 26.4;
six code blocks type-checked against the app's own sources), `camera-scan-guidance.md`,
`docs/research/api-roomplan.md` §9.2, `docs/SPEC.md` §1.4.

External, load-bearing: Xu et al., *GaussianProperty*, arXiv:2412.11258 · Li et al., *A Benchmark
Comparison of Four Off-the-Shelf Proprietary Visual–Inertial Odometry Systems*, Sensors 22(24):9873 ·
Apple, WWDC18 §610 *Understanding ARKit Tracking and Detection* · Apple ML Research, *3D Parametric
Room Representation with RoomPlan* · Apple, `ARPlaneAnchor` / `smoothedSceneDepth` /
`RoomCaptureSession.isSupported` documentation · Lazarow et al., *Cubify Anything*, CVPR 2025 ·
*Depth Anything V2* (Small: Apache-2.0) · Scaniverse capture guidance · Polycam capture guidance.
