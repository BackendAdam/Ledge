# Camera-only room scanning: coverage, sufficiency, and guidance UX

Research for the non-LiDAR scanning path (S-09). Scope: **how we model what the user has
seen, how we decide it is enough, and what we draw on the glass to get them there.**
The reconstruction backend is a separate question; this document specifies the contract
that backend needs from the capture session, and constrains it in a few places where the
UX and the algorithm are the same decision.

Output contract is unchanged: `ScannedRoom` exactly as in
`Ledge/Core/Model/RoomModel.swift`, produced by a `RoomScanning` conformer.

---

## 0. Recommendation up front

**Coverage model: a 2.5D column grid over the floor plane, 10 cm cells, six bytes per
cell, updated by frustum rasterisation with occupancy ray-casting.** Each cell carries an
azimuth-direction bitmask (12 bins × 30°), a height-band mask (3 bands), an observation
count, and a best-quality byte. That single structure answers every question we need to
ask — "have I seen this?", "from enough different angles to triangulate?", "at the heights
that matter?" — and costs ~86 KB and well under a millisecond per frame.

**On-screen guidance: two layers, and only two.**
1. **AR paint.** The room itself is the map. Covered geometry gets tinted in place;
   uncovered geometry stays bare. "You missed the corner behind you" needs no map, because
   when the user turns around the corner is visibly not painted.
2. **A coverage dial.** A 64 pt ring in the HUD, heading-up, one arc per 5° of room
   perimeter. **Two-tone: pale = seen, solid = triangulated.** The two tones are not
   decoration — a user who stands still and spins fills the pale ring to 100% and the solid
   ring to 0%, and that is precisely the scan we cannot reconstruct from. The dial is the
   only honest way to show it.

Plus one directional nudge that appears **only when the user stalls**, naming the largest
gap in words ("Turn around — the wall behind you is still blank"), never a persistent
minimap the user has to interpret.

**Verdict on the reference paper (arXiv 2412.11258, GaussianProperty): not applicable.**
It is a material-property labeller for an *already-reconstructed* 3D Gaussian scene. It
contains nothing about scanning, coverage, or guidance, and its runtime (SAM + GPT-4V per
segment + 3DGS optimisation + MPM) is off by orders of magnitude for a phone. One idea in
it is worth stealing and it is small — see §1.

---

## 1. The reference paper, honestly

**GaussianProperty: Integrating Physical Properties to 3D Gaussians with LMMs**, Xu et al.,
arXiv:2412.11258, 15 Dec 2024.

What it does: given a set of multi-view images and a reconstructed 3D Gaussian Splatting
scene, it runs SAM to segment each image, asks GPT-4V what material each segment is (via a
global-then-local prompting scheme), and projects those 2D material labels onto the 3D
Gaussians by **multi-view voting**. It then demonstrates two downstream uses — Material
Point Method soft-body simulation, and predicting a safe grasping force for a robot.

**Why it does not solve our problem.** Every stage assumes the reconstruction already
exists. The paper's input is posed multi-view images *plus a trained 3DGS scene*; producing
that scene is out of scope for the paper and is exactly the thing we do not have. There is
no coverage model, no capture guidance, no sufficiency criterion, no discussion of what a
user should do with a phone. On the "does it help us scan?" question the answer is a flat no.

**Why it also does not help the physics.** Ledge does not simulate deformable materials;
it simulates rigid rocking and sliding, where the properties that matter are mass,
centre-of-mass height, footprint half-width and floor friction. Those already come from the
clamped catalogue in `Core/Understanding`, which is *more* specific than a material label —
"tall bookcase, 307 kg/m³, partially loaded" beats "wood". MPM is the wrong solver for our
question and the paper's material→property table is coarser than what we ship.

**Runtime is disqualifying anyway.** SAM ViT-H is ~2.4 GB; a GPT-4V call per segment per
image is dozens of cloud round trips per object; 3DGS optimisation is minutes on a
discrete GPU. Nothing here runs during a 90-second scan on an iPhone 16.

**The one idea worth taking: multi-view voting on identity.** Today `ScanCropIndex` keeps
the *single best* crop per object and classifies once. A camera-only walk-around naturally
produces 5–20 well-framed views of the same object from different angles, for free. Voting
the on-device Vision classification across those views (and sending the top-2 *disagreeing*
views to gpt-5-mini rather than one arbitrary best) is a cheap, real accuracy win, and it
raises confidence honestly: agreement across views is evidence, and disagreement should
lower `IdentificationProvenance.confidence` rather than be hidden. That is a ~40-line change
to the crop index and it is the entire transferable content of the paper.

**What to read instead.** For camera-only room geometry the relevant literature is:
(a) **posed multi-view stereo** — ARKit VIO already gives metric camera poses and gravity on
every iPhone, so the hard part of photogrammetry (pose + scale) is *solved before we start*,
and this is by far the most under-appreciated fact in this whole problem; (b) **feed-forward
pointmap models** — DUSt3R → MASt3R → VGGT → MapAnything (2024–25), which now produce
metric-scale multi-view reconstructions from a handful of frames and are the modern answer
if we ever want a server-side rung; (c) **monocular metric depth** — Depth Anything V2
metric (Hypersim indoor, 20 m range) runs at ~34 ms/frame on an iPhone 15 Pro Max via Core
ML, i.e. usable at 2–5 Hz as a *prior* fused across ARKit poses, not as ground truth;
(d) **ARKit's own `ARPlaneAnchor`s** — vertical and horizontal plane detection works on
non-LiDAR devices via VIO and is free, on-device, and shipping today. For guidance
specifically: the next-best-view / coverage-grid view-planning literature (Hestia,
Coverage-First NBV) is the right frame, adapted from "robot picks the viewpoint" to
"human is told where to stand".

---

## 2. What the phone actually gives us, which constrains everything below

Before designing coverage we have to be precise about the substrate, because two of the
common intuitions are wrong.

