# Cloud scanning — the iOS seam

How a cloud reconstruction service bolts onto the shipping Ledge app without disturbing the
physics, the risk engine, the report, or the 688 passing tests.

**Audience:** an engineer in a fresh session with no memory of the conversation that produced this.
**Scope:** the client side only. The server pipeline, the Azure resources and the reconstruction
science are other documents in this folder. This one answers: *what changes in the Xcode project,
what must not, and exactly what bytes cross the boundary.*

---

## 0. Status — what is proven, what is assumed

Read this before quoting anything below.

### Proven (I read the code in this repository, at the paths given)

| Claim | Evidence |
|---|---|
| `ScannedRoom` / `ScannedObject` / `RoomSurface` / `Placement` / `Extents` are the whole downstream contract | `Ledge/Core/Model/RoomModel.swift` |
| `RoomScanning` is `@MainActor`, returns `AsyncStream<ScanEvent>`, and the stream must terminate with exactly one `.finished` or `.failed` | `Ledge/Features/Scan/RoomScanner.swift:29-50`, `ScanTypes.swift:501-523` |
| The scan pipeline's real integration point is `RawCapturedRoom` → `CapturedRoomConverter.convert` → `ConversionResult(room:quality:…)` — everything risky (floor rebasing, support resolution, centroid re-seating, confidence dropping, quality gate) lives *downstream* of `RawCapturedRoom` | `Ledge/Features/Scan/CapturedRoomConverter.swift:85-140, 296-400` |
| `RawCapturedRoom` is deliberately a *constructible* mirror of RoomPlan's `CapturedRoom`, built so the conversion can be tested without LiDAR | `ScanTypes.swift:4-18, 114-146` |
| Object categories key off exactly 16 RoomPlan strings plus a `default → .unknown` | `Ledge/Core/Physics/ObjectCatalog.swift:542-565`; the producer side is `CapturedRoomConverter.swift:688-712` |
| Rooms persist as `.ledgeroom` **directory** packages with `room.json` (a `RoomEnvelope` with its own `version`), plus fixed-name assets; `currentSchemaVersion == 1`, migrations dictionary is empty | `Ledge/Core/Store/RoomStore.swift:49-69, 176-234, 196-205` |
| `ScannedRoom.usdzFileName` / `.thumbnailFileName` are vestigial — `RoomStore` addresses assets by fixed path, not by these fields | `RoomStore.swift:222-233`; only test usage is `Tests/StoreTests.swift:60` |
| `RoomSummary` is never written to disk — it is built on demand and cached in memory | `RoomStore.swift:316-346`; no encode site exists |
| The two-track rule is enforced by `DisplayContract` (Track A → stage, never the reverse) and by the 0.35 hard cap on corrective assist, clamped in `init` | `Ledge/Features/Simulate/Engine/DisplayContract.swift:60, 92-95` |
| Excitation is `F = −m·a_g(t)` applied per **physics** step from `PhysicsSimulationEvents.WillSimulate`; floor and walls are `.static` and never move | `EarthquakeSimulator.swift:49-59, 188-198, 306-374` |
| `EarthquakeSimulator.observe()` measures displacement as `entity.position(relativeTo: nil) − runtime.startPosition`, where `startPosition` was captured as the **local** `entity.position` | `EarthquakeSimulator.swift:113, 428` — this is why §5.4 forbids translating any ancestor of the bodies |
| `Route`, `SheetRoute`, `CoverRoute` have exhaustiveness tests that fail when a case is added without updating `allDestinations` / `allSheets` / `allCovers` | `Ledge/App/Router.swift:142-150, 196-198, 227`; `Tests/ShellTests.swift:152-202` |
| `AppState.apply(_ event: ScanEvent)` switches exhaustively over `ScanEvent` | `Ledge/App/AppState.swift:326-347` |
| A cloud consent flag and its consent timestamp already exist and are already used for the vision pass | `Ledge/Core/Store/Settings.swift:79-84, 186-199` |
| 688 test functions across 20 files | `grep -rn "func test" Tests/ \| wc -l` = 688 |
| An on-device, LiDAR-free camera-scan architecture already exists as a decided spec and a large body of written-but-not-integrated code | `docs/CAMERA-SCAN.md`; `docs/handoff/wip-camera-scan/` (Coverage, Objects, Reconstruction, Session — 26 files, not in the app target) |

### Assumed / inferred (not measured, not tested by me)

- **Every number about Gaussian-splat rendering on iPhone** — gaussian counts, memory, frame rates,
  file sizes, sort costs. These are order-of-magnitude estimates from published figures, not
  measurements on a device. §5 marks each one.
- **That RealityKit still has no first-party Gaussian-splat primitive.** As of my knowledge cutoff
  (May 2026) I am not aware of one on iOS. *This is the single assumption most likely to be stale
  and most consequential — check the current SDK before writing a line of §5.* If Apple ships one,
  §5.2 option (c) collapses into "use the Apple thing" and this document's §5 is obsolete.
- **Third-party library facts** (MetalSplatter, Niantic SPZ, SOGS) are recalled from reading, not
  from having built against them. Versions, licences and capabilities must be re-verified.
- **Round-trip latency, queue behaviour and cost** — none of that is client-side and none of it is
  measured here.
- **The dimensional accuracy of a cloud reconstruction.** Unknown. §7.3 says so out loud and
  refuses to publish a tighter uncertainty than the on-device path until it is measured.

### Not tested

Nothing in this document was executed. No code was written, no build was run, no device was
touched. Every "this compiles" style claim below is a reading of existing code, not a compile.

### Confidence

| Section | Confidence | Why |
|---|---|---|
| §2 the seam (job model, not `RoomScanning`) | **High** | Follows directly from proven properties of `RoomScanning` and `ScanDraft` |
| §4 payload schema and field mapping | **High** | Derived line-by-line from `CapturedRoomConverter` |
| §6 what must not change | **High** | Enumerated from the code and its tests |
| §3 screens / job lifecycle | **Medium-high** | Design judgement, but constrained by the existing `Router`/`AppState` shape |
| §7 coexistence and honest labelling | **Medium** | Depends on accuracy numbers nobody has yet |
| §5 splat rendering | **Low-medium** | Rests on the stale-SDK assumption above and on unmeasured performance |

---

## 1. The one-paragraph answer

A cloud scan is **not** a `RoomScanning` implementation. It is a **persisted job**. The phone
records a video plus metrically-scaled ARKit poses into a capture bundle on disk, hands that bundle
to a background `URLSession`, and forgets about it; a `CloudScanJob` document on disk carries the
state machine (`capturing → pendingUpload → uploading → queued → processing → downloading → ready |
failed`) across app launches. When the job reaches `ready` the client downloads a **versioned
reconstruction bundle** whose geometry is expressed in RoomPlan's exact conventions, decodes it into
the existing `RawCapturedRoom` value type, and runs it through the existing, already-tested
`CapturedRoomConverter.convert`. From that instant onwards the room is indistinguishable from a
RoomPlan room and every existing screen, the physics, the risk engine and the report work unchanged.
The photorealistic Gaussian splat rides along as an **asset in the `.ledgeroom` package** and is
purely a skin: it is slaved to the RealityKit bodies that the analytic solver already governs, it
has no authority over anything, and a device that cannot render it falls back to today's boxes.

---

## 2. The seam

### 2.1 Why not a `RoomScanning` implementation

`RoomScanning` (`Ledge/Features/Scan/RoomScanner.swift:29`) is a good protocol for what it is: a
live, main-actor, in-memory capture session whose event stream ends with a complete `ScanResult`.
It is the wrong shape for a cloud job on four counts, each of which is a property of the existing
code and not a matter of taste:

