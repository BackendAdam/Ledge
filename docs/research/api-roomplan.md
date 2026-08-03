# Apple RoomPlan — Deep API Research

**Target:** iOS 17+ / iOS 26, Xcode 26, Swift 6
**Verified against:** iOS 26.4 SDK (Xcode 26.4.1, build 17E202), RoomPlan module `user-module-version 2.16.2`, Swift 6.3 compiler.

Ground truth for this document is the shipped module interface:

```
/Applications/Xcode.app/Contents/Developer/Platforms/iPhoneOS.platform/Developer/SDKs/
  iPhoneOS.sdk/System/Library/Frameworks/RoomPlan.framework/Modules/
  RoomPlan.swiftmodule/arm64e-apple-ios.swiftinterface
```

Everything in §1, §2, §5, §6, §8 is transcribed directly from that file, not from memory or blog posts. Where a fact comes from WWDC/forums/measurement studies rather than the SDK, it is marked **[external]**.

**Code verification.** Every implementation snippet in this document (15 blocks — the frame pump, both scan controllers, the geometry helpers, export, storage, and the replay path) was extracted and compiled as one program against the real SDK:

```
xcrun swiftc -typecheck -sdk $(xcrun --sdk iphoneos --show-sdk-path) \
      -target arm64-apple-ios17.0 -swift-version 6 final.swift     → 0 errors, 0 warnings
xcrun swiftc -typecheck -sdk $(xcrun --sdk iphonesimulator --show-sdk-path) \
      -target arm64-apple-ios17.0-simulator -swift-version 6 final.swift → 0 errors
```

Blocks shown as ```` ```swift ```` containing `{ get }` are transcriptions of the SDK's own interface (declarations, not code) and are not expected to compile standalone. Two real bugs were found and fixed by this process — the missing `@unknown default` (§1.3) and the non-isolated `RoomScanning` protocol (§7.4); both are documented in place as pitfalls.

---

## 0. TL;DR decision table

| Question | Answer |
|---|---|
| LiDAR required? | **Yes.** Hard requirement. `RoomCaptureSession.isSupported` is the gate. |
| Simulator? | **Compiles, never runs.** `isSupported == false`. Design a replay path. |
| Camera frames during scan? | **Yes**, via `roomCaptureSession.arSession`. Prefer polling `currentFrame` over stealing the delegate. |
| Serialize a scan? | **`CapturedRoomData` (Codable + Sendable)** — the raw scan. Also `CapturedRoom` is Codable. |
| Coordinate system | ARKit world: **meters, right-handed, Y-up, gravity-aligned**, origin = device pose at session start. |
| Transform convention | **Centered** on the element; columns 0/1/2 = right/up/forward basis; column 3 = center. |
| Anything new in iOS 18–26? | **No new API.** Surface unchanged since iOS 17. |

---

## 1. The data model

### 1.1 `CapturedRoom`

```swift
@available(iOS 16.0, *)
public struct CapturedRoom: Codable, Sendable {
    public var walls:    [CapturedRoom.Surface] { get }
    public var doors:    [CapturedRoom.Surface] { get }
    public var windows:  [CapturedRoom.Surface] { get }
    public var openings: [CapturedRoom.Surface] { get }
    @available(iOS 17.0, *)
    public var floors:   [CapturedRoom.Surface] { get }
    public var objects:  [CapturedRoom.Object]  { get }

    public var identifier: UUID { get }

    @available(iOS 17.0, *) public var sections: [CapturedRoom.Section] { get }
    @available(iOS 17.0, *) public var story:    Int { get }
    @available(iOS 17.0, *) public var version:  Int { get }
}
```

Notes on the top-level fields:

- **`walls` / `doors` / `windows` / `openings` / `floors`** are all `Surface`. They are *disjoint* arrays — a door appears only in `doors`, not also in `walls`. To iterate everything architectural, concatenate.
- **`floors`** is iOS 17+. It is the beautified floor polygon (use `polygonCorners`, not `dimensions`, for non-rectangular rooms).
- **`objects`** — furniture/appliance cuboids.
- **`identifier`** — UUID of the room itself. Stable within a scan, **new on every scan**. Do not use as a persistent room key across sessions; mint your own.
- **`sections`** (iOS 17+) — semantic sub-areas of an open-plan scan (kitchen / living room / …). A room can contain several.
- **`story`** (iOS 17+) — integer floor level. `0` for a single-storey scan; used by `StructureBuilder` for multi-storey.
- **`version`** (iOS 17+) — schema version of the captured data. Check this when decoding archived scans.

### 1.2 `CapturedRoom.Surface`

```swift
public struct Surface: Codable, Sendable {
    public var category:       Surface.Category  { get }
    public var confidence:     CapturedRoom.Confidence { get }
    public var completedEdges: Set<Surface.Edge> { get }
    public var dimensions:     simd_float3       { get }
    public var transform:      simd_float4x4     { get }
    public var identifier:     UUID              { get }
    public var curve:          Surface.Curve?    { get }
    @available(iOS 17.0, *) public var story:            Int   { get }
    @available(iOS 17.0, *) public var parentIdentifier: UUID? { get }
    @available(iOS 17.0, *) public var polygonCorners:   [simd_float3] { get }
}
```

#### `transform: simd_float4x4` — the convention

This is the single most important thing to get right.

- It is a **rigid-body model→world matrix**: world = `transform * local`.
- It is **centered**: `transform.columns.3.xyz` is the **centroid** of the element's bounding box, *not* a corner and *not* the floor-level base. A wall's translation sits at half its height above the floor.
- **Column semantics** (all unit-length, orthonormal, right-handed):
  - `columns.0` = local **+X / right** axis → along the wall's *width*
  - `columns.1` = local **+Y / up** axis → along the wall's *height* (≈ world up, gravity-aligned)
  - `columns.2` = local **+Z / forward** axis → the wall's **normal** (thickness direction)
  - `columns.3` = translation (center), `w == 1`
- There is **no scale** baked in. Size lives entirely in `dimensions`. Never try to recover size from the matrix.
- The box is **oriented, not axis-aligned** — do not treat `dimensions` as a world-space AABB.

Corner extraction (the canonical recipe, **[external]** — Apple DevForums 707998, and consistent with the column semantics above):

```swift
import simd
import RoomPlan

