import CoreGraphics
import CoreVideo
import Foundation
import simd

// MARK: - The ARKit-facing boundary
//
// Everything in WP-6 that does arithmetic consumes the value types below, never
// ARKit types. The adapter that fills them from a live `ARSession` lives in
// `CameraRoomScanner` and contains no arithmetic beyond a coordinate copy, which
// is the same discipline `CapturedRoomConverter` / `CapturedRoomConverter+RoomPlan`
// already follow — and the reason the whole session can be driven from a
// synthetic trajectory in the Simulator (CAMERA-SCAN §9.1).
//
// These names are deliberately prefixed. WP-1/2/3/5 own `PoseSample`,
// `PlaneObservation` and `MaskObservation`; the adapters between those and these
// are a field copy each, listed in `CameraScanPorts`' documentation below.

/// One camera pose, in metres, in ARKit's gravity-aligned world frame.
public struct CameraScanPose: Sendable {
    /// Camera→world. ARKit's camera looks down its own **−Z**.
    public var transform: simd_float4x4
    public var intrinsics: simd_float3x3
    public var imageSize: CGSize
    public var timestamp: TimeInterval
    /// 0…1 from `ARCamera.trackingState`. Poses below 1.0 are *not* geometry.
    public var trackingQuality: Double
    /// 0…1 from exposure duration — a proxy for motion blur.
    public var sharpness: Double
    /// Ambient light in lux, when the session reports it. Below ~120 the scan
    /// degrades and the user needs to be told.
    public var ambientIntensity: Double?

    public init(
        transform: simd_float4x4,
        intrinsics: simd_float3x3 = CameraScanPose.nominalIntrinsics,
        imageSize: CGSize = CGSize(width: 1920, height: 1440),
        timestamp: TimeInterval,
        trackingQuality: Double = 1,
        sharpness: Double = 1,
        ambientIntensity: Double? = nil
    ) {
        self.transform = transform
        self.intrinsics = intrinsics
        self.imageSize = imageSize
        self.timestamp = timestamp
        self.trackingQuality = trackingQuality
        self.sharpness = sharpness
        self.ambientIntensity = ambientIntensity
    }

    public var position: SIMD3<Float> {
        SIMD3(transform.columns.3.x, transform.columns.3.y, transform.columns.3.z)
    }

    /// The direction the camera looks, world space.
    public var forward: SIMD3<Float> {
        let c = transform.columns.2
        return SIMD3(-c.x, -c.y, -c.z)
    }

    /// Compass-style heading of the view direction, radians, about world +Y.
    /// Only differences matter, so the branch cut is irrelevant.
    public var heading: Float {
        let f = forward
        return atan2(f.x, f.z)
    }

    /// Pitch of the view direction, radians. Positive is up. Feeds the tilt cues.
    public var pitch: Float {
        let f = simd_normalize(forward)
        return asin(max(-1, min(1, f.y)))
    }

    /// A 1450 px focal length at 1920 × 1440, which is what a recent iPhone
    /// back camera reports. Used only as a default in tests and previews.
    public static let nominalIntrinsics = simd_float3x3(
        SIMD3(1450, 0, 0), SIMD3(0, 1450, 0), SIMD3(960, 720, 1))

    /// A pose looking horizontally from `position` towards `heading`, with the
    /// given pitch. The trajectory generators and the previews both build poses
    /// this way, so one definition is worth having.
    public static func looking(
        from position: SIMD3<Float>,
        heading: Float,
        pitch: Float = 0,
        timestamp: TimeInterval,
        trackingQuality: Double = 1
    ) -> CameraScanPose {
        // Camera basis: −Z is the view direction, +X right, +Y up.
        let f = simd_normalize(SIMD3<Float>(
            sin(heading) * cos(pitch), sin(pitch), cos(heading) * cos(pitch)))
        var up = SIMD3<Float>(0, 1, 0)
        var right = simd_cross(f, up)
        if simd_length(right) < 1e-4 { right = SIMD3(1, 0, 0) }
        right = simd_normalize(right)
        up = simd_normalize(simd_cross(right, f))
        return CameraScanPose(
            transform: simd_float4x4(
                SIMD4(right.x, right.y, right.z, 0),
                SIMD4(up.x, up.y, up.z, 0),
                SIMD4(-f.x, -f.y, -f.z, 0),
                SIMD4(position.x, position.y, position.z, 1)),
            timestamp: timestamp,
            trackingQuality: trackingQuality)
    }
}

/// One plane ARKit believes in, in world metres. The mirror of `ARPlaneAnchor`
/// with nothing in it we cannot construct in a test.
public struct CameraScanPlane: Sendable, Identifiable {

    /// `ARPlaneAnchor.Classification`, collapsed onto the vocabulary
    /// `RoomSurface.Kind` actually uses. Classification is **not** LiDAR-gated —
    /// it is A12-GPU-gated — which is why it is worth carrying (CAMERA-SCAN §1).
    public enum Kind: String, Sendable {
        case wall, floor, ceiling, door, window, table, seat, unknown
    }