1. **Lifetime.** The stream and its `AsyncStream.Continuation` live in a `@MainActor` class held by
   a view. `AppState.draft` (`AppState.swift:37-106`) is in-memory only. A job that takes three
   minutes must survive the app being backgrounded and jetsammed; a draft cannot.
2. **Terminality.** The protocol contract says the stream terminates with exactly one `.finished` or
   `.failed`. A cloud job can be *retried*, can be *resumed*, can go `queued → processing → queued`
   if a worker dies, and can be abandoned by the user and picked up later. Those are not stream
   events, they are document states.
3. **Cardinality.** A user can plausibly have two rooms in flight. `RoomScanning` is one-at-a-time
   by construction (`isScanning`, one continuation).
4. **The event vocabulary does not fit.** `ScanEvent` (`ScanTypes.swift:501`) has no case for
   "uploading 42 %", "queued behind 3 jobs", "server stage 2 of 5". Adding cases breaks
   `AppState.apply` (`AppState.swift:326`), which switches exhaustively — and `docs/CAMERA-SCAN.md`
   §0 row 9 already committed to "no new `ScanEvent` case". Keep that commitment.

### 2.2 What it is instead — three pieces

```
┌─ ON DEVICE, LIVE (seconds) ──────────────────────────────────────────┐
│  RoomCapturing (NEW protocol, sibling of RoomScanning)               │
│    • camera preview + coaching + coverage HUD                        │
│    • records H.264/HEVC video + ARKit pose log + intrinsics          │
│    • emits CaptureEvent (NEW enum, does not touch ScanEvent)         │
│    • terminates by writing a CaptureBundle to disk                   │
└──────────────────────────────┬───────────────────────────────────────┘
                               │ CaptureBundle (directory on disk)
┌──────────────────────────────▼───────────────────────────────────────┐
│  CloudScanService (NEW actor) + CloudScanJob (NEW Codable document)  │
│    • background URLSession upload, resumable                         │
│    • poll / push for status                                          │
│    • background URLSession download of the reconstruction bundle     │
│    • survives app termination; rehydrated at launch from disk        │
└──────────────────────────────┬───────────────────────────────────────┘
                               │ ReconstructionBundle (§4)
┌──────────────────────────────▼───────────────────────────────────────┐
│  CloudRoomImporter (NEW, pure, fully testable, no network)           │
│    manifest.json + room.json  ──►  RawCapturedRoom                   │
│                               ──►  CapturedRoomConverter.convert     │  ← EXISTING, UNCHANGED
│                               ──►  ConversionResult                  │
│                               ──►  ScanResult                        │  ← EXISTING TYPE
│    scene/*.spz + crops/*.jpg  ──►  .ledgeroom package assets         │
└──────────────────────────────┬───────────────────────────────────────┘
                               │ ScanResult
                    ┌──────────▼──────────┐
                    │ EXISTING FLOW       │
                    │ S-10 review gate    │  ← unchanged
                    │ S-11 processing     │  ← unchanged
                    │ S-12…S-15 stage     │  ← unchanged except the splat skin (§5)
                    └─────────────────────┘
```

The load-bearing decision is the third box. **The cloud's output is converted into a `ScanResult`,
which is the type the RoomPlan scanner already produces** (`ScanTypes.swift:385`). Everything after
that point — the quality gate, the object-understanding pipeline, the mass estimator, the physics,
the risk engine, the report, the share card — is reached by an already-tested route and does not
learn that a server exists.

### 2.3 New types, and where they live

All of this is **additive**. New files, new directory, no edits to existing scan files.

```
Ledge/Features/CloudScan/
├── Capture/
│   ├── RoomCapturing.swift          protocol + CaptureEvent + CaptureError
│   ├── CaptureBundle.swift          on-disk layout + Codable metadata
│   ├── VideoRoomCapturer.swift      AVAssetWriter + ARSession pose log (live)
│   ├── ReplayCapturer.swift         Simulator/preview stand-in, ships a fixture bundle
│   └── VideoImportCapturer.swift    "use a video I already have" (PHPicker)
├── Job/
│   ├── CloudScanJob.swift           the Codable state document
│   ├── CloudScanStore.swift         actor; job persistence, mirrors RoomStore's discipline
│   ├── CloudScanService.swift       actor; background URLSession, upload/poll/download
│   └── CloudScanCoordinator.swift   @MainActor @Observable; what the UI binds to
├── Import/
│   ├── ReconstructionManifest.swift  Codable DTOs for §4
│   ├── ReconstructionValidator.swift the §4.5 checks; rejects, never half-imports
│   └── CloudRoomImporter.swift       DTO → RawCapturedRoom → ScanResult
└── UI/
    ├── CloudCaptureView.swift        S-22
    ├── CloudJobView.swift            S-23
    └── PendingRoomRow.swift          the S-06 addition
```

`Ledge/Features/Splat/` (§5) is a separate, independently-shippable module.

### 2.4 Reuse the ARKit work that already exists

`docs/handoff/wip-camera-scan/` contains a large, carefully-written body of code that was built for
an *on-device* LiDAR-free scanner. Most of its capture half is exactly what the cloud path needs,
verbatim:

| File | Use in the cloud path |
|---|---|
| `Session/CameraScanPorts.swift` | `CameraScanPose` is already the right value type for the pose log — metric, gravity-aligned, with intrinsics, tracking quality and sharpness. Serialise it directly. |
| `Session/KeyframeSelector.swift` | Chooses which frames are worth keeping. This is precisely the "which frames do we upload" problem. |
| `Coverage/*` | The coverage grid and its HUD are the honest answer to "have you walked enough of the room" — and the cloud needs *more* coverage than the on-device path, not less. |
| `Session/TrackingMonitor.swift`, `ThermalGovernor.swift`, `DegradationLadder.swift` | Same job, unchanged: a capture that overheats or loses tracking produces an unusable upload, and it is much better to say so before spending a GPU minute. |
| `Session/CameraScanCoaching.swift`, `TrajectoryTracker.swift` | Coaching copy and trajectory quality. |

The *reconstruction* half (`Reconstruction/`, `Objects/`) is the part the cloud replaces. Do not
delete it — §7.2 gives it a job.

**The established fact that makes the whole cloud design work** (`docs/research/camera-scan-arkit.md`,
and restated in `CAMERA-SCAN.md` §0 row 4): **ARKit VIO pose is metric on a non-LiDAR iPhone**,
because scale comes from the accelerometer. The phone therefore ships metrically-scaled camera
poses alongside the video, which removes the hardest problem in monocular reconstruction — the
server never has to guess scale, it has to *honour* one. State this explicitly in the upload
contract (§3.2) so a server author cannot accidentally re-solve scale and drift off the phone's.

---

## 3. The job lifecycle, and the screens it needs

### 3.1 The state machine

```swift
enum CloudScanState: Codable, Hashable, Sendable {
    case capturing                                  // camera is live; bundle incomplete
    case pendingUpload                              // bundle on disk, waiting for wifi/consent
    case uploading(fraction: Double)
    case queued(position: Int?, etaSeconds: Double?)
    case processing(stage: String, fraction: Double) // stage is a server-supplied display string
    case downloading(fraction: Double)
    case importing                                  // local, sub-second
    case ready(roomID: UUID?)                       // reconstruction on disk, awaiting S-10
    case failed(CloudScanFailure)
    case cancelled
}
```

Rules, each of which exists because of something in the current code:

- **`processing.stage` is a display string chosen by the server, not an enum.** An enum here would
  freeze the client to one server pipeline; the pipeline will change more often than the app ships.
  The client renders it as-is and shows the fraction. (If you want machine-readable stages, add a
  parallel `stageCode: String` and treat unknown codes as opaque.)