/// The four corners of a planar surface, in world space, CCW from bottom-left.
func corners(of surface: CapturedRoom.Surface) -> [simd_float3] {
    let t = surface.transform
    let center = simd_float3(t.columns.3.x, t.columns.3.y, t.columns.3.z)
    let right  = simd_float3(t.columns.0.x, t.columns.0.y, t.columns.0.z)
    let up     = simd_float3(t.columns.1.x, t.columns.1.y, t.columns.1.z)

    let hw = surface.dimensions.x / 2   // half-width
    let hh = surface.dimensions.y / 2   // half-height

    return [
        center - right * hw - up * hh,  // bottom-left
        center + right * hw - up * hh,  // bottom-right
        center + right * hw + up * hh,  // top-right
        center - right * hw + up * hh,  // top-left
    ]
}
```

#### `dimensions: simd_float3` — which axis is what

Full extents (**not** half-extents), in **meters**, in the element's **local** frame:

| | `.x` | `.y` | `.z` |
|---|---|---|---|
| **Wall** | width (length along the wall) | height (floor→ceiling) | thickness — **effectively 0** |
| **Door / Window / Opening** | width | height | **0** (they are planar cut-outs) |
| **Floor** (iOS 17+) | bbox extent | bbox extent | ~0 — **use `polygonCorners` instead** |
| **Object** | width | height | depth |

> **Critical gotcha:** RoomPlan walls are **zero-thickness planes**. `dimensions.z` is ~0. RoomPlan does *not* measure wall thickness. If you need thickness for a floor plan, you must infer it (e.g. from paired parallel walls) or assume a constant. Any "0.2 m wall thickness" you see in sample code is the *renderer* extruding the plane, not measured data.

Objects are **cuboid approximations** — a real L-shaped sofa still returns one box; the `SofaType.lShaped` attribute is how you learn its true shape.

#### `category: Surface.Category`

```swift
public enum Category: Codable, Sendable, Equatable, Hashable {
    case wall
    case opening
    case window
    case door(isOpen: Bool)          // ← payload! not a simple case
    @available(iOS 17.0, *) case floor
}
```

`door` carries an associated `isOpen: Bool`. This breaks naive `switch` / `==` / `CaseIterable` usage — `Surface.Category` is **not** `CaseIterable`, unlike `Object.Category`. Match with `case .door(let isOpen)`.

#### `confidence: CapturedRoom.Confidence`

```swift
public enum Confidence: Codable, Sendable, Equatable, Hashable {
    case high, medium, low
}
```

Not `Comparable` and not `CaseIterable`. If you want to filter/sort, map it yourself:

```swift
extension CapturedRoom.Confidence {
    var score: Int {
        switch self {
        case .high: 2
        case .medium: 1
        case .low: 0
        @unknown default: 0
        }
    }
}
```

> **`@unknown default` is mandatory, not optional.** RoomPlan ships with library evolution enabled (`-enable-library-evolution`), so **every** RoomPlan enum is **non-frozen**. Under Swift 6 an exhaustive switch without `@unknown default` is a **hard error**, not a warning:
> `error: switch covers known cases, but 'CapturedRoom.Confidence' may have additional unknown values, possibly added in future versions`
> This applies to `Confidence`, `Surface.Category`, `Surface.Edge`, `Object.Category`, `Section.Label`, `Instruction`, and every `*Error` enum. Verified by compiling against the iOS 26.4 SDK with `-swift-version 6`.

#### `identifier` / `parentIdentifier`

- `identifier: UUID` — per-element, stable **within one scan session** (the live `didUpdate` stream keeps the same UUID as an element is refined). **Regenerated** by `RoomBuilder` for the final room and by `StructureBuilder`. Never persist as a cross-scan key.
- `parentIdentifier: UUID?` (iOS 17+) — hierarchy. Windows/doors point at their host **wall**; a chair points at its **table**; a dishwasher points at its **storage** unit. This is the join key for building a tree. **[external: WWDC23]**

```swift
// Group openings by their host wall.
let byWall = Dictionary(grouping: room.windows + room.doors) { $0.parentIdentifier }
for wall in room.walls {
    let cutouts = byWall[wall.identifier] ?? []
    print("wall \(wall.identifier) has \(cutouts.count) cut-outs")
}
```

#### `curve: Surface.Curve?`

Non-nil only for **curved walls**. Otherwise `nil` (the overwhelmingly common case).

```swift
public struct Curve: Codable, Sendable {
    @available(iOS 17.0, *) public var center: simd_float2 { get }
    public var radius:     Float { get }
    public var startAngle: Measurement<UnitAngle> { get }
    public var endAngle:   Measurement<UnitAngle> { get }
}
```

`radius` is in meters. Angles are `Measurement<UnitAngle>` — **always call `.converted(to: .radians).value`**, never assume the stored unit:

```swift
if let curve = wall.curve {
    let a0 = Float(curve.startAngle.converted(to: .radians).value)
    let a1 = Float(curve.endAngle.converted(to: .radians).value)
    let arcLength = curve.radius * abs(a1 - a0)
}
```

`center` is `simd_float2` (iOS 17+) — the arc center in the wall's local XZ plane.

#### `completedEdges: Set<Surface.Edge>`

```swift
public enum Edge: CaseIterable, Codable, Sendable { case top, right, bottom, left }
```

Which edges of the surface the user actually scanned to completion. `completedEdges.count < 4` during a live scan means "keep scanning". Excellent signal for driving your own coaching UI. In a final `RoomBuilder` output it is usually complete.

#### `polygonCorners: [simd_float3]` (iOS 17+)

The real, possibly non-rectangular outline — **slanted walls and floors**. In **local** coordinates; multiply through `transform` to get world space. For floors this is the only correct representation; `dimensions` is just the bbox.

```swift
func worldPolygon(of surface: CapturedRoom.Surface) -> [simd_float3] {
    surface.polygonCorners.map { local in
        let p = surface.transform * simd_float4(local.x, local.y, local.z, 1)
        return simd_float3(p.x, p.y, p.z)
    }
}
```

### 1.3 `CapturedRoom.Object`

```swift
public struct Object: Codable, Sendable {
    public var category:   Object.Category { get }
    public var confidence: CapturedRoom.Confidence { get }
    public var dimensions: simd_float3   { get }   // full extents, meters, local
    public var transform:  simd_float4x4 { get }   // centered, same convention as Surface
    public var identifier: UUID { get }
    @available(iOS 17.0, *) public var attributes: [any CapturedRoomAttribute] { get }
    @available(iOS 17.0, *) public var story: Int { get }
    @available(iOS 17.0, *) public var parentIdentifier: UUID? { get }

    @available(iOS 17.0, *)
    public func attribute<T>(of attributeType: T.Type) -> T? where T: CapturedRoomAttribute
}
```

Same `transform` convention as `Surface`: **centered**, orthonormal, no scale. So an object's footprint on the floor is `transform.columns.3.y - dimensions.y/2`.

Typed attribute lookup is the clean API — avoid casting through the existential array:

```swift
for sofa in room.objects where sofa.category == .sofa {
    if let type = sofa.attribute(of: SofaType.self) {
        print("sofa is \(type.rawValue)")   // rectangular | lShaped | lShapedExtension | singleSeat | unidentified
    }
}
```

### 1.4 `CapturedRoom.Section` (iOS 17+)

```swift
public struct Section: Codable, Sendable {
    public var label:  Section.Label { get }
    public var center: simd_float3   { get }
    @available(iOS 17.0, *) public var story: Int { get }

