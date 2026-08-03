# Camera-only room scanning on a non-LiDAR iPhone — what ARKit actually gives you

**Question this document answers:** what can an iPhone **without LiDAR** (iPhone 16, 15, 14, SE — the
majority of iPhones in use) do natively, with Apple frameworks only, on iOS 18/26, towards producing
the same `ScannedRoom` the RoomPlan path produces?

**Target:** iOS 18+ / iOS 26, Xcode 26, Swift 6 compiler, Swift 5 language mode (`project.yml`).
**Verified against:** iOS 26.4 SDK (Xcode 26.4.1, build 17E202).

Ground truth for every capability claim in §1, §5, §6 and §7 is the shipped SDK:

```
/Applications/Xcode.app/Contents/Developer/Platforms/iPhoneOS.platform/Developer/SDKs/
  iPhoneOS26.4.sdk/System/Library/Frameworks/ARKit.framework/Headers/*.h
  …/RoomPlan.framework/Modules/RoomPlan.swiftmodule/arm64e-apple-ios.swiftinterface
  …/RealityFoundation.framework/Modules/RealityFoundation.swiftmodule/arm64e-apple-ios.swiftinterface
  …/_RealityKit_SwiftUI.framework/Modules/_RealityKit_SwiftUI.swiftmodule/arm64e-apple-ios.swiftinterface
  …/Vision.framework/Modules/Vision.swiftmodule/arm64e-apple-ios.swiftinterface
```

plus Apple's own documentation text, quoted verbatim where it settles a question. Anything that comes
from a WWDC session, a third-party benchmark, or a measurement study is marked **[external]** and
attributed. Anything that is my judgement rather than a fact is marked **[judgement]**.