| Signal | Non-LiDAR iPhone | Note |
|---|---|---|
| Camera pose, 6-DoF, **metric** | Yes, ARKit VIO | ~0.02 m/s relative pose drift; ~0.19 m final drift over a long corridor. Room-scale is 3–8 cm. |
| Gravity vector | Yes | Y-up alignment is free; `Placement.yaw` is the only unknown rotation, as the model already assumes. |
| Absolute scale | **Yes** | IMU integration gives metric scale. This is the big one — we are not doing scale-free SfM. |
| Dense depth | **No** | `sceneDepth` is LiDAR-only. `estimatedDepthData` is a people-occlusion matte, not scene depth. |
| Sparse 3D points | Yes, `ARFrame.rawFeaturePoints` | Hundreds to a few thousand, biased to textured regions, noisy, no persistence guarantee. |
| Planes | Yes, `ARPlaneAnchor` horizontal **and** vertical | Slower and noisier than LiDAR, needs texture, but real. Gives us floor and walls directly. |
| Ambient light | Yes, `ARFrame.lightEstimate.ambientIntensity` | Already used by S-09 for the torch. |
| Thermal | Yes, `ProcessInfo.thermalState` | Already handled. |

Two consequences that drive the whole design:

1. **Pure rotation yields nothing.** With known metric poses, depth comes from parallax.
   A user standing still and spinning has zero baseline, so every observation is
   geometrically useless for depth no matter how many frames it produces. Any coverage
   model that counts "did a pixel land here" will read 100% on a scan that reconstructs to
   nothing. **Coverage must be direction-aware from the first line of code.**
2. **We do not know occlusion.** Without depth we cannot tell "I saw that wall" from "I
   saw a sofa in front of that wall". Occlusion has to be approximated by ray-casting
   through an occupancy grid built from planes and feature-point density — which is the
   same grid we use for coverage, so it costs nothing extra.

---

## 3. Coverage representation

### 3.1 The survey

**Spherical coverage map (panorama-style).** A sphere around a fixed station point, binned
in azimuth × elevation (typically 5–10° bins, ~1–3 K cells). Google's Photo Sphere is the
canonical implementation: orange target dots on the sphere that turn green when hit. Cheap
(one bin lookup per frame), trivially drawable, and *legible* — the "aim at the dot" loop is
understood by everyone. Matterport's smartphone mode is the same idea, three rings
(middle, up, down) from one standpoint.
**Fatal for us:** it is defined relative to one standpoint, and the whole point of our
interaction is that the user walks. It also encodes exactly the pure-rotation scan we cannot
use. Useful as a *sub*-widget for a single station, not as the room model.

**Voxel visibility / occupancy grid.** 3D grid, per voxel {unknown, free, occupied} plus a
visibility count. The standard robotics answer, and what every next-best-view planner
operates on. Accurate, handles occlusion properly via ray-casting, directly supports
"information gain of a candidate viewpoint".
**Cost:** a 6 × 6 × 3 m room at 5 cm is 120 × 120 × 60 = 864 K voxels; ray-casting a full
frustum into it per frame is real work, and it is 3D, which means it is hard to draw for a
human without turning into a point cloud they cannot read.

**Surfel confidence.** One oriented disc per observed surface patch, each with a confidence
that grows with observations and viewing-angle diversity (the ElasticFusion/InfiniTAM
lineage). This is the most *accurate* representation of "how well do I know this surface",
and it is genuinely drawable — it is what "live meshing feedback" is in Scaniverse and what
the grey shading is in Canvas.
**Problem:** surfels require a surface to attach to, and on a non-LiDAR phone we have no
dense surface until after reconstruction. Chicken-and-egg. We could attach surfels to
`ARPlaneAnchor` geometry only, which is a reasonable degraded form and is worth doing for
the *paint* layer (§5), but it cannot be the completeness metric because it says nothing
about regions where no plane has been found — which is precisely where the gaps are.

**View-direction histograms.** Per spatial cell, a histogram or bitmask over the directions
from which it has been observed. Rarely used alone; almost always a field inside one of the
above. This is the piece that encodes parallax, and it is the piece most implementations
forget.

**2D floor-plan coverage.** A single-layer grid over the floor, marking cells the camera
frustum has swept. Extremely cheap, extremely drawable (it *is* a minimap), and it matches
the topology of the task — a room is a vertical prism and a person walks in 2D.
**Problem alone:** it cannot distinguish "I saw the floor here" from "I saw the top of the
bookcase here", and heights are where our hazards live.

### 3.2 The recommendation: a 2.5D column grid

Take the 2D floor grid, and make each cell a **column** carrying the vertical and angular
information the flat version throws away. This is the cheapest structure that is
simultaneously a completeness metric, a parallax metric, an occlusion approximation, and a
drawable map.

```swift
/// One 10 cm × 10 cm column of the room, floor to ceiling.
/// 8 bytes, laid out so the whole grid is one contiguous array.
struct CoverageColumn {
    /// Azimuth bins the column has been observed from, 12 bins of 30°.
    /// popcount == angular coverage; the gap structure == triangulation angle.
    var directionMask: UInt16 = 0
    /// Height bands imaged: bit 0 = 0–0.6 m, bit 1 = 0.6–1.5 m, bit 2 = 1.5 m–ceiling.
    var bandMask: UInt8 = 0
    /// Saturating observation count.
    var observations: UInt8 = 0
    /// Best single-observation quality, 0…255 (sharpness × range × incidence).
    var bestQuality: UInt8 = 0
    /// Occupancy: 0 unknown, 1 free, 2 surface, 3 interior-of-object.
    var occupancy: UInt8 = 0
    var reserved: UInt16 = 0
}
```

Grid: 12 × 12 m extent at 10 cm = 120 × 120 = 14,400 columns = **115 KB**. Origin fixed at
the ARKit world origin, recentred once when the floor plane is established. Rooms larger
than 12 m are out of scope for a single scan (RoomPlan has the same limit, surfaced as
`sceneTooLarge`).

**Per-frame update.** At 30 Hz (or 15 Hz — see budget):

1. Project the camera frustum onto the floor plane as a triangle fan clipped at
   `maxRange = 6.0 m`, with the horizontal FOV of the active camera.
2. Rasterise that footprint with a scanline fill; for each touched column, ray-cast a 2D DDA
   from the camera column outward and stop at the first column with `occupancy >= 2`
   (approximate occlusion). Mark everything up to that point.