    public enum Label: String, Codable, Sendable {
        case livingRoom, bedroom, bathroom, kitchen, diningRoom, unidentified
    }
}
```

Note `Section` exposes only `label`, `center`, `story` — **there is no membership list**. It does not tell you which objects belong to which section. If you need that, assign objects to the nearest section center yourself:

```swift
func nearestSection(to object: CapturedRoom.Object,
                    in room: CapturedRoom) -> CapturedRoom.Section? {
    let p = simd_float3(object.transform.columns.3.x,
                        object.transform.columns.3.y,
                        object.transform.columns.3.z)
    return room.sections.min { simd_distance($0.center, p) < simd_distance($1.center, p) }
}
```

---

## 2. Complete category lists (iOS 26.4 SDK)

### 2.1 `CapturedRoom.Object.Category` — **16 cases**, `CaseIterable`

```swift
public enum Category: Codable, Sendable, CaseIterable {
    case storage
    case refrigerator
    case stove
    case bed
    case sink
    case washerDryer
    case toilet
    case bathtub
    case oven
    case dishwasher
    case table
    case sofa
    case chair
    case fireplace
    case television
    case stairs
}
```

That is the **complete and current** list. **No cases were added in iOS 18, 19/26, or 26.4** — this is identical to the iOS 16 launch set. Anything you need beyond these 16 (lamps, rugs, plants, artwork, doors-as-objects, kitchen islands, desks, wardrobes) you must detect yourself — which is exactly why a vision-model side-channel on the camera frames (§4) is the right architecture.

`.stairs` is present but notoriously unreliable.

### 2.2 `CapturedRoom.Surface.Category` — **5 cases**, NOT `CaseIterable`

```swift
public enum Category: Codable, Sendable, Equatable, Hashable {
    case wall
    case opening
    case window
    case door(isOpen: Bool)
    @available(iOS 17.0, *) case floor
}
```

No `.ceiling`. RoomPlan does not model ceilings — infer the ceiling plane from wall height.

### 2.3 Object attribute enums (iOS 17+), all `String`-raw + `CaseIterable`

| Enum | Cases | Applies to |
|---|---|---|
| `ChairType` | `dining`, `stool`, `swivel`, `unidentified` | chair |
| `ChairLegType` | `four`, `star`, `unidentified` | chair |
| `ChairArmType` | `existing`, `missing` | chair |
| `ChairBackType` | `existing`, `missing` | chair |
| `SofaType` | `rectangular`, `lShaped`, `lShapedExtension`, `singleSeat`, `unidentified` | sofa |
| `TableType` | `coffee`, `dining`, `unidentified` | table |
| `TableShapeType` | `rectangular`, `circularElliptic`, `lShaped`, `unidentified` | table |
| `StorageType` | `cabinet`, `shelf` | storage |

Discover programmatically:

```swift
for category in CapturedRoom.Object.Category.allCases {
    let types = category.supportedAttributeTypes            // [any CapturedRoomAttribute.Type]
    let combos = category.supportedCombinations             // [[any CapturedRoomAttribute]]
    print(category, types.count, combos.count)
}
```

---

## 3. World coordinate system

RoomPlan emits everything in the **ARKit world coordinate space of the underlying `ARSession`**. There is no RoomPlan-specific frame.

- **Units:** meters. Always. Every `Float` in `dimensions`, `transform.columns.3`, `Curve.radius`, `Section.center`, `polygonCorners`.
- **Handedness:** right-handed.
- **Up axis:** **+Y is up**, opposite gravity. −Z is "forward" from the device's initial pose, +X to its right.
- **Gravity alignment:** yes. RoomPlan requires `ARWorldTrackingConfiguration`, whose default `worldAlignment` is `.gravity`. So the Y axis is physically vertical and floors come out horizontal (`floor.transform.columns.1 ≈ (0,1,0)`). Walls are vertical planes; their normals lie in the XZ plane.
- **Origin:** the **device's position and heading at the moment the `ARSession` started** (not when `RoomCaptureSession.run` was called, if you supplied your own session). The origin's Y sits at device height, so **the floor is at negative Y** (typically ≈ −1.2 to −1.6 m). Do not assume floor Y == 0.
- **Heading:** with `.gravity`, the XZ orientation is arbitrary (device-relative), **not** compass-aligned. To get true north you would need `.gravityAndHeading` — but RoomPlan is documented/reported to misbehave with it, and it is not the supported path. Treat the room's yaw as arbitrary and derive your own "primary axis" from the longest wall.

Deriving floor level and a canonical yaw:

```swift
/// Floor plane Y. Prefer the real floor; fall back to the wall bottoms.
func floorY(of room: CapturedRoom) -> Float {
    if let floor = room.floors.first { return floor.transform.columns.3.y }
    return room.walls.map { $0.transform.columns.3.y - $0.dimensions.y / 2 }.min() ?? 0
}

/// Yaw (radians about +Y) of the longest wall — a stable canonical orientation.
func canonicalYaw(of room: CapturedRoom) -> Float {
    guard let longest = room.walls.max(by: { $0.dimensions.x < $1.dimensions.x })
    else { return 0 }
    let right = longest.transform.columns.0
    return atan2(right.z, right.x)
}
```

For a 2D floor plan, project by **dropping Y** and using (x, z). Note that world +Z points "toward the viewer"; to get a conventional top-down plan with north up you generally plot `(x, -z)`.

---

## 4. RoomCaptureView vs RoomCaptureSession vs custom ARSession — and getting camera frames

### 4.1 The three tiers

| | `RoomCaptureView` | `RoomCaptureSession` | `RoomCaptureSession(arSession:)` |
|---|---|---|---|
| Coaching UI | **built in, free** | none — you build it | none — you build it |
| Live 3D preview | built in | you render it | you render it |
| Post-processing | automatic | you call `RoomBuilder` | you call `RoomBuilder` |
| ARSession | owned, exposed via `.captureSession.arSession` | owned, exposed via `.arSession` | **yours** |
| iOS | 16+ | 16+ | **17+** |

```swift
@available(iOS 16.0, *)
@MainActor public class RoomCaptureView: UIView {
    public var captureSession: RoomCaptureSession! { get }
    weak public var delegate: (any RoomCaptureViewDelegate)?
    public var isModelEnabled: Bool { get set }
    public override init(frame: CGRect)
    @available(iOS 17.0, *) public init(frame: CGRect, arSession: ARSession)   // ← iOS 17
}

@available(iOS 16.0, *)
public class RoomCaptureSession {
    public init()
    @available(iOS 17.0, *) @_disfavoredOverload
    public init(arSession: ARSession? = nil)                                   // ← iOS 17

    public func run(configuration: Configuration)
    public func stop()
    @available(iOS 17.0, *) @_disfavoredOverload
    public func stop(pauseARSession: Bool = true)                              // ← iOS 17

    public struct Configuration { public var isCoachingEnabled: Bool; public init() }

    weak public var delegate: (any RoomCaptureSessionDelegate)?
    public var arSession: ARSession                                            // ← always accessible
    public static var isSupported: Bool { get }
}
```

**How to get the live coaching UI:** use `RoomCaptureView`. That is the *only* way to get Apple's animated wall/door/object overlay, the ARCoachingOverlay, and the VoiceOver guidance for free. `isCoachingEnabled` on `RoomCaptureSession.Configuration` only controls the ARKit coaching overlay + `Instruction` emission; the rich visualizer belongs to the view.

`isModelEnabled` toggles the live 3D model rendering inside `RoomCaptureView`.

### 4.2 Getting `ARFrame` camera images during a scan — **yes, two ways**

**`RoomCaptureSession` always exposes `.arSession`, even when you didn't supply one** (`public var arSession: ARSession`). So you do **not** strictly need the iOS 17 custom-session initializer just to read frames. But supplying your own session is still the better architecture, because you control the configuration and its lifetime.

**Key constraint:** `ARSession` has exactly **one** `delegate` slot, and RoomPlan uses it internally. Setting `arSession.delegate = self` puts you in a fight with RoomPlan over a slot the framework needs. It may appear to work; it is not contractual, and it's the fastest way to break tracking or starve RoomPlan of frames.

> **Recommended: poll `arSession.currentFrame` on a `CADisplayLink`.** No delegate contention, no `ARFrame` retention warnings, and you get natural rate-limiting — which matters because you're feeding a vision model at ~0.5–2 Hz, not 60 Hz.

#### Working code — frame pump + RoomPlan, Swift 6 concurrency-clean

```swift
import ARKit
import CoreVideo
import RoomPlan
import UIKit

/// Pulls camera frames out of a live RoomPlan scan for downstream vision work,
/// without contending for the ARSession delegate slot.
@MainActor
final class ScanFramePump {

    /// Emitted snapshot. Deliberately does NOT hold the ARFrame.
    struct Snapshot: @unchecked Sendable {
        let pixelBuffer: CVPixelBuffer     // deep-copied, safe to hold
        let cameraTransform: simd_float4x4 // camera → world (same frame as CapturedRoom)
        let intrinsics: simd_float3x3
        let timestamp: TimeInterval
    }

    private weak var arSession: ARSession?
    private var link: CADisplayLink?
    private var lastEmitted: TimeInterval = 0
    private let interval: TimeInterval
    private let onSnapshot: @MainActor (Snapshot) -> Void