- **`ready` does not auto-import.** It parks. The user reviews at S-10 like everyone else, because
  the quality gate is the app's honesty mechanism and skipping it for cloud rooms would be a lie of
  omission.
- **`failed` carries a `CloudScanFailure` with user-facing copy**, matching the pattern `ScanError`
  already sets (`ScanTypes.swift:437-495`: every case has a `title` and an actionable `message`).
  Do **not** add cases to `ScanError` — `Tests/ScanTests.swift:665` enumerates it and `ScanView`
  renders it; a separate type keeps the LiDAR path's tests untouched.

`CloudScanFailure` cases, with the copy obligation:

| Case | Recoverable | Copy obligation |
|---|---|---|
| `captureTooShort` | yes, re-capture | say how long is enough, in seconds |
| `captureTooBlurry` / `trackingLost` | yes, re-capture | say what to do differently |
| `uploadFailed(underlying)` | yes, retry | never show a URLError code |
| `serverRejected(reason)` | no | the server's own human-readable reason, verbatim |
| `reconstructionFailed(reason)` | yes, re-capture | must distinguish "your video" from "our server" |
| `malformedReconstruction` | no, this is our bug | apologise, offer to send diagnostics, keep the bundle |
| `quotaExceeded` | no | say when it resets |
| `expired` | no | server-side retention elapsed before download |
| `cancelled` | — | silent |

### 3.2 What gets uploaded

```
capture-<id>/
├── capture.json          manifest: schema, version, device, ARKit config, consent stamp
├── video.mov             HEVC, 1920×1440 or 1920×1080, 30 fps, ~60–120 s
├── poses.jsonl           one JSON object per frame, time-aligned to video PTS
└── frames/NNNN.jpg       optional: the KeyframeSelector's picks, full quality
```

`poses.jsonl`, one line per sample (this is the `CameraScanPose` field set, serialised):

```json
{"t":12.3667,"T":[16 floats, column-major, camera→world, metres],
 "K":[9 floats, column-major intrinsics],"w":1920,"h":1440,
 "q":1.0,"sharp":0.87,"lux":210}
```

`capture.json` must declare, in machine-readable form, the two things a server can get wrong:

```json
{ "schema":"ai.skarmy.ledge.capture", "version":1,
  "captureId":"…", "createdAt":"…",
  "device":{"model":"iPhone15,2","os":"18.4","hasLiDAR":false},
  "frame":{"unit":"m","up":"+Y","handedness":"right","gravityAligned":true,
           "cameraLooksDown":"-Z","scaleSource":"arkit-vio"},
  "scaleIsAuthoritative":true,
  "video":{"fps":30,"width":1920,"height":1440,"codec":"hevc","durationS":94.2},
  "coverage":{"azimuthFraction":0.86,"loopClosed":true,"walkedAreaM2":13.1},
  "consent":{"uploadAcceptedAt":"…","policyVersion":3}
}
```

`"scaleIsAuthoritative": true` is not decoration. It is the instruction that the server's
reconstruction must be **rigidly aligned to the supplied poses**, not scale-solved independently. If
the server ever needs to disagree it must say so in the reconstruction manifest with a
`scaleCorrection` factor and a reason, and the client must surface that as a quality warning — a
silent scale change would move every mass, every slenderness ratio and every risk band.

**Privacy.** This is a genuinely bigger ask than the existing cloud vision pass, which sends small
object crops. A video of someone's bedroom is the most sensitive thing this app will ever handle.
Consequences for the client:

- A **separate** consent flag from `cloudIdentificationEnabled` (`Settings.swift:79`). Reusing it
  would silently widen a consent the user already gave for something much smaller. Add
  `cloudReconstructionEnabled` + `cloudReconstructionConsentAt` following the exact pattern at
  `Settings.swift:186-199`.
- Consent copy must state retention: how long the video lives on the server, and that deleting the
  room deletes the job.
- The capture bundle is deleted from the device as soon as the upload is acknowledged, and the job
  keeps only the manifest.
- S-05's current copy — "Frames are processed on your iPhone. Nothing is recorded or uploaded."
  (SPEC §1.4 S-05) — **becomes false** for this path and must be rewritten or branched. Flagging
  this explicitly because it is the kind of thing that ships wrong.

### 3.3 Screens

Two new routes, one new sheet, one addition to S-06.

| ID | Screen | Presentation | Route |
|---|---|---|---|
| **S-22** | Cloud capture — video + coaching + coverage | full screen, camera, immersive | `Route.cloudCapture` |
| **S-23** | Room being built — job status, cancel, retry | pushed, non-immersive | `Route.cloudJob(jobID: UUID)` |
| **S-06+** | Library gains a "Being built" section above "Your rooms" | — | — |
| **S-21b** | Import an existing video | sheet (PHPicker) | `SheetRoute.importVideo` |

Router work, and the tests it will break until you do it (`Tests/ShellTests.swift:152-202`):

- add the cases to `Route` / `SheetRoute`
- add them to `Route.allDestinations` and `SheetRoute.allSheets`
- fill in `name`, `specScreen`, `title`, `isImmersive` for each (the switches are exhaustive, so the
  compiler will find them all)
- add intents to `Router`: `startCloudCapture()`, `openCloudJob(_:)`, `importVideo()`
- `startScan(deviceCanScan:)` (`Router.swift:385`) currently routes non-LiDAR users to `.demoRooms`.
  §7 replaces that decision.

`CoverRoute` is asserted against a hard-coded set (`ShellTests.swift:201`); do not add a cover.

**S-23 is not a modal spinner, and this is the point of the whole design.** The user taps "Done" at
the end of S-22, sees a confirmation, and is returned to the **library**, where their room appears
immediately as a pending row with a progress bar. They can close the app. A local notification fires
when the job is ready. Tapping the pending row opens S-23; tapping a `ready` row goes straight to
S-10. Anything else — a full-screen "please wait 4 minutes" — is a worse product and will be
abandoned by users on the third scan.

### 3.4 Background execution, honestly

- Upload and download use `URLSessionConfiguration.background`, so they continue and complete after
  the app is suspended or killed, and the app is relaunched into the background to handle
  completion. This is the only mechanism that genuinely survives termination.
- Status polling between upload and download does **not** get the same guarantee.
  `BGAppRefreshTask` runs when iOS feels like it, which may be never. Do not design as if it is a
  timer.
- Therefore: the server should send a **push notification** on completion (silent push +
  user-visible fallback), and the client should treat polling as best-effort. On every foreground,
  reconcile every non-terminal job against the server. This is the honest architecture; anything
  that promises "you'll be notified in exactly N minutes" is not.
- If push is out of scope for v1, say so in the copy: "We'll check when you next open Ledge."

### 3.5 What the coordinator looks like from the UI

```swift
@MainActor @Observable
final class CloudScanCoordinator {
    private(set) var jobs: [CloudScanJob]          // newest first, non-terminal first
    func begin(draft: ScanDraft) -> CloudScanJob.ID // from S-07's answers
    func attach(bundle: CaptureBundle, to id: CloudScanJob.ID)
    func retry(_ id: CloudScanJob.ID)
    func cancel(_ id: CloudScanJob.ID)
    func importReady(_ id: CloudScanJob.ID) async throws -> ScanResult
    func reconcileAll() async               // call on foreground and on launch
}
```

It is added to `LedgeEnvironment` (`CompositionRoot.swift:271-331`) as one more stored property and
constructed in `CompositionRoot.live()`. `LedgeEnvironment.makePreview` gets a stubbed one backed
by a fixture bundle, so every `#Preview` and every screen test keeps working offline — this is the
same discipline the file already applies to `scannerFactory`.