3. For each marked column, set the azimuth bin of `(cameraPosition − columnCentre)`, OR in
   the height bands whose world Y range projects inside the vertical FOV at that column's
   range, bump `observations`, and max in `bestQuality`.
4. Fold `ARPlaneAnchor` extents and `rawFeaturePoints` into `occupancy` on a slower loop
   (2 Hz is plenty; planes update far slower than that).

**Cost.** A 6 m, 68° footprint at 10 cm covers ≈ 2,000 columns worst case; the DDA is
amortised because rays share prefixes if you rasterise in polar order. Measured analogues
(occupancy-grid mapping on mobile) put this at 0.2–0.6 ms per frame on an A18-class chip
with a contiguous `UnsafeMutableBufferPointer` and no allocations. At 15 Hz that is under
1% of a frame budget. **Run the update at 15 Hz, not 60** — coverage changes far slower
than the display, and halving it buys headroom for the vision pipeline that is competing
for the same cores.

**Why this and not voxels.** Rooms are prisms. Collapsing the vertical axis from 60 voxels
to a 3-bit band mask loses almost nothing about *coverage* (we are not reconstructing from
this grid, we are deciding where to send the user) and buys a 60× reduction and a
structure that draws as a top-down map without further processing.

**Why the direction mask is the load-bearing field.** `popcount(directionMask) × 30°` is a
lower bound on the angular spread of views; the largest run of *set* bits gives the
contiguous arc; the presence of two set bits separated by ≥ 1 unset bin certifies ≥ 30°
triangulation angle. So the same 16 bits that answer "have I seen it?" also answer "can I
triangulate it?" — no second data structure, no second pass. This is the single design
decision I would defend hardest.

### 3.3 The derived quantities the UI actually consumes

The grid is internal. The HUD consumes a small value type, published at 6–10 Hz (any faster
and the ring shimmers):

```swift
public struct CoverageSummary: Codable, Hashable, Sendable {
    /// 72 arcs of 5° around the room centroid, in room space.
    /// Each: 0 = unseen, 1 = seen (any direction), 2 = triangulated (≥30° spread).
    public var perimeter: [UInt8]           // 72 bytes
    /// Fraction of in-shell floor columns with observations ≥ 1.
    public var interior: Double
    /// Fraction of *seen* perimeter arcs that are also triangulated.
    public var parallax: Double
    /// Fraction of seen columns whose bandMask has bit 2 (high band) set —
    /// the band our hazards live in.
    public var highBand: Double
    /// Bearing, radians in room space, of the centre of the largest unseen run.
    /// nil once no run exceeds 15°.
    public var largestGapBearing: Double?
    /// Metres the user has actually translated. Distinguishes walking from spinning.
    public var pathLength: Double
    public var isReadyToFinish: Bool
}
```

`perimeter` is built by walking the room shell — the alpha-hull of vertical
`ARPlaneAnchor`s, falling back to the convex hull of occupied columns — sampling it every
25 cm, and binning each sample by its bearing from the shell centroid into 72 arcs. A 4 × 5
m room gives ~72 samples for 72 arcs, so it is close to 1:1 and the ring reads as literal.

### 3.4 Integration with the existing types, without touching S-09/S-10/S-11

`ScanEvent` is consumed by exhaustive `switch`es, so **do not add a case** — that is a
source break in every screen. Instead add one optional stored property to `ScanProgress`
with a default:

```swift
public var coverage: CoverageSummary? = nil
```

Every existing initialiser call site and every existing reader keeps compiling; the HUD
renders the dial only when it is non-nil, which is exactly the LiDAR/camera distinction we
want. The four existing tracks map honestly onto camera coverage:

| Existing track | Camera-path meaning |
|---|---|
| `walls` | perimeter arcs at state ≥ 1, ÷ 72 |
| `floor` | `interior` |
| `openings` | doors/windows found by the detector (Vision, not geometry) |
| `objects` | detected object count ÷ 6, unchanged |

`ScanProgress.overall` then keeps working untouched. The new ring is an **additive HUD
layer**, not a redesign of S-09 — the pill, the coverage bar, the close button, the CTA and
the torch all stay where they are.

---

## 4. Sufficiency criteria, with numbers

These are the thresholds an implementation can assert against. Where I have a source it is
named; where the number is a derivation from our own geometry I say so.

### 4.1 Depth from parallax — the governing equation

With known metric poses (which ARKit gives us), the depth uncertainty of a triangulated
point is

    σ_Z ≈ (Z² / (f · B)) · σ_d          [pure geometry, small-angle]

- `f` — focal length in pixels. iPhone main camera at 1920 × 1440, ~68° horizontal FOV:
  `f = (1920/2)/tan(34°) ≈ 1424 px`.
- `B` — baseline, i.e. how far the user moved between the two views.
- `Z` — distance to the surface.
- `σ_d` — matching error, realistically 0.5–1.0 px on textured indoor surfaces.

At `Z = 3 m`, `σ_d = 0.7 px`: `B = 0.30 m → σ_Z ≈ 1.5 cm`; `B = 0.80 m → σ_Z ≈ 0.55 cm`.
The geometry is **not** our limiting factor. What limits us is pose drift (2 cm/s
relative, ~3–8 cm accumulated over a room-scale loop), textureless walls where `σ_d`
explodes, and occlusion. That informs the honesty framing in §6: quote ±5% on dimensions,
not the ±0.5 cm the triangulation equation flatters us with.

Equivalent angular form — **triangulation angle** `θ ≈ 2·atan(B / 2Z)`:

| θ | B/Z | At Z = 3 m | Verdict |
|---|---|---|---|
| < 3° | < 0.05 | < 16 cm | Unusable. Depth error > 20%. |
| 5° | 0.087 | 26 cm | Hard floor. Reconstruct, flag heavily. |
| **15°** | **0.26** | **80 cm** | **Target minimum.** Matches the widely used 10–60° reliable band (NASA ASP heuristic) at its low end. |
| 30° | 0.52 | 1.6 m | Comfortable. One 30° bin gap in our mask. |
| > 60° | > 1.15 | > 3.5 m | Matching accuracy starts to fall; diminishing returns. |

