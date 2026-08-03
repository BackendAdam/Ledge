# Capture and guidance for cloud reconstruction

**What this document is.** The phone-side half of the cloud pipeline: what the user records, how the
app makes that recording good enough for a photorealistic reconstruction, what exactly gets uploaded,
how we reject hopeless input before paying for a GPU, and what the user looks at for the several
minutes the server is working.

**What this document is not.** It says nothing about which reconstruction method wins (VGGT vs
COLMAP vs MASt3R-SfM vs gsplat), nothing about Azure SKUs, and nothing about how the splat gets
turned into simulatable rigid bodies. Those belong in the sibling documents. Where a decision here
constrains those documents, it is called out in §9.

**Audience.** An engineer in a fresh session with no memory of this conversation. Every threshold
below is meant to be assertable in a unit test; every string is meant to be pasted into code.

---

## 0. Read this first — proven, assumed, and how confident I am

### 0.1 What I actually did

| | |
|---|---|
| **Ran on a device** | Nothing. Zero device testing. No timings measured, no file sizes measured, no capture session ever started. |
| **Compiled** | Nothing. No Swift in this document has been type-checked. (The sibling doc `camera-scan-arkit.md` *did* type-check its snippets; this one did not, and its snippets are shorter and more schematic for that reason.) |
| **Verified against the SDK** | Yes — I grepped and read the real headers in `iPhoneOS26.4.sdk` (Xcode 26.4). Every claim tagged **[SDK]** below is a header I opened in this session and quoted. |
| **Verified against this repo** | Yes — I read `Ledge/Features/Scan/*.swift`, `Ledge/Features/ScanFlow/*.swift` and `Ledge/Core/Seismic/RigidBlockSolver.swift`. Claims tagged **[repo]** cite code I read. |
| **Read about** | Everything else. Tagged **[external]** with a source, or **[derived]** where it is arithmetic from a stated premise, or **[judgement]** where it is my opinion. |

**Tag legend used throughout.** `[SDK]` = read in the iOS 26.4 headers this session · `[repo]` = read in
this codebase this session · `[external]` = published source, cited · `[derived]` = arithmetic from
premises stated in place · `[judgement]` = my opinion, argued but not evidenced · `[UNTESTED]` = a
design I am proposing that nobody has run.

### 0.2 The answers, in one table

| Question | Answer | Confidence |
|---|---|---|
| Should the phone upload a video file? | **No — for the guided path.** Upload selected keyframes plus a pose log. Video only for the bring-your-own path, where it is all we have. | High. §1 argues it three ways. |
| Can we record images and ARKit poses at the same time? | **Yes, and the sync problem does not exist**, because you write the frames yourself from `ARFrame.capturedImage` and stamp them with `ARFrame.timestamp`. `AVCaptureSession` is not an option — ARKit owns the camera. | High. **[SDK]** + **[external]** |
| Does the phone give us metric scale? | **Yes**, via ARKit VIO. This is the load-bearing fact of the whole architecture and it is established in `camera-scan-arkit.md` §2, not re-derived here. | High, inherited. |
| Can a bring-your-own video be made metric? | **Not reliably.** Best available is a monocular metric-depth prior corrected by one user-entered dimension. Lands on rung 2–3 of the accuracy ladder, never rung 1. | High that it is hard; medium on the ±15–25 % number. |
| Can we reject a hopeless video in seconds, on device? | **Yes, mostly** — a three-tier pre-flight, ~10 s on device for the expensive tier. It will not catch everything. | Medium. The specific metrics are **[UNTESTED]**. |
| Is the existing capture guidance (`camera-scan-guidance.md`) still right? | **Mostly yes, one number is wrong.** Its 30 °/s rotation limit is too fast for photorealistic reconstruction; the derived limit is 10–20 °/s and depends on exposure. See §2.3. | High on the derivation, medium on the constants. |

### 0.3 The three things in here most likely to be wrong

1. **The blur budget constants (§2.3).** The *form* of the equation is textbook and safe. The
   thresholds — 4 px for keyframe acceptance, 8 px for a user warning — are my judgement about what
   3DGS tolerates, not a measurement. If they are wrong, the capture is either needlessly slow or
   quietly blurry. **This is the single highest-value thing to measure first.**
2. **The upload sizes (§1.1).** Every byte count is derived from published typical iPhone JPEG/HEIC
   sizes scaled by pixel count. Nobody has encoded a real frame. They could be 40 % off in either
   direction.
3. **The homography-residual parallax test (§6.3c).** It is a clean idea with a real API behind it,
   and I have never run it. It will misfire on textureless rooms. Treat the numbers as placeholders
   until somebody builds the test harness in §6.6.

---

## 1. The decision that reframes the brief: the phone should not upload a video

The owner said "record a video". That is exactly right as a *user experience* — a video is what a
person understands, and the on-screen affordance should be a record button. It is the wrong thing to
*transmit*.

### 1.1 The payload comparison

Reference capture: a 4 × 5 m bedroom, 100 s walk, ARKit streaming 1920 × 1440 (the standard
`isRecommendedForHighResolutionFrameCapturing` format **[SDK]**, `ARVideoFormat.h:46`).

| Option | Bytes | Server-side work | Image quality for 3DGS |
|---|---|---|---|
| HEVC video, 1920×1440 @30, 14 Mbps | ~175 MB **[derived]** | Must demux + decode + select frames | Inter-frame prediction smears wall micro-texture; mosquito noise around edges becomes floaters |
| HEVC video, 1920×1440 @30, 8 Mbps | ~100 MB **[derived]** | Same | Visibly worse; blocking on flat walls |
| **250 HEIC stills, 1920×1440, q0.85** | **~75 MB** **[derived, ±40 %]** | Decode only | All-intra, no temporal artefacts |
| 250 JPEG stills, same | ~140 MB **[derived]** | Decode only | Same as HEIC, twice the bytes |
| Pose log, 30 Hz, 100 s (3 000 entries) | ~750 KB raw, ~180 KB gzipped **[derived]** | Parse | n/a |
| Plane/anchor sidecar | < 50 KB **[derived]** | Parse | n/a |
| Person-segmentation masks, 240×180 RLE × 250 | ~1–3 MB **[derived]** | Parse | n/a (used as training masks) |

**Derivation of the still-image number.** A 12 MP iPhone JPEG of an indoor scene is typically
~2.5 MB **[external, common knowledge]**. 1920 × 1440 = 2.76 MP = 23 % of 12 MP, so ~0.58 MB at the
same quality. HEIC at matched visual quality is roughly half of JPEG **[external]** → ~0.30 MB.
250 × 0.30 MB = 75 MB. **This is an estimate. Measure it.**

### 1.2 Three independent reasons stills win

1. **Quality.** 3DGS is a per-pixel photometric optimiser. Temporal compression artefacts are
   *spatially structured noise that changes between views*, which is precisely the signal 3DGS
   explains by inventing floating Gaussians. All-intra stills remove that failure mode entirely.
   **[judgement, but well-supported — this is the standard complaint about video-sourced splats
   [external]]**
2. **Bytes.** 75 MB beats 100–175 MB, and the 75 MB version is the higher-quality one.
3. **Selection happens where the information is.** The phone knows the camera pose, the tracking
   state, the exposure duration, the angular velocity and the coverage grid. It can pick the 250 best
   frames using all of that. The server, handed a video, has to re-derive a worse version of the same
   judgement from pixels alone. **Do the selection where the metadata lives.**

There is a fourth reason that is not about quality: a 30 fps video of someone's bedroom contains
~3 000 frames of their private space; 250 selected frames contain fewer. That is a real, if modest,
privacy improvement, and it is easier to defend in a privacy policy.

### 1.3 What the app ships instead: the capture package

```
capture-<uuid>.ledgecap/          (a directory; uploaded as N block-sized parts, see §7.2)
  manifest.json                   ~8 KB    schema, device, conventions, planes, coverage, consent
  poses.jsonl                     ~180 KB  one line per ARFrame, gzipped
  frames/000000.heic … 000249.heic  ~75 MB
  masks/000000.rle … (optional)   ~2 MB    person segmentation, if the device supports it
  thumb.jpg                       ~40 KB   one hero frame, for the library row and the Live Activity
```

Format is specified in §4.4.

### 1.4 Two ingest shapes, one server contract

The server must accept two things, and normalise both to the same internal tuple
`(frames, poses?, intrinsics?, planes?, masks?, scaleHint?)`:

| Shape | Source | Has poses? | Has metric scale? | Ladder ceiling |
|---|---|---|---|---|
| **A: capture package** | The in-app guided capture | Yes, per frame | Yes, from VIO | Rung 1 |
| **B: raw video file** | Photos picker, AirDrop, "I already have one" | No | No | Rung 2–3 |

Shape B goes through server-side frame extraction and SfM. Shape A skips SfM entirely — that is the
whole point of carrying the poses. **Do not let the pipeline collapse these into one path "for
simplicity"; the difference between them is the difference between a correct answer and a plausible
one.**

---

## 2. What makes a capture reconstructable

### 2.1 The governing tension nobody mentions

Two requirements pull in opposite directions and the resolution is not obvious:

- **Parallax needs translation.** Depth comes from baseline. A stationary spin yields nothing
  (established at length in `camera-scan-guidance.md` §2). The most parallax-productive motion is
  walking *along* a wall with the camera pointed *at* it — pure lateral translation.
- **Sharpness hates translation.** Lateral translation at distance *Z* produces image-plane motion of
  `(v⊥/Z)·f` px/s. Pointing at a wall while walking past it is the worst case for motion blur, for
  exactly the same geometric reason it is the best case for parallax.

The naive resolution is "walk slower". The correct resolution is **shorten the exposure**, because
blur is `motion × exposure` and only one of those two terms costs the user time.

**And we cannot set the exposure.** ARKit owns the `AVCaptureDevice`; there is no public API to lock
or cap exposure duration on an `ARSession` **[SDK — no such property on `ARConfiguration`,
`ARSession` or `ARVideoFormat`; `ARVideoFormat.defaultPhotoSettings` (iOS 26) applies only to
`captureHighResolutionFrameUsingPhotoSettings:`]**. What we *can* do:

- **Read** it: `ARCamera.exposureDuration` (seconds, iOS 13+) and `exposureOffset` (EV)
  **[SDK, `ARCamera.h:74,79`]**, plus the full `ARFrame.exifData` dictionary (iOS 16+)
  **[SDK, `ARFrame.h:88`]**.
- **Influence** it: more light in the room shortens the exposure. The torch is the only lever the app
  owns, and `ScanTorch` already exists **[repo, `ScanView.swift` references `ScanTorch.isAvailable`]**.
  The torch only helps within ~2 m, so it is a partial lever.
- **Select** on it: reject blurry frames at keyframe time.

So the honest capture instruction is: **"Turn the lights on, then move gently."** Light is the thing
that makes a fast, comfortable capture possible; without it the user has to move at a speed that
feels unnatural.

### 2.2 The thresholds, as a validator would check them