    public var id: UUID
    public var kind: Kind
    /// Anchor→world with the plane's centre already folded into the translation,
    /// so column 3 is the plane's centroid.
    public var transform: simd_float4x4
    /// Full extents in the plane's local frame: x = width, z = depth.
    public var extent: SIMD3<Float>
    /// World-space boundary vertices, when ARKit supplied them.
    public var boundary: [SIMD3<Float>]
    /// Where the device was when this plane was last updated. The shell builder
    /// needs it to reject mirrors — a plane seated *behind* a confident wall.
    public var observedFrom: SIMD3<Float>?
    public var timestamp: TimeInterval

    public init(
        id: UUID = UUID(),
        kind: Kind,
        transform: simd_float4x4,
        extent: SIMD3<Float>,
        boundary: [SIMD3<Float>] = [],
        observedFrom: SIMD3<Float>? = nil,
        timestamp: TimeInterval = 0
    ) {
        self.id = id
        self.kind = kind
        self.transform = transform
        self.extent = extent
        self.boundary = boundary
        self.observedFrom = observedFrom
        self.timestamp = timestamp
    }

    /// Unit normal, world space. ARKit's plane normal is its local +Y.
    public var normal: SIMD3<Float> {
        let c = transform.columns.1
        return simd_normalize(SIMD3(c.x, c.y, c.z))
    }

    public var centre: SIMD3<Float> {
        SIMD3(transform.columns.3.x, transform.columns.3.y, transform.columns.3.z)
    }

    public var isVertical: Bool { abs(normal.y) < 0.35 }
    public var area: Float { extent.x * extent.z }
}

/// A pose plus, optionally, the pixels that went with it. Only the vision pass
/// gets pixels, and only at the governor's analysis rate.
///
/// `@unchecked Sendable` for the same reason `ScanFramePump.Snapshot` is: the
/// buffer is a private deep copy nothing else can reach, and it is never mutated.
public struct CameraScanFrame: @unchecked Sendable {
    public var pose: CameraScanPose
    public var pixelBuffer: CVPixelBuffer?

    public init(pose: CameraScanPose, pixelBuffer: CVPixelBuffer? = nil) {
        self.pose = pose
        self.pixelBuffer = pixelBuffer
    }
}

// MARK: - What the coverage grid tells the session

/// The parts of WP-1's `CoverageSummary` the session's gating actually reads.
///
/// Kept separate from `CoverageSummary` so WP-6 compiles and is testable before
/// WP-1 lands, and so the HUD's presentation concerns (72 arcs, bearings in
/// screen space) never leak into the rung ladder. The adapter is six lines.
public struct CameraScanCoverageReading: Hashable, Sendable {
    /// Fraction of the perimeter arcs seen at all, 0…1.
    public var perimeterSeen: Double
    /// Fraction **of the seen arcs** that were seen from ≥ 2 azimuth bins
    /// separated by ≥ 30°, i.e. that actually triangulate. 0…1.
    public var perimeterTriangulated: Double
    /// Fraction of in-shell floor columns observed, 0…1.
    public var interior: Double
    /// Fraction of seen arcs with the 1.5 m+ band imaged, 0…1.
    public var highBand: Double
    /// Fraction of seen arcs with the 0–0.6 m band imaged, 0…1.
    public var lowBand: Double
    /// Bearing of the largest unseen wedge, radians in room space; nil under 15°.
    public var largestGapBearing: Double?

    public init(
        perimeterSeen: Double = 0,
        perimeterTriangulated: Double = 0,
        interior: Double = 0,
        highBand: Double = 0,
        lowBand: Double = 0,
        largestGapBearing: Double? = nil
    ) {
        self.perimeterSeen = perimeterSeen
        self.perimeterTriangulated = perimeterTriangulated
        self.interior = interior
        self.highBand = highBand
        self.lowBand = lowBand
        self.largestGapBearing = largestGapBearing
    }
}

/// What the shell builder has so far, in RoomPlan's own vocabulary.
public struct CameraScanShellSnapshot: Sendable {
    public var walls: [RawSurface]
    public var floors: [RawSurface]
    public var doors: [RawSurface]
    public var windows: [RawSurface]
    public var openings: [RawSurface]
    /// Walls that were closed by the Manhattan prior rather than observed. The
    /// count is reported, never hidden (CAMERA-SCAN §2.3).
    public var inferredWallCount: Int
    /// Walls all four of whose edges were seen — drives the existing
    /// `wallCompleteness` gate.
    public var completeWallCount: Int
    public var ceilingHeight: Float?