Our 30° azimuth bins mean **two set bits separated by one unset bin certifies ≥ 30°**, and
two *adjacent* set bits certify only ≥ 0° (they could be 1° apart). So the triangulation
test is `there exist set bits i, j with circular distance ≥ 2`. Cheap: precompute a
256-entry table on the low byte, or just test `mask & rotate(mask, 2) != 0` over the 12-bit
ring — one instruction each way.

### 4.2 Concrete thresholds

**Per surface patch (a perimeter arc or a floor column):**
- **Seen:** ≥ 1 observation with `bestQuality ≥ 96` (i.e. sharp enough and inside 1.0–5.0 m).
- **Triangulated:** direction mask satisfies the ≥ 2-bin-separated test above, i.e. ≥ 30°
  spread, and ≥ 3 total observations.
- **Well-conditioned:** ≥ 3 direction bins set spanning ≥ 60°, ≥ 5 observations, and at
  least one observation at incidence angle < 60° from the surface normal (glancing views
  are almost useless — a wall seen at 80° incidence contributes nothing to its own depth).

**Per height band, per perimeter arc:**
- Band 1 (0.6–1.5 m) is mandatory — it is the body of every wall and most furniture.
- Band 2 (1.5 m–ceiling) is **weighted highest for us**, because tall furniture and
  wall-mounted objects are where the hazard is. A bookcase top seen from below only is a
  height we are guessing at, and `topHeight` feeds directly into strike-zone scoring.
- Band 0 (0–0.6 m) is **weighted second**, because the footprint half-width is the `b` in
  `Extents.governingHalfWidth` and hence in the rocking threshold. Get the base of a
  bookcase wrong by 5 cm and the slenderness ratio moves ~10%, which crosses risk bands.
  This is the Ledge-specific twist on the generic coverage problem: **the bands are not
  equally important, and the app should route the user's attention accordingly.** A camera
  held at chest height and never tilted produces a scan that is 100% covered in band 1 and
  useless for the physics.

**Whole-room gates** (a 4 × 5 m bedroom is the reference case):

| Gate | Threshold | Why |
|---|---|---|
| Perimeter seen | ≥ 85% of 72 arcs | Below this the shell cannot be closed and `floorArea` is fiction. |
| Perimeter triangulated | ≥ 70% of seen arcs | The pure-rotation guard. |
| Interior floor coverage | ≥ 60% of in-shell columns | Furniture positions come from floor contact. |
| High band | ≥ 60% of seen arcs have bit 2 | Heights of tall objects. |
| Path length | ≥ 6 m of actual translation | A 4 × 5 m room's perimeter is 18 m; 6 m is a third of a loop and is the floor for parallax. |
| Loop closure | returns within 1.0 m of a previously visited pose at least once | Bounds VIO drift. ARKit relocalises against its own map; a closed loop cuts final drift roughly in half. |
| Keyframes | ≥ 40, spaced ≥ 20 cm translation **or** ≥ 15° rotation | Standard SLAM keyframe spacing; 15° is the ORB-SLAM-family default region. |
| Frame-to-frame overlap | ≥ 60% | Below this tracking degrades; ARKit will tell us via `trackingState` before our own metric does. |
| Objects | ≥ 1 detected | Same as the LiDAR gate. |
| Elapsed | ≥ 45 s, ≤ 240 s | Below 45 s no room has ever met the gates above. Above 240 s thermal throttling degrades both tracking and the camera pipeline; RoomPlan's own advice is under 5 minutes and camera-only is *hotter*, not cooler. |

**Motion limits** (these drive coaching, not gates):
- Walking speed ≤ 0.6 m/s. Polycam's guidance is "about 2 feet per second" (0.6 m/s) and
  that is a good number to inherit; faster loses tracking.
- Rotation ≤ 30°/s. Indoors at 1/60 s exposure, 45°/s smears ~0.75° across the frame,
  which at `f = 1424 px` is ~19 px of blur — enough to kill feature matching outright.
- Distance to the surface being scanned: **1.0–4.0 m**. Below 0.8 m a wall fills the frame
  and there is nothing to match; beyond 5 m the required baseline for 15° grows past 1.3 m.
- Ambient ≥ 120 lux (the existing torch threshold is right).

### 4.3 The "is it enough for *our* verdict" question

Ledge does not need survey accuracy; it needs the earthquake verdict to be meaningful. The
verdict is dominated by:
- `slenderness = centreOfMassHeight / governingHalfWidth` → needs height and the *smaller*
  horizontal footprint dimension. Both to ~±5 cm.
- `mass` → volume × clamped density prior. Volume error is cubic in dimension error, but
  the catalogue clamp truncates the tails, and the risk engine already carries ±30% on mass.
- Distance from object to occupant zone → needs positions to ~±10 cm; a bed 30 cm off does
  not change whether a bookcase can reach it.

So the honest statement is: **±5% on linear dimensions and ±10 cm on positions keeps the
verdict inside the uncertainty the engine already models.** That is achievable with the
gates above. It is also why the degradation ladder in §6 can go quite far down before the
product stops being worth shipping — a floor plan with catalogue-prior heights still
produces a defensible verdict for "the bookcase next to the bed is unanchored".

---

## 5. How shipping apps do this

Concretely, and with a verdict on whether each pattern survives the move from "orbit an
object" to "walk around a room".

### RoomPlan (Apple, LiDAR)
**Drawn:** `RoomCaptureView`'s animated wireframe — walls, doors, windows and object boxes
snap into place with a spring animation as they are recognised, in-place in AR. Plus
`ARCoachingOverlayView` for tracking problems.
**Says:** six instructions, no localised text of their own — `.normal`, `.moveCloseToWall`,
`.moveAwayFromWall`, `.slowDown`, `.turnOnLight`, `.lowTexture`. (Our `ScanCoach` already
translates all six into human copy, and that copy is good; reuse it verbatim.)
**Progress:** none, by design. Apple shows no percentage. The wireframe *is* the progress.
**Errors:** thrown as `CaptureError`, screen-level.
**Translates?** The wireframe-appears-in-place pattern is the single best idea in the whole
survey and it translates directly. The absence of a completeness metric does not — Apple
can omit it because LiDAR converges in ~30 s and the user can see it. We converge slower
and less obviously, so we need the dial they don't.