    init(arSession: ARSession,
         framesPerSecond: Double = 1.0,
         onSnapshot: @escaping @MainActor (Snapshot) -> Void) {
        self.arSession = arSession
        self.interval = 1.0 / framesPerSecond
        self.onSnapshot = onSnapshot
    }

    func start() {
        stop()
        let link = CADisplayLink(target: self, selector: #selector(tick))
        // Cheap wake-ups; we throttle precisely in tick().
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 10, maximum: 30, preferred: 15)
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    func stop() {
        link?.invalidate()
        link = nil
    }

    @objc private func tick() {
        // `currentFrame` is a snapshot read; we must not retain the ARFrame.
        guard let frame = arSession?.currentFrame else { return }
        guard frame.timestamp - lastEmitted >= interval else { return }
        guard frame.camera.trackingState.isUsable else { return }
        lastEmitted = frame.timestamp

        guard let copy = Self.deepCopy(frame.capturedImage) else { return }

        onSnapshot(Snapshot(pixelBuffer: copy,
                            cameraTransform: frame.camera.transform,
                            intrinsics: frame.camera.intrinsics,
                            timestamp: frame.timestamp))
        // `frame` goes out of scope here — ARKit reclaims it immediately.
    }

    /// ARKit recycles `capturedImage` buffers. Holding one past this call stalls
    /// the camera pipeline ("delegate is retaining N ARFrames"). Always copy.
    private static func deepCopy(_ src: CVPixelBuffer) -> CVPixelBuffer? {
        var dst: CVPixelBuffer?
        let attrs: [CFString: Any] = [
            kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary
        ]
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault,
            CVPixelBufferGetWidth(src),
            CVPixelBufferGetHeight(src),
            CVPixelBufferGetPixelFormatType(src),
            attrs as CFDictionary,
            &dst)
        guard status == kCVReturnSuccess, let dst else { return nil }

        CVPixelBufferLockBaseAddress(src, .readOnly)
        CVPixelBufferLockBaseAddress(dst, [])
        defer {
            CVPixelBufferUnlockBaseAddress(dst, [])
            CVPixelBufferUnlockBaseAddress(src, .readOnly)
        }

        // ARKit gives 420f (bi-planar YCbCr) — copy every plane.
        let planes = max(1, CVPixelBufferGetPlaneCount(src))
        for p in 0..<planes {
            guard let s = CVPixelBufferGetBaseAddressOfPlane(src, p),
                  let d = CVPixelBufferGetBaseAddressOfPlane(dst, p) else { return nil }
            let sBytes = CVPixelBufferGetBytesPerRowOfPlane(src, p)
            let dBytes = CVPixelBufferGetBytesPerRowOfPlane(dst, p)
            let height = CVPixelBufferGetHeightOfPlane(src, p)
            let width  = min(sBytes, dBytes)
            for row in 0..<height {
                memcpy(d.advanced(by: row * dBytes),
                       s.advanced(by: row * sBytes),
                       width)
            }
        }
        return dst
    }
}

private extension ARCamera.TrackingState {
    var isUsable: Bool {
        if case .normal = self { return true }
        return false
    }
}
```

#### Wiring it to a custom `ARSession` + `RoomCaptureView` (iOS 17+)

This is the configuration you want for Ledge: Apple's coaching UI **and** your own frames.

```swift
import ARKit
import RoomPlan
import UIKit

@available(iOS 17.0, *)
@MainActor
final class RoomScanViewController: UIViewController {

    private let arSession = ARSession()
    private lazy var captureView = RoomCaptureView(frame: .zero, arSession: arSession)
    private var pump: ScanFramePump?
    private let roomBuilder = RoomBuilder(options: [.beautifyObjects])

    override func viewDidLoad() {
        super.viewDidLoad()

        guard RoomCaptureSession.isSupported else {
            showUnsupported()   // no LiDAR, or Simulator — see §7
            return
        }

        captureView.frame = view.bounds
        captureView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        captureView.delegate = self
        view.addSubview(captureView)

        pump = ScanFramePump(arSession: arSession, framesPerSecond: 1.0) { [weak self] snap in
            self?.handle(snap)
        }
    }

    func startScan() {
        var config = RoomCaptureSession.Configuration()
        config.isCoachingEnabled = true
        captureView.captureSession.run(configuration: config)
        pump?.start()
    }

    func stopScan() {
        pump?.stop()
        // pauseARSession: false keeps the world origin alive for a follow-up
        // room scan in the SAME coordinate system (see §6.3 MultiRoom).
        captureView.captureSession.stop(pauseARSession: false)
    }

    private func handle(_ snap: ScanFramePump.Snapshot) {
        // Hand off to your vision model. `cameraTransform` is in the SAME world
        // frame as every CapturedRoom transform, so you can project a detection
        // straight back onto a wall.
        Task.detached(priority: .utility) {
            // await visionService.classify(snap)
        }
    }

    private func showUnsupported() { /* present replay / mock path */ }
}

@available(iOS 17.0, *)
extension RoomScanViewController: RoomCaptureViewDelegate {
    // Return true to let RoomCaptureView run RoomBuilder and show the result.
    // Return false to take the raw CapturedRoomData and process it yourself.
    nonisolated func captureView(shouldPresent roomDataForProcessing: CapturedRoomData,
                                 error: (any Error)?) -> Bool {
        true
    }

    nonisolated func captureView(didPresent processedResult: CapturedRoom,
                                 error: (any Error)?) {
        guard error == nil else { return }
        Task { @MainActor in self.finish(with: processedResult) }
    }

    @MainActor private func finish(with room: CapturedRoom) { /* persist, §8 */ }
}
```

> `RoomCaptureViewDelegate` inherits from `NSCoding`, so your conforming type must be an `NSObject` subclass (a `UIViewController` is). Both methods have default implementations, so you can implement only what you need.

#### The scene-depth trap **[external]**

If you need `frame.sceneDepth` **as well as** RoomPlan, note that RoomPlan reconfigures your `ARSession` on `run()` and **drops `.sceneDepth` from `frameSemantics`**. Reported workaround: after RoomPlan has started, re-run your own configuration with scene depth enabled.

```swift
// In captureSession(_:didStartWith:) — AFTER RoomPlan has configured the session.
func captureSession(_ session: RoomCaptureSession,
                    didStartWith configuration: RoomCaptureSession.Configuration) {
    let cfg = ARWorldTrackingConfiguration()
    cfg.sceneReconstruction = .mesh
    if ARWorldTrackingConfiguration.supportsFrameSemantics(.sceneDepth) {
        cfg.frameSemantics.insert(.sceneDepth)
    }
    // Do NOT pass .resetTracking / .removeExistingAnchors — that would nuke the
    // world origin and invalidate every CapturedRoom transform.
    session.arSession.run(cfg, options: [])
}
```

This is unsupported/fragile. If you only need RGB frames (the Ledge case), **don't do this** — plain `frame.capturedImage` is always present.

#### Projecting a vision detection back onto the room

Because `frame.camera.transform` and `CapturedRoom` transforms share one world frame, a 2D detection can be ray-cast onto a wall:

```swift
/// Convert a normalized image point + camera pose into a world-space ray.
func worldRay(normalizedPoint p: CGPoint,
              snapshot s: ScanFramePump.Snapshot,
              imageSize: CGSize) -> (origin: simd_float3, direction: simd_float3) {
    let px = Float(p.x * imageSize.width)
    let py = Float(p.y * imageSize.height)
    let K = s.intrinsics
    let camDir = simd_normalize(simd_float3((px - K[2][0]) / K[0][0],
                                            -(py - K[2][1]) / K[1][1],
                                            -1))   // ARKit camera looks down -Z
    let R = simd_float3x3(simd_float3(s.cameraTransform.columns.0.x, s.cameraTransform.columns.0.y, s.cameraTransform.columns.0.z),
                          simd_float3(s.cameraTransform.columns.1.x, s.cameraTransform.columns.1.y, s.cameraTransform.columns.1.z),
                          simd_float3(s.cameraTransform.columns.2.x, s.cameraTransform.columns.2.y, s.cameraTransform.columns.2.z))
    let origin = simd_float3(s.cameraTransform.columns.3.x,
                             s.cameraTransform.columns.3.y,
                             s.cameraTransform.columns.3.z)
    return (origin, simd_normalize(R * camDir))
}