These are the numbers. Where a number is inherited from `camera-scan-guidance.md` it says so; where
it *contradicts* that document it is flagged in bold.

#### Session-level gates (checked at "Done", before upload)

| Gate | Threshold | Basis |
|---|---|---|
| Duration | ≥ 45 s, target 90–150 s, hard cap 240 s | Inherited, `camera-scan-guidance.md` §4.2 |
| Translated path length | ≥ 8 m | **Raised from 6 m.** 6 m is the floor for *geometry*; a photorealistic splat wants a full loop. A 4×5 m room's perimeter is 18 m. **[judgement]** |
| Accepted keyframes | ≥ 150, target 250, cap 400 | 200–500 images is the published room-scale 3DGS range **[external]**; with poses supplied we sit at the low end because we are not paying for SfM redundancy **[judgement]** |
| Perimeter arcs seen (72 × 5°) | ≥ 85 % | Inherited |
| Perimeter arcs triangulated (≥ 30° spread) | ≥ 70 % of seen | Inherited — the pure-rotation guard |
| Interior floor columns observed | ≥ 60 % | Inherited |
| High band (≥ 1.5 m) coverage | ≥ 60 % of seen arcs | Inherited |
| Loop closure | returns within 1.0 m of an earlier pose at least once | Inherited |
| Frames at `trackingState == .normal` | ≥ 90 % of accepted keyframes | **[judgement]** — anything `.limited` has a pose we should not send |
| `ARFrame.worldMappingStatus` at finish | `.mapped` or `.extending` | **[SDK, `ARFrame.h:150`]**; `.limited`/`.notAvailable` means the map never consolidated |
| Median accepted-frame blur | ≤ 2.5 px | §2.3 **[judgement]** |
| Median `ambientIntensity` | ≥ 400 | §2.4. **Contradicts the app's current 120 threshold.** |

#### Per-frame gates (checked at keyframe selection)

| Gate | Threshold |
|---|---|
| Tracking state | `.normal` only. Not `.limited(_)`, not `.notAvailable`. |
| Predicted blur (§2.3) | ≤ 4.0 px |
| Measured sharpness (variance of Laplacian, luma, 480p) | ≥ 0.35 × the running 80th percentile of the session |
| Mean luma | 25 ≤ L̄ ≤ 230 (8-bit) |
| Blown fraction (luma > 250) | ≤ 25 % of pixels |
| Crushed fraction (luma < 8) | ≤ 30 % of pixels |
| Person coverage (from `segmentationBuffer`) | ≤ 20 % of pixels, else drop the frame |
| Time since last accepted keyframe | ≥ 180 ms (rate cap: ~5.5/s) |

#### Inter-keyframe motion caps (these bound *spacing*, not speed)

| Cap | Threshold | Basis |
|---|---|---|
| Yaw between consecutive keyframes | ≤ 20° | 70 % overlap at ~68° HFOV requires ≤ 20° of yaw **[derived]**; matches the published 70–80 % overlap guidance **[external]** |
| Translation between consecutive keyframes | ≤ 0.50 m | At 2.5 m range a frame spans 2·2.5·tan(34°) = 3.37 m; 0.5 m of lateral motion is 85 % overlap **[derived]** |
| Minimum motion to *emit* a keyframe | 0.12 m translation **or** 8° yaw | Denser than SLAM keyframing (20 cm / 15°) because 3DGS wants view density, not just triangulability **[judgement]** |
| Maximum interval with no keyframe | 1.5 s | So a user standing still at a good vantage still contributes |

**Self-consistency check [derived]:** 100 s at 0.45 m/s = 45 m of path; at 0.12 m spacing that is
375 translation-triggered candidates, before rotation triggers. Trimming to 250 by quality is a
comfortable margin, not a stretch. The numbers hang together.

### 2.3 The blur budget — the formula, and the correction to the prior guidance

Predicted image-plane blur for a frame, in pixels:

```
β  =  β_rot + β_trans
β_rot   = ω · t_exp · f
β_trans = (v⊥ / Z̄) · t_exp · f
```

- `ω` — angular speed, rad/s. Compute from consecutive `ARCamera.transform` rotations:
  `ω = angle(Rᵢ₋₁ᵀ·Rᵢ) / Δt`, using the frame timestamps for `Δt`, never `1/fps`.
- `v⊥` — the component of camera velocity perpendicular to the optical axis (camera −Z), m/s.
- `Z̄` — representative scene distance. Use the median depth of the coverage columns inside the
  frustum; fall back to 2.5 m when unknown.
- `t_exp` — `ARCamera.exposureDuration`, seconds **[SDK]**.
- `f` — `intrinsics[0][0]`, i.e. `fx` in pixels **[SDK, `ARCamera.h:55–64`]**. ≈ 1424 px at
  1920 × 1440 for a ~68° HFOV **[derived, from `camera-scan-guidance.md` §4.1]**.

**Thresholds [judgement]:** accept a keyframe at `β ≤ 4.0 px`; warn the user when the 1-second median
`β` exceeds `8.0 px` for more than 1.0 s.

**What that implies for the user, and why the prior document's 30 °/s is wrong.**

| Exposure | Room | Max ω for β_rot ≤ 4 px | Max v⊥ at Z = 2.5 m for β_trans ≤ 4 px |
|---|---|---|---|
| 1/30 s | Dim (lamp only) | 4.8 °/s | 0.21 m/s |
| 1/60 s | Normal indoor, lights on | 9.7 °/s | 0.42 m/s |
| 1/120 s | Bright / daylight | 19.3 °/s | 0.84 m/s |
| 1/250 s | Direct sun through a window | 40 °/s | 1.75 m/s |

All **[derived]** from the formula above with `f = 1424`.

`camera-scan-guidance.md` §4.2 sets "rotation ≤ 30 °/s" and "walking ≤ 0.6 m/s". Those are correct
limits for *feature tracking*, which is what that document was designing for. They are **too fast for
a photorealistic reconstruction in a normally-lit room** — at 1/60 s, 30 °/s produces ~12.4 px of
smear **[derived]**, which is a visibly soft frame. The corrected coaching targets are:

- **Rotation: ~10 °/s in normal light** — "a full turn takes about half a minute".
- **Walking: ~0.45 m/s** — roughly 1.5 ft/s, slower than Polycam's published 2 ft/s **[external]**.
- **And say why**: turning the lights on is what lets them go faster. That is the one piece of
  physics worth communicating to the user, and it is communicable in six words.

Both limits should be *computed live from the actual exposure*, not hard-coded. The app has
`exposureDuration` every frame; use it.

### 2.4 Light