### Object Capture (Apple, iOS 17)
**Drawn:** an adjustable bounding box, then a **ring of white dots** around the object.
Dots light up as you orbit past them. Haptic tap + audio tone + a visible pulse on each
capture.
**Says:** guided passes with short tutorial videos between them — "flip the object", "scan
from a lower angle", "now the top". `ObjectCaptureSession.feedback` carries states like
`.objectNotFlippable`.
**Progress:** literally the fraction of the dot ring lit, plus "pass 1 of 3".
**Translates?** The **ring** translates, inverted. Object Capture's ring is the user's path
around a fixed object; ours is the room's perimeter around a moving user. Same affordance,
same "fill the circle" legibility. The **multi-pass structure** also translates and is
underrated — "one pass at eye level, one tilted up, one tilted down" is exactly Scaniverse's
advice for rooms and it maps onto our three height bands. The bounding box does not.

### Object Capture Area Mode (Apple, WWDC24)
**Drawn:** a **reticle that behaves as a brush** — you move it across surfaces to "paint in"
detail; it disappears when you are too close or too far, which is a beautifully economical
way to teach the working distance without words. Plus a camera-pose visualisation showing
where images were taken, so you can verify coverage *on location*.
**Says:** move slowly in regular paths; capture multiple rows at different heights.
**Translates?** The disappearing reticle is the best distance-feedback idea I found and
costs nothing to implement. The camera-pose visualisation is the closest existing shipping
thing to what we want, but it is a developer's view of coverage, not a civilian's — it shows
*where you were*, not *where you still need to go*, and inverting that is the whole job.

### Polycam
**Drawn:** white guidelines during LiDAR capture; live preview mesh.
**Says:** "steady walking pace, about 2 feet per second"; "start in a corner and aim at the
opposite corner near the floor"; too fast causes "LiDAR drift".
**Progress:** haptic buzz confirms capture is live; auto vs manual shutter.
**Translates?** The **start-in-a-corner-aim-at-the-opposite-corner** opening instruction is
excellent and we should steal it verbatim — it is the fastest way to establish the shell,
gives VIO maximum feature spread, and it is a physical instruction anyone can follow. The
haptic-on-capture is worth keeping as the "the app is alive" signal.

### Canvas (Occipital)
**Drawn:** scanned surfaces fill in as **shades of grey, in place** — the paint pattern.
Explicitly framed as "so you can see what you've already scanned and avoid over-overlapping".
**Translates?** Directly. This is the AR paint layer, and it is the answer to "how do I tell
someone they missed the corner behind them" — you don't tell them, you leave it grey.

### Matterport (smartphone)
**Drawn:** a sequence of **red dots** you aim at, one at a time, from a fixed standpoint;
three rings (middle, up, down) per station. A preview window afterwards where **solid black
areas mark missing coverage**.
**Says:** stand in the middle, rotate the *device* not your body; then move 1.5–2 m and
repeat; keep line-of-sight between stations.
**Translates?** The station-based model is wrong for us — it is a photosphere stitcher, and
its "rotate the device, not your body" instruction is the exact opposite of what we need
(that instruction *minimises* parallax). But the **black-holes-in-the-preview** review step
translates perfectly to S-10: show the user their own room with the unseen parts missing,
and offer "scan the gaps" as an action.

### Scaniverse (Niantic)
**Says (this is the most concrete room guidance published anywhere):** three passes around
the perimeter — one level, one tilted up for the ceiling, one tilted down for the floor;
walk boundaries with the camera pointed inward, sweeping slightly left and right; do
clockwise **and** counterclockwise passes; then a lattice grid across the interior. Vary
height, tilt and distance. Keep previously captured features in view. "A shorter scan with
strong coverage is more reliable than a longer scan with gaps."
**Drawn:** live meshing feedback; a warning when a scan passes 180 s.
**Translates?** This is our capture choreography, almost verbatim. The clockwise +
counterclockwise detail matters more than it sounds: it doubles the direction-bin coverage
on every wall for free, because the second pass views each patch from the mirrored bearing.

### RealityScan (Epic)
**Drawn:** colour-coded coverage preview; **AR Guidance mode** overlaying a live quality
point cloud plus the positions of photos already taken, showing where more are needed.
**Translates?** The colour-coded coverage idea translates; the point cloud does not — a
civilian cannot read a point cloud, and showing one is a confession that you did not do the
work of turning it into an instruction.

### Face ID enrolment (Apple)
**Drawn:** a ring of tick marks around your face; ticks light as you move your head so the
nose traces a circle. Two rounds.
**Says:** "Move your head slowly to complete the circle", then corrective single lines —
"Move your iPhone a little lower".
**Progress:** the ring, and only the ring. No numbers.
**Errors:** never blames; always states the next physical action.
**Translates?** The *interaction grammar* translates completely and is the best model in the
survey for our HUD: **one circular target, no numbers, corrective copy that names a physical
action, and a hard finish state.** Notably Apple runs it twice and does not explain why —
users accept a second pass without complaint when the first one visibly succeeded. That is
permission for our three-phase structure.

### Google Photo Sphere
**Drawn:** orange target dots; you centre one, it turns green, the shutter fires
automatically. Continues until the sphere is covered, including up and down.
**Translates?** The **aim-at-the-dot-until-it-turns-green** micro-loop is the most
teachable capture interaction ever shipped, and it is worth using for the *gap-fixing*
phase (§6, phase 3) where we know exactly where we want the camera pointed. Not for the
main walk, where forcing a discrete aim-and-hold would be tedious over 90 seconds.

### Synthesis