/// Intersect that ray with a surface's plane; nil if it misses the bounded quad.
func hit(_ surface: CapturedRoom.Surface,
         origin: simd_float3, direction: simd_float3) -> simd_float3? {
    let t = surface.transform
    let center = simd_float3(t.columns.3.x, t.columns.3.y, t.columns.3.z)
    let normal = simd_float3(t.columns.2.x, t.columns.2.y, t.columns.2.z)
    let denom = simd_dot(normal, direction)
    guard abs(denom) > 1e-6 else { return nil }
    let d = simd_dot(normal, center - origin) / denom
    guard d > 0 else { return nil }
    let p = origin + direction * d

    // Bounds-check in the surface's local frame.
    let right = simd_float3(t.columns.0.x, t.columns.0.y, t.columns.0.z)
    let up    = simd_float3(t.columns.1.x, t.columns.1.y, t.columns.1.z)
    let rel = p - center
    guard abs(simd_dot(rel, right)) <= surface.dimensions.x / 2,
          abs(simd_dot(rel, up))    <= surface.dimensions.y / 2 else { return nil }
    return p
}
```

---

## 5. Session lifecycle and `RoomBuilder`

### 5.1 `RoomCaptureSessionDelegate`

```swift
@available(iOS 16.0, *)
public protocol RoomCaptureSessionDelegate: AnyObject {
    func captureSession(_ s: RoomCaptureSession, didUpdate room: CapturedRoom)
    func captureSession(_ s: RoomCaptureSession, didAdd room: CapturedRoom)
    func captureSession(_ s: RoomCaptureSession, didChange room: CapturedRoom)
    func captureSession(_ s: RoomCaptureSession, didRemove room: CapturedRoom)
    func captureSession(_ s: RoomCaptureSession, didProvide instruction: RoomCaptureSession.Instruction)
    func captureSession(_ s: RoomCaptureSession, didStartWith configuration: RoomCaptureSession.Configuration)
    func captureSession(_ s: RoomCaptureSession, didEndWith data: CapturedRoomData, error: (any Error)?)
}
```

**All seven have default (empty) implementations** via a protocol extension — implement only what you need. The protocol is `AnyObject`-constrained and `delegate` is `weak`.

Ordering and semantics:

1. `didStartWith(configuration:)` — after `run()`, once ARKit is configured. The only safe place to touch the ARSession config.
2. `didAdd` / `didChange` / `didRemove` — fine-grained deltas. **Careful:** the parameter is the *whole* `CapturedRoom`, containing only the added/changed/removed elements — it is a *diff payload shaped like a room*, not the full room.
3. `didUpdate(room:)` — the **complete current room**, coarse-grained. This is what you render. Fires frequently; keep it cheap.
4. `didProvide(instruction:)` — live coaching. Drive your own HUD from this if you're not using `RoomCaptureView`.
5. `didEndWith(data:error:)` — after `stop()`. Gives you `CapturedRoomData` (the raw scan) — **this is your serialization checkpoint** (§8).

```swift
public enum Instruction {
    case moveCloseToWall, moveAwayFromWall, slowDown, turnOnLight, normal, lowTexture
}

public enum CaptureError: LocalizedError {
    case exceedSceneSizeLimit, worldTrackingFailure, invalidARConfiguration,
         deviceTooHot, deviceNotSupported, internalError
}
```

Note `Instruction` and `CaptureError` are **not** `CaseIterable` and carry no localized user-facing strings beyond `errorDescription` on the error. You must supply your own instruction copy.

### 5.2 `RoomBuilder`

```swift
@available(iOS 16.0, *)
public class RoomBuilder {
    public init(options: ConfigurationOptions)
    public func capturedRoom(from capturedRoomData: CapturedRoomData) async throws -> CapturedRoom

    public struct ConfigurationOptions: OptionSet {
        public static let beautifyObjects: ConfigurationOptions
    }

    public enum BuildError: LocalizedError {
        case insufficientInput, invalidInput, exceedSceneSizeLimit,
             deviceNotSupported, internalError
    }
}
```

- `.beautifyObjects` snaps objects to walls, squares things up, cleans the floor polygon. **Effectively always want this.** It is the only option.
- `capturedRoom(from:)` is `async throws`, takes a few seconds, and runs off the main thread.
- **`RoomBuilder` is not `Sendable`.** Under Swift 6 strict concurrency, confine one instance to an actor (or `@MainActor`) rather than sharing it across tasks.
- **`deviceNotSupported`** — `RoomBuilder` requires LiDAR too. You cannot rebuild a room from archived `CapturedRoomData` on a non-LiDAR device. **This is the single most important constraint for the replay path** (§7/§8): archive the finished `CapturedRoom`, not just `CapturedRoomData`.

Full custom-session flow:

```swift
import ARKit
import RoomPlan

@available(iOS 17.0, *)
@MainActor
final class ScanCoordinator: NSObject, RoomCaptureSessionDelegate {

    private let arSession = ARSession()
    private lazy var session = RoomCaptureSession(arSession: arSession)
    private let builder = RoomBuilder(options: [.beautifyObjects])

    private(set) var liveRoom: CapturedRoom?
    private(set) var finalRoom: CapturedRoom?
    var onInstruction: ((RoomCaptureSession.Instruction) -> Void)?

    override init() {
        super.init()
        session.delegate = self
    }

    func start() throws {
        guard RoomCaptureSession.isSupported else {
            throw CapturedRoom.Error.deviceNotSupported
        }
        var config = RoomCaptureSession.Configuration()
        config.isCoachingEnabled = true
        session.run(configuration: config)
    }

    func stop(keepWorldOrigin: Bool = false) {
        session.stop(pauseARSession: !keepWorldOrigin)
    }

    // MARK: RoomCaptureSessionDelegate

    nonisolated func captureSession(_ s: RoomCaptureSession, didUpdate room: CapturedRoom) {
        Task { @MainActor in self.liveRoom = room }
    }

    nonisolated func captureSession(_ s: RoomCaptureSession,
                                    didProvide instruction: RoomCaptureSession.Instruction) {
        Task { @MainActor in self.onInstruction?(instruction) }
    }

    nonisolated func captureSession(_ s: RoomCaptureSession,
                                    didEndWith data: CapturedRoomData,
                                    error: (any Error)?) {
        if let error { print("capture failed: \(error)"); return }
        Task { @MainActor in
            do {
                self.finalRoom = try await self.builder.capturedRoom(from: data)
            } catch {
                print("RoomBuilder failed: \(error)")
            }
        }
    }
}
```

---

## 6. Export

### 6.1 `USDExportOptions`

```swift
public struct USDExportOptions: OptionSet {
    public let rawValue: Int32
    public static let parametric: USDExportOptions  // structured USD hierarchy w/ named nodes
    public static let mesh:       USDExportOptions  // triangle geometry (DEFAULT)
    public static let model:      USDExportOptions  // substitute 3D models via ModelProvider
}
```

`.parametric` is the interesting one for downstream tooling — it writes a semantic USD scene graph (nodes named per wall/door/object) rather than a soup of triangles. Combine with `.mesh` to get both.

### 6.2 The two `export` overloads

```swift
@available(iOS 16.0, *)
public func export(to url: URL,
                   exportOptions: USDExportOptions = .mesh) throws