    public init(
        walls: [RawSurface] = [],
        floors: [RawSurface] = [],
        doors: [RawSurface] = [],
        windows: [RawSurface] = [],
        openings: [RawSurface] = [],
        inferredWallCount: Int = 0,
        completeWallCount: Int = 0,
        ceilingHeight: Float? = nil
    ) {
        self.walls = walls
        self.floors = floors
        self.doors = doors
        self.windows = windows
        self.openings = openings
        self.inferredWallCount = inferredWallCount
        self.completeWallCount = completeWallCount
        self.ceilingHeight = ceilingHeight
    }

    public var openingCount: Int { doors.count + windows.count + openings.count }
}

/// What the object lifter has so far.
public struct CameraScanObjectSnapshot: Sendable {
    public var objects: [RawObject]
    /// JPEG crops keyed by `RawObject.identifier`. Unlike the RoomPlan path
    /// there is no re-keying problem: nothing regenerates our identifiers.
    public var crops: [UUID: Data]
    /// Objects whose depth came from the catalogue because the track never had
    /// two views ≥ 30° apart. CAMERA-SCAN §4.2 — the dimension that decides
    /// whether the app says "this will fall on your child".
    public var approximateDepthIDs: Set<UUID>
    /// Tracks discarded for too few sightings, so `droppedObjectCount` is honest.
    public var discardedTrackCount: Int

    public init(
        objects: [RawObject] = [],
        crops: [UUID: Data] = [:],
        approximateDepthIDs: Set<UUID> = [],
        discardedTrackCount: Int = 0
    ) {
        self.objects = objects
        self.crops = crops
        self.approximateDepthIDs = approximateDepthIDs
        self.discardedTrackCount = discardedTrackCount
    }
}

// MARK: - The three ports

/// WP-1's coverage grid, as the session sees it.
///
/// Adapter, when WP-1 lands: `ingest(pose:)` → `CoverageGrid.update(with:)` over
/// a `PoseSample`; `reading()` → six fields of `CoverageSummary`.
@MainActor
public protocol CameraScanCoveragePort: AnyObject {
    func reset()
    func ingest(pose: CameraScanPose)
    func ingest(planes: [CameraScanPlane])
    /// ARKit corrected the pose by this many metres. Everything accumulated
    /// before a large correction is suspect.
    func noteCorrection(_ metres: Double)
    func reading() -> CameraScanCoverageReading
}

/// WP-3's shell builder, as the session sees it.
///
/// Adapter: `ingest` → `WallEvidence.accumulate`; `remove` → the `didRemove`
/// handling that stops ARKit's plane merges accumulating ghost walls.
@MainActor
public protocol CameraScanShellPort: AnyObject {
    func reset()
    func ingest(planes: [CameraScanPlane], pose: CameraScanPose?)
    func remove(planeIDs: [UUID])
    /// A relocalisation moved the world by this much; re-fit or invalidate.
    func invalidate(afterCorrection metres: Double)
    func snapshot() -> CameraScanShellSnapshot
}

/// WP-5's object lifter, as the session sees it.
@MainActor
public protocol CameraScanObjectPort: AnyObject {
    func reset()
    /// Called at the governor's analysis rate, with pixels.
    func ingest(frame: CameraScanFrame, floor: RawSurface?)
    func invalidate(afterCorrection metres: Double)
    /// Crops produced since the last call, for `.capturedFrame` events.
    func takeNewCrops() -> [(objectID: UUID, jpeg: Data)]
    func snapshot() -> CameraScanObjectSnapshot
}

// MARK: - Null implementations

/// The v1 default for every port that has not been wired yet.
///
/// This is not a stub for testing's sake: a scanner whose reconstruction
/// packages are absent must still start, coach, track, govern its thermals and
/// terminate honestly with `.nothingCaptured` rather than crash or claim a room.
@MainActor
public final class NullCoveragePort: CameraScanCoveragePort {
    public init() {}
    public func reset() {}
    public func ingest(pose: CameraScanPose) {}
    public func ingest(planes: [CameraScanPlane]) {}
    public func noteCorrection(_ metres: Double) {}
    public func reading() -> CameraScanCoverageReading { CameraScanCoverageReading() }
}

@MainActor
public final class NullShellPort: CameraScanShellPort {
    public init() {}
    public func reset() {}
    public func ingest(planes: [CameraScanPlane], pose: CameraScanPose?) {}
    public func remove(planeIDs: [UUID]) {}
    public func invalidate(afterCorrection metres: Double) {}
    public func snapshot() -> CameraScanShellSnapshot { CameraScanShellSnapshot() }
}

@MainActor
public final class NullObjectPort: CameraScanObjectPort {
    public init() {}
    public func reset() {}
    public func ingest(frame: CameraScanFrame, floor: RawSurface?) {}
    public func invalidate(afterCorrection metres: Double) {}
    public func takeNewCrops() -> [(objectID: UUID, jpeg: Data)] { [] }
    public func snapshot() -> CameraScanObjectSnapshot { CameraScanObjectSnapshot() }
}