| Pattern | Source | Use it? |
|---|---|---|
| Geometry appears in place, animated | RoomPlan | **Yes** — primary feedback |
| Covered surfaces tint / grey in place | Canvas, Scaniverse | **Yes** — this is the "map" |
| Ring that fills | Face ID, Object Capture | **Yes** — inverted to the room perimeter |
| Reticle that vanishes out of range | OC Area Mode | **Yes** — free distance teaching |
| Multi-pass with explicit named passes | OC, Scaniverse | **Yes** — maps to height bands |
| Start in a corner, aim at the far corner | Polycam | **Yes** — opening instruction |
| CW + CCW perimeter loops | Scaniverse | **Yes** — doubles direction bins free |
| Aim-at-dot-until-green | Photo Sphere | **Yes, but only for gap fixing** |
| Black holes in a review preview | Matterport | **Yes** — S-10 review |
| Haptic on capture | Polycam, OC | **Yes** — liveness |
| Fixed-station photosphere | Matterport | **No** — kills parallax |
| Live point cloud / camera poses | RealityScan | **No** — unreadable by civilians |
| Percentage-only progress bar | (everywhere, badly) | **No** — says nothing actionable |

---

## 6. The interaction, concretely

The user's own words were "kind of like a panorama — you walk around the room". The design
takes that seriously: the mental model is *one continuous sweep that closes on itself*, and
the ring is the visible proof that it closed.

### 6.1 The three phases

**Phase 1 — Anchor (0–20 s). "Stand in a corner. Point at the far corner, near the floor."**
Polycam's opener. Establishes the floor plane, maximum feature spread, and the world origin.
The user takes 2–3 steps *diagonally into the room* while holding that aim — this is a
deliberate translation, and it seeds the first triangulated columns so the solid ring is not
at zero when Phase 2 starts. Ends when the floor plane is confirmed and ≥ 2 m of path
length exists.

**Phase 2 — The walk (20–90 s). "Now walk the room with the camera pointed at the walls."**
Perimeter loop, camera pointed roughly inward-to-outward at the walls, sweeping gently up
and down (the sweep is what fills the three height bands and it happens naturally if we ask
for it once). One full loop. The ring fills behind them like a progress arc — this is the
moment the whole interaction earns its "panorama" description, because the ring *is* the
room and it closes as they close.

**Phase 3 — The gaps (90 s+). "Two spots left."**
Once the loop closes, the app stops asking for a pattern and starts naming specific gaps.
This is where the Photo Sphere micro-loop appears: a single target chevron on the edge of
the screen pointing at the largest unseen bearing, and when the user turns toward it, a
soft target that fills as they hold the aim. One gap at a time, never a list.

### 6.2 What the user sees, at second N

**t = 0–3.** Camera live, everything else quiet. One centred line: *"Stand in a corner and
point at the opposite corner, near the floor."* No ring yet — an empty ring at t=0 reads as
failure. Torch button appears if lux < 120.

**t = 5.** Floor plane found: a subtle grid tint washes across the floor in AR (Canvas's
grey, but in our surface tint at low alpha). Haptic tap. Copy changes to *"Good. Now take a
few steps into the room, keeping that aim."* The dial fades in at the bottom-right, mostly
empty, with the user's heading marked at the top. First 2–3 arcs go pale.

**t = 15.** First walls tinted where they've been seen. First arcs go **solid** as the
diagonal walk generates baseline. Copy: *"Now walk around the room with the camera on the
walls."* A soft arrow on the floor in AR indicates the direction to walk (clockwise by
default; if they start counterclockwise, the arrow flips within 2 s and never mentions it).

**t = 30.** Roughly a quarter of the ring filled, mostly solid. Furniture boxes have started
to appear in place with the RoomPlan-style spring animation — this is the moment the user
first believes the app is working, and it should not arrive later than 30 s. Object count
line under the coverage bar: *"3 objects found"* (existing `ScanCoach.objectSummary`).
Coaching pill is quiet (`.normal`) unless something is wrong.

**t = 60.** Ring ~60–70%. The walls behind the user are visibly tinted; the ones ahead are
not. If they have been holding the phone level the whole time, the **first band nudge**
fires: *"Tilt up as you go — we're missing the tops of things."* (This cue does not exist in
RoomPlan's vocabulary and it is the second-most-valuable new one after the pure-rotation
guard.) "Done scanning" is still disabled but its veil is visibly lifting.

**t = 90.** Loop closes. The ring completes with a distinct animation — the arcs sweep to
solid and a single haptic success tap. *"That's the room."* "Done scanning" becomes enabled
and primary. If gaps remain, the copy is *"That's the room — two spots still look thin"*
with a tertiary "Show me" that starts Phase 3.

**t = 120.** Phase 3, if the user opted in. One chevron, one gap, one sentence. When the gap
fills: haptic, the chevron moves to the next gap or disappears. When none remain:
*"That's everything. Nice."*

**t = 240.** Hard nudge: *"Scans over four minutes lose accuracy — finish up."* At 300 s,
auto-finish with whatever we have and route to the S-10 gate. Never destroy the scan.

### 6.3 How they know they are done

Three signals, in order of how many users will read them:
1. **The ring closes.** No number required. This is the same "it filled up" completion signal
   as Face ID, and it is why the ring must be a full circle rather than a bar.
2. **A haptic success tap and a state change on the CTA.** The button going from veiled to
   `fearlessDark` is a strong signal on its own.
3. **The copy says so.** *"That's the room — finish whenever you like."* (already in
   `ScanCoach.readyToFinish`, and the phrasing is right: permission, not command.)

### 6.4 Telling someone they missed the corner behind them, without a map

Four mechanisms, in escalation order. Each fires only if the previous one has not worked,
so a competent user never sees mechanisms 3 and 4.

1. **Leave it bare.** The corner is untinted in AR. When the user turns toward it — which
   they will, sooner or later — it is self-evidently unfinished. Zero words. This handles
   most cases and it is the reason AR paint is layer one rather than a nice-to-have.
2. **The ring's gap sits at a bearing.** The dial is heading-up, so an unfilled arc at the
   bottom of the dial means "behind you", literally and spatially. That is one step of
   interpretation, not a map-reading exercise.
3. **A chevron on the screen edge**, at the correct bearing, pulling toward the gap. Fires
   after 4 s of no coverage gain. This is the same affordance as an off-screen waypoint in
   a game and needs no learning.
4. **Words that name a landmark, not a coordinate.** *"Turn around — the wall behind you is
   still blank."* Where possible, use a recognised object as the landmark: *"The corner past
   the bed hasn't been scanned."* We already have object detection running; using its output
   for *navigation copy* rather than only for the report is nearly free and is what makes
   the instruction feel like a person talking. Never say "cell 47,12" and never make them
   read a minimap.