@available(iOS 17.0, *) @_disfavoredOverload
public func export(to url: URL,
                   metadataURL: URL? = nil,
                   modelProvider: ModelProvider? = nil,
                   exportOptions: USDExportOptions = .mesh) throws
```

The file extension of `url` decides the format: **`.usdz`** (zipped, single file) or **`.usd` / `.usda`**. Wrong/missing extension throws `CapturedRoom.Error.urlMissingFileExtension` / `.urlInvalidFileExtension`.

```swift
public enum Error: LocalizedError {
    case urlInvalidScheme, urlInvalidFilePath, urlMissingFileExtension,
         urlInvalidFileExtension, deviceNotSupported
}
```

`metadataURL` (iOS 17+) writes a side-car mapping **USDZ node name → element `UUID`**, letting you rejoin the exported geometry with the parametric data at render time. **[external: WWDC23]**

```swift
import RoomPlan

func exportRoom(_ room: CapturedRoom, to folder: URL) throws -> URL {
    let usdz = folder.appending(path: "room.usdz")
    let meta = folder.appending(path: "room-metadata.json")
    try room.export(to: usdz,
                    metadataURL: meta,
                    modelProvider: nil,
                    exportOptions: [.parametric, .mesh])
    return usdz
}
```

`.model` requires a `ModelProvider` mapping categories/attribute-combinations to your own USDZ assets:

```swift
@available(iOS 17.0, *)
func modelProvider(assets: URL) throws -> CapturedRoom.ModelProvider {
    var provider = CapturedRoom.ModelProvider()
    try provider.setModelFileURL(assets.appending(path: "chair_dining.usdz"),
                                 for: [ChairType.dining, ChairLegType.four])
    try provider.setModelFileURL(assets.appending(path: "table.usdz"), for: .table)
    return provider
}
```

Throws `ModelProvider.Error.attributeCombinationNotSupported` for a combination the SDK doesn't recognise (validate with `category.supportsCombination(_:)`), or `.nonExistingFile(url:)`.

### 6.3 Multi-room: `StructureBuilder` + `CapturedStructure`

```swift
@available(iOS 17.0, *)
public class StructureBuilder {
    public typealias ConfigurationOptions = RoomBuilder.ConfigurationOptions
    public init(options: ConfigurationOptions)
    public func capturedStructure(from rooms: [CapturedRoom]) async throws -> CapturedStructure

    public enum BuildError: LocalizedError {
        case insufficientInput, invalidInput, invalidRoomLocation,
             exceedSceneSizeLimit, deviceNotSupported, internalError
    }
}

@available(iOS 17.0, *)
public struct CapturedStructure: Codable, Sendable {
    public var rooms: [CapturedRoom] { get }
    public var walls, doors, windows, openings, floors: [Surface] { get }
    public var objects:  [Object]  { get }
    public var sections: [Section] { get }
    public var identifier: UUID { get }
    public var version: Int { get }
    public func export(to url: URL, metadataURL: URL? = nil,
                       modelProvider: ModelProvider? = nil,
                       exportOptions: USDExportOptions = .mesh) throws
}
```

**Hard precondition:** every input `CapturedRoom` must live in **the same ARKit world coordinate system**, or you get `BuildError.invalidRoomLocation`. Two supported ways to guarantee that **[external: WWDC23]**:

**(a) Continuous ARSession** — same visit, walk room to room:

```swift
session.run(configuration: config)
session.stop(pauseARSession: false)   // ← keeps the world origin alive
session.run(configuration: config)    // room 2, same coordinate frame
session.stop()                        // done
```

**(b) ARWorldMap relocalization** — different day:

```swift
// After scan 1: persist the map.
arSession.getCurrentWorldMap { map, _ in
    guard let map else { return }
    if let data = try? NSKeyedArchiver.archivedData(withRootObject: map,
                                                    requiringSecureCoding: true) {
        try? data.write(to: mapURL)
    }
}

// Before scan 2: relocalize into it, THEN start RoomPlan.
let data = try Data(contentsOf: mapURL)
let map = try NSKeyedUnarchiver.unarchivedObject(ofClass: ARWorldMap.self, from: data)
let cfg = ARWorldTrackingConfiguration()
cfg.initialWorldMap = map
session.arSession.run(cfg, options: [])
// wait for camera.trackingState == .normal (relocalization complete), then:
session.run(configuration: config)
```

Then merge:

```swift
@available(iOS 17.0, *)
func merge(_ rooms: [CapturedRoom]) async throws -> CapturedStructure {
    let builder = StructureBuilder(options: [.beautifyObjects])
    return try await builder.capturedStructure(from: rooms)
}
```

**[external: WWDC23]** Recommended envelope: single-storey residential, **≤ ~2,000 sq ft / 186 m²** total, ≥ 50 lux.

---

## 7. Device requirements, Info.plist, and the Simulator

### 7.1 Hardware

- **LiDAR is mandatory.** RoomPlan does not run on any non-LiDAR device — no degraded mode, no fallback.
- Supported: iPhone 12 Pro / Pro Max and later **Pro / Pro Max** models; iPad Pro 11″ (2nd gen+) and 12.9″ (4th gen+). Base and Plus iPhones, iPhone SE/16e, and non-Pro iPads have **no LiDAR** and are out.
- **A12 Bionic or later** (implied by LiDAR-era hardware anyway).
- **iOS 16.0+** for the core API; **iOS 17.0+** for floors, sections, story, `parentIdentifier`, `polygonCorners`, attributes, `ModelProvider`, custom `ARSession`, and `StructureBuilder`. Target **iOS 17** as your floor — the iOS 16 subset is missing too much.

### 7.2 The one API gate

```swift
guard RoomCaptureSession.isSupported else { /* unsupported path */ }
```

`RoomCaptureSession.isSupported` is the **only** check you need — it covers LiDAR, OS version, and the Simulator in one call. Do not hand-roll a device-model allowlist; it will rot.

On an unsupported device, everything still **compiles and instantiates**; failures surface at runtime as `RoomCaptureSession.CaptureError.deviceNotSupported`, `RoomBuilder.BuildError.deviceNotSupported`, and `CapturedRoom.Error.deviceNotSupported`.

### 7.3 Info.plist

```xml
<key>NSCameraUsageDescription</key>
<string>Ledge uses the camera and LiDAR scanner to measure and map your room.</string>
```

- **`NSCameraUsageDescription` is required.** Without it the app **crashes** the instant the ARSession starts. This is the only mandatory key.
- No location, motion, or microphone key is needed for RoomPlan itself.
- Optional, if you want to hide the app from LiDAR-less devices on the App Store — but this also blocks install on any non-LiDAR device, so only do it if the whole app is scanning:
  ```xml
  <key>UIRequiredDeviceCapabilities</key>
  <array>
      <string>arkit</string>
      <string>iphone-ipad-minimum-performance-a12</string>
  </array>
  ```
  Note there is **no** `lidar` capability string — you cannot gate on LiDAR via plist. Gate at runtime.

### 7.4 The Simulator — verified empirically

I typechecked a representative RoomPlan program against both SDKs:

```
xcrun swiftc -typecheck -sdk $(xcrun --sdk iphonesimulator --show-sdk-path) \
  -target arm64-apple-ios17.0-simulator rptest.swift   → exit 0
xcrun swiftc -typecheck -sdk $(xcrun --sdk iphoneos --show-sdk-path) \
  -target arm64-apple-ios17.0 rptest.swift             → exit 0