`ScanDraft` (`AppState.swift:37`) is reused unchanged for the cloud path's name/kind/building
answers from S-07. When a job reaches `ready` and the user opens it, the coordinator produces a
`ScanResult` and the existing `AppState.updateDraft { $0.result = … }` path takes over. **No new
field on `ScanDraft` is required.**

---

## 4. What comes back — the reconstruction bundle, v1

### 4.1 Shape

A single archive (or a set of signed URLs; the client should handle both, but prefer one archive
for atomicity):

```
reconstruction-<jobId>/
├── manifest.json                 ← the versioned index; read this first, trust nothing else until it validates
├── room.json                     ← geometry, in RoomPlan conventions → RawCapturedRoom
├── scene/
│   ├── scene.spz                 ← static shell: walls, floor, ceiling, fixtures. Movable furniture REMOVED.
│   └── objects/<objectId>.spz    ← one splat cluster per movable object, in room space, one file each
├── crops/<objectId>.jpg          ← best view of each object, for Core/Understanding (§4.6)
├── thumbnail.heic                ← a rendered hero view of the room
└── diagnostics.json              ← optional; never parsed for behaviour, only shown in a debug screen
```

### 4.2 `manifest.json`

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
    "scaleSource": "arkit-vio",
    "scaleCorrection": 1.0,
    "scaleCorrectionReason": null
  },

  "geometry": { "path": "room.json", "sha256": "…" },

  "splat": {
    "format": "spz/2",
    "shDegree": 1,
    "static": { "path": "scene/scene.spz", "gaussians": 486210, "bytes": 21884112, "sha256": "…" },
    "splatToRoom": [16 floats, column-major],
    "clusters": [
      { "objectId": "…", "path": "scene/objects/….spz", "gaussians": 38400,
        "bytes": 1740221, "sha256": "…",
        "centroid": [1.24, 0.88, -2.05], "extents": [0.82, 1.90, 0.34] }
    ]
  },

  "crops": [ { "objectId": "…", "path": "crops/….jpg", "sha256": "…" } ],
  "thumbnail": { "path": "thumbnail.heic", "sha256": "…" },

  "metrics": {
    "framesUsed": 214, "reconstructionSeconds": 187.4,
    "poseAlignmentRmsM": 0.019,
    "coverageFraction": 0.86,
    "estimatedRoomDimensionErrorPct": 5.0,
    "estimatedObjectDimensionErrorPct": 11.0
  },

  "warnings": [
    { "code": "wall_low_coverage", "severity": "warn",
      "surfaceId": "…", "message": "One wall was only partly visible." }
  ]
}
```

Rules the client enforces:

- Unknown `version` **greater** than the client's → refuse with "Update Ledge to open this room",
  exactly mirroring `RoomStoreError.schemaTooNew` (`RoomStore.swift:27-29`).
- Unknown *fields* are ignored. Unknown `warnings[].code` renders the `message` and nothing else.
  This is what lets the server evolve without a client release.
- Every asset is checksummed. A checksum mismatch is `malformedReconstruction`, not a partial
  import.
- `splat` may be **absent entirely**. A reconstruction with geometry and no splat is valid and
  useful, and the client must handle it as the normal case, not as an error (§5.5).

### 4.3 `room.json` — the geometry, in RoomPlan's conventions

This is the most important interface in the whole project, and the rule is one sentence:

> **The server's job is to fill `RawCapturedRoom` honestly. Nothing downstream of `RawCapturedRoom`
> changes.**

(That is the same architectural constraint `docs/CAMERA-SCAN.md` §2.1 imposed on the on-device path,
for the same reason: `CapturedRoomConverter` is where every axis convention, floor rebasing, parent
resolution, category refinement, confidence dropping and quality computation already lives and is
already tested.)

```json
{
  "identifier": "b0f1…",
  "walls":    [ Surface, … ],
  "doors":    [ Surface, … ],
  "windows":  [ Surface, … ],
  "openings": [ Surface, … ],
  "floors":   [ Surface, … ],
  "objects":  [ Object,  … ]
}
```

`Surface`:

```json
{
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
```

`Object`:

```json
{
  "identifier": "uuid",
  "category": "storage|refrigerator|stove|bed|sink|washerDryer|toilet|bathtub|oven|dishwasher|table|sofa|chair|fireplace|television|stairs|unknown",
  "confidence": "high|medium|low",
  "transform": [16 floats, COLUMN-major],
  "dimensions": [width, height, depth],
  "parentIdentifier": null
}
```

The conventions, spelled out because getting any one of them wrong is silent and catastrophic
(each is stated in `CapturedRoomConverter.swift:8-33` as a property of RoomPlan that the converter
depends on):

1. **Column-major, 16 floats**: `[c0.x,c0.y,c0.z,c0.w, c1.x,…, c3.x,c3.y,c3.z,c3.w]`, matching
   `simd_float4x4(SIMD4, SIMD4, SIMD4, SIMD4)`.
2. **Transforms are centred.** `columns.3` is the bounding-box **centroid**, not a corner and not
   the base. Off-by-half-height here silently doubles every object's centre-of-mass height and
   therefore every slenderness ratio and every risk band.
3. **Transforms are orthonormal with no scale.** Size lives only in `dimensions`.
4. **`dimensions` are full extents**, not half-extents: `x = width, y = height, z = depth`, metres.
5. **Vertical planes** (wall/door/window/opening): local +X is width **in the world XZ plane**,
   local +Y is world up, local +Z is the normal, and `dimensions.z ≈ 0`. The converter substitutes a
   nominal 1 cm thickness (`Options.nominalSurfaceThickness`); do not send a made-up thickness.
6. **Floors use a rotated local frame**: local +Z is the **vertical** normal, local +X and +Y span
   the floor plane. So a floor's `dimensions.y` is a *horizontal* extent. The converter relies on
   this (`CapturedRoomConverter.swift:216-224`); sending a floor in the wall convention produces a
   two-metre-thick floor.
7. **Y-up, right-handed, metres, gravity-aligned.** Yaw is the only rotation that carries
   information for objects.
8. **The origin can be anywhere.** The converter rebases the floor plane to `y = 0` and centres the
   footprint on the origin itself (`origin(of:options:)`, `CapturedRoomConverter.swift:158-201`).
   Do not pre-rebase — but *do* tell us where the origin is, because the splat has to be in the
   **same** frame (§4.4).
9. **`parentIdentifier` is a semantic association, not a support relation.** The converter checks
   support geometrically and will override you (`supportHost`, `CapturedRoomConverter.swift:405+`).
   Send the association if you have it; it is a hint, not an instruction.
10. **`category` must be one of the 16 strings** at `ObjectCatalog.swift:543-563` (plus `unknown`).
    Anything else silently becomes `.unknown`, which is a real object with a generic mass prior —
    worse than a typo, because it looks like it worked. The server's own taxonomy must be mapped
    into this vocabulary server-side, and the mapping must be in the pipeline's version notes.
11. **`confidence` is the three-valued RoomPlan scale**, which the converter turns into
    1.0 / 0.7 / 0.3 (`ScanTypes.swift:26-33`) and then uses as a **drop threshold at 0.5**
    (`Options.minimumObjectConfidence`). So `low` means "this object will be deleted". Use it
    deliberately: a spurious object gets a mass, a risk band and a place in the ranked list, and it
    teaches the user the app is guessing.
12. **`completedEdgeCount`** (0…4) drives the wall-completeness quality gate — the converter fails
    the scan if fewer than 80 % of walls report 4 (`CapturedRoomConverter.swift:565`). A server that
    always sends 4 disables a safety check; a server that always sends 0 fails every scan. Send the
    honest number, defined as "how many of this wall's four edges were actually observed".
13. **`polygonCorners`** are in the element's **local** frame and are used for the floor-area
    calculation, which matters for L-shaped rooms (`CapturedRoomConverter.swift:584-602`). Send them
    for floors at minimum.

### 4.4 The splat's frame

The splat and the geometry **must be in the same coordinate frame** — the pre-rebase frame declared
in `manifest.frame`. `splatToRoom` exists as an escape hatch for a pipeline whose splat trainer has
its own convention (many do: −Y up, or a COLMAP frame); if it is not identity, the client applies it
once at load.

The client must then apply the **same rebasing** the converter applied to the geometry, or the
photoreal room will sit 1.4 m below the physics room. `CapturedRoomConverter.Origin` is
`internal` but its computation is exposed via `CapturedRoomConverter.origin(of:options:)`, which
`RoomPlanScanner` already calls for exactly this reason (`RoomScanner.swift:577`). Use the same
call, bake the translation into `splatToRoom` at import time, and store the *baked* transform in the
package so nothing has to recompute it later. **Write a test for this**: a fixture room whose floor
is at y = −1.4 must produce a splat transform that puts the splat floor at y = 0.

### 4.5 Validation before import

`ReconstructionValidator` rejects the whole bundle rather than importing a broken room. Checks:

- manifest `schema` matches, `version ≤ client max`
- every asset present, size matches, sha256 matches
- ≥ 1 floor; ≥ 3 walls (fewer is allowed but will fail the quality gate as `.roomShape`, which is
  the correct behaviour, not an import error)
- every `transform` orthonormal to 1e-3 and free of scale
- vertical planes: `|columns.1 − (0,1,0)| < 1e-2`, `dimensions.z < 0.05`
- floors: `|columns.2 − (0,1,0)| < 1e-2`
- objects: `columns.1 ≈ +Y`; all dimensions finite and > 0
- all identifiers unique across the whole document; every `parentIdentifier` resolves
- every `category` in the allowed set (unknown → warn, coerce to `"unknown"`, do not fail)
- every `splat.clusters[].objectId` resolves to an object in `room.json` (a cluster for a
  non-existent object is a pipeline bug and must fail loudly)
- `scaleCorrection` within [0.9, 1.1] unless `scaleCorrectionReason` is present

This validator is a pure function over decoded values and should have the densest unit tests of
anything in this work package, including a corpus of deliberately-corrupt fixtures. It is the only
thing standing between a server regression and a physics engine confidently reporting nonsense.

### 4.6 Field-by-field map onto `ScannedRoom`

The client does **not** construct `ScannedRoom` directly. It constructs `RawCapturedRoom` and calls
the existing converter. This table therefore has three columns: what the server sends, what it
becomes in `RawCapturedRoom`, and what the *existing, unchanged* converter then does with it.

| `room.json` | `RawCapturedRoom` | What `CapturedRoomConverter` produces |
|---|---|---|
| `identifier` | `.identifier` | `ScannedRoom.id = ScanIdentity.derive(identifier, salt:"room")` — deterministic, so re-importing the same bundle yields the same room id |
| `walls[]` etc. | `.walls/.doors/.windows/.openings/.floors` (kept disjoint) | one `RoomSurface` each |
| `Surface.identifier` | `RawSurface.identifier` | `RoomSurface.id = derive(…, salt:"surface")` |
| `Surface.kind` | `RawSurface.kind` (`RoomSurface.Kind`) | `RoomSurface.kind` verbatim |
| `Surface.transform` | `RawSurface.transform` | `placement.centre` = translation, **rebased**; `placement.yaw` = `atan2(c0.z, c0.x)` |
| `Surface.dimensions` | `RawSurface.dimensions` | `Extents`; floors/ceilings map `(x, nominal, y)`, vertical planes map `(x, y, max(z, nominal))` |
| `Surface.isOpen` | `RawSurface.isOpen` | `RoomSurface.isOpen` |
| `Surface.confidence` | `RawSurface.confidence` | `RoomSurface.confidence` = 1.0 / 0.7 / 0.3. **Surfaces are never dropped by confidence** |
| `Surface.completedEdgeCount` | `RawSurface.completedEdgeCount` | `ScanQualityReport.completeWallFraction` → `.wallCompleteness` issue |
| `Surface.polygonCorners` | `RawSurface.polygonCorners` | `ScanQualityReport.floorArea` (shoelace) → `.roomShape` issue |
| `objects[]` | `.objects` | `[ScannedObject]` |
| `Object.identifier` | `RawObject.identifier` | `ScannedObject.id = derive(…, salt:"object")`, plus `sourceIdentifiers` / `objectIDsBySource` maps for crop re-keying |
| `Object.category` | `RawObject.category` | `ObjectType` via `candidates(forRoomPlanCategory:)` + geometry prior; recorded in `IdentificationProvenance.scannerCategory` |
| `Object.confidence` | `RawObject.confidence` | `IdentificationProvenance.confidence`; **< 0.5 ⇒ object dropped**, counted in `droppedObjectCount` |
| `Object.transform` | `RawObject.transform` | `placement.centre` (rebased, then **re-seated** onto the resolved support), `placement.yaw` |
| `Object.dimensions` | `RawObject.dimensions` | `Extents`; any dimension < 0.02 m ⇒ dropped |
| `Object.parentIdentifier` | `RawObject.parentIdentifier` | a *hint* to `supportHost`; the real `supportedBy` / `supportHeight` are resolved geometrically, bottom-up |
| — | — | `ScannedObject.mass` from `MassEstimator.mass(type:extents:)` |
| — | — | `mounting` from `ObjectType.defaultMounting`; `loading = .partial`; `centreOfMassHeight` from the type's prior |
| `manifest.metrics`, `warnings` | — | **not** part of the room; stored in the provenance sidecar (§4.7) |

Things the server **must not** send, because the app owns them and would have to ignore them:
`mass`, `centreOfMassHeight`, `loading`, `mounting`, `isAnchored`, `supportedBy`, `supportHeight`,
`note`, `RoomKind`, `BuildingContext`. Mass in particular: the catalogue-clamped density priors
carry an explicit ±30 % and are validated against manufacturer specs; a learned mass estimate would
be a large regression (`docs/CAMERA-SCAN.md` §1 records exactly this finding about GaussianProperty,
whose mass APE is ~160 %).

`ScanQualityReport` is produced by the converter, not by the server. `manifest.warnings` are
*additional* copy shown on S-10 beneath the existing issues — never a substitute for them.

### 4.7 Where it all lands in the `.ledgeroom` package

Additions marked ★. Everything else is exactly as `RoomStore.swift:176-188` documents it today.

```
Rooms/<roomID>.ledgeroom/
├── room.json                     RoomEnvelope { version, isSample, room }   ← unchanged, still v1
├── room.usdz                     (RoomPlan rooms only)
├── thumbnail.heic
├── crops/<objectID>.jpg
├── assessments/<runID>.json
├── provenance.json           ★   how this room was made, and how sure we are
└── scene/                    ★   the photorealistic asset, cloud rooms only
    ├── scene.spz             ★   static shell
    ├── objects/<objectID>.spz ★  one cluster per movable object
    └── scene.manifest.json   ★   the server manifest, stored verbatim for support/debugging
```

**No change to `ScannedRoom` and no schema bump.** This is deliberate and it is not stylistic:

- `ScannedRoom` is `Hashable`/`Equatable` and the app **diffs it** — `RoomStore.swift:266-269`
  documents that even the date encoding strategy was chosen to keep round-tripped rooms equal to
  in-memory ones. A new stored property changes `==`, changes the encoded JSON, and changes what
  "this room is unmodified" means.
- `RoomStore` already addresses assets by **fixed path**, and `usdzFileName` / `thumbnailFileName`
  are vestigial (nothing but a test reads them). Adding `splatFileName` would follow a pattern that
  the code has already abandoned.
- `docs/CAMERA-SCAN.md` §0 row 8 made the identical call for dimensional provenance — sidecar, not
  a model property. Be consistent.

`provenance.json`:

```json
{ "schema":"ai.skarmy.ledge.provenance", "version":1,
  "source":"cloud",
  "captureId":"…", "jobId":"…", "pipeline":"ledge-recon 0.4.1",
  "capturedAt":"…", "reconstructedAt":"…",
  "uncertainty":{ "roomDimensionPct":5.0, "objectWidthPct":11.0,
                  "objectDepthPct":18.0, "positionM":0.09 },
  "scene":{ "hasSplat":true, "staticGaussians":486210, "clusterCount":9, "bytes":24118032 },
  "warnings":[ { "code":"wall_low_coverage", "message":"One wall was only partly visible." } ] }
```

`source` is an open enum: `roomplan | cloud | cameraOnDevice | fixture`. Absent file ⇒ `roomplan`,
which is correct for every room that exists today, so **no migration is required** and
`RoomStore.currentSchemaVersion` stays 1.

### 4.8 `RoomStore` additions (all additive)

```swift
// Assets
func sceneDirectory(for roomID: UUID) -> URL
func splatURL(for roomID: UUID) -> URL?
func objectSplatURL(objectID: UUID, roomID: UUID) -> URL?
func installScene(from bundle: URL, for roomID: UUID) throws   // moves, does not copy
func deleteScene(for roomID: UUID) throws                      // "free up space"
func sceneBytes(for roomID: UUID) -> Int64

// Provenance
func loadProvenance(for roomID: UUID) -> RoomProvenance?
func saveProvenance(_ p: RoomProvenance, for roomID: UUID) throws
```

and `RoomSummary` gains `source: RoomProvenance.Source` and `hasSplat: Bool`. This is safe:
`RoomSummary` is `Codable` but is **never persisted** — it is built in `summary(for:)` and cached in
memory only. Read the sidecar inside `summary(for:)` and let the existing `Stamp` cache
(`RoomStore.swift:239-243`) cover it; the extra `stat` per room is negligible against the
`assessments(for:)` directory walk that already happens on every listing.

### 4.9 Export / import — a bug waiting to happen

`RoomArchive` (`RoomStore.swift:156-167`) flattens a package into **one JSON document with binaries
base64-encoded**. If you do nothing, exporting a cloud room silently drops the splat and the
provenance, and importing it produces a room that claims to be a RoomPlan scan.

Do all three of these:

1. Add `var provenance: Data?` to `RoomArchive`. Optional ⇒ synthesised decoding uses
   `decodeIfPresent`, so old archives still decode. Round-trip it in `export`/`install`.
2. Do **not** base64 a 24 MB splat into a JSON document. Either move export to a real zip container,
   or — cheaper and honest — omit the scene by default and tell the user: *"Photorealistic scene not
   included (24 MB). The room, the report and the fix-it plan are."*
3. `RoomStore.diskUsage()` already exists and Settings already shows it. Add a per-room scene size
   and a "Delete photorealistic scenes" action, because a library of ten cloud rooms is ~250 MB and
   users will notice.

---

## 5. Rendering the splat on device

> **Confidence: low-medium.** This section rests on the assumption that RealityKit still has no
> first-party Gaussian-splat primitive on iOS (§0). Verify that before building. Every performance
> number here is an estimate, not a measurement.

### 5.1 The finding that determines the whole design

A Gaussian splat scene trained from a video of a room **bakes the furniture into the room**. If you
render it as one asset and then shake RealityKit boxes in front of it, the user sees a ghost
bookcase standing perfectly still while a grey box topples through it. That is worse than today's
honest boxes.

Therefore the *server* must return a **segmented** scene: a static shell with the movable furniture
removed, plus one splat cluster per movable object, each in room space (§4.1). This is a hard
requirement on the server pipeline that comes from a client rendering constraint, and it is the most
important thing this document has to say to whoever writes the server.

Given that, the on-device architecture is simple and safe:

> **Track V — appearance.** Track A (analytic) decides. The RealityKit body moves, as it does today,
> under exactly the same forces. The splat cluster for an object is parented to that body's entity
> and inherits its transform. Track V has **zero authority**: it reads transforms and writes
> pixels. It can never change an outcome, a caption, a marker or a number in the report.

The splat is a **skin**, not a simulation. `DisplayContract`, `OutcomeReconciler` and
`EarthquakeSimulator` are untouched.

### 5.2 Three ways to get splats on screen, and the verdict

**(a) Two stacked views — MetalSplatter behind, `RealityView` in front with a clear background.**
Cheap to build. Fatal flaw: no shared depth buffer, so a physics body behind a splat wall draws in
front of it. Acceptable **only** for the idle room viewer with no physics running, and even there
only if the camera cannot go outside the room. Verdict: use as a v0 demo, not as the product.

**(b) Abandon RealityKit and render everything in one Metal pass.** Correct depth, full control —
and you lose RealityKit's physics, which *is* the simulation. Verdict: no.

**(c) Render splats inside RealityKit via `LowLevelMesh` (iOS 18+) plus a custom material.** Build
one quad per Gaussian into a `LowLevelMesh`, update its vertex/index buffers each frame from a
compute shader that (i) transforms each cluster by its host entity's current transform and (ii)
depth-sorts. Depth, lighting integration and the existing gesture/tap plumbing all keep working,
because the splats are just another `ModelComponent` in the same scene graph. Verdict: **this is the
one to build.** It is a real piece of engineering — a compute pipeline, a sort, and a
premultiplied-alpha material — but it is the only option that composes with the app that exists.

Notes on (c), all of which need verifying against the current SDK:
- `LowLevelMesh` and `LowLevelTexture` are iOS 18+, which matches the deployment floor.
- RealityKit's `CustomMaterial` (Metal surface/geometry shaders) is available on iOS and macOS but
  not visionOS. Ledge is iPhone-only, so this is fine — but if visionOS ever appears, this decision
  has to be revisited.
- Correct splat compositing needs order-dependent alpha blending, i.e. a per-frame back-to-front
  sort. Confirm you can control blend state and depth-write per material.

### 5.3 Budgets (estimates, to be measured)

| Quantity | Proposed budget | Basis |
|---|---|---|
| Static shell Gaussians | ≤ 600 k | rough ceiling for a 60 fps radix sort + rasterise on an A16-class GPU |
| Per-object cluster | ≤ 60 k | keeps a 10-object room under ~1.2 M total |
| Spherical-harmonic degree | ≤ 1, prefer 0 | SH3 is ~48 of the ~59 floats per Gaussian; dropping it cuts memory ~4× and matters more than it looks |
| Compressed size, whole room | 15–30 MB | SPZ is reported at roughly 10× smaller than PLY; PLY at SH3 is ~236 B/Gaussian, so 1 M ≈ 236 MB → ~24 MB |
| Decompressed GPU residency | 60–120 MB | at SH1, ~60–120 B/Gaussian |
| Download on cellular | never by default | 24 MB unprompted is not acceptable |

Formats worth evaluating server-side, in order: **SPZ** (Niantic, open-sourced Dec 2024, MIT,
purpose-built for this, ~10× smaller than PLY) → **SOGS/SOG** (PlayCanvas, image-texture based,
reported ~20× smaller, but decoding is more work on device) → PLY (only as a debug fallback; do not
ship it to phones). All three claims here are recalled from reading and must be re-verified.

### 5.4 Making the whole room shake — the one trap

The owner wants the walls, floor and camera to shake, not just the furniture. There is a tempting
one-line implementation that **will break the simulator**, and it is worth writing down precisely so
nobody discovers it the hard way:

> **Do not translate `stage.anchor`, `simulationRoot`, or any ancestor of the physics bodies.**

`EarthquakeSimulator.observe()` computes displacement as
`entity.position(relativeTo: nil) − runtime.startPosition` (`EarthquakeSimulator.swift:428`), where
`startPosition` was captured as the body's **local** `entity.position` at construction
(`EarthquakeSimulator.swift:113`). Today those two frames coincide because the anchor sits at world
zero with an identity `simulationRoot`. Translate an ancestor by the ground displacement and every
body appears to have moved by that amount: the reconciler starts pushing against a phantom offset,
`DisplayContract.isSatisfied` fails for `.stays` objects, and `didDiverge` lights up "Playback
simplified" on a run that was fine.

The safe implementation, which touches nothing in `Core/` or in the simulator:

> **Move the camera by −x_g(t).** `SimulationView.applyCamera()` (`SimulationView.swift:173-175`)
> already sets the camera every frame from `StageCameraState`. Add a ground-displacement offset to
> `position` and `target`. Rendering-wise this is identical to translating the entire world by
> +x_g(t) — walls, floor, splat shell and furniture all shake together and the camera behaves like
> an observer standing outside the building — while the physics solve, the force model and the
> displacement measurement are all bit-for-bit unchanged.

Getting x_g(t): `GroundMotion` exposes acceleration and a trapezoidal PGV but **no displacement**
accessor, and naive double integration of a synthetic accelerogram drifts badly (the record's own
`omegaF` high-pass exists precisely to bound this — `GroundMotion.swift:82-83`). So:

- compute a **band-passed, baseline-corrected** double integral **once**, at scenario build time;
- put it in `Features/Simulate/` as a *display* quantity — **not** in `Core/Seismic/`, which is
  frozen (§6) and must not gain a display-only API;
- clamp the amplitude for comfort (a real 0.3 g record has several centimetres of displacement; on
  a phone screen that reads fine, but scaling it up "for effect" would be a lie about intensity, so
  clamp, never exaggerate);
- respect `accessibilityReduceMotion` — camera shake is a genuine nausea trigger and this one is not
  optional.

### 5.5 The fallback ladder

The stage must render on every supported device, every time. Three rungs, top to bottom:

1. **Full photoreal** — static shell splat + per-object clusters slaved to the bodies. Object box
   meshes hidden (keep the colliders, keep `InputTargetComponent` so taps still hit).
2. **Shell only** — static splat + today's boxes for the furniture. Honest and still striking; the
   room looks real, the furniture is obviously a model. Use when cluster assets are missing, when
   object count is high, or when memory is tight.
3. **Boxes** — exactly today's stage, `SceneBuilder` unchanged. This is the default and it must
   always work.

Gate on, in order: asset present → user setting → `os_proc_available_memory()` headroom →
`ProcessInfo.processInfo.thermalState` (drop a rung at `.serious`, go to rung 3 at `.critical`) →
measured frame time (drop a rung after N consecutive frames over budget).

Do this without special cases in `SceneBuilder`: add a `SplatSkinComponent` and a system that
attaches clusters to bodies. `SceneBuilder.build` should be able to run entirely unaware that splats
exist — which is also what keeps its existing tests valid.

Also: **risk tinting.** Today objects are tinted by risk band (`SceneBuilder.Options.tintByRisk`).
A photoreal object cannot be tinted without looking broken. Replace the tint with an outline/halo
(the selection halo machinery already exists, `SceneBuilder.swift:429-452`) or a floor-projected
band marker. Do not silently drop the risk channel — it is load-bearing in the results screen.

### 5.6 What a user with an unsupported device sees

Nothing bad, and nothing dishonest. The room opens on rung 3, and the room detail says
"Photorealistic view unavailable on this iPhone" with a one-line reason. It must **never** be an
error, and the report must be byte-identical either way — because it is: the splat contributes
nothing to any number.

---

## 6. What must not change

### 6.1 Off limits — do not edit these directories

| Path | Why | What enforces it |
|---|---|---|
| `Ledge/Core/Seismic/` | `RigidBlockSolver` is validated against closed-form Housner solutions; `IntensityScale` against published ASCE 7-22 and Worden 2012 values. These are the app's claim to rigour. | `Tests/RigidBlockSolverTests.swift`, `Tests/IntensityScaleTests.swift` |
| `Ledge/Core/Risk/` | The scoring model and its ensemble aggregation. A change here changes every band the user has ever seen. | `Tests/RiskEngineTests.swift` |
| `Ledge/Core/Physics/` | Density priors, friction pairs, mass clamps — all sourced and bracketed against manufacturer data. | `Tests/UnderstandingTests.swift`, `Tests/AdviceTests.swift` |
| `Ledge/Core/Advice/`, `Ledge/Core/Report/` | Downstream of everything; changes here are visible as wrong advice. | `Tests/AdviceTests.swift`, `Tests/ReportTests.swift` |
| `Ledge/Core/Model/RoomModel.swift` | The contract (§4.7). Changing stored properties changes `Codable`, changes `==`, and forces a `RoomStore` schema bump and a migration. | `Tests/StoreTests.swift`, `Tests/ScanTests.swift` |
| `Ledge/Core/Model/RoomFixtures.swift` | Deterministic fixture IDs that many tests assert against, and the seeded demo rooms users already have on disk. | widely; `RoomStore.seedSamplesIfNeeded` |
| `Ledge/Features/Simulate/Engine/DisplayContract.swift`, `OutcomeReconciler.swift` | The two-track rule and the 0.35 assist cap. The cap is clamped in `init` so no caller can widen it — keep it that way. | `Tests/SimulationEngineTests.swift` |
| `Ledge/Features/Scan/CapturedRoomConverter.swift` | The tested conversion. **Extend by constructing new inputs, never by editing the conversion.** | `Tests/ScanTests.swift` |
| `Ledge/Features/Scan/ScanTypes.swift` | Adding a `ScanEvent` or `ScanError` case breaks exhaustive switches in `AppState` and `ScanView` and their tests. | `Tests/ScanTests.swift:665`, `Tests/ScanScreenTests.swift` |

### 6.2 Allowed, additive changes

- New directories: `Features/CloudScan/`, `Features/Splat/`
- `Router`: new `Route` / `SheetRoute` cases **plus** their `allDestinations` / `allSheets` entries
  and the four switches (`name`, `specScreen`, `title`, `isImmersive`)
- `LedgeEnvironment`: one new stored property (`cloudScans`) + construction in `live()` and
  `makePreview()`
- `AppSettings`: `cloudReconstructionEnabled`, `cloudReconstructionConsentAt`, `splatRenderingMode`
  — following the existing `decodeIfPresent`-with-default pattern at `Settings.swift:125-126`
- `RoomStore`: the asset and provenance accessors in §4.8; `RoomArchive` gains optional fields
- `RoomSummary`: `source`, `hasSplat` (in-memory only)
- `LibraryModel`: a pending-jobs section
- `SceneBuilder`: a new component type and a system that attaches skins — **without** changing what
  `build` produces today
- `SimulationView`: the camera-shake offset (§5.4)
- Copy changes to S-05 and S-08 (§3.2, §7.1)

### 6.3 The invariants that must survive, stated as testable assertions

1. A room imported from a cloud bundle produces byte-identical `RoomAssessment` values to the same
   `ScannedRoom` produced any other way. (The risk engine never sees provenance.)
2. Splat rendering on or off changes **no** value in `RoomAssessment`, `DisplayContract`,
   `FailureMarker` or the PDF.
3. `EarthquakeSimulator` with skins attached produces the same `divergences` set as without.
4. Every existing test still passes, unmodified. If a test needs changing, stop and ask why.
5. A `.ledgeroom` written by today's build still opens; a `.ledgeroom` written by the new build with
   no cloud room in it is byte-identical to what today's build would write.

---

## 7. Migration and coexistence

### 7.1 Nothing migrates

There is no migration. `RoomStore.currentSchemaVersion` stays 1. Existing rooms have no
`provenance.json`, which reads as `source: roomplan`, which is true. Existing tests are unaffected.

The only behavioural change to the existing flow is the routing decision at
`Router.startScan(deviceCanScan:)` (`Router.swift:385`), which today sends non-LiDAR users to the
demo rooms. That becomes a three-way choice, and S-08's copy — currently "This iPhone doesn't have a
LiDAR scanner" as a dead end — stops being the destination for "no LiDAR" and must be rewritten. It
survives as the *demo* entry point, which is what it is good at.

### 7.2 Three capture paths, one library

| Path | Who gets it | Cost | Speed | What you get |
|---|---|---|---|---|
| **RoomPlan** | iPhone Pro with LiDAR | free | ~3 min, instant result | best geometry; boxes |
| **Cloud video** | anyone, incl. LiDAR users who want the look | GPU minutes, real money | ~90 s capture + minutes of waiting | photoreal room; geometry accuracy unmeasured |
| **On-device camera** (`docs/CAMERA-SCAN.md`, currently in `docs/handoff/`) | anyone, offline | free | ~90 s, instant result | boxes; ±6 % room, ±12–20 % object |

These are not competitors, and the on-device work is not wasted. The recommended arrangement:

- **LiDAR device:** RoomPlan is the default. Offer "Photorealistic scan" as a clearly-labelled
  alternative that costs time and needs a network.
- **No LiDAR, online, consented:** cloud is the default.
- **No LiDAR, offline / declined / job failed:** the on-device camera path is the fallback, and its
  capture front-end is the *same code* the cloud path uses (§2.4). This is the strongest argument
  for finishing that work rather than shelving it: it is simultaneously the offline product and the
  cloud's capture layer.

Note the honest tension for the owner: shipping both means two reconstruction pipelines to maintain.
If only one can be resourced, cloud-with-a-graceful-"you're offline" message is the smaller surface.
That is a product call, not a technical one, and it should be made explicitly rather than by drift.

### 7.3 How a mixed library is presented honestly

**Badge the source everywhere the room is shown** — library row, room header, findings, PDF, share
card. `docs/CAMERA-SCAN.md` §5.3 already established this rule for camera-scanned rooms; apply the
same rule with the same seriousness to cloud rooms.

- Library row: a small provenance chip next to the risk badge — "LiDAR" / "Photo" / "Demo".
- Room header: one line — "Built from a video, 2 Aug. Measurements are estimates."
- Method screen (S-20): a new section explaining what the cloud does and does not know. It already
  hosts the equations and citations; this belongs there.
- PDF and share card: the provenance line is not optional and not in small print.

**Verdicts.** `CAMERA-SCAN.md` §5.3 requires camera-scanned rooms to publish a **band range from a
sensitivity sweep** rather than a point verdict, because ±12 % on a dimension moves objects across
bands. The same logic applies to cloud rooms and the same mechanism should be reused.

**And be honest about not knowing.** Nobody has measured the cloud pipeline's dimensional accuracy.
Until it has been measured — on the same synthetic harness `CAMERA-SCAN.md` §9 specifies, *and* on
real rooms with a tape measure — a cloud room must publish **no tighter an uncertainty than the
on-device path**. Writing "±5 %" into `provenance.json` because it feels right would be exactly the
failure mode this whole document exists to prevent. The `manifest.metrics.estimated*ErrorPct` fields
are the server's *self-report*; treat them as telemetry, not as truth, until they are validated
against ground truth.

### 7.4 Cost, quota and the thing users will actually complain about

The client needs to know about quota before the user records a 90-second video, not after. Surface
remaining quota on S-07 or S-22 *before* capture, and fail early with a clear message. A user who
records, waits for an upload, and *then* learns they are out of credits will delete the app.

---

## 8. Build order

Each work package ends somewhere shippable and testable, and the first three do not need a server.

| WP | What | Depends on | Done when |
|---|---|---|---|
| **C-1** | `ReconstructionManifest` DTOs + `ReconstructionValidator` + `CloudRoomImporter`. Pure, offline, no network, no UI. | nothing | a fixture bundle on disk imports to a `ScanResult` that opens on S-12 and shakes; a corpus of corrupt fixtures all reject cleanly |
| **C-2** | `CloudScanJob` + `CloudScanStore` + `CloudScanCoordinator`, backed by a **fake** service that walks the state machine on a timer | C-1 | jobs survive app kill; S-06 pending rows and S-23 render every state; cancel and retry work |
| **C-3** | `RoomCapturing` + `VideoRoomCapturer` + `VideoImportCapturer`; capture bundle written to disk. Reuse `docs/handoff/wip-camera-scan/` coverage, coaching, keyframe and thermal code | nothing | a real 90 s bundle on a real phone, with poses that reproject correctly |
| **C-4** | `CloudScanService`: background upload, poll/push, background download, reconcile-on-foreground | C-2, C-3, a server | end-to-end against staging |
| **C-5** | Provenance sidecar, badges, honest copy, S-05/S-08 rewrite, Method section, PDF line | C-1 | a mixed library reads honestly at every surface |
| **C-6** | Camera shake (§5.4) — independent of everything else and worth shipping alone | nothing | walls appear to shake; `divergences` unchanged on the fixture rooms; reduce-motion respected |
| **C-7** | Splat rendering: loader, `LowLevelMesh` pipeline, sort, `SplatSkinComponent`, fallback ladder | C-1 for assets | rung 1 on a modern iPhone, rung 3 always; assessment values bit-identical with skins on and off |
| **C-8** | Storage management: scene sizes, delete-scenes, export/import round trip | C-1, C-7 | a cloud room exports and re-imports with provenance intact |

C-6 is a good first commit: it is small, it is visible, it needs no server, and it demonstrates the
"whole room shakes" idea to the owner within a day.

---

## 9. Open questions for whoever builds this

1. **Does the current iOS SDK have a first-party splat primitive?** Everything in §5 changes if so.
2. **Can the server actually segment furniture out of a splat scene reliably?** §5.1 makes it a hard
   requirement. If it cannot, the honest fallback is rung 2 forever (photoreal shell, boxed
   furniture) — which is still a large visual upgrade, and the client design already supports it. It
   is worth deciding this *before* building the cluster plumbing.
3. **Push notifications, or polling only, in v1?** Changes the copy and the perceived quality.
4. **Do LiDAR users get the cloud option?** It costs money per scan for a cosmetic gain. A
   defensible v1 is: cloud only where RoomPlan cannot run.
5. **What is the server's retention period, and does deleting a room delete the job?** Consent copy
   cannot be written until this is answered.
6. **Does the on-device camera-scan path (`docs/handoff/`) ship?** §7.2. Decide explicitly.
7. **What is the actual dimensional accuracy of the cloud reconstruction?** Until measured, §7.3
   forbids claiming it is better than the on-device path.