### 6.5 If they stop early

Never block, never scold, never lose data.

- "Done scanning" is **enabled from the moment a floor plane and one wall exist**, which is
  ~15 s. Before the gates pass it is styled as tertiary, labelled *"Finish anyway"*.
- Tapping it presents a `medium` sheet: the room as we have it, rendered with the unseen
  parts genuinely absent (Matterport's black holes — the honesty comes from the picture, not
  the copy). Two buttons: primary *"Keep scanning"*, secondary *"Use what we have"*.
- Choosing *"Use what we have"* does not fail — it drops the scan down the ladder in §7 and
  stamps the result. The user gets a report; the report says what it is standing on.
- **Never restart.** Backgrounding, a phone call, or a tracking loss must not discard the
  grid. `CoverageColumn` is a flat POD array; snapshot it plus the ARKit world map on
  `scenePhase` change and restore on return. Losing 90 seconds of a user's walk is the worst
  outcome in this entire feature and it is entirely avoidable.

### 6.6 New coaching cues the camera path needs

`ScanCoach.Cue` gains four cases. All four are additive; the existing six keep their copy.

| Cue | Fires when | Copy | Tone |
|---|---|---|---|
| `.pureRotation` | ≥ 60° of yaw accumulated with < 15 cm of translation in the last 3 s | "Take a step as you turn" / "Standing still doesn't give us depth — walk as you sweep." | `.attention` |
| `.tiltUp` | high-band coverage < 40% while perimeter-seen > 50% | "Tilt up as you go" / "We're missing the tops of things — that's where the risk is." | `.nudge` |
| `.tiltDown` | low-band coverage < 40% while perimeter-seen > 50% | "Angle down a little" / "We need to see where the furniture meets the floor." | `.nudge` |
| `.closeTheLoop` | perimeter-seen ≥ 80%, loop not closed | "Head back to where you started" / "Finishing the loop keeps everything lined up." | `.nudge` |

`.pureRotation` is the highest-value addition in the document. It is the failure mode a
camera-only scanner has that a LiDAR one does not, it is invisible to the user, it is
catastrophic for reconstruction, and it is what a naive implementation of "kind of like a
panorama" produces by default — because a panorama is *exactly* the motion that yields no
parallax. If we ship one new cue, ship this one.

---

## 7. Failure, degradation, and honesty

### 7.1 The ladder

Five rungs. The scan lands on the highest rung whose gates it passes, and **the rung is
recorded in the model, not just in the UI**, so the report can never overclaim.

| Rung | Gates | What we produce | Dimensional claim |
|---|---|---|---|
| **1. Full camera 3D** | Perimeter ≥ 85%, triangulated ≥ 70%, high band ≥ 60%, loop closed, ≥ 1 object | Full `ScannedRoom` — wall polygons, floor, per-object `Placement` + `Extents` from triangulated geometry | **±5%** on linear dimensions, ±10 cm positions |
| **2. Boxy room** | Perimeter ≥ 60%, triangulated ≥ 50% | Walls snapped to the two dominant plane normals → a rectangle (or L, if two clear normal pairs); objects as cuboids from detection + floor contact + monocular-depth prior; unseen object depth = width (square-footprint prior) | **±12%**, and objects with one direction bin flagged individually |
| **3. Floor plan only** | Perimeter ≥ 40%, or triangulated < 50% | 2D layout + object footprints; **heights from the catalogue prior**, not measured | **±20%**, heights marked `.catalogue` |
| **4. Guided manual entry** | Anything less | "Tell us about the room": pick a shape, pick furniture from the catalogue, one size slider calibrated against a door (0.8 m) visible in the camera | **±25%**, everything `.user`/`.catalogue` |
| **5. Demo room (S-08)** | User opts out entirely | Existing fixture path, unchanged | N/A — explicitly a demo |

Two notes on the ladder. **Rung 3 is more useful than it looks**: tip-over risk is dominated
by slenderness and by distance to an occupant zone, both of which survive a plan-view-plus-
catalogue-heights reconstruction. A verdict of "the unanchored bookcase is within falling
distance of the bed" is correct and actionable from a floor plan. **Rung 4 should not be
treated as defeat.** A guided list — "which of these is in the room?" against the existing
`ObjectType` catalogue — plus a door-width scale reference produces a room the physics can
chew on, in about 60 seconds, on any phone, in the dark. It is also the right destination
when a user simply does not want to walk around waving a phone. Ship it as a first-class
alternative entry point, not only as a failure sink.