```

`RoomPlan.framework` **is present in the iPhoneSimulator SDK** with a byte-identical module interface (same `user-module-version 2.16.2`; only the target triple and a few transitively-imported frameworks differ).

**Consequences — this is the crux of the mock/replay design:**

| | Simulator |
|---|---|
| `import RoomPlan` | ✅ compiles |
| Reference every type/enum/`Codable` conformance | ✅ works |
| `CapturedRoom` / `CapturedRoomData` decode from JSON | ✅ **works** — pure `Codable`, no hardware |
| `RoomCaptureSession.isSupported` | ❌ **`false`** |
| `ARWorldTrackingConfiguration.isSupported` | ❌ `false` (no ARKit world tracking in Simulator) |
| `RoomCaptureSession.run(_:)` | ❌ no-op / `deviceNotSupported` |
| `RoomBuilder.capturedRoom(from:)` | ❌ throws `.deviceNotSupported` |
| `CapturedRoom.export(to:…)` | ❌ throws `CapturedRoom.Error.deviceNotSupported` |
| `RoomCaptureView` | renders empty; no camera |

You do **not** need `#if targetEnvironment(simulator)` to compile. You **do** need a runtime branch.

**Recommended architecture:** put every RoomPlan capability behind a protocol and inject a replay implementation.

```swift
import Foundation
import RoomPlan

/// `@MainActor` on the protocol is required, not stylistic: the live implementation
/// wraps RoomCaptureSession/RoomCaptureView, which are main-actor-bound and NOT
/// Sendable. A non-isolated protocol here produces, under Swift 6:
///   error: conformance of 'LiveRoomScanner' to protocol 'RoomScanning' crosses
///          into main actor-isolated code and can cause data races
@MainActor
protocol RoomScanning: AnyObject {
    var isAvailable: Bool { get }
    func start() throws
    func stop()
    var onLiveUpdate: ((CapturedRoom) -> Void)? { get set }
    var onFinished:   ((Result<CapturedRoom, any Error>) -> Void)? { get set }
}

/// Simulator / non-LiDAR path: replays a CapturedRoom archived from a real device.
/// Works because CapturedRoom is plain Codable — no hardware, no RoomBuilder.
@MainActor
final class ReplayRoomScanner: RoomScanning {
    var isAvailable: Bool { true }
    var onLiveUpdate: ((CapturedRoom) -> Void)?
    var onFinished:   ((Result<CapturedRoom, any Error>) -> Void)?

    private let fixture: URL
    private var task: Task<Void, Never>?

    init(fixture: URL) { self.fixture = fixture }

    func start() throws {
        let room = try JSONDecoder().decode(CapturedRoom.self,
                                            from: Data(contentsOf: fixture))
        task = Task { @MainActor in
            // Fake a progressive scan so the UI exercises the same code paths.
            for _ in 0..<5 {
                try? await Task.sleep(for: .milliseconds(600))
                if Task.isCancelled { return }
                self.onLiveUpdate?(room)
            }
            self.onFinished?(.success(room))
        }
    }

    func stop() { task?.cancel(); task = nil }
}

@MainActor
func makeScanner(fixture: URL) -> any RoomScanning {
    RoomCaptureSession.isSupported
        ? LiveRoomScanner()                  // your RoomCaptureSession wrapper
        : ReplayRoomScanner(fixture: fixture)
}
```

Capture fixtures once on real hardware (§8), commit the JSON, and the entire downstream pipeline — floor-plan geometry, section assignment, vision-model fusion, UI — becomes unit-testable and Simulator-runnable. **Do not** archive only `CapturedRoomData` for this purpose: rehydrating it needs `RoomBuilder`, which needs LiDAR.

---

## 8. Serialization

Both are `Codable`. Straight from the interface:

```swift
@available(iOS 16.0, *) public struct CapturedRoomData: Codable, Sendable { … }
@available(iOS 16.0, *) public struct CapturedRoom:     Codable, Sendable { … }
@available(iOS 17.0, *) public struct CapturedStructure: Codable, Sendable { … }
```

Note `CapturedRoomData` exposes **only** `init(from:)` and `encode(to:)` — it is an **opaque blob**. No public properties, no way to construct one yourself. You get it exclusively from `didEndWith(data:)`.

| | `CapturedRoomData` | `CapturedRoom` |
|---|---|---|
| Contains | raw scan observations (opaque) | final parametric result |
| Size | **large** (MBs) | **small** (KBs) |
| Inspectable | ✗ | ✓ |
| Re-processable with `RoomBuilder` | ✓ | ✗ |
| Rehydrates without LiDAR | ✗ (`RoomBuilder` needs LiDAR) | ✓ **pure decode** |

**Recommendation: persist both.** `CapturedRoom` is your working record and your Simulator fixture; `CapturedRoomData` is the negative — keep it if you want to re-run `RoomBuilder` after an SDK improvement, or feed `StructureBuilder` later.

```swift
import Foundation
import RoomPlan

enum ScanStore {
    private static let encoder: JSONEncoder = {
        let e = JSONEncoder(); e.outputFormatting = [.sortedKeys]; return e
    }()

    /// Small, inspectable, decodable anywhere (incl. Simulator).
    static func saveRoom(_ room: CapturedRoom, to url: URL) throws {
        try encoder.encode(room).write(to: url, options: .atomic)
    }

    static func loadRoom(_ url: URL) throws -> CapturedRoom {
        try JSONDecoder().decode(CapturedRoom.self, from: Data(contentsOf: url))
    }

    /// Large, opaque; needed only to re-run RoomBuilder / StructureBuilder.
    static func saveRawData(_ data: CapturedRoomData, to url: URL) throws {
        try encoder.encode(data).write(to: url, options: .atomic)
    }

    /// ⚠️ LiDAR-only — throws BuildError.deviceNotSupported in the Simulator.
    static func rebuild(from url: URL) async throws -> CapturedRoom {
        let raw = try JSONDecoder().decode(CapturedRoomData.self,
                                           from: Data(contentsOf: url))
        return try await RoomBuilder(options: [.beautifyObjects]).capturedRoom(from: raw)
    }
}
```

**Versioning caveat.** `CapturedRoom.version` (iOS 17+) is the schema version. Apple has changed the encoded representation between OS releases; a `CapturedRoomData` blob written by an older OS is not guaranteed to decode/rebuild on a newer one. **Store `version` alongside your archive and handle decode failure gracefully** — never let a `DecodingError` on an old fixture crash the app. `CapturedRoom` JSON has proven far more durable in practice than `CapturedRoomData`, another reason to prefer it.

Prefer JSON over `PropertyListEncoder` — `CapturedRoom` contains `Measurement<UnitAngle>` and nested existentials that round-trip more predictably through JSON, and JSON diffs in git.

---

## 9. Pitfalls and accuracy

### 9.1 API pitfalls (from the interface)