**Code verification.** Every Swift block below marked ```` ```swift ```` (six blocks: the capability
probe, the session configuration, the triangulator, the plane-anchor bridge, the rectangle lifter,
the thermal governor) was extracted into one file and type-checked against the real SDK *together
with the app's own sources*, so the types it produces really are the ones
`CapturedRoomConverter.convert` consumes:

```
xcrun swiftc -typecheck -sdk $(xcrun --sdk iphoneos --show-sdk-path) \
  -target arm64-apple-ios18.0 -swift-version 5 \
  Ledge/Core/Model/*.swift Ledge/Features/Scan/*.swift \
  Ledge/Core/Physics/{ObjectCatalog,FrictionDatabase,MassEstimator}.swift \
  Ledge/Core/Seismic/*.swift CameraScanSnippets.swift        → 0 errors, 0 warnings

… -sdk $(xcrun --sdk iphonesimulator --show-sdk-path) \
  -target arm64-apple-ios18.0-simulator …                     → 0 errors, 0 warnings
```

Two real defects were found by that process and are documented in place: `ObjectCaptureSession` is
invisible without `import SwiftUI` (§6.2), and `simd_float4x4` is not `Hashable`, so any value type
carrying a camera pose cannot be (§8.4).

---

## 0. TL;DR

**Is ARKit's VIO pose metric on a non-LiDAR iPhone? Yes — unambiguously, by design, and to about
1 % of distance travelled.** Metric scale in ARKit comes from the accelerometer, not from depth
hardware. A phone with no LiDAR produces exactly the same kind of pose as a phone with LiDAR, in
metres, gravity-aligned. That single fact makes this feature tractable with first-party APIs.

| Question | Answer |
|---|---|
| World tracking (6-DoF pose) on a base iPhone? | **Yes.** `ARWorldTrackingConfiguration.isSupported` — A9 and later, i.e. everything that runs iOS 18. |
| Is that pose in real metres? | **Yes.** IMU-derived scale. ~1 % of path length; ~0.02 m/s relative drift. **[external]** |
| Plane detection, horizontal *and* vertical? | **Yes.** Since iOS 11.0 / 11.3. No depth sensor involved. |
| Plane **classification** (wall/floor/ceiling/door/window)? | **Yes** — A12 GPU and later. *Not* LiDAR-gated. This is the surprise win. |
| Scene reconstruction / `ARMeshAnchor`? | **No.** `supportsSceneReconstruction` — "requires a device with a LiDAR Scanner". |
| `sceneDepth` / `smoothedSceneDepth`? | **No.** "ARKit supports scene depth only on LiDAR-capable devices." |
| `estimatedDepthData` (person-segmentation depth)? | **Yes** (A12+), but it is depth **of people only**. Useless for furniture. |
| Raw feature points? | **Yes**, but Apple explicitly disclaims their stability. Usable as a *prior*, not as structure. |
| RoomPlan in a reduced camera-only mode? | **No.** `isSupported` is "true if the device contains a LiDAR Scanner; otherwise, false." No reduced mode exists in iOS 17, 18 or 26. |
| Object Capture / `PhotogrammetrySession` on-device? | **iOS: LiDAR + A14 + iOS 18 required.** And it reconstructs *objects*, not rooms, and takes minutes. Not usable. |
| Camera intrinsics for triangulation? | **Yes**, full pinhole `K` per frame, in pixels, for the native sensor buffer. No distortion coefficients — use the central ~70 % of the frame. |
| Can this hit the `ScannedRoom` contract? | **Yes**, with an honest ±5–10 % dimensional uncertainty instead of LiDAR's ±1–2 %. **[judgement]** |
| Does the referenced paper (arXiv 2412.11258) help? | **Not for scanning.** It is GaussianProperty — material/physical-property tagging of 3D Gaussians using SAM + GPT-4V. See §10. |

**The shape of the answer.** ARKit alone gives you: metric pose, gravity, classified walls and
floors, and a per-frame pinhole camera. That is enough to build the room *shell* (walls, floor,
ceiling height, doors, windows) with first-party APIs and no novel research. It does **not** give you
furniture bounding boxes — there is no non-LiDAR equivalent of RoomPlan's object detector — so the
furniture half has to be built from Vision detections lifted to metres by triangulation and
raycasting, fed into the existing `Core/Understanding` pipeline. §11 lays that out.

---

## 1. ARKit on a non-LiDAR device: the exact capability matrix

### 1.1 The four gates, and what each is really gated on

There are exactly four runtime checks that matter, and they are gated on three different things.
Conflating them is the most common error in AR code.

| Check | Declared in | Gated on |
|---|---|---|
| `ARWorldTrackingConfiguration.isSupported` | `ARConfiguration.h` | **A9 SoC** — every device that runs iOS 18. |
| `ARPlaneAnchor.isClassificationSupported` | `ARPlaneAnchor.h:95` | **A12 GPU** — "Plane classification is available on iOS devices with A12 or later GPU." |
| `ARWorldTrackingConfiguration.supportsFrameSemantics(_:)` | `ARConfiguration.h:178` | **per-semantic**; `.sceneDepth`/`.smoothedSceneDepth` need **LiDAR**, `.personSegmentation*` need **A12**. |
| `ARWorldTrackingConfiguration.supportsSceneReconstruction(_:)` | `ARConfiguration.h:324` | **LiDAR**. Apple: "Scene reconstruction requires a device with a LiDAR Scanner, such as the fourth-generation iPad Pro." |

Apple's wording on scene depth, verbatim from the `smoothedSceneDepth` documentation, is the
cleanest statement of the LiDAR gate anywhere in the docs:

> ARKit samples this distance using the LiDAR scanner … **ARKit supports scene depth only on
> LiDAR-capable devices**, so call `supportsFrameSemantics(_:)` to ensure device support before
> attempting to enable scene depth.

and from `ARFrame.sceneDepth`:

> Add the `sceneDepth` frame semantic to your configuration's `frameSemantics` to instruct the
> framework to populate this value with `ARDepthData` **captured by the LiDAR scanner**.

### 1.2 What a base iPhone 16 gets, item by item

| ARKit facility | Non-LiDAR iPhone | Notes |
|---|---|---|
| 6-DoF world tracking (`ARCamera.transform`) | ✅ | Metric. §2. |
| Gravity-aligned world (`worldAlignment = .gravity`) | ✅ | `(0,-1,0)` is down. Same convention as `Placement`. |
| `ARCamera.intrinsics`, `imageResolution`, `projectionMatrix` | ✅ | Per frame. §8. |
| `ARCamera.trackingState` + `.trackingStateReason` | ✅ | `initializing / excessiveMotion / insufficientFeatures / relocalizing`. Direct feed for coaching. |
| `ARFrame.worldMappingStatus` | ✅ | `notAvailable / limited / extending / mapped`. A free scan-quality signal. |
| Horizontal plane detection | ✅ | iOS 11.0. |
| Vertical plane detection | ✅ | iOS 11.3. §3. |
| `ARPlaneAnchor.geometry` (`boundaryVertices` — the true convex outline) | ✅ | Not just the AABB. |
| `ARPlaneAnchor.planeExtent` (`width`, `height`, `rotationOnYAxis`) | ✅ | iOS 16+ replacement for the deprecated `extent`. |
| Plane classification → `.wall .floor .ceiling .table .seat .window .door` | ✅ **(A12+)** | The whole vocabulary of `RoomSurface.Kind` except `.opening`. |
| Raycasting (`.existingPlaneGeometry`, `.existingPlaneInfinite`, `.estimatedPlane`) | ✅ | `.estimatedPlane` works with no plane anchor at all — it uses the feature cloud. |
| `ARFrame.rawFeaturePoints` | ✅ | §4. |
| `ARWorldMap` save/relocalise | ✅ | Lets a scan be resumed. |
| `ARFrame.capturedImage` + `exifData` | ✅ | Full-range 420f YCbCr, native sensor orientation. |
| `session.captureHighResolutionFrame(…)` (iOS 16) / `…UsingPhotoSettings` (iOS 26) | ✅ | 12 MP still without stopping the session — good for object crops. |
| **`ARMeshAnchor` / scene reconstruction** | ❌ | LiDAR. |
| **`ARFrame.sceneDepth` / `smoothedSceneDepth`** | ❌ | LiDAR. |
| `ARFrame.estimatedDepthData` + `segmentationBuffer` | ⚠️ A12+ | Depth **only where a person is**. Apple: "Each non-background pixel in the segmentation buffer maps to a depth value in this buffer." Not a scene depth map. |
| `ARFrame.capturedDepthData` | ❌ | TrueDepth front camera, `ARFaceTrackingConfiguration` only. |
| People occlusion, body tracking, image/object detection | ✅ (A12+) | Irrelevant here. |

**The one genuinely surprising line is plane classification.** It is A12-gated, not LiDAR-gated, and
it hands you the semantic labels the `ScannedRoom` contract needs — wall, floor, ceiling, door,
window — for free, from vision alone. A base iPhone 16 (A18) is far past A12.

### 1.3 The capability probe

```swift
import ARKit
import RoomPlan
import RealityKit
import SwiftUI          // ObjectCaptureSession lives in _RealityKit_SwiftUI

/// What this specific device's sensors can actually do, answered by the SDK's
/// own capability checks and never by a device allow-list.
public struct ScanCapability: Sendable, Hashable {

    // Vision + IMU only. True on every A9 device, i.e. every phone that can run
    // iOS 18 at all.
    public var worldTracking: Bool
    public var horizontalPlanes: Bool
    public var verticalPlanes: Bool
    /// Wall / floor / ceiling / table / seat / window / door labels on plane
    /// anchors. A12 GPU and later — *not* LiDAR-gated.
    public var planeClassification: Bool

    // LiDAR-only, all four of them.
    public var sceneReconstruction: Bool
    public var sceneReconstructionWithClassification: Bool
    public var sceneDepth: Bool
    public var smoothedSceneDepth: Bool

    /// Person-only depth. A12+. Metres, but only where a human is.
    public var personSegmentationDepth: Bool

    public var roomPlan: Bool
    public var objectCapture: Bool

    @MainActor
    public static var current: ScanCapability {
        // ARKit's checks throw an exception if called on the ARConfiguration
        // base class, so every one of these goes through the concrete subclass.
        let w = ARWorldTrackingConfiguration.self
        return ScanCapability(
            worldTracking: ARWorldTrackingConfiguration.isSupported,
            horizontalPlanes: ARWorldTrackingConfiguration.isSupported,
            verticalPlanes: ARWorldTrackingConfiguration.isSupported,
            planeClassification: ARPlaneAnchor.isClassificationSupported,
            sceneReconstruction: w.supportsSceneReconstruction(.mesh),
            sceneReconstructionWithClassification:
                w.supportsSceneReconstruction(.meshWithClassification),
            sceneDepth: w.supportsFrameSemantics(.sceneDepth),
            smoothedSceneDepth: w.supportsFrameSemantics(.smoothedSceneDepth),
            personSegmentationDepth:
                w.supportsFrameSemantics(.personSegmentationWithDepth),
            roomPlan: RoomCaptureSession.isSupported,
            objectCapture: ObjectCaptureSession.isSupported)
    }

    /// The only honest LiDAR test available to an app. Every LiDAR-gated API
    /// agrees with it, so any one of them can stand for the sensor.
    public var hasLiDAR: Bool { sceneDepth }

    /// A camera-only scan needs metric pose and plane detection, and nothing
    /// else. Both are present on every iOS 18 device.
    public var supportsCameraOnlyScan: Bool { worldTracking && verticalPlanes }
}
```

### 1.4 Three traps, all verified

1. **`supportsFrameSemantics` must be called on the subclass.** `ARConfiguration.h:172` and the
   documentation both warn: "Do not call this function on the superclass, `ARConfiguration`. Only
   configuration subclasses support frame semantics." Calling it on the base class is a runtime
   exception, not a `false`.

2. **Setting an unsupported frame semantic throws.** `ARConfiguration.h:163`: "An exception is thrown
   if the option is not supported." So `frameSemantics.insert(.smoothedSceneDepth)` on a base iPhone
   crashes the app. Always gate the insert, as §1.5 does.

3. **`ObjectCaptureSession` does not exist without `import SwiftUI`.** It is declared in
   `_RealityKit_SwiftUI`, which `RealityKit` only re-exports transitively. `import RealityKit` alone
   gives `error: cannot find 'ObjectCaptureSession' in scope`; adding `import SwiftUI` fixes it.
   Found by compiling, not by reading.

### 1.5 The session configuration a camera-only scan wants

```swift
import ARKit

public enum CameraScanSession {

    /// The configuration for a camera-only room scan.
    ///
    /// Everything switched on here is free on a non-LiDAR phone; everything
    /// switched off costs battery and heat for no geometry.
    @MainActor
    public static func configuration() -> ARWorldTrackingConfiguration {
        let configuration = ARWorldTrackingConfiguration()

        // Y-up, +Y against gravity, origin at the device pose when the session
        // starts. Exactly the frame `Placement` is defined in, so no conversion
        // is needed — same as the RoomPlan path.
        configuration.worldAlignment = .gravity

        configuration.planeDetection = [.horizontal, .vertical]

        // Autofocus changes the focal length, which changes the intrinsics
        // ARKit reports; ARKit handles that, and turning autofocus off makes
        // near objects blurry and *costs* tracking quality. Leave it on.
        configuration.isAutoFocusEnabled = true

        // Nothing here needs environment textures or image/object detection.
        configuration.environmentTexturing = .none

        // 60 fps buys nothing for a person walking at 0.5 m/s and costs about a
        // third more power. Pick the lowest-frame-rate format at the highest
        // resolution the device offers.
        let formats = ARWorldTrackingConfiguration.supportedVideoFormats
        if let format = formats
            .filter({ $0.framesPerSecond <= 30 })
            .max(by: { $0.imageResolution.width < $1.imageResolution.width }) {
            configuration.videoFormat = format
        }

        // Scene depth and reconstruction are LiDAR-only; asking for them on a
        // non-LiDAR device throws. Ask anyway on the devices that have them —
        // the same scanner then quietly gets better.
        let type = ARWorldTrackingConfiguration.self
        if type.supportsFrameSemantics(.smoothedSceneDepth) {
            configuration.frameSemantics.insert(.smoothedSceneDepth)
        }
        if type.supportsSceneReconstruction(.meshWithClassification) {
            configuration.sceneReconstruction = .meshWithClassification
        }
        return configuration
    }
}
```

Note the last block. Writing the camera-only scanner as *the* scanner, which opportunistically uses
depth when it exists, is better than writing a second scanner. It also means the LiDAR path gets a
tested fallback if RoomPlan ever fails on a supported device.

---

## 2. Is ARKit's VIO pose metric without LiDAR? — **Yes.** This is the load-bearing fact

### 2.1 Why it is metric, in one paragraph

Monocular vision alone is scale-ambiguous: a small room seen from close up and a large room seen from
far away produce identical images. An IMU resolves that, because the accelerometer measures
acceleration in m/s², and double-integrating it over the interval between two camera frames gives a
translation in metres. The vision system supplies the *direction* and the long-term stability; the
inertial system supplies the *scale* and the short-term precision. Apple say this in as many words in
WWDC18 session 610, *Understanding ARKit Tracking and Detection* **[external]**: from computer vision
ARKit takes high accuracy over larger time intervals, and from motion data it takes high update rates,
good precision at small intervals, "as well as the metric scale" — and the resulting pose "provides
its information in correct scale in meters."

**LiDAR is not part of that loop.** LiDAR feeds `sceneDepth`, `ARMeshAnchor`, and RoomPlan's
geometry; it is not what makes `ARCamera.transform` metric. A base iPhone's `ARCamera.transform` is
in the same units as an iPhone 16 Pro's.

### 2.2 Measured accuracy and drift **[external]**

The best public benchmark is Jinyu Li et al., *A Benchmark Comparison of Four Off-the-Shelf
Proprietary Visual–Inertial Odometry Systems*, Sensors 22(24):9873, 2022
(<https://pmc.ncbi.nlm.nih.gov/articles/PMC9785098/>). ARKit was run on an iPhone 12 Pro Max,
iOS 14.7.1, against OptiTrack ground truth and building blueprints.

| Sequence | Length | ARKit relative pose error | ARKit final drift |
|---|---|---|---|
| Rectangle (motion capture) | 50.5 m | 0.02 m/s | **0.09 m** |
| Circle (motion capture) | 68.7 m | 0.02 m/s | **0.02 m** |
| Triangle (motion capture) | 58.9 m | 0.04 m/s | **0.26 m** |
| Star (motion capture) | 61.8 m | 0.03 m/s | **0.17 m** |
| Indoor hallway | 84.0 m | — | **0.14 m** |
| Indoor stairs | 114.1 m | — | **0.19 m** |
| Indoor corridor | 145.2 m | — | **0.79 m** |

Two conclusions the paper draws that matter here: ARKit "showed the most stable and high
accuracy/consistency" of the four systems tested, and — the scale statement — "the height of each
floor estimated by ARKit and the actual height (the ground truth) from the building blueprint were
approximately identical". Where the Intel T265 showed a systematic scale error, ARKit did not.

Sanity-check that against the scale of the problem here. A room scan is a **2–5 m** walk around a
**3–6 m** room, not a 145 m corridor. At the observed drift rates:

- 0.02–0.04 m/s over a 180 s scan is an *upper bound* of 3.6–7.2 m of accumulated drift **if it never
  loop-closed** — but that number is relative pose error integrated open-loop, and it is not how the
  error behaves in a small space. In a room you keep re-observing the same walls, so ARKit relocalises
  continuously and the error is bounded by the map, not by time.
- The right figure for a room is the *final drift over path length*: 0.02–0.26 m over 50–70 m, i.e.
  **0.04 %–0.45 % of path length**, and 0.14–0.79 m over 84–145 m, i.e. **0.17 %–0.55 %**.
- Independent distance-estimation studies put ARKit's back-camera error at **< ±2.5 cm at 1–3 m**
  in the image centre **[external]** (Accuracy and Usability of Smartphone-Based Distance Estimation
  Approaches, <https://pmc.ncbi.nlm.nih.gov/articles/PMC10939328/>).

**[judgement]** For a 3–6 m room, budget **1 % of dimension, ±2 cm floor** for pose-induced error —
so a 4.0 m wall measured through ARKit pose should land within about 4.0 ± 0.06 m. That is not the
error that will dominate. The error that will dominate is *where you decide the wall is*, which is
§3, not where the phone thinks it is.

### 2.3 What actually breaks metric scale, and what to do about it

These are the failure modes that matter for a room walk, in descending order of practical risk:

1. **Poor inertial excitation.** Scale is observable only through *changes* in acceleration. Someone
   who walks a perfect constant-velocity straight line gives the filter almost no scale information,
   and it coasts on whatever it converged to during initialisation. In practice a person walking
   around furniture holding a phone provides plenty of excitation; the risk case is a user standing
   still in the middle of the room and pivoting. **Coaching fix: make them walk, not spin.** This is
   also why the "sweep it like a panorama from one spot" mental model in the brief is the wrong one
   to sell — a pure rotation gives *zero* translation baseline and therefore zero triangulation and
   weak scale. The instruction has to be "walk the perimeter, keep the camera moving sideways."
2. **Bad initialisation.** ARKit reports `.limited(.initializing)` until the filter has converged.
   Anything captured before `trackingState == .normal` should be discarded, not merely down-weighted.
3. **Sustained tracking loss and relocalisation.** `.limited(.relocalizing)` after a blackout can
   re-anchor the map with a small pose jump. Detect the transition and either re-fit the affected
   walls or invalidate the scan.
4. **Thermal throttling.** When iOS cuts the camera frame rate, the vision half of VIO starves and
   the IMU half drifts. §9.
5. **Rolling shutter and motion blur under fast rotation.** Handled by ARKit, but degrades feature
   quality; the existing `ScanFramePump` already derives a `sharpness` proxy from
   `ARCamera.exposureDuration` and that is exactly the right signal to reuse.

### 2.4 Metric pose ⇒ metric structure

If the pose is metric, then two frames with a known baseline plus per-frame intrinsics give metric
depth for any pixel correspondence, by classical two-view triangulation. There is no learning, no
scale prior, no calibration step. This is the entire mathematical content of the feature:

```swift
/// Triangulating a pixel correspondence between two camera poses.
///
/// This is the whole feature in twenty lines: ARKit's pose is metric, so the
/// midpoint of the two back-projected rays is a point in metres. Everything
/// else — walls, boxes, dimensions — is bookkeeping on top of this.
///
/// Kept free of ARKit so it can be unit-tested against synthetic cameras.
public enum MetricTriangulation {

    /// One sighting of a point: where the camera was, what its intrinsics were,
    /// and which pixel the point landed on.
    public struct Sighting: Sendable {
        /// `ARFrame.camera.transform` — camera→world, metres.
        public var cameraTransform: simd_float4x4
        /// `ARFrame.camera.intrinsics`, in pixels, for `imageSize`.
        public var intrinsics: simd_float3x3
        /// Pixel in the captured image, origin top-left, in the same space the
        /// intrinsics are expressed in (i.e. `ARFrame.capturedImage`'s native
        /// landscape buffer — not the rotated view).
        public var pixel: CGPoint

        public init(
            cameraTransform: simd_float4x4,
            intrinsics: simd_float3x3,
            pixel: CGPoint
        ) {
            self.cameraTransform = cameraTransform
            self.intrinsics = intrinsics
            self.pixel = pixel
        }
    }

    public struct Point: Hashable, Sendable {
        /// World position, metres, in the ARKit session frame.
        public var world: SIMD3<Float>
        /// Angle between the two viewing rays. Below ~2° the depth estimate is
        /// numerically worthless however good the pose is.
        public var parallaxDegrees: Float
        /// Half the distance between the two rays at closest approach, metres.
        /// A large value means the correspondence was wrong.
        public var residual: Float
        /// Distance from the first camera, metres.
        public var range: Float
    }

    /// The world-space unit ray for a pixel.
    ///
    /// ARKit's camera looks down its own −Z with +X right and +Y up, while the
    /// captured image has its origin top-left with y growing downward. The sign
    /// flip on the v term is that difference, and getting it wrong mirrors every
    /// reconstructed point through the optical axis.
    public static func ray(_ s: Sighting) -> SIMD3<Float>? {
        let fx = s.intrinsics.columns.0.x
        let fy = s.intrinsics.columns.1.y
        let cx = s.intrinsics.columns.2.x
        let cy = s.intrinsics.columns.2.y
        guard fx > 0, fy > 0 else { return nil }

        let x = (Float(s.pixel.x) - cx) / fx
        let y = -(Float(s.pixel.y) - cy) / fy
        let dCamera = simd_normalize(SIMD3<Float>(x, y, -1))

        let r = s.cameraTransform
        let rotation = simd_float3x3(
            SIMD3(r.columns.0.x, r.columns.0.y, r.columns.0.z),
            SIMD3(r.columns.1.x, r.columns.1.y, r.columns.1.z),
            SIMD3(r.columns.2.x, r.columns.2.y, r.columns.2.z))
        return simd_normalize(rotation * dCamera)
    }

    public static func origin(_ s: Sighting) -> SIMD3<Float> {
        SIMD3(s.cameraTransform.columns.3.x,
              s.cameraTransform.columns.3.y,
              s.cameraTransform.columns.3.z)
    }

    /// Midpoint of the common perpendicular between the two rays.
    ///
    /// - Parameter minimumParallaxDegrees: reject correspondences seen from
    ///   nearly the same direction. At 2° a 1 cm pose error becomes a ~30 cm
    ///   depth error, so there is no point keeping them.
    public static func triangulate(
        _ a: Sighting,
        _ b: Sighting,
        minimumParallaxDegrees: Float = 2
    ) -> Point? {
        guard let da = ray(a), let db = ray(b) else { return nil }

        let cosine = max(-1, min(1, simd_dot(da, db)))
        let parallax = acos(cosine) * 180 / .pi
        guard parallax >= minimumParallaxDegrees else { return nil }

        let oa = origin(a), ob = origin(b)
        let w = oa - ob
        let a11 = simd_dot(da, da)          // 1
        let a12 = simd_dot(da, db)
        let a22 = simd_dot(db, db)          // 1
        let b1 = simd_dot(da, w)
        let b2 = simd_dot(db, w)
        let denominator = a11 * a22 - a12 * a12
        guard abs(denominator) > 1e-8 else { return nil }

        let ta = (a12 * b2 - a22 * b1) / denominator
        let tb = (a11 * b2 - a12 * b1) / denominator
        // Both points must be in front of their own camera.
        guard ta > 0, tb > 0 else { return nil }

        let pa = oa + da * ta
        let pb = ob + db * tb
        return Point(
            world: (pa + pb) / 2,
            parallaxDegrees: parallax,
            residual: simd_distance(pa, pb) / 2,
            range: ta)
    }
}
```

**The parallax gate is not optional.** Depth error from a two-view triangulation goes as
`σ_z ≈ z² · σ_pixel / (f · baseline)`. Concretely, with `f ≈ 1450 px` (typical ARKit wide-lens
intrinsic at 1920×1440) and a 1-pixel matching error:

| Range | Baseline 0.1 m | Baseline 0.3 m | Baseline 1.0 m |
|---|---|---|---|
| 1 m | ±7 mm | ±2 mm | ±0.7 mm |
| 2 m | ±28 mm | ±9 mm | ±3 mm |
| 4 m | ±110 mm | ±37 mm | ±11 mm |

So a person walking a metre along a wall gets centimetre structure at room range, and a person
standing still gets nothing. **The coaching UI's real job is to manufacture baseline.**

### 2.5 The honest error budget **[judgement]**

| Source | Contribution to a wall length |
|---|---|
| VIO pose drift over a 3-minute room walk | ~0.5–1 % |
| Triangulation with ≥ 0.3 m baseline at 2–4 m | ~1–2 % |
| Plane-fit ambiguity: where a wall "is" behind a sofa | ~2–5 % |
| Furniture bounding-box inflation from silhouettes | ~5–15 % |
| **Room dimensions, combined** | **±3–7 %** |
| **Furniture dimensions, combined** | **±10–20 %** |

Compare against what the app already tolerates: ±25 % on friction, ±30 % on mass. A ±10–20 % box
dimension is *inside the existing uncertainty envelope*, not outside it. It matters most through
`Extents.governingHalfWidth`, which enters the rocking threshold linearly — so a 15 % underestimate
of a bookcase's depth makes it look ~15 % more tip-prone. That is a real bias and it should be
surfaced, not buried: the camera-only path should widen the uncertainty band on the verdict rather
than shift the point estimate.

---

## 3. Plane detection without LiDAR

### 3.1 What it gives you

Vertical plane detection has existed since iOS 11.3 and is pure vision + IMU. Each `ARPlaneAnchor`
carries:

- `transform` — the plane's pose. **The plane lies in the anchor's local x–z plane; local +Y is the
  normal.** (This is *not* RoomPlan's convention; see §3.4.)
- `center` — the plane's centre **in the anchor's own frame**, not world.
- `planeExtent` (iOS 16+) — `width`, `height`, and `rotationOnYAxis`. Apple changed the semantics in
  iOS 16: "In iOS 16, the framework doesn't rotate the anchor automatically and its transform matrix
  remains unchanged. Instead, the framework exposes the angle in `rotationOnYAxis` that you apply to
  any plane extent geometry in your app." Miss that and every wall is rotated wrongly by up to 90°.
- `geometry.boundaryVertices` — the convex polygon ARKit believes is the plane's true outline. This
  is much better than the rectangle for deciding *how much* of a wall was actually seen.
- `classification` + `classificationStatus` — A12+.
- `alignment` — `.horizontal` or `.vertical`.

### 3.2 Quality, and what it costs in time **[external + judgement]**

There is no Apple-published accuracy figure for vision-only plane detection, and I would not trust a
blog number, so this is characterised qualitatively and must be measured on device (§12).

- **Floors are easy.** A carpeted or wooden floor with any texture is found within a few seconds of
  the phone pointing downwards while moving. The floor is also the single most valuable plane you get,
  because it fixes the world's Y origin — ARKit's origin Y is the *device's starting height*, not the
  floor, so the room has to be rebased exactly as `CapturedRoomConverter.origin` already does for
  the RoomPlan path.
- **Textured walls are fine.** Wallpaper, brick, bookshelves, pictures, skirting boards, light
  switches — anything with feature points — produce vertical planes within seconds of sideways motion.
- **Blank painted walls are the core failure mode.** Vertical plane detection needs feature points on
  the surface, and a matte white wall in even lighting has close to none. Third-party experience is
  consistent on this: plain walls often require getting very close, and embossed/textured paint works
  where flat paint does not **[external]**. ARKit 3+ added ML-assisted plane detection that infers
  planes with few features from room context **[external, unverified]**, which helps but does not
  eliminate the problem.
- **Glass and mirrors are actively harmful.** A mirror produces a *virtual* feature cloud behind the
  wall plane and can seat a plane anchor metres too far back; a window at night is the same failure.
  Detecting this is not free — the practical mitigation is that mirrors and windows are usually
  bounded by a frame that `DetectRectanglesRequest` can find (§7), and a plane whose points sit
  behind an already-confident wall plane should be rejected outright.
- **Low light** raises exposure duration, which blurs features, which starves both tracking and plane
  detection. `ARCamera.exposureDuration` is the signal; `ScanCoach.Cue.turnOnLight` already exists.
- **Time.** Expect a competent 3 × 4 m room to yield 3–5 usable vertical planes in 60–120 s of
  deliberate perimeter walking, versus RoomPlan's 30–60 s. **[judgement — must be measured.]**

### 3.3 Can plane anchors be assembled into a closed room outline?

**Partly, and not by themselves.** Concretely:

- ARKit gives you *unordered, unlabelled, possibly overlapping, possibly duplicated* vertical planes.
  It does not know they bound a room, does not extend them to corners, and will happily emit a plane
  for the front face of a wardrobe.
- **Plane merging is a real event, not an edge case.** When ARKit decides two anchors are one
  surface, it *removes* one anchor and extends the other. Any wall list keyed by anchor UUID must
  handle `session(_:didRemove:)`, or the room will accumulate ghost walls.
- The workable recipe is the one RoomPlan itself uses **[external — Apple ML Research, *3D Parametric
  Room Representation with RoomPlan*]**: project plane evidence into the XZ plane, fit 2D lines,
  cluster by angle, snap to a Manhattan (right-angle) prior when the angles are within a few degrees,
  intersect adjacent lines to get corners, and close the polygon. With a Manhattan prior a room whose
  fourth wall was never seen can still be closed — and *that fact must be reported*, which is what
  `ScanQualityReport.Issue.roomShape` and `completeWallFraction` already exist to do.
- Ceiling height: the vertical extent of wall planes plus any `.ceiling`-classified horizontal plane.
  A floor plus the tallest wall extent is usually enough, and `ScannedRoom.ceilingHeight` already
  falls back to 2.4 m.

**[judgement]** The room shell — walls, floor, ceiling height, and door/window rectangles — is
genuinely achievable with first-party APIs to ±3–7 %. It is the boring, reliable half the brief
predicted, and it is most of the value, because the shell is what the earthquake simulation needs to
know about egress and about what furniture can fall against.

### 3.4 `ARPlaneAnchor` → the `RawSurface` the converter already consumes

The two frameworks disagree about basis, and that disagreement is the only hard part:

| | ARKit `ARPlaneAnchor` | RoomPlan / `RawSurface` |
|---|---|---|
| Plane lies in | local **x–z** | local **x–y** |
| Normal is | local **+Y** | local **+Z** |
| Width axis | local X (then rotated by `rotationOnYAxis`) | local X |
| Height axis | local Z (then rotated) | local Y — and for a wall, world up |
| `center` | in the anchor's frame | column 3 of the transform, in world |

```swift
import ARKit

/// Bridges an ARKit plane anchor into the scan model's `RawSurface`, which is
/// what `CapturedRoomConverter.convert` already consumes.
///
/// Rather than trust ARKit to have put "up" on a particular in-plane axis, the
/// wall basis is rebuilt from the world normal and gravity. That is robust to
/// a plane anchor that is a degree or two off vertical, which is the normal
/// case on a phone with no depth sensor.
public enum PlaneAnchorBridge {

    /// Planes more than this far from vertical are not walls.
    public static let wallToleranceDegrees: Float = 12

    public struct WallGeometry: Sendable {
        /// Centred, orthonormal, RoomPlan-convention transform.
        public var transform: simd_float4x4
        /// Full extents, metres: x = width, y = height, z = thickness (0).
        public var dimensions: SIMD3<Float>
    }

    public static func wall(from anchor: ARPlaneAnchor) -> WallGeometry? {
        guard anchor.alignment == .vertical else { return nil }

        let m = anchor.transform
        let axisX = simd_normalize(SIMD3(m.columns.0.x, m.columns.0.y, m.columns.0.z))
        let axisY = simd_normalize(SIMD3(m.columns.1.x, m.columns.1.y, m.columns.1.z))
        let axisZ = simd_normalize(SIMD3(m.columns.2.x, m.columns.2.y, m.columns.2.z))

        // Local +Y is the plane normal.
        var normal = axisY
        let up = SIMD3<Float>(0, 1, 0)
        guard abs(simd_dot(normal, up)) < cos(
            (90 - wallToleranceDegrees) * .pi / 180) else { return nil }

        // Width runs horizontally along the wall; height is what is left of
        // world-up once the normal is removed.
        var width = simd_cross(up, normal)
        guard simd_length(width) > 1e-4 else { return nil }
        width = simd_normalize(width)
        let height = simd_normalize(simd_cross(normal, width))
        // Re-orthogonalise the normal so the basis is exactly orthonormal even
        // if the anchor was a degree off plumb.
        normal = simd_cross(width, height)

        // The extent rectangle, rotated about the normal by ARKit's angle.
        let theta = anchor.planeExtent.rotationOnYAxis
        let c = cos(theta), s = sin(theta)
        // R_y(theta) applied to local X and local Z, expressed in world axes.
        let extentU = axisX * c - axisZ * s          // planeExtent.width axis
        let extentV = axisX * s + axisZ * c          // planeExtent.height axis

        let halfU = anchor.planeExtent.width / 2
        let halfV = anchor.planeExtent.height / 2

        // Axis-aligned bounds of the rotated rectangle in the (width, height)
        // basis. When the plane really is vertical one of the two dot products
        // in each line is ~0 and this reduces to a straight relabelling.
        let halfWidth = abs(halfU * simd_dot(extentU, width))
            + abs(halfV * simd_dot(extentV, width))
        let halfHeight = abs(halfU * simd_dot(extentU, height))
            + abs(halfV * simd_dot(extentV, height))
        guard halfWidth > 0.02, halfHeight > 0.02 else { return nil }

        // `center` is expressed in the anchor's own frame.
        let centre4 = m * SIMD4<Float>(
            anchor.center.x, anchor.center.y, anchor.center.z, 1)
        let centre = SIMD3(centre4.x, centre4.y, centre4.z)

        let transform = simd_float4x4(
            SIMD4(width.x, width.y, width.z, 0),
            SIMD4(height.x, height.y, height.z, 0),
            SIMD4(normal.x, normal.y, normal.z, 0),
            SIMD4(centre.x, centre.y, centre.z, 1))

        return WallGeometry(
            transform: transform,
            dimensions: SIMD3(halfWidth * 2, halfHeight * 2, 0))
    }

    /// The scan model's surface kind for a classified plane. Everything ARKit
    /// cannot classify falls back on geometry, which is what `.none` means.
    public static func kind(for anchor: ARPlaneAnchor) -> RoomSurface.Kind? {
        switch anchor.classification {
        case .wall: return .wall
        case .floor: return .floor
        case .ceiling: return .ceiling
        case .window: return .window
        case .door: return .door
        case .table, .seat, .none: return nil
        @unknown default: return nil
        }
    }

    /// A plane anchor carries no confidence value, so one has to be invented —
    /// honestly. Area is a decent proxy for how much of the surface was
    /// actually swept, and a boundary polygon with many vertices means ARKit
    /// grew the plane from real observations rather than one lucky patch.
    public static func confidence(for anchor: ARPlaneAnchor) -> RawConfidence {
        let area = anchor.planeExtent.width * anchor.planeExtent.height
        let vertices = anchor.geometry.boundaryVertices.count
        switch (area, vertices) {
        case let (a, v) where a >= 2.0 && v >= 8: return .high
        case let (a, _) where a >= 0.8: return .medium
        default: return .low
        }
    }

    /// The full bridge: an ARKit plane anchor as the scan model's raw surface.
    public static func rawSurface(from anchor: ARPlaneAnchor) -> RawSurface? {
        guard let geometry = wall(from: anchor) else { return nil }
        let kind = self.kind(for: anchor) ?? .wall
        return RawSurface(
            identifier: anchor.identifier,
            kind: kind,
            confidence: confidence(for: anchor),
            transform: geometry.transform,
            dimensions: geometry.dimensions,
            // ARKit has no notion of a "completed edge"; claiming four would
            // silently pass the wall-completeness gate that exists to catch
            // exactly this kind of half-seen wall.
            completedEdgeCount: 0)
    }
}
```

Note the last field. `completedEdgeCount: 0` is deliberate: the quality gate that already exists in
`ScanQualityReport` is precisely the mechanism for telling the user a camera-only scan is less
complete than a LiDAR one, and lying to it would be the single easiest way to make this feature
dishonest.

---

## 4. Raw feature points

`ARFrame.rawFeaturePoints` is an `ARPointCloud` with `count`, `points` (`simd_float3`, world metres)
and `identifiers` (`uint64_t`, stable per tracked feature across frames — which is the genuinely
useful part).

Apple's own documentation is a warning label:

> ARKit does **not guarantee** that the number and arrangement of raw feature points will remain
> stable between software releases, or even between subsequent frames in the same session.
> Regardless, the point cloud can sometimes prove useful when **debugging** your app's placement of
> virtual objects.

What that means in practice:

- **Density is low and scene-dependent.** Order hundreds of points per frame in a textured room,
  near zero on a blank wall. There is no published figure and Apple explicitly refuses to promise
  one. It is a *sparse* SLAM map, not a reconstruction.
- **They are already metric and already in the world frame**, so no work is needed to use them.
- **They are biased towards texture**, which is exactly the opposite of the distribution you want:
  dense on the bookshelf, absent on the wall you are trying to locate.
- `identifiers` being stable means you *can* accumulate a persistent cloud across a session by
  keyed union, and you *can* use it to (a) seat a plane where ARKit has not yet created an anchor,
  (b) reject a mirror plane whose points contradict a confident wall, (c) estimate the free-space
  extent of the room for the coverage HUD.

**[judgement] Verdict: use feature points as a prior and as a validator, never as the structure.**
The structure should come from plane anchors (§3), raycasts (`.estimatedPlane` internally consumes
the same cloud but with ARKit's own fitting, which is better than anything reimplemented on top of
the public cloud), and explicit triangulation of Vision detections (§2.4, §7).

---

## 5. RoomPlan on non-LiDAR devices — strictly gated, no reduced mode

This was worth checking carefully because a "yes" would change everything. It is a clear **no**.

Apple's documentation for `RoomCaptureSession.isSupported`:

> Before attempting to begin a session, ensure the user's device supports room scanning. This
> property is **true if the device contains a LiDAR Scanner; otherwise, false**.

Checked against the iOS 26.4 SDK's `RoomPlan.swiftinterface`: there is exactly one `isSupported` in
the whole module, on `RoomCaptureSession`; four separate error enums —
`CapturedRoom.Error` (export), `RoomBuilder.BuildError`, `StructureBuilder.BuildError` and
`RoomCaptureSession.CaptureError` — each carry a `deviceNotSupported` case; and there is **no**
reduced-fidelity mode, no `Configuration` flag, and no alternative entry point anywhere in the
module. Nothing was added in iOS 17, 18, or 26 — consistent with `docs/research/api-roomplan.md`
§0, which already records "Anything new in iOS 18–26? **No new API.**"

`RoomCaptureSession.isSupported` therefore remains the correct single gate, and
`makeRoomScanner(replaying:duration:)` in `RoomScanner.swift` is correctly written. What changes is
only the *fallback*: today it returns `ReplayScanner`; it should return the new camera-only scanner.

---

## 6. Object Capture / `PhotogrammetrySession` — real on iOS, and still not usable here

### 6.1 What exists

Both halves of Object Capture are genuinely present in the **iOS** SDK, which surprised me:

- `_RealityKit_SwiftUI.ObjectCaptureSession` — `@MainActor`, `iOS 17.0+`, with `isSupported`,
  `CaptureState`, `Feedback`, `Tracking`, `userCompletedScanPassUpdates`, and an
  `ObjectCaptureView`. This is the guided capture UI.
- `RealityFoundation.PhotogrammetrySession` — `@available(iOS 17.0, macOS 12.0, …)`, with
  `Request.modelFile` / `.modelEntity` / `.bounds` / `.pointCloud` / `.poses`,
  `Configuration.checkpointDirectory`, `Configuration.ignoreBoundingBox` (iOS 18+), and
  `Limits { maximumInputImageDimension, maximumNumberOfInputImages }`. This is the reconstructor,
  running **on device**.

### 6.2 Why it does not solve this problem

Five independent reasons, any one of which is fatal:

1. **It requires LiDAR anyway.** Apple's own sample, *Scanning objects using Object Capture*, states
   the requirement flatly: "A LiDAR Scanner. An A14 Bionic chip or later. iOS or iPadOS 18 or later."
   A DTS engineer explains the reasoning in the developer forums **[external,
   <https://developer.apple.com/forums/thread/775564>]**: "The *'LiDAR capabilities'* requirement here
   refers to both the camera *and* the SoC (primarily the GPU). So although you don't technically need
   a LiDAR camera for photogrammetry you *do* need a powerful GPU and those happen to be in iOS
   devices that have a LiDAR camera." Interesting, but the gate is still the gate:
   `ObjectCaptureSession.isSupported` returns `false` on a base iPhone 16.
2. **It reconstructs objects, not rooms.** The whole API is built around orbiting a bounded object on
   a turntable or floor, with a bounding box the user places. There is no room mode, and the
   `Request.Detail` set on iOS is `.reduced` only.
3. **It is offline, not live.** Reconstruction takes minutes and produces a mesh; the app needs live
   coverage feedback during the walk, which is the entire UX of S-09/S-10.
4. **It produces a mesh, not a parametric room.** `ScannedRoom` needs labelled cuboids with yaw and
   extents. Turning an Object Capture mesh into that is the same segmentation problem you started
   with, plus an expensive detour.
5. **Metric?** The output is metric in the sense that it inherits scale from the capture session's
   ARKit poses (`Request.poses` returns `Pose { translation, rotation }` in the session frame). So
   the scale story is fine — it is everything else that isn't.

**[judgement] Verdict: not a path.** The one piece worth stealing is `ObjectCaptureSession`'s
*feedback vocabulary* — `Feedback`, `Tracking.Reason`, `userCompletedScanPassUpdates` — which is a
well-tested taxonomy of "what to tell a person waving a phone at a thing", and maps neatly onto
`ScanCoach.Cue`.

---

## 7. Vision framework

iOS 18 shipped an entirely new Swift-native Vision API (`Vision.swiftinterface`,
`@available(iOS 18.0)`) with `async/await` `perform(on:orientation:)`, `Sendable` requests, and
per-stage compute-device selection via `setComputeDevice(_:for:)`. The old `VNRequest`/`VNRequestHandler`
world still exists but is legacy. Ledge targets iOS 18+, so use the new one.

### 7.1 Rectangle detection — the highest-value Vision request here

`DetectRectanglesRequest` returns `RectangleObservation` with four `NormalizedPoint` corners and a
confidence. Combined with ARKit raycasting against a detected plane, four coplanar corners give a
**metric quadrilateral from a single frame** — no baseline required. That is the cheapest accurate
measurement in the whole system, and it is exactly what doors, windows, mirrors, pictures, TV
screens, and the flat faces of wardrobes and bookcases look like.

```swift
import ARKit
import Vision
import UIKit

/// Turns a Vision rectangle observation (a window, a door, a picture frame,
/// the face of a wardrobe) into world-space metres by raycasting its corners
/// against ARKit's planes.
@available(iOS 18.0, *)
public enum RectangleLifting {

    public struct MetricRectangle: Hashable, Sendable {
        public var corners: [SIMD3<Float>]      // TL, TR, BR, BL, world metres
        public var width: Float
        public var height: Float
    }

    /// - Parameters:
    ///   - observation: from `DetectRectanglesRequest`, normalised, origin
    ///     lower-left in the orientation the request was run at.
    ///   - imageSize: the size of the image the request was run on, points.
    public static func lift(
        _ observation: RectangleObservation,
        imageSize: CGSize,
        orientation: UIInterfaceOrientation,
        session: ARSession
    ) -> MetricRectangle? {
        let normalised = [
            observation.topLeft, observation.topRight,
            observation.bottomRight, observation.bottomLeft,
        ]

        var world: [SIMD3<Float>] = []
        world.reserveCapacity(4)
        for point in normalised {
            // Vision's origin is lower-left; ARKit's viewport is upper-left.
            let p = point.toImageCoordinates(imageSize, origin: .upperLeft)
            guard let query = session.currentFrame?.raycastQuery(
                from: p,
                allowing: .existingPlaneGeometry,
                alignment: .any),
                let hit = session.raycast(query).first
            else { return nil }
            let t = hit.worldTransform
            world.append(SIMD3(t.columns.3.x, t.columns.3.y, t.columns.3.z))
        }

        let width = (simd_distance(world[0], world[1])
            + simd_distance(world[3], world[2])) / 2
        let height = (simd_distance(world[0], world[3])
            + simd_distance(world[1], world[2])) / 2
        guard width > 0.05, height > 0.05 else { return nil }
        return MetricRectangle(corners: world, width: width, height: height)
    }

    /// Rectangle detection tuned for architecture rather than documents: a
    /// door is roughly 0.4 aspect, a window anywhere from 0.5 to 2, and both
    /// are seen off-axis so the quadrature tolerance has to be generous.
    public static func wallRectangleRequest() -> DetectRectanglesRequest {
        var request = DetectRectanglesRequest()
        request.minimumAspectRatio = 0.2
        request.maximumAspectRatio = 3.0
        request.quadratureToleranceDegrees = 30
        request.minimumSize = 0.1
        request.minimumConfidence = 0.6
        request.maximumObservations = 8
        return request
    }
}
```

**Caveat.** `raycastQuery(from:allowing:alignment:)` takes a point in *view* coordinates and is
meant to be called on the frame with a viewport; if the scanner does not host an `ARView`, use
`ARCamera.unprojectPoint(_:ontoPlane:orientation:viewportSize:)` or build the ray directly with
`MetricTriangulation.ray` and intersect it with the fitted wall plane analytically. The latter is
what I would actually ship — it removes the viewport dependency entirely and makes the maths
testable. **[judgement]**

### 7.2 Horizon detection

`DetectHorizonRequest` → `HorizonObservation` gives the roll angle of the horizon in a single image.
On a phone this is redundant: ARKit already supplies gravity to far better precision than an image
prior can, via `worldAlignment = .gravity`. **Skip it.**

### 7.3 Optical flow and image registration

- `TrackOpticalFlowRequest` → `OpticalFlowObservation` — a dense per-pixel flow field, with
  `computationAccuracy` and `frameAnalysisSpacing`. Dense flow between two frames whose relative
  pose you already know from ARKit is, in principle, exactly the correspondence field
  `MetricTriangulation` wants: run it, keep pixels whose flow is consistent with the epipolar
  geometry, triangulate. That is a legitimate first-party dense-stereo path.
  **But it is expensive** — dense flow at even a few frames per second on a base iPhone competes
  directly with ARKit for GPU, and §9 says there is no headroom. **[judgement] Use it sparingly:
  on demand, on a handful of key frame pairs the coverage tracker selects, not continuously.**
- `TrackTranslationalImageRegistrationRequest` / `TrackHomographicImageRegistrationRequest` — cheap
  global alignment between two frames. The homography one is genuinely useful for *planar* surfaces:
  if two views of a wall are related by a homography, decomposing it (given `K`) yields the plane
  normal and distance up to scale, and ARKit's baseline supplies the scale. A cheaper, more robust
  route to "where exactly is this wall" than dense flow.

### 7.4 Everything else in iOS 18/26 worth knowing

| Request | Availability | Use here |
|---|---|---|
| `DetectContoursRequest` | iOS 18 | Silhouettes of furniture against a wall — a cheap bounding-quadrilateral source for the object pass. |
| `GenerateForegroundInstanceMaskRequest` | iOS 18 | Per-instance foreground masks. The most direct route to "here is one piece of furniture, here is its silhouette", which is what the object bounding boxes have to be built from. |
| `ClassifyImageRequest`, `CoreMLRequest` | iOS 18 | Already used by `Core/Understanding/OnDeviceVision.swift`. Reuse, do not duplicate. |
| `RecognizeTextRequest` | iOS 18 | Book spines, TV brands — weak evidence for the classifier, and a privacy liability. Skip. |
| **`DetectLensSmudgeRequest`** | **iOS 26** | Genuinely useful and almost free: a smudged lens is a leading cause of bad tracking, and "wipe your camera" is the best coaching message no scanning app shows. |
| `RecognizeDocumentsRequest`, `DocumentObservation` | iOS 26 | Irrelevant. |
| `DetectHumanRectanglesRequest` | iOS 18 | Detect a person in frame and *drop* the frame — you do not want a housemate in the room model, or in a crop sent to the cloud classifier. |

**There is no first-party monocular depth API on iOS 26.** Vision has no depth request; the only
depth in the OS is LiDAR (`sceneDepth`), TrueDepth (front camera), person-segmentation depth, and
AVFoundation's dual-camera disparity (§8.5). Apple's *Depth Pro* metric-depth model exists as
open-source research with a Core ML export, but it is a model you would ship, not an Apple framework,
and it is far too heavy to run per-frame on a base iPhone. Out of scope for "Apple frameworks only".

---

## 8. Camera intrinsics

### 8.1 What ARKit gives you

```objc
// ARCamera.h
@property (nonatomic, readonly) simd_float3x3 intrinsics;      // K, pixels
@property (nonatomic, readonly) CGSize        imageResolution; // the size K is for
@property (nonatomic, readonly) simd_float4x4 projectionMatrix;
@property (nonatomic, readonly) simd_float4x4 transform;       // camera → world
- (simd_float3)unprojectPoint:(CGPoint)point
                 ontoPlaneWithTransform:(simd_float4x4)planeTransform
                            orientation:(UIInterfaceOrientation)orientation
                           viewportSize:(CGSize)viewportSize;
- (CGPoint)projectPoint:(simd_float3)point orientation:… viewportSize:…;
```

Apple: "The values `fx` and `fy` are the pixel focal length, and are identical for square pixels. The
values `ox` and `oy` are the offsets of the principal point from the top-left corner of the image
frame. All values are expressed in pixels." So `K = [[fx,0,0],[0,fy,0],[cx,cy,1]]` in column-major
`simd_float3x3` — `intrinsics.columns.0.x = fx`, `.columns.1.y = fy`, `.columns.2.x = cx`,
`.columns.2.y = cy`. That is exactly how `CropGeometry.project` already reads it.

### 8.2 What triangulation needs, and the three conventions that must agree

1. **`intrinsics` describe `capturedImage`, in the camera's native sensor orientation** — Apple:
   "This size describes the image in the `capturedImage` buffer, which contains image data in the
   camera device's native sensor orientation." Not the rotated view, not the display. Any pixel fed
   to `MetricTriangulation` must be in that buffer's coordinates, origin top-left.
2. **`camera.transform` is orientation-independent.** Apple: "This transform creates a local
   coordinate space for the camera that is constant with respect to device orientation … the x-axis
   always points along the long axis of the device … the z-axis points away from the device on the
   screen side." So the camera looks down its own **−Z**, +X right, +Y up, in landscape-right terms —
   and rotating the phone does not change that. Only the *display* transform rotates.
3. **Image y grows downward; camera y grows upward.** Hence the `-(v - cy)/fy` in
   `MetricTriangulation.ray`, matching the `fy * (-p4.y / depth) + cy` already in
   `CropGeometry.project`.

### 8.3 What ARKit does *not* give you: distortion

`ARCamera` exposes no distortion coefficients and no lookup table. Apple describe `intrinsics` as
based on "a pinhole camera model", and `capturedImage` is the camera image — there is no promise it
has been undistorted. AVFoundation's `AVCameraCalibrationData` (with `lensDistortionLookupTable`) is
not reachable from an `ARFrame`.

**[judgement] Practical consequence:** restrict triangulation and rectangle-corner lifting to the
central ~70 % of the frame, where an iPhone wide lens departs from a pinhole by well under a pixel,
and treat corner-of-frame correspondences as low-weight. A structural wall-length error of 1–2 %
from edge distortion would otherwise be invisible and systematic — the worst kind.

### 8.4 A Swift gotcha, found by compiling

`simd_float4x4` and `simd_float3x3` conform to `Equatable` but **not** `Hashable`. Any value type
that stores a camera pose therefore cannot be `Hashable` without a hand-written `hash(into:)`. This
bit both `MetricTriangulation.Sighting` and `PlaneAnchorBridge.WallGeometry` above; both are
`Sendable`-only as a result. Worth knowing before designing the scanner's state types.

### 8.5 The dual-camera depth option, and why it is a trap

iPhone 16 and 16 Plus have Wide + Ultra-Wide rear cameras, so `AVCaptureDevice` exposes
`builtInDualWideCamera` and `AVCaptureDepthDataOutput` can deliver disparity. Three reasons not to:

1. **It cannot run concurrently with ARKit.** ARKit owns the capture session; you would have to stop
   the AR session to use AVFoundation, and lose the pose that makes everything metric.
2. **Accuracy is `.relative`, not `.absolute`.** `AVDepthData.h`: "If the accuracy is reported to be
   `AVDepthDataAccuracyRelative`, the values within the map are usable relative to one another …
   **but do not accurately convey real world distance.**" Dual-camera disparity on iPhone is normally
   reported as relative.
3. Baseline is ~1 cm and useful range is a metre or two — portrait-mode range, not room range.

**Verdict: no.** ARKit's own multi-metre walking baseline is strictly better than a 1 cm stereo rig.

---

## 9. The practical envelope: thermal, battery, frame rate, memory

### 9.1 The uncomfortable truth

**A camera-only scan is more expensive than the LiDAR scan, not less.** LiDAR does the geometry in
dedicated hardware; without it, every metre of wall is paid for in CPU/GPU feature extraction, plane
fitting, and whatever Vision work you add on top. The device that has to do the harder job is also
the cheaper device with the smaller thermal mass.

### 9.2 What is known **[external]**

- Apple's own guidance (developer forums, thread 704304) is that an ARKit session costs roughly the
  same as leaving the camera open, plus the overhead of continuous frame processing — a heavy but
  not pathological drain.
- Halving the video format's frame rate (60 → 30 fps) is described by Apple as having "the largest
  impact" on the power cost of an AR configuration. That is why §1.5 picks a ≤ 30 fps format.
- Under thermal pressure iOS reduces the camera's effective frame rate, which starves ARKit of frames
  and degrades world tracking — the failure is not "the app gets slow", it is "the geometry gets
  wrong". Reported drops on depth-camera pipelines are dramatic (≈15 fps → ≈5 fps).
- `docs/research/api-roomplan.md` §9.2 already sets the house rule: **keep scans under ~5 minutes**,
  and `ScanProgress.isOverlong` fires at 270 s.

### 9.3 Budget for a base iPhone **[judgement — must be validated on device, §12]**

| Resource | Target for a 3-minute camera-only scan |
|---|---|
| ARKit video format | ≤ 30 fps, ≥ 1440 px wide. Never 4K, never 60 fps. |
| Our own analysis rate | 4–6 Hz at `.nominal` thermal state, 1 Hz at `.serious`. |
| Dense optical flow | Off by default. On demand, ≤ 1 pair per 2 s, and never above `.fair`. |
| Peak resident memory added by the scanner | < 60 MB. Retain **zero** `ARFrame`s. |
| Persistent point cloud | Cap at ~20 k points (≈ 250 KB) with spatial voxel decimation. |
| Kept JPEG crops | Already capped: `ScanCropIndex(maximumCrops: 64, maximumBytes: 8 MB)`. |
| Expected battery cost | 8–15 % of a base iPhone battery for a 3-minute scan. |
| Thermal | Expect `.fair` by ~90 s and `.serious` by ~4 min on a warm phone. Design for it. |

**The single biggest memory rule is already established in this codebase and must be repeated:**
never retain an `ARFrame` or its `capturedImage` past the callback. `ScanFramePump.deepCopy` exists
for exactly this reason, and the camera-only scanner should reuse `ScanFramePump` rather than take
the `ARSessionDelegate` slot.

### 9.4 The governor

```swift
/// Keeps a long camera-only scan inside the phone's thermal envelope.
///
/// A camera-only scan is *more* expensive than the LiDAR one, not less: there
/// is no depth sensor doing the geometry in hardware, so every metre of wall
/// is paid for in CPU/GPU feature work. On a base iPhone the session has to
/// shed work before iOS starts dropping camera frames, because a throttled
/// camera is what actually destroys tracking.
public struct ThermalGovernor: Sendable {

    public enum Level: Int, Sendable, Comparable {
        case full = 0, reduced, minimal, stop
        public static func < (a: Level, b: Level) -> Bool {
            a.rawValue < b.rawValue
        }
    }

    /// Frames per second handed to the triangulation/vision work. ARKit itself
    /// keeps running at the video format's rate; this throttles *our* load.
    public var analysisFrameRate: Double {
        switch level {
        case .full: return 6
        case .reduced: return 3
        case .minimal: return 1
        case .stop: return 0
        }
    }

    public var level: Level
    /// Copy for the coaching pill when the level is not `.full`.
    public var message: String? {
        switch level {
        case .full: return nil
        case .reduced: return "Slow down a little — your iPhone is warming up."
        case .minimal: return "Your iPhone is hot. Finish this wall and stop."
        case .stop: return "Your iPhone is too hot to keep scanning."
        }
    }

    public init(level: Level = .full) { self.level = level }

    /// `.serious` is the point at which iOS begins cutting the camera's frame
    /// rate on its own; by `.critical` it has already cut it.
    public static func level(
        for thermalState: ProcessInfo.ThermalState,
        elapsed: TimeInterval,
        isLowPowerMode: Bool
    ) -> Level {
        if thermalState == .critical { return .stop }
        if thermalState == .serious { return .minimal }
        if thermalState == .fair || isLowPowerMode { return .reduced }
        // Even on a cool phone, a scan that has run this long has stopped
        // adding information and started adding drift.
        if elapsed > 240 { return .reduced }
        return .full
    }
}
```

`ScanError.deviceTooHot` already exists and already has user-facing copy, so `.stop` has somewhere to
go.

---

## 10. The reference paper: arXiv 2412.11258

**It is not about scanning.** arXiv 2412.11258 is *GaussianProperty: Integrating Physical Properties
to 3D Gaussians with LMMs* (Xu, Ge, Qiu et al., 15 Dec 2024, 17 pages). It is a **training-free**
pipeline that: segments multi-view images with SAM; asks GPT-4V what material each segment is;
projects those per-view material labels onto an **already-reconstructed** 3D Gaussian Splatting model
by majority voting; and then uses the resulting per-Gaussian material properties (density, Young's
modulus, Poisson ratio) to drive Material Point Method simulation and to predict robotic grasping
forces.

**Its inputs are multi-view images *and a 3D reconstruction you already have*.** It does not build
geometry, does not estimate scale, and says nothing about metric reconstruction. Its outputs are
material labels, not dimensions.

So, plainly: **it does not help with the camera-only scanning problem at all.** Whoever sent it
probably pattern-matched on "images → physics simulation", which is a fair description of Ledge but
not of the gap Ledge has.

**Where it is genuinely interesting is a different part of this app.** Strip the Gaussians out and
GaussianProperty's core claim is: *a vision-language model, prompted per segment across several
views, with cross-view voting, is a good estimator of material and therefore of density.* Ledge
already does something adjacent — `Core/Understanding` runs geometry prior → Vision → gpt-5-mini →
clamped catalogue, and `MassEstimator` turns a catalogue density prior plus bounding-box volume into
a mass, with `LoadingState` as the user-correctable escape hatch. The paper's transferable ideas are:

1. **Ask the model for material, not just identity.** "Oak veneer particle board" versus "solid oak"
   is a 1.6× density difference — bigger than the empty/packed `LoadingState` multiplier — and it is
   a question a VLM answers well from a crop.
2. **Vote across views.** Ledge currently keeps *one* best crop per object (`ScanCropIndex`). The
   paper's multi-view voting is a cheap, well-evidenced way to reduce single-crop error — and the
   camera-only path will naturally produce several good views of each object, because the user walks
   around them.
3. **Report a distribution, not a point.** The paper's voting yields a confidence per property, which
   is exactly the shape `IdentificationProvenance.confidence` already has.

**[judgement]** Worth a follow-up spike on the *classification* side once camera-only scanning
exists — and worth saying to the user, clearly, that the paper is not the answer to the question they
asked it about.

---

## 11. What this adds up to **[judgement]**

The feature is tractable with first-party APIs. The architecture that falls out of the facts above:

1. **One `ARSession`**, `worldAlignment = .gravity`, `planeDetection = [.horizontal, .vertical]`,
   ≤ 30 fps format, opportunistically enabling depth on devices that have it (§1.5).
2. **Room shell from plane anchors.** Classify with `ARPlaneAnchor.classification` (A12+), bridge to
   `RawSurface` (§3.4), fit XZ lines, Manhattan-snap, close the polygon, rebase onto the floor.
   Report `completedEdgeCount: 0` honestly so the existing quality gate can see the truth.
3. **Doors and windows from `DetectRectanglesRequest`**, lifted to metres against the fitted wall
   plane (§7.1). These are the highest-accuracy measurements in the scan.
4. **Furniture from Vision silhouettes + triangulation.** `GenerateForegroundInstanceMaskRequest`
   or `DetectContoursRequest` for silhouettes; `MetricTriangulation` (§2.4) plus a
   floor-plane-intersection constraint for the base of each object; a gravity-aligned cuboid fitted
   to the resulting point set. Feed the crops into the **existing** `Core/Understanding` pipeline
   unchanged — the `RawObject.category` string it consumes can be produced by the on-device
   classifier just as well as by RoomPlan.
5. **Coaching that manufactures baseline.** The coverage HUD's real job is not "have you looked at
   this wall" but "have you looked at this wall *from two places far enough apart*". Track, per
   azimuth sector, both the fact of observation and the maximum camera baseline achieved. This is the
   single most important UX consequence of §2.4 and it is the opposite of the panorama metaphor.
6. **Honesty plumbed through, not bolted on.** `RawConfidence` per surface, `completedEdgeCount`,
   `ScanQualityReport.Issue`, `IdentificationProvenance.isUncertain` and `ScanResult` already exist.
   The camera-only path should widen the *uncertainty band* on the verdict — the app already models
   ±25 % friction and ±30 % mass, and a ±10–20 % dimension belongs in that same envelope. It should
   not quietly present a camera-only scan as if it were a LiDAR one.
7. **Same `RoomScanning` protocol, same `ScanEvent` stream.** S-09/S-10/S-11 do not change. The only
   change outside the new files is `makeRoomScanner`, which stops returning `ReplayScanner` on a
   non-LiDAR device.

---

## 12. What must still be measured on a real device

Everything above is either SDK-verified, documented by Apple, or published measurement. These are the
numbers that are **[judgement]** and that no amount of desk research can settle. They need a base
iPhone (16 or SE 3) and three real rooms — one textured, one white-walled, one with a big mirror:

1. Time to first usable vertical plane, per wall, in each room.
2. Fraction of walls ARKit ever finds at all in the white-walled room, and whether ML-assisted plane
   detection rescues it.
3. Measured wall lengths against a tape measure, over a 2-minute and a 4-minute scan, ×5 repeats.
   This is the number that decides whether the feature ships.
4. Whether a mirror seats a false plane, and whether a rectangle-frame veto catches it.
5. `ProcessInfo.thermalState` timeline over 5 minutes, and the frame rate ARKit actually sustains.
6. Battery delta for a 3-minute scan, measured, not estimated.
7. `rawFeaturePoints.count` distribution per room type — to decide whether the cloud is worth keeping
   at all.
8. Whether `ARFrame.worldMappingStatus` reaching `.mapped` is a usable proxy for "this scan is good",
   which would be a very cheap quality gate.