**Rung 5 stops being the destination for "no LiDAR".** Today S-08 is where the majority of
iPhone owners land. After this work it should only be reachable by explicit choice ("just
show me what this does"), which also fixes the S-08 copy — *"This iPhone can't scan"* is
about to become false and must change.

### 7.2 The model change that makes this honest

`IdentificationProvenance` already does exactly the right thing for object *identity*. The
missing sibling is provenance for *dimensions*, and without it the ladder is invisible to
the risk engine.

```swift
/// Where an object's or surface's measurements came from, and how much to
/// trust them. Feeds the same uncertainty machinery as the ±25% friction and
/// ±30% mass envelopes.
public struct DimensionalProvenance: Codable, Hashable, Sendable {
    public enum Source: String, Codable, Sendable {
        case lidar          // RoomPlan. ±2%
        case camera         // Triangulated from a camera scan. ±5%
        case cameraApprox   // Boxy / single-direction. ±12%
        case catalogue      // Type prior, not measured. ±20%
        case user           // Entered or corrected by hand. ±8%
    }
    public var source: Source
    /// 1σ relative uncertainty on each linear dimension.
    public var relativeUncertainty: Double
}
```

Added as a defaulted property on `ScannedObject` and `RoomSurface`
(`= .init(source: .lidar, relativeUncertainty: 0.02)`) so every existing initialiser call
and every one of the 688 tests keeps compiling and keeps meaning what it meant. The risk
engine then widens its Monte Carlo bands for camera scans instead of pretending, and S-15
can say *"Dimensions from a camera scan — about ±5%"* next to a verdict rather than under a
disclaimer nobody reads. **This is the whole "honest about its accuracy" requirement in one
struct**, and it is worth building before the scanner, not after.

`ScanQualityReport` gains the matching issues: `.insufficientParallax`,
`.incompletePerimeter`, `.missingHeights`, and a `rung: Int`. S-10's existing checklist
renders them with no structural change — it is already a list of issues with pass rules and
fail copy.

### 7.3 In-scan failure handling

- **Tracking lost.** Do **not** reset the grid and do **not** show a full-screen error. Freeze
  the ring at its current fill, dim the AR paint, and say *"Point back at something you've
  already scanned."* ARKit relocalises against its own map far more often than people
  expect; a full-screen takeover here converts a 3-second hiccup into an abandoned session.
  Escalate to the existing `.trackingLost` screen only after 15 s of failed relocalisation.
- **Too dark.** Existing torch prompt at < 120 lux. If the torch is on and it is still dark,
  say so once and offer rung 4.
- **Blank wall.** Existing `.lowTexture` copy is good ("Point at something with more
  detail... aim for a corner or a doorway"). Camera-only makes this *more* common than
  RoomPlan does, so it should be allowed to fire more often.
- **Thermal.** Camera-only is hotter than RoomPlan, not cooler — continuous vision inference
  plus ARKit plus a live AR render. Move the elapsed warning from 4:30 to **3:30** and the
  auto-finish to 5:00.
- **Room too large.** Grid is 12 × 12 m. Beyond that, say the existing `sceneTooLarge` copy
  ("Scan one room at a time — that's also where the results are most accurate"), which is
  already both true and kind.

### 7.4 The line we should not cross

The app must refuse to put a confident number on a scan it cannot stand behind — that is
already the stated purpose of the S-10 gate and it should not be softened for the camera
path just because the camera path is harder. The correct response to a bad camera scan is
to move *down the ladder*, not to lower the bar on rung 1. A boxy room labelled "boxy" is
an honest product; a triangulated room labelled "measured" that was actually a spin in the
middle of the floor is not.

---

## 8. Build order

1. `DimensionalProvenance` + `ScanQualityReport` issues + `CoverageSummary` on
   `ScanProgress`. All additive and defaulted; nothing downstream breaks. Tests first —
   these are pure value types and the existing test culture covers them well.
2. `CoverageGrid` — the column grid, frustum rasteriser, DDA occlusion, and the derived
   `CoverageSummary`. Fully testable headless by feeding it synthetic camera trajectories:
   a spin (must report high `perimeter`, ~zero `parallax`), a perimeter walk (must pass all
   gates), a half-walk (must name the correct `largestGapBearing`). This is the piece most
   worth writing before any UI exists.
3. The four new `ScanCoach.Cue` cases and their copy, driven off `CoverageSummary`.
4. The HUD: AR paint layer + the dial, added to S-09 as layers, gated on
   `progress.coverage != nil`.
5. `CameraRoomScanner: RoomScanning` — the capture session, keyframe selection, and the
   reconstruction. Separate concern, separate document; it consumes the grid's
   `bestQuality` and keyframe decisions rather than duplicating them.
6. Rung 4 (guided manual entry) as an independent screen. It is the cheapest rung to build,
   it is useful on its own, and having it done removes all the pressure to overclaim on the
   rungs above it.

---

## Sources

- [GaussianProperty (arXiv:2412.11258)](https://arxiv.org/abs/2412.11258)
- [Meet Object Capture for iOS — WWDC23](https://wwdcnotes.com/documentation/wwdc23-10191-meet-object-capture-for-ios/) · [ObjectCaptureSession](https://developer.apple.com/documentation/realitykit/objectcapturesession)
- [Discover Area Mode for Object Capture — WWDC24](https://developer.apple.com/videos/play/wwdc2024/10107/)
- [Scan Techniques for Scaniverse](https://www.nianticspatial.com/docs/scaniverse/techniques/)
- [Polycam: Which Capture Mode Should I Use?](https://learn.poly.cam/hc/en-us/articles/48565771018772-Which-Capture-Mode-Should-I-Use) · [Polycam review — LiDAR vs Photo mode](https://3dwithus.com/polycam-3d-scanning-app-review-lidar-vs-photo-mode)
- [Matterport Smartphone Capture](https://support.matterport.com/hc/en-us/articles/360041121413-Smartphone-Capture-Beta-) · [Using Matterport for iPhone](https://support.matterport.com/hc/en-us/articles/360046984954-Using-Matterport-for-iPhone)
- [Canvas / Structure Sensor room scanning](https://www.3dmag.com/reviews/canvas-3d-room-scanning-structure-sensor/)
- [RealityScan Mobile 1.8 — AR Guidance](https://80.lv/articles/realityscan-mobile-1-8-released)
- [Photo Sphere capture UI](https://photography.tutsplus.com/tutorials/gettin-round-how-to-make-a-spherical-image-with-google-camera--cms-24856)
- [Benchmark of proprietary VIO systems (ARKit drift)](https://www.mdpi.com/1424-8220/22/24/9873)
- [How ARKit and ARCore recognise vertical planes without depth](https://www.griddynamics.com/blog/arkit-arcore-recognize-vertical-planes)
- [Depth Anything V2 Core ML performance](https://deepwiki.com/kaylorchen/Depth-Anything-V2/8.2-apple-core-ml)
- [Review of feed-forward 3D reconstruction: DUSt3R → VGGT](https://arxiv.org/pdf/2507.08448) · [MapAnything](https://arxiv.org/html/2509.13414v2)
- [Hestia: voxel-face-aware next-best-view](https://arxiv.org/pdf/2508.01014)
- [Improved 3D reconstruction pipeline — triangulation angle thresholds](https://www.nature.com/articles/s41598-025-18318-x)
- [ORB-SLAM (keyframe/parallax criteria)](https://ar5iv.labs.arxiv.org/html/1502.00956)
- Internal: `docs/research/api-roomplan.md`, `docs/SPEC.md` §S-08–S-11, `Ledge/Features/Scan/*`, `Ledge/Core/Model/RoomModel.swift`