1. **`Surface.Category.door(isOpen:)` has a payload.** `Surface.Category` is not `CaseIterable`; `== .door` won't compile as you'd expect. Always `case .door(let isOpen)`.
2. **`Confidence` is not `Comparable`.** Map to `Int` yourself.
3. **Walls have zero thickness.** `dimensions.z ≈ 0`. RoomPlan never measures wall thickness.
4. **No ceilings.** No `.ceiling` surface category. Infer from wall height.
5. **`transform` is centered**, not corner- or base-anchored. Off-by-half-height is the #1 rendering bug.
6. **`dimensions` are full extents**, not half-extents.
7. **Floor is at negative Y**, not 0 — origin sits at device height.
8. **UUIDs are not stable across scans**, and `RoomBuilder` regenerates them. Mint your own persistent IDs.
9. **`didAdd`/`didChange`/`didRemove` deliver a `CapturedRoom`-shaped diff**, not a full room. Only `didUpdate` gives you everything.
10. **`RoomCaptureViewDelegate: NSCoding`** — conformer must be an `NSObject`.
11. **`RoomBuilder` / `RoomCaptureSession` are not `Sendable`.** Under Swift 6 strict concurrency, confine them to an actor. Delegate callbacks arrive `nonisolated`; hop with `Task { @MainActor in … }`. Any abstraction protocol wrapping them must itself be `@MainActor`, or conformance fails with `#ConformanceIsolation` (§7.4).
11b. **Every RoomPlan enum is non-frozen.** `-enable-library-evolution` means exhaustive `switch` without `@unknown default` is a **hard error** in Swift 6 (§1.3). Bites `Confidence`, both `Category` types, `Instruction`, `Section.Label`, and all error enums.
12. **`stop()` vs `stop(pauseARSession:)`** — the no-arg iOS 16 version pauses the ARSession, destroying the world origin. For multi-room you must call `stop(pauseARSession: false)`.
13. **Never pass `.resetTracking` / `.removeExistingAnchors`** when re-running the ARSession mid-flow — it invalidates every transform you've collected.
14. **Don't retain `ARFrame`s.** "The delegate of ARSession is retaining N ARFrames" → camera stalls, device overheats, scan quality collapses. Deep-copy the pixel buffer and drop the frame immediately (§4).
15. **RoomPlan strips `.sceneDepth`** from `frameSemantics` when it configures the session (§4).
16. **`CapturedRoom.export` throws `deviceNotSupported`** — export is *also* LiDAR-gated. Don't plan on exporting USDZ from a Simulator or server.
17. `.stairs` detection and `story` inference are unreliable; treat multi-storey as experimental.

### 9.2 Accuracy characteristics **[external]**

- **Typical dimensional error: ~1–3 cm** for well-lit, well-scanned surfaces within ~3 m.
- iPhone LiDAR itself: **≤2 cm to 3 m**, **3–5 cm from 3–4 m**, degrading sharply **beyond ~4–5 m**. The sensor's usable range is the binding constraint.
- **Error accumulates.** A documented case measured a 6.45 m wall as 6.821 m — **+37 cm (5.7%)**. Long walls and large open plans compound drift. Do not present RoomPlan output as survey-grade.
- **Right angles are not guaranteed.** Walls come back a degree or two off square. If your product needs orthogonality, snap/regularize as a post-process.
- **Practical envelope:** single room **≤ 30 × 30 ft (9 × 9 m)**; multi-room total **≤ ~2,000 sq ft**; **≥ 50 lux**; keep scans **under ~5 minutes** (thermal throttling degrades results and `deviceTooHot` is a real error case).

**Failure modes:**
- **Mirrors and floor-to-ceiling glass** — LiDAR sees through/past them; produces phantom rooms and gross distortion. The worst failure mode.
- **Very dark / matte-black surfaces** — absorb IR, no returns.
- **High ceilings** beyond LiDAR range — walls truncate.
- **Low texture** (blank white walls) — VIO drift; you'll get `.lowTexture` instructions.
- **Sunlight** — ambient IR washes out the sensor near windows.
- **Repeated back-to-back scans** — thermal throttling.

**Mitigations:** surface `Instruction` prominently; use `completedEdges.count == 4` and `confidence == .high` as a real quality gate before accepting a scan; close doors and open curtains; re-scan rather than trusting a low-confidence result.

---

## 10. iOS 18 / iOS 26 status

**There is no new RoomPlan API in iOS 18 or iOS 26.** This is a firm finding, not an absence of evidence: I diffed the shipped iOS 26.4 module interface against the documented iOS 17 surface. Every symbol is gated `@available(iOS 16.0, *)` or `@available(iOS 17.0, *)`. **There is not a single `@available(iOS 18.0, *)`, `iOS 19`, or `iOS 26` annotation anywhere in the 811-line interface.**

Concretely:
- `Object.Category` still has exactly **16** cases — unchanged since iOS 16.
- `Surface.Category` still has **5** — unchanged since iOS 17.
- No new attribute enums beyond the eight `CapturedRoomAttribute` types added in iOS 17.
- No SwiftUI wrapper. `RoomCaptureView` is still a `UIView` requiring `UIViewRepresentable`.
- No async/`AsyncSequence` alternative to the delegate protocol.
- No visionOS availability — RoomPlan remains **iOS/iPadOS only**. (On visionOS the equivalent capability is ARKit's `PlaneDetectionProvider` / `SceneReconstructionProvider`, a completely different API.)
- No macOS availability — you cannot post-process scans on a Mac with `RoomBuilder`.

The module was rebuilt for Swift 6.3 with `Sendable` conformances on the data types (`CapturedRoom`, `CapturedRoomData`, `CapturedStructure`, `Surface`, `Object`, and the enums), which is what makes the `Codable` fixtures safe to pass across concurrency domains. The reference-type classes (`RoomCaptureSession`, `RoomBuilder`, `StructureBuilder`, `RoomCaptureView`) are **not** `Sendable`.

**Read-through for Ledge:** RoomPlan is a **mature, frozen** framework. Apple's investment moved to visionOS spatial APIs. Plan on the 16 object categories being the permanent ceiling, and build your vision-model side-channel (§4) as a first-class component rather than a stopgap — it is not going to be obsoleted by a future RoomPlan release.

---

## Sources

- **iOS 26.4 SDK module interface** (primary, authoritative) — `RoomPlan.framework/Modules/RoomPlan.swiftmodule/arm64e-apple-ios.swiftinterface`, module version 2.16.2
- [Create parametric 3D room scans with RoomPlan — WWDC22 session 10127](https://developer.apple.com/videos/play/wwdc2022/10127/)
- [Explore enhancements to RoomPlan — WWDC23 session 10192](https://developer.apple.com/videos/play/wwdc2023/10192/)
- [CapturedRoom.Surface — Apple Developer Documentation](https://developer.apple.com/documentation/roomplan/capturedroom/surface)
- [RoomPlan Overview — Apple Developer](https://developer.apple.com/augmented-reality/roomplan/)
- [3D Parametric Room Representation with RoomPlan — Apple Machine Learning Research](https://machinelearning.apple.com/research/roomplan)
- [DevForums 707998 — Use the transform and dimensions to generate 4 corner points](https://developer.apple.com/forums/thread/707998)
- [DevForums 710134 — ARSession and RoomCaptureSession](https://developer.apple.com/forums/thread/710134)
- [DevForums 763400 — RoomCaptureSession custom ARSession missing SceneDepth](https://developer.apple.com/forums/thread/763400)
- [DevForums 782990 — The delegate of ARSession is retaining x ARFrames](https://developer.apple.com/forums/thread/782990)
- [DevForums 718576 — Creating Floor Plan with RoomPlan](https://developer.apple.com/forums/thread/718576)
- [RoomPlan is Awful and it's Great! — it-jim](https://www.it-jim.com/blog/roomplan-framework-by-apple/)
- [Apple RoomPlan API Integration for Innovative AR Apps — it-jim](https://www.it-jim.com/blog/apple-roomplan-api/)
- [iPhone LiDAR Accuracy for Construction — SimplyWise](https://www.simplywise.com/blog/iphone-lidar-construction-accuracy/)
- [Apple's RoomPlan overview — Volpis](https://volpis.com/blog/apple-roomplan-overview/)
- [Create a 2D floor plan with RoomPlan and SpriteKit — To The Root](https://totheroot.io/article/create-a-2-d-floor-plan-with-room-plan-and-sprite-kit-part-i)