`ARLightEstimate.ambientIntensity` — Apple's header says verbatim: *"In a well lit environment, this
value is close to 1000. It typically ranges from 0 (very dark) to around 2000 (very bright)."*
**[SDK, `ARLightEstimate.h:22]`**

The app currently treats < 120 as "too dark" (per `camera-scan-guidance.md` §4.2, described as
"120 lux"). Two problems:

1. **The unit is not lux.** It is ARKit's own arbitrary scale anchored at 1000 ≈ well-lit.
2. **120 is nearly pitch black on that scale.** Warning only below 120 means we warn only when the
   scan has already failed.

**Recommended thresholds [judgement — needs a device calibration pass]:**

| `ambientIntensity` | Meaning | Action |
|---|---|---|
| ≥ 700 | Good | Nothing |
| 400–700 | Workable but exposures are long | Silent; tighten the motion caps in §2.3 |
| 200–400 | Dim | `.turnOnLight` cue, offer the torch |
| < 200 | Too dark | Persistent `.turnOnLight`, block "Done" from becoming primary, offer rung 4 |

Also record `ambientColorTemperature` (Kelvin, 6500 = white) **[SDK, `ARLightEstimate.h:34]`** in the
pose log. Mixed colour temperature — daylight window plus tungsten lamp — produces per-frame white
balance swings that 3DGS bakes in as blotchy colour. Whether the server should compensate is a
question for the reconstruction document; the phone's job is to record the number.

### 2.5 Keyframe selection, concretely

A ring buffer of the last ~12 frames, and one decision function:

```
accept(frame) when:
    tracking == .normal
  ∧ β(frame) ≤ 4.0 px
  ∧ sharpness(frame) ≥ 0.35 × running80thPercentile
  ∧ luma and person gates pass
  ∧ (‖p − p_last‖ ≥ 0.12 m  ∨  |Δyaw| ≥ 8°  ∨  Δt ≥ 1.5 s)
  ∧ Δt ≥ 0.18 s

then: if ‖p − p_last‖ > 0.50 m or |Δyaw| > 20°, we have a coverage hole →
      retroactively accept the best-β frame from the ring buffer that sits
      between them, even if it failed the sharpness percentile.
```

The retroactive step matters. A user who sweeps quickly past a corner produces a *gap*, and a
slightly soft frame in the gap is worth much more to 3DGS than no frame at all. **[judgement]**

Budget management: keep accepting up to 400. If the session runs long, drop frames by lowest quality
score *within the densest spatial bins*, never uniformly — you want to thin over-covered regions, not
punch new holes. Score = `w₁·sharpness + w₂·(1/β) + w₃·coverageNovelty`, with `coverageNovelty` =
number of coverage columns this frame is the *first* to observe from its azimuth bin. **[UNTESTED]**

### 2.6 Mirrors, windows, glass and screens

These are the four things that make a beautiful splat of a wrong room.

| Hazard | What it does to the reconstruction | Can we detect it on device? |
|---|---|---|
| **Mirror** | The reflected room reconstructs as a real room *behind* the wall. Geometry gains a phantom volume; SfM/pose estimation can be pulled off by the reflected features. | **Partially.** See below. |
| **Window (daytime)** | Blown highlights (no gradient to match) plus an outdoor scene at effectively infinite depth that reconstructs as a wall-shaped hole or a smear. | **Yes** — blown-pixel fraction. |
| **Glossy TV / monitor** | Specular highlights are view-dependent; 3DGS handles some of this with spherical harmonics but a black screen with a moving reflection is a floater factory. | Weakly. |
| **Glass table / door** | Nothing to match; the surface simply does not reconstruct. | No. |

**Mirror detection, proposed [UNTESTED]:** a mirror is a large planar quadrilateral whose *interior
optical flow is roughly twice the flow of the surrounding wall*, because the virtual image moves at
twice the camera's motion relative to the plane. Concretely:

1. `VNDetectRectanglesRequest` **[SDK, header present]** on 1 in 10 frames, `minimumSize` ~0.15.
2. For each stable rectangle, compute mean optical-flow magnitude inside vs. in an annulus outside,
   using `VNTrackOpticalFlowRequest` **[SDK, header present]** at low accuracy on a 480p frame.
3. Ratio > 1.7 sustained over 5 detections → flag the rectangle's world-space region as a
   suspected mirror.

I like this test because it is physically motivated and uses shipping APIs, and I have not run it. It
will produce false positives on doorways to other rooms (where the flow ratio is also elevated,
because the visible content is further away). **Do not act on it destructively.** Use it to:

- fire a one-time coaching line (§3.4 `.mirror`), and
- write a `suspectedSpecularRegions` array into `manifest.json` so the server can down-weight or mask
  those pixels during optimisation.

**The reliable mechanism is the review step, not the detector.** In the S-10-equivalent review
screen, show the hero frames and ask once: *"Tap any mirrors or TVs."* One tap, no explanation
needed, and it is strictly better information than any classifier. **[judgement]**

**Windows: do not tell people to avoid them.** Rooms have windows; a scan that dodges them has a hole
where a wall should be. Instead: detect blown fraction per frame, and if > 25 % of a *frame* is blown,
fire `.faceAwayFromWindow` once with copy that asks for a different angle rather than avoidance
(§3.4). Also: record the blown mask so the server can exclude those pixels from the photometric loss.

### 2.7 Floor and ceiling

**The floor is not optional and it is the thing users skip.** Two independent reasons:

1. The physics needs it. `Extents.governingHalfWidth` — the `b` in the rocking threshold — comes from
   where an object *meets the floor* **[repo, `RigidBlockSolver.Block.aspectRatio` = `halfWidth/comHeight`
   and `rockingThresholdInG` = `aspectRatio`]**. A bookcase whose base you never saw has a guessed `b`.
2. The whole-room shake needs it visually. If the floor is a hole, the room reads as furniture
   floating in a void the moment the camera moves during the simulation.

Requirement: **≥ 60 % of in-shell floor columns observed**, and a dedicated tilt-down pass. In the
motion caps, the tilt-down pass is the one where users move fastest and blur worst — it deserves its
own slower coaching.

**The ceiling is close to optional.** Ceilings are large, flat, textureless and evenly lit — the worst
possible 3DGS input, which is why splat ceilings come out as noisy grey soup. Recommendation
**[judgement]**: ask for one brief tilt-up sweep (≈ 8 s) to establish ceiling *height* and the
light-fixture positions, and let the reconstruction pipeline replace the ceiling with a flat plane at
the measured height, textured from the median ceiling colour. Say nothing about this to the user. The
alternative — spending 25 s of their patience on a surface that will look bad regardless — is a bad
trade.

### 2.8 The whole thing as one validator

The above collapses to a single value type the app can compute at any moment and the tests can assert
against. This mirrors the existing `ScanQualityReport` **[repo, `ScanTypes.swift`]** and should extend
it rather than replace it:

```swift
public struct CaptureReadiness: Codable, Hashable, Sendable {
    public var durationSeconds: Double
    public var pathLengthMetres: Double
    public var acceptedKeyframes: Int
    public var perimeterSeen: Double        // 0…1
    public var perimeterTriangulated: Double
    public var floorCoverage: Double
    public var highBandCoverage: Double
    public var didCloseLoop: Bool
    public var normalTrackingFraction: Double
    public var medianBlurPixels: Double
    public var medianAmbientIntensity: Double
    public var suspectedMirrorCount: Int
    public var blownFrameFraction: Double

    /// The highest ladder rung this capture can honestly claim.
    /// Ladder defined in camera-scan-guidance.md §7.1.
    public var rung: Int { /* pure function of the above */ }
    public var blockers: [Blocker]          // ordered, most important first
}
```

Pure function, no I/O, trivially testable against synthetic trajectories — a spin, a perimeter walk, a
half-walk, a walk in the dark. Write these tests before any UI. **[judgement, but this is exactly the
pattern `camera-scan-guidance.md` §8 already recommends and the repo's test culture already follows]**

---

## 3. Live guidance during capture

### 3.1 What carries over unchanged

`camera-scan-guidance.md` §3 and §6 already specify the coverage model and the interaction, and they
are right. Do not redesign them. Specifically, keep:

- The **2.5D column grid** (10 cm cells, 12-bin azimuth mask, 3 height bands) as the coverage model.
- The **AR paint layer** — covered geometry tinted in place, uncovered left bare. This is the map.
- The **coverage dial** — 64 pt ring, heading-up, two-tone (pale = seen, solid = triangulated). The
  two-tone is non-negotiable: it is the only honest display of the pure-rotation failure.
- The **three phases**: anchor in a corner → walk the perimeter → fix named gaps.
- The **stall chevron** and the landmark-naming copy.
- The **five-rung ladder** and `DimensionalProvenance`.

### 3.2 What the cloud path adds, and why

The prior design was built for a *geometry* pipeline, where the question is "can we triangulate
this?". A photorealistic pipeline adds a second question — "does this **look** right?" — and that
introduces guidance the old design has no vocabulary for.

| New concern | Why it did not exist before | New UI |
|---|---|---|
| **Motion blur** | Feature tracking survives 12 px of smear; 3DGS does not | The blur meter (§3.3, layer 4) and the `.tooFast` cue |
| **Light level** | Tracking works at 200 intensity; photorealism does not | Raised thresholds, torch promoted |
| **Keyframe banking** | There were no keyframes | Tick marks on the dial — the single best morale mechanism available |
| **Mirrors and windows** | Geometry mostly ignores them | `.mirror` / `.faceAwayFromWindow`, and the review tap |
| **Upload cost** | Nothing was uploaded | The size estimate on the finish sheet |

### 3.3 The screen, layer by layer

Five layers, bottom to top. Layers 0–2 exist in the prior design; 3 and 4 are new.

**Layer 0 — the camera.** Full-bleed. Nothing else.

**Layer 1 — AR paint.** Covered wall/floor geometry tinted in place at low alpha; bare where unseen.
Inherited.

**Layer 2 — the coverage dial.** 64 pt ring, bottom-right, heading-up, 72 arcs of 5°. Pale = seen,
solid = triangulated. Inherited.

**Layer 3 — the keyframe ticks (new).** A second, thinner ring 4 pt outside the dial. Each accepted
keyframe adds one 1 pt tick at its own bearing, and each tick arrives with a *soft haptic and a
sub-frame flash*. This is Object Capture's dot-ring and Photo Sphere's shutter-fire, and it is the
single thing that makes a 100-second walk feel productive rather than uncertain. It also means the
user can *see* when they stop banking frames — a stationary user watches the ticks stop, which
teaches the parallax lesson without a word. **[judgement — I rate this the highest-value new UI
element in this document.]**

Rate-limit the haptic to 2 Hz so five keyframes a second do not buzz continuously.

**Layer 4 — the blur meter (new).** *Not* a number and *not* always visible. When the 1-second median
β exceeds 6 px, the AR paint desaturates slightly and a soft vignette blooms at the frame edges —
i.e. the screen *itself looks smeared*. Below 6 px it is invisible. This is Object Capture Area Mode's
disappearing reticle applied to a different variable: the feedback is the thing itself, not a symbol
for it. If the median exceeds 8 px for 1 s, escalate to the `.tooFast` string.

**Layer 5 — the coaching pill and the CTA.** Exactly one message at a time, strict priority (§3.4).
The existing S-09 chrome — pill, coverage bar, close, torch, "Done scanning" — stays where it is
**[repo, `ScanView.swift` / `ScanFlowChrome.swift`]**.

**What is deliberately not on screen:** a minimap, a point cloud, a percentage, a frame counter, a
"quality: 87 %" badge, or an FPS readout. Every one of those has appeared in a competitor and every
one of them is a confession that the app did not convert its telemetry into an instruction.

### 3.4 The cue table

Single-slot HUD. Highest-priority firing cue wins. Every cue has a **trigger**, a **clear**
condition (hysteresis — never the inverse of the trigger), a **min-dwell** (how long it stays up once
shown, so messages do not flicker) and a **cooldown** (minimum gap before it may fire again).

Existing cues from `ScanCoach.Cue` **[repo]** keep their copy verbatim and are marked *(existing)*.
The four cues proposed in `camera-scan-guidance.md` §6.6 are marked *(proposed there)*. The rest are
new here.

| # | Cue | Trigger | Clear | Dwell / cooldown | Headline | Detail | Tone |
|---|---|---|---|---|---|---|---|
| 1 | `.trackingLost` *(existing)* | `trackingState != .normal` for 1.5 s | `.normal` for 1.0 s | 2 s / 0 s | "Point back at something you've already scanned" | "We lost our place for a second." | attention |
| 2 | `.tooDark` (from `.turnOnLight` *(existing)*) | median `ambientIntensity` < 200 over 2 s | > 320 over 2 s | 3 s / 15 s | "Turn on a light" | "It's a bit dark for the scanner to see." | attention |
| 3 | `.tooFast` (new) | 1 s median β > 8 px, sustained 1.0 s | β < 5 px for 1.5 s | 2.5 s / 6 s | "Ease off — the picture is smearing" | "Slow, steady moves come out sharper." | nudge |
| 4 | `.pureRotation` *(proposed there)* | ≥ 60° cumulative yaw with < 0.15 m translation in the last 3 s | ≥ 0.30 m translation in 2 s | 3 s / 10 s | "Take a step as you turn" | "Standing still doesn't give us depth — walk as you sweep." | attention |
| 5 | `.tooClose` (from `.moveCloseToWall`/`.moveAwayFromWall` *(existing)*) | median frustum depth < 0.8 m for 2 s | > 1.2 m for 1.5 s | 2 s / 8 s | "Step back a little" | "You're too close to see the whole wall." | nudge |
| 6 | `.tooFar` | median frustum depth > 5.0 m for 3 s | < 4.0 m for 2 s | 2 s / 12 s | "Move closer to the wall" | "About an arm's length works best." | nudge |
| 7 | `.lowTexture` *(existing)* | ARKit instruction, or < 8 % of frame area above the gradient floor for 3 s | — | 3 s / 12 s | "Point at the far wall" | "Blank surfaces are hard to lock on to — aim for a corner or a doorway." | attention |
| 8 | `.faceAwayFromWindow` (new) | blown fraction > 25 % for 2 s | < 12 % for 2 s | 3 s / 30 s (max twice per session) | "Try a different angle on that window" | "Bright glare hides the wall around it." | nudge |
| 9 | `.mirror` (new) | mirror detector (§2.6) confirms a region | region leaves frame | 4 s / once per region | "Careful with that mirror" | "Sweep past it rather than into it — reflections confuse the model." | nudge |
| 10 | `.tiltUp` *(proposed there)* | high-band coverage < 0.40 while perimeter-seen > 0.50 | high band ≥ 0.55 | 3 s / 20 s | "Tilt up as you go" | "We're missing the tops of things — that's where the risk is." | nudge |
| 11 | `.tiltDown` *(proposed there)* | low-band coverage < 0.40 while perimeter-seen > 0.50 | low band ≥ 0.55 | 3 s / 20 s | "Angle down a little" | "We need to see where the furniture meets the floor." | nudge |
| 12 | `.noKeyframes` (new) | no keyframe accepted in 3.0 s while tracking `.normal` and coverage < 0.85 | any keyframe accepted | 2 s / 10 s | "Keep moving — we're not collecting anything" | "A few steps in any direction will do it." | nudge |
| 13 | `.closeTheLoop` *(proposed there)* | perimeter-seen ≥ 0.80 and loop not closed | loop closed | 4 s / 25 s | "Head back to where you started" | "Finishing the loop keeps everything lined up." | nudge |
| 14 | `.gapChevron` (new, not a string) | 4 s with no coverage gain and a gap arc ≥ 15° exists | gap filled | — | *(a chevron at the gap bearing, no text)* | — | — |
| 15 | `.elapsedLong` *(existing shape)* | elapsed > 210 s | — | persistent / — | "Scans over four minutes lose accuracy — finish up." | — | nudge |
| 16 | `.readyToFinish` *(existing)* | all §2.2 session gates pass | — | persistent | "That's the room — finish whenever you like" | "Anything else you point at gets added." | steady |
| 17 | `.normal` *(existing)* | nothing else firing | — | — | "Looking good — keep going" | — | steady |

**Phase-opening lines** (centred, no pill, shown once each):

| When | Copy |
|---|---|
| t = 0 | "Stand in a corner and point at the opposite corner, near the floor." |
| Floor plane confirmed (~t = 5 s) | "Good. Now take a few steps into the room, keeping that aim." |
| ≥ 2 m path (~t = 15 s) | "Now walk around the room with the camera on the walls." |
| Perimeter ≥ 50 % and high band < 40 % (~t = 60 s) | "Tilt up as you go — we're missing the tops of things." |
| Loop closes (~t = 90 s) | "That's the room." *(or "That's the room — two spots still look thin")* |
| Entering gap-fixing | "Two spots left. Turn toward the arrow." |
| All gaps filled | "That's everything. Nice." |

**Rules the copy obeys** (inherited from `ScanCoach` **[repo]**, and worth restating because they are
the reason the existing copy is good): say what to *do*, never what they did wrong; never a word only
an engineer knows — no "parallax", "keyframe", "baseline", "reconstruction", "splat"; never leave the
screen without an instruction; permission, not command, at the finish line.

**One string in the existing app must change.** S-08 says *"This iPhone can't scan"* **[repo, per
`camera-scan-guidance.md` §7.1]**. After this work that is false on every iPhone. It becomes an
explicit user choice ("Just show me what this does"), not a device verdict.

### 3.5 The timeline, second by second

Largely inherited from `camera-scan-guidance.md` §6.2; the deltas for the cloud path are in bold.

- **t = 0–3.** Camera live, one centred line, nothing else. Torch button appears if intensity < 320.
- **t = 5.** Floor plane found → AR floor tint washes in, haptic tap, copy advances. Dial fades in.
  **First keyframes bank; the first ticks appear on the outer ring.**
- **t = 15.** First walls tinted. First arcs go solid. Walk-direction arrow on the floor.
  **~40 ticks on the ring.**
- **t = 30.** Quarter ring. Objects appear in place with the spring animation. Object count line.
  **~90 ticks.** This is the moment the user first believes it is working; it must not slip later.
- **t = 60.** Ring 60–70 %. `.tiltUp` fires if the phone has been level throughout. **~170 ticks.**
  "Done scanning" veil visibly lifting.
- **t = 90.** Loop closes. Ring completes with the sweep animation and a success haptic. **~250
  ticks — the keyframe budget is met, and the outer ring being full is a second completion signal.**
- **t = 120.** Gap-fixing, one chevron at a time.
- **t = 210.** "Scans over four minutes lose accuracy — finish up."
- **t = 240.** Auto-finish with whatever exists. **Never discard.**

### 3.6 Finishing, and the moment we ask for money

Tapping "Done scanning" presents a `medium` sheet. This is a new screen the LiDAR path does not need,
because it is where the user consents to sending their bedroom to a server.

```
        [ hero frame ]

        Your room, ready to build

        250 photos · 78 MB · about 4 minutes

        ⓘ  Tap any mirrors or TVs        →   [ 3 thumbnails ]

        Send over Wi-Fi only  ◉ / ○

        [ Build my room ]                    (primary)
        [ Keep scanning ]                    (secondary)
        [ Not now — keep it on my phone ]    (tertiary)
```

Notes on each element:

- **The size and the time are stated up front.** 78 MB is a real cost on a metered plan. Saying it is
  cheap and it buys enormous trust; hiding it is the thing that generates one-star reviews.
- **"Send over Wi-Fi only"** defaults *on* when the device is on cellular and the package is > 40 MB.
  When on, the job queues and a notification fires when it starts.
- **"Not now"** must genuinely keep the package on device and offer it in the library later. A capture
  that cost the user two minutes of walking should never be destroyed by a networking decision.
- **The mirror tap** is one gesture and replaces a classifier we cannot make reliable.
- If the session fails a §2.2 gate, this sheet instead shows the Matterport-style honest picture — the
  room with the unseen parts genuinely absent — with primary "Keep scanning" and secondary "Build it
  anyway (less accurate)".

### 3.7 Two realities the design must survive

**One hand, arm extended, eyes on the room.** Everything actionable is in the bottom third. Nothing
requires reading more than seven words at a glance. No control smaller than 44 pt.

**Accessibility.** The dial and the ticks are visual-only, which is a real gap. Provide: a VoiceOver
`accessibilityValue` on the dial that reads "room coverage, 62 %, largest gap behind you"; a
per-keyframe audio tick (off by default, on under "Sounds"); and haptics that already carry the
keyframe and completion events. The three phase transitions should each post a
`UIAccessibility.Notification.announcement`. A blind user cannot do this capture unaided and we should
not pretend otherwise — route them to rung 4 (guided manual entry) as a first-class alternative, which
`camera-scan-guidance.md` §7.1 already argues for on independent grounds.

---

## 4. Recording poses alongside the image stream

This is the section with the least room for interpretation. Get any of it wrong and the server
produces a confidently wrong room.

### 4.1 Which API, and why `AVCaptureSession` is not one

**There is exactly one running capture session on iOS, and ARKit owns it.** Multiple Apple developer
forum threads state this plainly, including Apple staff: there is no supported way to run a second
`AVCaptureSession` (or access another camera) while an `ARSession` is running **[external —
developer.apple.com/forums threads 81971, 812818, 95733]**. `AVCaptureMultiCamSession` does not rescue
this; it produces resource conflicts and dropped frames.

So the pipeline is:

```
ARSession
   └─ session(_:didUpdate frame: ARFrame)          (ARSessionDelegate, on the session queue)
         ├─ frame.camera.transform / .intrinsics / .trackingState / .exposureDuration   → pose log
         ├─ frame.capturedImage  (CVPixelBuffer, 420YpCbCr8BiPlanarFullRange)
         │     ├─ coverage grid + blur/sharpness metrics   (Metal / vImage, downsampled)
         │     └─ if accepted as a keyframe → HEIC encode → frames/NNNNNN.heic
         ├─ frame.segmentationBuffer  (if .personSegmentation supported)  → masks/NNNNNN.rle
         └─ frame.lightEstimate, frame.worldMappingStatus, frame.anchors  → pose log / manifest
```

**Hold `capturedImage` for as short a time as possible.** ARKit recycles the pixel buffer pool; a
delegate that retains buffers across frames will stall the session. Copy or encode immediately, or
`CVPixelBufferRetain` into a bounded ring buffer that drops rather than grows. Encoding must not run
on the session delegate queue — hand the retained buffer to a dedicated serial encode queue with a
hard depth cap (say 8) and drop on overflow. **[judgement, standard practice; the forums note that
concurrent reads of `capturedImage` slow the output badly [external]]**

**Should we also write an actual `.mov`?** Only if the user wants to keep it. If so:
`AVAssetWriter` + `AVAssetWriterInput` + `AVAssetWriterInputPixelBufferAdaptor`, appending
`frame.capturedImage` with `CMTime(seconds: frame.timestamp, preferredTimescale: 1_000_000)`. Do it at
720p and a low bitrate — it is a keepsake, not a reconstruction input. It is not uploaded.

**High-resolution hero frames (optional, phase 2).** iOS 16+ has
`ARSession.captureHighResolutionFrame(completion:)`, which triggers an out-of-band 12 MP still without
tearing down the session **[SDK, `ARSession.h:221`]**; check
`ARVideoFormat.isRecommendedForHighResolutionFrameCapturing` first **[SDK, `ARVideoFormat.h:46`]**.
iOS 26 adds a variant taking custom `AVCapturePhotoSettings`
(`captureHighResolutionFrameUsingPhotoSettings:completion:`) **[SDK, `ARSession.h:233`]**, which is
the only route to any exposure control at all and is worth a look.

Tempting, and I would not ship it in v1: forum reports describe errors and hitches around this call
**[external — developer.apple.com/forums 709811, 805839]**, a 12 MP still is ~4× the bytes, and a
capture hitch during a walk risks a tracking blip at exactly the moment we most want a good pose. If
it is pursued, take ~30 hero frames at low cadence during Phase 3 (gap fixing), when the user is
standing still by design.

### 4.2 Synchronisation — the problem you avoid by not creating it

The obvious architecture (record a video with one API, log poses with another, align the clocks
afterwards) creates a genuinely hard problem: `CMSampleBuffer` presentation timestamps and
`CACurrentMediaTime()` are documented as potentially different clock domains **[external — Apple
developer forums]**, and ARKit's header describes `ARFrame.timestamp` only as *"A timestamp
identifying the frame"* **[SDK, `ARFrame.h:76`]** without naming its epoch.

**Do not create the problem.** Because every image we save comes out of an `ARFrame`, and every pose
comes out of the *same* `ARFrame`, the association is by identity, not by time:

```
frames/000042.heic  ↔  the poses.jsonl line with "i": 42
```

The timestamp is recorded for ordering, velocity estimation and debugging — never as a join key.
**Never index frames by `index × (1/fps)`**: ARKit drops frames under thermal pressure, so wall-clock
spacing is not uniform. **[judgement, high confidence]**

If a `.mov` is written, its PTS is `frame.timestamp` by construction, so it also joins by identity —
but nothing downstream should depend on that.

### 4.3 The coordinate conventions, written out

This is where reconstruction pipelines break, and it is worth being exhaustive.

**ARKit** (with `worldAlignment = .gravity`, which the existing camera-scan config uses **[repo, via
`camera-scan-arkit.md` §1.5]**):

- World: right-handed, **+Y up** (against gravity), origin at the device pose when the session began.
- Camera: **+X right, +Y up, −Z forward** (OpenGL convention).
- `ARCamera.transform` is **camera → world** — Apple: *"The transformation matrix that defines the
  camera's rotation and translation in world coordinates."* **[SDK, `ARCamera.h:26–28]`**
- `simd_float4x4` is **column-major**; `columns.3` is the translation.
- `ARCamera.intrinsics` is `[[fx,0,0],[0,fy,0],[px,py,1]]` in column-major memory, i.e. the matrix
  `fx 0 px / 0 fy py / 0 0 1`, in **pixels**, with the origin *"at the center of the upper-left
  pixel"* **[SDK, `ARCamera.h:55–64]`** — that is, a 0.5-pixel-centred convention, matching OpenCV.
- `ARCamera.imageResolution` gives the size those intrinsics apply to **[SDK, `ARCamera.h:69]`**.

**COLMAP / OpenCV / gsplat**: +X right, **+Y down, +Z forward**; extrinsics stored as **world →
camera**.

**The conversion.** Let `C` be `ARCamera.transform` (camera → world, ARKit convention) and

```
F = diag(1, −1, −1, 1)          (flip Y and Z; F = F⁻¹)
```

Then

```
worldToCamera_OpenCV  =  F · C⁻¹
```

Take `R` = its upper-left 3×3 and `t` = its translation column. COLMAP `images.txt` wants
`QW QX QY QZ TX TY TZ` = quaternion(R) followed by `t`.

**Sanity check [derived].** With `C = I` (camera at the origin, ARKit axes) a world point at
`(0, 0, −1)` is one metre in front of the ARKit camera. `R·p = diag(1,−1,−1)·(0,0,−1) = (0,0,1)` —
positive Z, in front of the OpenCV camera. Correct.

**Image orientation.** `capturedImage` is always in **native sensor orientation** — 1920 wide × 1440
tall, landscape — regardless of how the user is holding the phone, and `intrinsics` describe *that*
buffer. **Save the frames in that orientation. Do not rotate. Do not write an EXIF orientation tag.**
Rotating requires permuting `K` and the camera basis together, which is a bug factory. The repo's own
`CropGeometry.project` already assumes exactly this — it projects with
`u = fx·x/d + cx`, `v = fy·(−y)/d + cy` straight against `ARFrame.camera.intrinsics` and
`imageResolution` **[repo, `FrameCapture.swift`]** — so this convention is already load-bearing in
shipping code.

**Per-frame intrinsics, not one shared `K`.** Autofocus is left enabled (turning it off makes near
objects blurry and *costs* tracking quality **[repo/derived, `camera-scan-arkit.md` §1.5]**), and
focusing changes the effective focal length. ARKit reports updated intrinsics per frame. Therefore:

- Write `K` on **every** line of `poses.jsonl`.
- The server must use a **per-image** camera model (COLMAP: one `CAMERA` per image, or the
  `PINHOLE`-per-image path; gsplat/nerfstudio: per-image `fx, fy, cx, cy`).
- **A pipeline that assumes a single shared intrinsic across the sequence will be subtly wrong** —
  small errors, spread everywhere, that look like "the splat is a bit soft". This is the most likely
  silent failure in the whole cloud design and belongs in the reconstruction document's checklist.

**Distortion.** ARKit exposes no distortion coefficients **[SDK — no such property on `ARCamera`]**.
Two options for the server: model as pure pinhole and accept residual radial error at the frame edges
(the prior research recommends trusting the central ~70 % **[repo/derived,
`camera-scan-arkit.md` §8.3]**), or let the reconstruction refine a `SIMPLE_RADIAL` model with the
extrinsics held fixed. The second is better and costs little. Flagged for the reconstruction document.

### 4.4 The on-disk format

#### `manifest.json`

```jsonc
{
  "schema": "ledge.capture/1",
  "captureId": "A1B2C3D4-…",
  "createdAt": "2026-08-02T14:03:11Z",

  "device": {
    "model": "iPhone16,2", "os": "26.4", "app": "1.4.0 (312)",
    "hasLiDAR": false, "thermalStateAtFinish": "fair"
  },

  "conventions": {
    "units": "metres",
    "world": { "handedness": "right", "up": "+Y", "alignment": "gravity" },
    "camera": { "forward": "-Z", "up": "+Y", "right": "+X" },
    "transform": "cameraToWorld",
    "matrixOrder": "columnMajor",
    "intrinsicsOrigin": "centerOfUpperLeftPixel",
    "imageOrientation": "nativeSensorLandscape",
    "distortion": "none-reported"
  },

  "video": { "streamResolution": [1920, 1440], "streamFps": 60 },
  "frames": { "count": 250, "format": "heic", "quality": 0.85,
              "resolution": [1920, 1440] },

  "floor": { "y": -1.412, "source": "ARPlaneAnchor", "confidence": 0.9 },

  "planes": [                                  // final ARPlaneAnchor set — see §4.5
    { "id": "…", "classification": "wall", "alignment": "vertical",
      "transform": [16 floats], "extent": [3.10, 0.0, 2.42],
      "boundary": [[x,z], …] }
  ],

  "coverage": {                                // CoverageSummary, camera-scan-guidance.md §3.3
    "perimeter": [0,1,2,2,…],                  // 72 bytes
    "interior": 0.71, "parallax": 0.78, "highBand": 0.64,
    "pathLength": 14.2, "loopClosed": true
  },

  "readiness": { /* CaptureReadiness, §2.8 */ "rung": 1 },

  "suspectedSpecularRegions": [                // §2.6, from the detector AND the review tap
    { "source": "user", "kind": "mirror",
      "planeTransform": [16 floats], "extent": [0.9, 0.0, 1.8] }
  ],

  "consent": { "cloudProcessing": true, "retainForImprovement": false,
               "grantedAt": "2026-08-02T14:04:02Z" }
}
```

#### `poses.jsonl` — one object per ARFrame, gzipped, ~250 bytes/line

```jsonc
{"i":42,"t":18234.5613,"kf":1,"img":"frames/000042.heic",
 "T":[0.998,0.0,-0.06,0.0, 0.01,0.99,0.14,0.0, 0.06,-0.14,0.98,0.0, 1.23,1.41,-0.87,1.0],
 "K":[1424.2,1424.2,959.5,719.5],
 "res":[1920,1440],
 "ts":0,"tsr":0,"wms":1,
 "exp":0.0083,"eoff":-0.1,"amb":742,"cct":3900,
 "blur":1.9,"sharp":0.71,"person":0.0}
```

| Key | Meaning |
|---|---|
| `i` | ARFrame ordinal since session start. **The join key.** |
| `t` | `ARFrame.timestamp`, seconds. Ordering and velocity only — never a join key. |
| `kf` | 1 if this frame was saved as a keyframe. |
| `img` | Path, present iff `kf == 1`. |
| `T` | `ARCamera.transform`, 16 floats, **column-major**, camera → world. |
| `K` | `[fx, fy, px, py]` in pixels, for `res`. |
| `res` | The resolution `K` applies to. |
| `ts` | Tracking state: `0` normal, `1` limited/initializing, `2` limited/excessiveMotion, `3` limited/insufficientFeatures, `4` limited/relocalizing, `5` notAvailable. |
| `tsr` | Raw `ARTrackingStateReason` for forward compatibility. |
| `wms` | `ARFrame.worldMappingStatus`: `0` notAvailable, `1` limited, `2` extending, `3` mapped **[SDK, `ARFrame.h:150`]**. |
| `exp` | `ARCamera.exposureDuration`, seconds. |
| `eoff` | `ARCamera.exposureOffset`, EV. |
| `amb` | `ARLightEstimate.ambientIntensity`. |
| `cct` | `ARLightEstimate.ambientColorTemperature`, K. |
| `blur` | Predicted β, px (§2.3). |
| `sharp` | Normalised measured sharpness, 0…1. |
| `person` | Fraction of the frame covered by a detected person. |

Write **every** frame, not just keyframes. 3 000 lines gzips to under 200 KB **[derived]**, and the
non-keyframe poses are what a server-side pose refinement or a drift diagnosis needs. Cutting them
saves nothing and forecloses options.

**Version the schema and reject unknown majors on the server.** Captures will sit on phones for
weeks; the server will change underneath them.

#### `masks/NNNNNN.rle`

If `ARWorldTrackingConfiguration.supportsFrameSemantics(.personSegmentation)` (A12+), enable it, take
`ARFrame.segmentationBuffer` **[SDK, `ARFrame.h:159`]**, downsample to 240 × 180, threshold, and
run-length encode. ~2–8 KB per frame **[derived]**.

Two payoffs from one cheap signal:

1. **Reconstruction quality.** People move. A person in 40 frames is the classic source of 3DGS
   ghosts. Masking them out of the photometric loss is the standard fix and we can supply the masks
   for free instead of running a segmentation model on the GPU server.
2. **Privacy.** A person-coverage number per frame lets the app drop frames containing people
   entirely (the §2.2 per-frame gate), which is both a better reconstruction and a much better
   sentence in the privacy policy.

### 4.5 The plane sidecar — the highest-value non-image payload

`ARPlaneAnchor` gives classified horizontal *and* vertical planes on a non-LiDAR iPhone
**[established, `camera-scan-arkit.md` §1, §3]**. Shipping the final anchor set costs < 50 KB and
gives the server, before it looks at a single pixel:

- **The floor height**, in world Y. Which is the datum the whole physics is expressed against.
- **The gravity direction**, exactly (it is +Y by construction of `.gravity` alignment).
- **Wall planes with classifications and boundary polygons.** These are a metric room shell that the
  reconstruction can use as a *prior* or a *sanity check* — "your reconstructed geometry disagrees
  with ARKit's wall plane by 40 cm" is a very cheap way to catch a scale or drift failure.
- **The metric anchor for anything the server solves up to scale.** If the reconstruction stack turns
  out to be VGGT or another feed-forward pointmap model whose output is scale-ambiguous, the plane set
  plus the pose track pins the scale without any user input.

This is close to free and I would build it before anything else in §4.

### 4.6 Budget

All **[derived]**, all **[UNTESTED]** — these are the numbers to prove or disprove first.

| Item | Estimate | Note |
|---|---|---|
| Coverage grid update, 15 Hz | 0.2–0.6 ms/frame | Inherited from `camera-scan-guidance.md` §3.2 |
| Sharpness + luma stats at 480p | < 1 ms/frame on GPU | vImage or a small Metal kernel |
| HEIC encode, 1920×1440 | 15–35 ms each, hardware | At 2.5 keyframes/s → ~8 % of one core |
| Person mask downsample + RLE | < 1 ms | |
| Peak disk during a 150 s capture | ~120 MB | Frames + masks + poses |
| Thermal | **The real risk.** ARKit + person segmentation + continuous encode + AR rendering, for 150 s | `camera-scan-guidance.md` §7.3 already recommends moving the elapsed warning to 3:30; this pipeline is hotter still. Wire `ProcessInfo.thermalState` to shed load: at `.serious` drop the person masks, then the keyframe rate, then the AR paint. Never drop the pose log. |
| Battery | ~4–8 % for a 150 s capture | Comparable to recording video with AR on |

**Storage hygiene.** Write to `Application Support/Captures/<uuid>/`, `.isExcludedFromBackup = true`,
and delete on confirmed server-side ingest, on user deletion, or after 7 days — whichever comes first.
Never `tmp/` (the system can delete mid-upload) and never the Photos library.

### 4.7 What must be verified on a real device before any of this is trusted

A short, high-value test list. Each is an afternoon.

1. **Projection round-trip.** Place an `ARAnchor` at a known world point, project it with `K` and
   `transform` per §4.3, and check the pixel lands where the object is in the *raw* `capturedImage`
   buffer (not the rendered view). Confirms the transform convention, the intrinsics convention, and
   the sensor-orientation assumption in one test. **Do this first — everything else depends on it.**
2. **Does `intrinsics` actually vary?** Log `fx` for a 60 s walk. If it is constant, the per-frame-`K`
   requirement relaxes and the server contract simplifies. If it varies by > 0.5 %, it is mandatory.
3. **HEIC size and encode time.** Encode 100 real indoor frames at 1920×1440, q0.85. Replaces every
   byte estimate in §1.1.
4. **`ambientIntensity` calibration.** Walk a room with a lux meter (a second phone works) at four
   light levels. Replaces the guessed table in §2.4.
5. **The blur constants.** Capture the same room three times — deliberately slow, natural, and
   deliberately fast — log β, and reconstruct all three. This is the only way to find out whether
   4 px is the right acceptance threshold. **Highest-value experiment in this document.**
6. **Thermal envelope.** Run the full pipeline for 240 s on the oldest supported device and log
   `thermalState`, frame rate and encode queue depth. Determines whether the person masks survive.
7. **`ARFrame.timestamp`'s clock.** One line: log `frame.timestamp - CACurrentMediaTime()`. If it
   hovers near zero, they share a domain, and any future `.mov` alignment is trivial. Cheap to know.

---

## 5. The upload-an-existing-video path

### 5.1 What is actually lost

| | Guided capture | Bring-your-own video |
|---|---|---|
| Camera poses | Metric, per frame, from VIO | None — must be solved by SfM |
| **Absolute scale** | **Yes** | **No.** See §5.2. |
| Gravity direction | Exact | Must be inferred (vertical vanishing point, or floor-plane fit) |
| Intrinsics | Per frame, exact | Unknown. Must be self-calibrated by SfM. |
| Floor height | From `ARPlaneAnchor` | Inferred from the reconstruction |
| Frame selection | Pose-aware, quality-aware | Pixel heuristics only |
| Person masks | Free from ARKit | A segmentation model on the GPU server |
| Coverage guarantee | Enforced live | None |
| Lens used | Known (wide) | Unknown; may be ultra-wide, may have digital zoom, may change mid-clip |

Two of these are much worse than they look:

**Intrinsics are genuinely unknown.** iPhone *photos* carry focal length in EXIF; iPhone *videos*
essentially do not — QuickTime metadata from the Camera app carries make, model, software, creation
date and location, but not a usable focal length, and the community consensus is that Photos does not
even attempt to display it for video because it can change mid-clip with lens switching or digital
zoom **[external — discussions.apple.com 254576323, developer.apple.com forums 691318]**. So the
server must self-calibrate. COLMAP does this routinely and it works, but it is another thing to get
wrong, and **if the clip contains an automatic lens switch (wide → ultra-wide, which iPhones do
silently when you get close to something) a single-camera-model assumption is simply false.**
Detecting a mid-clip focal-length change from pixels alone is possible (a discontinuity in the flow
field's scale) but is not something I would rely on. **[judgement]**

**Rolling shutter.** Handheld video from an unknown app may have rolling-shutter skew and, worse,
electronic image stabilisation, which *warps each frame non-rigidly* and breaks the pinhole model
outright. iPhone video EIS is on by default. This is a real and under-discussed problem for
photogrammetry from consumer video **[judgement, medium confidence]**, and it is another reason the
BYO path cannot reach rung 1.

### 5.2 Recovering scale — three routes, honestly ranked

Reconstruction is scale-free without a metric reference. Options, worst to best:

**(c) Monocular metric depth as a prior.** Run a metric depth model (Depth Anything V2 metric
Hypersim, UniDepth, Metric3D) on ~10 well-spread frames, then solve for the single global scale factor
that best aligns the SfM depths to the predicted metric depths in a robust (median-of-ratios) sense.
Typical indoor accuracy for these models is roughly ±10–20 % **[external, from the model papers'
reported δ₁/AbsRel on indoor benchmarks; I have not validated it]**. Cheap, fully automatic, never
wrong by a factor of two. **Use this as the default.**

**(b) A known object in the scene.** Detect a standard-size feature and scale to it. Interior doors
are ~0.80 × 2.00 m, standard outlets and light switches have national standards, A4/Letter paper is
exact. Doors are the best target — large, planar, high-contrast, and already something the app
detects. Error is the variance of real door widths, maybe ±8 %. **Use this to cross-check (c); if
they disagree by more than 25 %, do not silently pick one — ask.**

**(a) Ask the user.** One question, one number: *"Roughly how wide is this room?"* with a slider from
2 m to 8 m pre-set to the (c) estimate, and a live outline that resizes as they drag. A person who has
lived in a room for a year knows its width to about ±10 %, and unlike (b) and (c) their error is
*independent* of the model's error. **This is the only route that is dependable, and it takes four
seconds.** Ship it as a confirmation of (c), not as a replacement — asking for a number cold is much
harder than asking someone to nudge a plausible one.

**Recommendation:** run (c) always, run (b) when a door is found, present the result to the user as
(a) with the estimate pre-filled, and record the outcome in `DimensionalProvenance` as
`.cameraApprox` (±12 %) when the user confirmed and `.catalogue` (±20 %) when they skipped.

### 5.3 How much does a scale error actually cost the verdict?

This is worth answering precisely, because the intuition ("wrong scale ⇒ garbage") is wrong.

From `RigidBlockSolver` **[repo]**:

- Static rocking threshold = `aspectRatio = halfWidth / comHeight` **[repo, `rockingThresholdInG`]**.
  A uniform scale error cancels. **Scale-invariant.**
- Sliding threshold = `staticFriction`. **Scale-invariant.**
- Slenderness angle `α = atan(b/h)` and restitution `r = 1 − 1.5·sin²α`. **Scale-invariant.**
- Pivot radius `R = √(b² + h²)`. **Scales linearly.**
- Housner frequency parameter `p = √(3g / 4R)` **[repo]**. **Scales as `R^(−1/2)`.**
- Mass = volume × density. **Scales as the cube.**

So a uniform scale error `s`:

| Quantity | Effect of a scale error `s` | At `s` = 1.20 (20 % too big) |
|---|---|---|
| *Whether* rocking starts | none | none |
| *Whether* sliding starts | none | none |
| Rocking dynamics (`p`) | `s^(−1/2)` | −8.7 % |
| Mass | `s³` | +73 % |
| Distance to an occupant zone | `s` | +20 % |

**[derived, directly from the repo's formulas.]**

The honest summary: **a 20 % scale error does not change whether an object tips; it changes how
violently, and it badly changes the mass estimate.** For Ledge's core verdict — "is this bookcase a
hazard to the person in that bed?" — the dominant terms survive. For the *reported* numbers ("about
86 kg") they do not, and a 73 % mass error is not something to hide behind a caveat.

Therefore: the BYO path should present the verdict and suppress or heavily band the mass figure, and
`DimensionalProvenance` must carry the wider uncertainty into the risk engine's Monte Carlo bands
exactly as `camera-scan-guidance.md` §7.2 designs. **The machinery already exists; this path just
needs to use it honestly.** This is also a question the seismic/risk document should confirm rather
than take from me.

### 5.4 The flow

```
"I already have a video"
   → PHPickerViewController (videos only, no library permission needed)
   → Tier 0 container checks              (< 1 s, on device)     → reject or continue
   → Tier 1 sampled analysis              (5–15 s, on device)    → reject / warn / continue
   → "This video will give us a rough room, not a measured one."  ← the honesty screen
   → upload the original file             (§7.2)
   → server: extract frames, SfM, scale recovery
   → app: ask the user to confirm the room width  (§5.2a)
   → the rest of the pipeline
```

**Upload the original file, do not extract frames on device.** Two reasons: H.265 inter-frame coding
usually makes the original *smaller* than the extracted stills, and keeping the original preserves the
server's ability to re-extract at a different cadence when the pipeline improves. (This is the
opposite of the guided path's recommendation, and the asymmetry is deliberate: on the guided path we
have metadata the server lacks, so selection belongs on the phone; here we have nothing the server
lacks, so it belongs on the server.)

Cap it: reject files over ~600 MB or 8 minutes outright, with copy that suggests trimming.

### 5.5 The honest ceiling

**This path tops out at rung 2, and usually rung 3.** Say so, once, before the upload, in one screen
the user cannot miss and does not have to read twice:

> **A recorded video gives us a rough room**
>
> Without the phone's motion sensors we can't measure your room exactly — we can rebuild what it
> looks like, and estimate sizes to within about 15 %.
>
> For a measured room, record a new scan and we'll guide you through it. It takes about two minutes.
>
> [ Use this video anyway ]   [ Record a new scan ]

Do not bury this in the report. A user who discovers after the fact that the numbers were estimates
has been misled, and Ledge's entire proposition is that it does not do that.

---

## 6. Pre-flight validation before spending GPU money

Goal: never start a GPU job that was going to fail. Secondary goal, equally important: never *reject*
a capture that would have worked, because that is a user who walked around their bedroom for nothing.

### 6.1 Three tiers

| Tier | Where | Cost | Latency | Catches |
|---|---|---|---|---|
| **0** | Device | ~0 | < 1 s | Wrong file type, absurd duration/resolution, screen recordings, no decodable frames |
| **1** | Device | CPU/GPU for ~10 s | 5–15 s | Blur, exposure, no-parallax, no-texture, not-a-room, too-little-turning |
| **2** | Cheap CPU server | ~$0.002 | 30–90 s | Frames that will not register in SfM — the ground truth for "will reconstruction work" |

Guided captures skip Tier 1 entirely — the live guidance and `CaptureReadiness` (§2.8) already did it
better, with poses. Guided captures should still run Tier 2, because Tier 2 is nearly free and is the
last chance to catch a systematic bug in the capture package before paying for a GPU.

### 6.2 Tier 0 — container checks

| Check | Reject when |
|---|---|
| Track present | No video track |
| Duration | < 15 s or > 8 min |
| Resolution | Shorter side < 540 px |
| Frame rate | < 20 fps or > 120 fps |
| Decodable frame count | < 200 |
| Aspect ratio | Outside 1:2 … 2:1 (catches cropped/rotated exports) |
| Screen recording | `com.apple.quicktime.software` present with no `.make`/`.model`, or resolution exactly matches a known device screen size |
| Bitrate | < 1.5 Mbps for the resolution (a heavily re-compressed forward from a messaging app) |

All from `AVAsset` metadata; no decoding needed beyond a frame count.

### 6.3 Tier 1 — sampled on-device analysis

Decode at 3 fps via `VNVideoProcessor` **[SDK, header present, iOS 14+]** with a
`VNVideoProcessor.FrameRateCadence(3)`, capped at 240 sampled frames, working at 480p.

**(a) Sharpness.** Variance of the Laplacian on the luma plane (vImage convolution, or
`MPSImageLaplacian`). Report the median and the fraction of frames below `0.30 ×` the clip's 80th
percentile.

*Honest caveat:* **absolute Laplacian-variance thresholds are meaningless across scenes.** Published
values range from 12 to 500 depending on content **[external]**. A textured Persian rug and a white
wall differ by an order of magnitude with identical focus. **Always use a within-clip relative
threshold**, never an absolute one. Reject when > 40 % of frames fall below the relative floor.

**(b) Exposure.** Per frame: mean luma, fraction > 250, fraction < 8. Reject when the median mean-luma
is outside [25, 230], or when > 40 % of frames are > 25 % blown.

**(c) Parallax — the important one.** Between frames ~0.5 s apart:

1. `VNHomographicImageRegistrationRequest` **[SDK, `VNImageRegistrationRequest.h:52`]** →
   `VNImageHomographicAlignmentObservation.warpTransform`, a `matrix_float3x3`
   **[SDK, `VNObservation.h:534`]**.
2. Warp the floating frame by `H` and compute the mean absolute difference against the reference in
   the **central 70 %** of the frame (edges are where lens distortion lives).
3. A pure rotation is *exactly* described by a homography, so its residual is at the noise floor.
   Translation through a 3D scene produces depth-dependent residuals that a homography cannot absorb.
   **Low residual across the whole clip ⇒ the camera did not move ⇒ unreconstructable.**

Reject when the median residual is below the noise floor for > 70 % of the pairs.

*Honest caveats.* This is a **proxy, not a measurement**, and it is **[UNTESTED]**. It will report
"no parallax" for a genuinely translating camera in a room with no texture (nothing to disagree
about), which is why it must be gated on the texture check (d) rather than fired alone. It will also
report low residual for a camera translating while pointed at a single flat wall, which is a real
capture that is genuinely hard to reconstruct — so that false positive is arguably correct.
`VNHomographicImageRegistrationRequest` gives no inlier count, which is what one would really want.

**(d) Texture.** Fraction of 16 × 16 blocks whose gradient energy exceeds a floor. If the median is
< 20 %, the room is mostly blank walls: warn, do not reject.

**(e) Content sanity.** On 12 evenly-spaced frames:
- `ClassifyImageRequest` (Vision's taxonomy has indoor-scene labels). If fewer than 4 frames return
  any room-ish label above 0.3 → warn "This doesn't look like a room."
- `DetectFaceRectanglesRequest`. Faces in > 50 % of frames → warn "This looks like a video of a
  person." (It is also the privacy prompt: offer to drop those frames.)
- `CalculateImageAestheticsScoresRequest.isUtility` **[SDK, verified in the Swift interface]** — flags
  "utility" images such as screenshots and documents. A cheap second signal for screen recordings.

**(f) Turning.** Integrate the rotation component of the per-pair homographies to a cumulative yaw. If
the total turned angle is < 180°, warn: "It looks like you only saw part of the room."

**Cost [derived, ±3×].** The per-frame statistics are milliseconds. The ~120 homography registrations
dominate; I would budget 30–80 ms per pair at 480p **[UNTESTED guess]** → **4–10 s total**. Run it on
a background queue behind a determinate progress bar with a cancel button, and start the upload
optimistically in parallel so a pass costs no extra wall-clock time.

### 6.4 Tier 2 — the cheap-server SfM smoke test

The only honest predictor of "will reconstruction succeed" is a small reconstruction. On a cheap CPU
VM (no GPU):

1. Take 60 evenly-spaced frames at 640 px.
2. Extract features and match sequentially (+ a few loop candidates).
3. Run incremental SfM.
4. **Gate: ≥ 80 % of the 60 frames register into a single connected model, with a mean reprojection
   error < 1.5 px, and a track length distribution that is not degenerate.**

Fails ⇒ do not allocate a GPU. Cost is seconds of CPU — call it a fifth of a cent — against a GPU job
that costs 100× that. **[judgement; the cost ratio is the argument, and it is robust to being wrong by
an order of magnitude.]**

For guided captures, replace steps 2–3 with a triangulation-only pass using the *supplied* poses:
triangulate the matched features at the known poses and check the reprojection error. If the supplied
poses are wrong (a convention bug — see §4.3), this catches it in seconds instead of producing a
plausible-looking but wrong splat ten minutes later. **This test is worth building for that reason
alone.**

### 6.5 The decision table, and what we say

Three outcomes only. Never a numeric score, never a "quality: 62 %".

| Verdict | When | UI |
|---|---|---|
| **Accept** | All gates pass | Proceed silently |
| **Warn** | 1–2 soft gates fail (texture, turning, aesthetics, mild blur) | One sentence + "Use it anyway" / "Record a new one" |
| **Reject** | Any hard gate fails (Tier 0, no-parallax, > 40 % blurry, exposure) | Named reason + the fix + an alternative |

Copy, one string per reason:

| Reason | Copy |
|---|---|
| Too short | "That clip is too short. We need about a minute of walking around the room." |
| Too long | "That's a long video. Trim it to a couple of minutes of the room and try again." |
| Too small | "That video is too low-resolution to rebuild from. 1080p or better works best." |
| Screen recording | "That looks like a screen recording. We need a video you filmed of the room itself." |
| No parallax | "It looks like the camera stayed in one spot. We need you to walk around — that's how we work out depth." |
| Too blurry | "Most of that video is blurry. A slower walk, with the lights on, comes out much sharper." |
| Too dark | "That room was too dark for us to see. Turn the lights on and try again." |
| Too bright / blown | "There's a lot of glare in that video. Try again with the blinds part-closed." |
| Not a room | "We couldn't find a room in that video. Ledge scans the inside of a room you're standing in." |
| A person | "That looks like a video of a person rather than a room." |
| Only part of the room | "It looks like you only saw part of the room — we'll rebuild what's there, but expect gaps." *(warn)* |
| Blank walls | "Those walls are pretty bare, which makes them hard to rebuild. We'll do our best." *(warn)* |

Every reject offers **"Record a new scan"** as the primary action, because the guided path is strictly
better and this is the best moment to say so.

### 6.6 What this will get wrong, and the harness that would tell us

**Known blind spots.** Rolling-shutter/EIS warping (invisible to all of the above). Mid-clip lens
switching. Mirrors. A video that passes every check and reconstructs into a lovely splat of the wrong
room because the user filmed their neighbour's living room. Textureless rooms that trip the parallax
test for the wrong reason.

**The harness.** Build a corpus of ~40 real videos before tuning a single threshold: 10 good guided
captures, 10 good handheld videos, 5 pure spins, 5 too-fast, 5 too-dark, 5 not-rooms. Run the full
reconstruction on all 40 and record which actually succeeded. Then tune Tier 1's thresholds to
maximise recall of the failures at ≤ 5 % false-reject on the successes. **Without this corpus every
number in §6.3 is a guess, and I want that stated plainly rather than discovered later.**

---

## 7. The waiting experience

### 7.1 The shape of the wait

| Stage | Duration | Visible? |
|---|---|---|
| Package + validate | 5–20 s | Yes, in-app |
| Upload (75 MB) | 30 s Wi-Fi / 60–120 s LTE **[derived]** | Yes, and backgroundable |
| Queue for a GPU | 0–3 min | The worst part — nothing is happening and it is invisible |
| Reconstruction | 3–15 min | Server-reported stages |
| Download the result | 10–60 s | |
| **Total** | **~5–20 minutes** | |

**The design problem is not the length, it is the shape.** Five minutes of a *legible* process feels
shorter than ninety seconds of a spinner. Three principles:

1. **Never hold the user hostage.** They can leave the app, lock the phone, or start something else.
   The job is a background job in the real sense.
2. **Always be showing something true.** Never a fake progress bar. `ProcessingView` already refuses
   to ship a spinner and shows the room filling in with real intermediate results **[repo,
   `ProcessingView.swift` header comment]** — that instinct is exactly right and this is where it pays
   off most.
3. **The wait must be worth something.** Give them a preliminary answer during it. §7.6.

### 7.2 Upload

**Azure Block Blob + background `URLSession`.** This combination is unusually well-matched and worth
spelling out:

- `URLSession` background uploads require a **file-backed** body **[external, Apple docs]** and cannot
  resume mid-file after a failure — they restart. Restarting a 75 MB upload on a flaky connection is a
  terrible experience.
- Azure Blob's `Put Block` / `Put Block List` API is built for exactly this: upload N independent
  blocks with client-chosen block IDs, then commit them with one small call.
- So: **split the package into ~8 MB parts and issue one background `uploadTask(with:fromFile:)` per
  part**, each to a pre-signed SAS URL with `?comp=block&blockid=…`. On completion of all parts, one
  small `?comp=blocklist` PUT commits the blob. A failed part retries alone.

Configuration:
- `URLSessionConfiguration.background(withIdentifier: "ai.ledge.capture-upload")`, one identifier for
  the app's lifetime.
- `sessionSendsLaunchEvents = true` so the app is relaunched to finish the commit.
- `isDiscretionary = false` when the user is watching; `true` only for a Wi-Fi-deferred job.
- `allowsCellularAccess` follows the toggle on the finish sheet (§3.6).
- `allowsExpensiveNetworkAccess = false` on Personal Hotspot by default.

**iOS 26 note:** `BGContinuedProcessingTask` gives user-initiated long tasks a system-provided progress
UI that survives leaving the app **[external]**. That is a good fit for the packaging + upload phase
and worth adopting where available, with the background `URLSession` as the floor.

**Idempotency.** Every part carries the `captureId` and a content hash. Re-uploading a part must be
safe, because it will happen.

### 7.3 Job status: push, not poll

- On commit, `POST /jobs` with the `captureId` → returns a `jobId`.
- The server pushes **APNs** at exactly three moments: **queued → started** (only if the queue wait
  exceeded 60 s, so we do not notify for nothing), **preview ready**, and **done** (or **failed**).
- The app polls `GET /jobs/{id}` only while it is in the foreground on the waiting screen, at 3 s, then
  backing off to 10 s. Never poll in the background.
- **Push payloads must be self-sufficient enough to render the notification.** "Your room is ready"
  with the stage name, not a silent push that requires a fetch to say anything.

### 7.4 A Live Activity

For a 5–20 minute job this is the right primitive, not a nicety. ActivityKit, started when the upload
begins, push-updated via APNs (`apns-push-type: liveactivity`) **[external]**, showing:

- Lock Screen: the hero frame, the room name, the current stage in words, a determinate bar.
- Dynamic Island compact: a small ring + the stage glyph.
- Ends with "Your room is ready" and a deep link.

Stage names the user sees — five, in plain words, never the internal pipeline names:

1. "Sending your room" (upload)
2. "Getting started" (queue — and say so honestly if the wait is long: "Busy right now — you're next")
3. "Working out where you walked" (pose/SfM)
4. "Rebuilding the room" (splat training — the long one; this is where the determinate bar earns its
   keep)
5. "Setting up the earthquake" (physics prep)

### 7.5 The progressive preview, built from things we already have

The strongest asset here is that **the phone already knows what the room looks like** before the
server says anything. The coverage grid, the plane anchors and the detected objects are all local, and
`IsometricRoomFigure` already renders exactly that kind of drawing **[repo,
`ScanFlow/IsometricRoomFigure.swift`, 560 lines]**.

So the waiting screen is not a placeholder — it is **the user's own room, drawn from on-device data,
assembling itself**, exactly as `ProcessingView` already does for the LiDAR path. Then, as server
stages complete, it upgrades in place:

| Stage | What replaces what |
|---|---|
| Local, immediate | The isometric drawing from planes + coverage + detected objects |
| Poses solved (~1 min) | A thin camera-path ribbon traced through the drawing — "here's where you walked" |
| Coarse geometry (~2–4 min) | The wireframe room snaps to the server's geometry |
| Splat ready (~5–15 min) | Cross-fade to the real thing |

Each transition is a small visible improvement, which is the mechanism that makes a long wait feel
like progress rather than like a queue. **[judgement]**

### 7.6 The provisional verdict — the best idea in this section

Ledge's entire on-device pipeline already runs without the cloud: catalogue priors, mass estimation,
the rigid-block solver, the risk engine, the advice generator. `ProcessingView` is explicit that the
cloud pass is a bonus that can fail silently **[repo, header comment]**.

**So run the whole thing locally, from the plane anchors and the detected objects, while the server
works.** By the time the upload finishes, the user has:

> **Three things worth checking**
> — while we finish building your room
>
> • The tall bookcase next to the bed isn't anchored
> • The TV is close to the edge of the unit
> • The wardrobe is taller than it is deep
>
> *These are our first impressions. The full report will be more precise.*

This is transformative for the wait. Instead of "please hold", the user gets **the thing they came
for**, immediately, with an honest promise of something better. It also completely de-risks the
cloud: if the GPU job fails, times out, or the user has no signal, they already have a real report,
and the failure is a downgrade rather than a dead end.

It costs almost nothing to build — every component exists — and it should be treated as a requirement
of the cloud architecture, not an enhancement. **[judgement, high conviction]**

### 7.7 Failure, cost and honesty

- **Job fails.** Never charge, never lose the capture. Keep the package for 7 days and offer one
  retry. Say what happened in the same vocabulary as §6.5 — "we couldn't work out where the camera
  was" beats "job 4f3a failed".
- **User has no signal for hours.** The package sits on disk with a library row: "Bedroom — waiting to
  send (78 MB)". Tapping it retries.
- **User deletes the app mid-job.** The server orphans the job on a TTL. Nothing to do client-side.
- **The result is bad.** There must be a path from the finished report back to "this doesn't look
  right" → re-scan, without the user feeling they wasted the first attempt.
- **Retention.** Say plainly on the consent sheet how long frames are kept server-side and offer
  delete-on-completion as the default. A photorealistic capture of someone's bedroom is a more
  sensitive artefact than anything Ledge has handled before, and the app's existing tone — honest
  about accuracy — should extend to being honest about data.

### 7.8 What the waiting screen says

| Moment | Copy |
|---|---|
| Packaging | "Getting your scan ready…" |
| Uploading | "Sending your room — 34 of 78 MB" |
| Upload done, queued < 60 s | "Almost there…" |
| Queued > 60 s | "Busy right now — you're in the queue. We'll ping you when it's ready." |
| Poses | "Working out where you walked" |
| Splat training | "Rebuilding the room — this is the slow part, about 6 minutes left" |
| Physics | "Setting up the earthquake" |
| Done (foreground) | "Your room's ready." |
| Done (push) | "Your room is ready — see what an earthquake does to it." |
| Failed | "We couldn't finish that one. [reason]. Your scan is saved — want to try again?" |

And, always, the escape hatch: **"You can close the app — we'll let you know."**

---

## 8. Build order

Each step is independently useful and independently testable. Nothing here requires the server to
exist until step 6.

1. **`CaptureReadiness` + the extended `ScanQualityReport` issues** (§2.8). Pure value types, no I/O,
   the repo's test culture already covers this pattern well. Tests first.
2. **The device verification list in §4.7, items 1–4.** Half a day, and it replaces a third of this
   document's guesses with measurements. *Do this before writing capture code.*
3. **The pose recorder** — `ARSessionDelegate` → `poses.jsonl` + `manifest.json` + the plane sidecar
   (§4.4, §4.5). No images yet. Verify by reconstructing the walked path and comparing to a tape
   measure.
4. **The keyframe selector + HEIC writer** (§2.5), with the blur/sharpness metrics (§2.3). Ship it
   writing to disk only; look at the frames by hand. This is where §4.7 item 5 gets answered.
5. **The guidance layers** — keyframe ticks (layer 3), blur meter (layer 4), the new cues (§3.4),
   built on the existing `CoverageGrid` and `ScanCoach`. Additive; the LiDAR path is untouched.
6. **The upload pipeline** (§7.2) against a stub endpoint that just stores the blob. Verify a
   backgrounded, airplane-moded, force-quit upload recovers.
7. **The provisional verdict** (§7.6). Independent of everything above, useful on its own, and it is
   the thing that makes a slow cloud acceptable. Arguably belongs at #1.
8. **Tier 0 + Tier 1 pre-flight** (§6.2, §6.3) and the BYO video flow (§5.4).
9. **Tier 2** (§6.4), including the pose-triangulation smoke test that catches convention bugs.
10. **Live Activity + push** (§7.3, §7.4).

The validation corpus (§6.6) should be collected in parallel with all of this, starting immediately.
It is the long pole and it is the only thing that turns the guesses in §2 and §6 into numbers.

---

## 9. What this constrains in the other documents

Things decided here that the reconstruction and infrastructure documents must honour or explicitly
override:

1. **Per-image intrinsics are mandatory** (§4.3). A shared-camera-model pipeline is subtly wrong.
2. **The pose convention is `F · C⁻¹`** (§4.3). Whoever writes the ingest must implement exactly this
   and test it with the round-trip in §4.7 item 1.
3. **Ingest accepts two shapes**, and must not collapse them (§1.4).
4. **The frame count contract is 150 minimum / 250 target / 400 cap** (§2.2). If the reconstruction
   stack needs more, the capture UX gets longer and §2 needs revisiting.
5. **Person masks and specular-region hints are supplied** and should be used, not recomputed (§4.4).
6. **Plane anchors are supplied** and are the cheapest available metric anchor and sanity check
   (§4.5). Particularly relevant if the stack is scale-ambiguous (VGGT and the feed-forward pointmap
   family are).
7. **The server must expose staged progress** with the five stage names in §7.4, and push on three
   events (§7.3).
8. **Tier 2 must run before GPU allocation** (§6.4).
9. **Open question for the seismic/risk document:** confirm §5.3's scale-sensitivity analysis, and
   decide whether the BYO path should suppress absolute mass figures entirely.
10. **Open question for the reconstruction document:** does the pipeline want a ceiling at all, or is
    §2.7's "measure the height, synthesise the plane" the right call?

---

## Sources

Internal (read this session):
- `docs/research/camera-scan-guidance.md` — coverage model, dial, phases, ladder, `DimensionalProvenance`
- `docs/research/camera-scan-arkit.md` — ARKit capability matrix, metric VIO, session configuration, intrinsics
- `docs/research/camera-scan-paper.md` — GaussianProperty evaluation
- `Ledge/Features/Scan/{ScanTypes,ScanCoach,FrameCapture}.swift`
- `Ledge/Features/ScanFlow/{ScanView,ProcessingView,IsometricRoomFigure}.swift`
- `Ledge/Core/Seismic/RigidBlockSolver.swift`

SDK headers (iPhoneOS26.4.sdk, read this session):
- `ARKit.framework/Headers/{ARCamera,ARFrame,ARSession,ARVideoFormat,ARLightEstimate,ARConfiguration}.h`
- `Vision.framework/Headers/{VNImageRegistrationRequest,VNObservation,VNVideoProcessor,VNTrackOpticalFlowRequest,VNDetectRectanglesRequest}.h`
- `Vision.framework/Modules/Vision.swiftmodule/arm64e-apple-ios.swiftinterface`

External:
- [Discover ARKit 6 — WWDC22](https://developer.apple.com/videos/play/wwdc2022/10126/) · [`recommendedVideoFormatForHighResolutionFrameCapturing`](https://developer.apple.com/documentation/arkit/arconfiguration/3930047-recommendedvideoformatforhighres)
- [ARKit 6 high-resolution frame capture issues](https://developer.apple.com/forums/thread/709811) · [capture error thread](https://developer.apple.com/forums/thread/805839)
- [ARSession and AVCaptureSession cannot coexist](https://developer.apple.com/forums/thread/81971) · [ultra-wide during ARSession](https://developer.apple.com/forums/thread/812818) · [ARKit and AVCaptureSession](https://developer.apple.com/forums/thread/95733)
- [ARKit Data Logger (pose logging reference implementation)](https://github.com/PyojinKim/ARKit-Data-Logger)
- [Recording ARKit as video (AVAssetWriter + capturedImage)](https://developer.apple.com/forums/thread/80789)
- [Downloading/uploading files in the background — Apple](https://developer.apple.com/documentation/Foundation/downloading-files-in-the-background) · [large background uploads](https://developer.apple.com/forums/thread/129040)
- [iOS 26 `BGContinuedProcessingTask`](https://dev.to/arshtechpro/wwdc-2025-ios-26-background-apis-explained-bgcontinuedprocessingtask-changes-everything-9b5)
- [COLMAP guide for 3D Gaussian Splatting](https://www.3dgsviewers.com/learn/guide/colmap) · [Gaussian splatting from video workflow](https://polyvia3d.com/guides/gaussian-splatting-from-video) · [capture & create guide](https://www.polyvia3d.com/guides/gaussian-splatting-from-photos)
- [Splat-based 3D Scene Reconstruction with Extreme Motion-blur, ICCV 2025](https://openaccess.thecvf.com/content/ICCV2025/papers/Jang_Splat-based_3D_Scene_Reconstruction_with_Extreme_Motion-blur_ICCV_2025_paper.pdf) · [Deblur-GS](https://github.com/Chaphlagical/Deblur-GS)
- [Video-Based 3D Reconstruction: photogrammetry and visual SLAM review (frame-quality rejection)](https://www.mdpi.com/2313-433X/12/3/128)
- [Laplacian-variance blur detection](https://www.geeksforgeeks.org/computer-vision/how-to-check-for-blurry-images-in-your-dataset-using-the-laplacian-method/) · [photogrammetry image quality](https://3d-voxelia.com/en/ratgeber/bildqualitaet-photogrammetrie)
- [VGGT (CVPR 2025)](https://github.com/facebookresearch/vggt)
- [iPhone video metadata / focal length absent](https://discussions.apple.com/thread/254576323) · [finding focal length and sensor height](https://developer.apple.com/forums/thread/691318)
- [Polycam capture guidance](https://learn.poly.cam/hc/en-us/articles/48565771018772-Which-Capture-Mode-Should-I-Use) · [Scaniverse scan techniques](https://www.nianticspatial.com/docs/scaniverse/techniques/)
