import Foundation
import simd

// MARK: - The ARKit-facing boundary
//
// Nothing in this directory imports ARKit. The coverage model and the guidance
// engine consume `PoseSample` — a plain value type an ARKit adapter fills in
// four lines — so every claim this package makes can be asserted against
// synthetic trajectories whose answers are known to the millimetre.
//
// See docs/CAMERA-SCAN.md §9.1 for why the boundary is drawn here.

/// One camera pose, with just enough optics to rasterise its view onto the floor.
///
/// The frame is ARKit's: right-handed, Y-up, gravity-aligned, camera looking down
/// its own **−Z**, with `columns.0` right, `columns.1` up and `columns.3` the
/// position in metres.
public struct PoseSample: Sendable, Equatable {

    /// Camera-to-world. Metric, gravity-aligned.
    public var transform: simd_float4x4

    /// Full field of view in radians, measured **about the camera's own axes**:
    /// `x` spans the image's local +X (right) and `y` its local +Y (up).
    ///
    /// Deliberately not "horizontal" and "vertical": a phone held in portrait
    /// rotates the sensor, and the only convention-free statement is the one
    /// made in camera axes. The rasteriser derives world azimuth and elevation
    /// from the transform, so it is correct at any roll.
    public var fieldOfView: SIMD2<Float>

    /// Seconds, on any monotonic clock. Only differences are used.
    public var timestamp: TimeInterval

    /// 0…1 estimate of how usable this frame is: focus, exposure and motion blur
    /// folded into one number. 1 when unknown.
    public var sharpness: Float

    /// False before `trackingState == .normal`, and while relocalising. Poses
    /// that are not tracking are **discarded, never down-weighted** (§3.3).
    public var isTracking: Bool

    public init(
        transform: simd_float4x4,
        fieldOfView: SIMD2<Float>,
        timestamp: TimeInterval,
        sharpness: Float = 1,
        isTracking: Bool = true
    ) {
        self.transform = transform
        self.fieldOfView = fieldOfView
        self.timestamp = timestamp
        self.sharpness = sharpness
        self.isTracking = isTracking
    }

    /// Field of view from a pinhole intrinsics matrix and the image size it was
    /// calibrated for, in the same (sensor) axes.
    public init(
        transform: simd_float4x4,
        intrinsics: simd_float3x3,
        imageSize: SIMD2<Float>,
        timestamp: TimeInterval,
        sharpness: Float = 1,
        isTracking: Bool = true
    ) {
        let fx = max(intrinsics.columns.0.x, 1)
        let fy = max(intrinsics.columns.1.y, 1)
        self.init(
            transform: transform,
            fieldOfView: SIMD2(2 * atan(imageSize.x / (2 * fx)),
                               2 * atan(imageSize.y / (2 * fy))),
            timestamp: timestamp,
            sharpness: sharpness,
            isTracking: isTracking)
    }

    // MARK: Derived

    public var position: SIMD3<Float> {
        SIMD3(transform.columns.3.x, transform.columns.3.y, transform.columns.3.z)
    }

    /// Unit vector the camera looks along.
    public var forward: SIMD3<Float> {
        let c = transform.columns.2
        return simd_normalize(SIMD3(-c.x, -c.y, -c.z))
    }

    public var right: SIMD3<Float> {
        let c = transform.columns.0
        return simd_normalize(SIMD3(c.x, c.y, c.z))
    }

    public var up: SIMD3<Float> {
        let c = transform.columns.1
        return simd_normalize(SIMD3(c.x, c.y, c.z))
    }

    /// World azimuth of `forward`, radians, in the same convention
    /// `RawScanGeometry.yaw` uses: `atan2(z, x)`, so 0 is +X and the angle
    /// increases clockwise seen from above. Positive differences are to the
    /// user's **right**.
    public var heading: Double { Double(CoverageMath.azimuth(forward)) }
}

// MARK: - The grid cell

/// One 10 cm × 10 cm column of the room, floor to ceiling.
///
/// Exactly 8 bytes and trivially copyable, so the whole grid is one contiguous
/// POD array that can be snapshotted verbatim when the app is backgrounded —
/// losing a user's 90-second walk is the worst outcome this feature has
/// (docs/CAMERA-SCAN.md §6.5).
public struct CoverageColumn: Equatable, Sendable {

    /// Azimuth bins this column has been observed **from**: 12 bins of 30°,
    /// bin 0 starting at azimuth 0 (+X) and increasing clockwise from above.
    ///
    /// The load-bearing field. `nonzeroBitCount × 30°` is angular coverage, and
    /// two set bits at circular distance ≥ 2 certify ≥ 30° of triangulation
    /// angle — so the same 12 bits answer both "have I seen it?" and "can I
    /// measure it?". A naive counter reads 100 % on a spin that reconstructs to
    /// nothing; this reads 100 % seen and 0 % triangulated.
    public var directionMask: UInt16 = 0

    /// Height bands imaged at this column.
    /// bit 0 = floor…`bandBoundaries.x`, bit 1 = middle, bit 2 = `bandBoundaries.y`…ceiling.
    public var bandMask: UInt8 = 0

    /// Saturating observation count.
    public var observations: UInt8 = 0

    /// Best single-observation quality, 0…255: sharpness × range suitability ×
    /// incidence.
    public var bestQuality: UInt8 = 0

    /// 0 unknown, 1 free, 2 surface, 3 interior of an object.
    public var occupancy: UInt8 = 0

    /// Quantised outward normal for `occupancy == 2`: high bit set means "known",
    /// low byte is the normal's azimuth in 256ths of a turn. Used to reject
    /// glancing views, which contribute almost nothing to a surface's own depth.
    public var packedNormal: UInt16 = 0

    public init() {}

    /// ≥ 1 observation good enough to count. The threshold lives in
    /// `CoverageGrid.Configuration.seenQuality`.
    public func isSeen(threshold: UInt8) -> Bool { bestQuality >= threshold }

    /// Two viewing directions at least 30° apart — enough baseline for the depth
    /// of whatever is in this column to be measured rather than guessed.
    public var isTriangulated: Bool { CoverageMath.hasTriangulationSpread(directionMask) }
}

// MARK: - The summary the HUD and the gates consume

/// The derived, publishable view of the grid. Small, `Codable`, and computed at
/// 6–10 Hz — faster makes the dial shimmer.
///
/// This is the type that becomes `ScanProgress.coverage`.
public struct CoverageSummary: Codable, Hashable, Sendable {

    /// 72 arcs of 5° of room perimeter, indexed by bearing from the shell
    /// centroid. 0 unseen, 1 seen, 2 triangulated.
    public var perimeter: [UInt8]

    /// Fraction of in-shell floor columns observed well enough to count.
    public var interior: Double

    /// Triangulated arcs ÷ seen arcs. **The honesty number.** A spin drives
    /// `perimeterSeen` to ~1 and this to ~0.
    public var parallax: Double

    /// Fraction of seen arcs whose high band (1.5 m+) was imaged. Weighted
    /// highest for Ledge: tall things fall, and `topHeight` feeds the strike zone.
    public var highBand: Double

    /// Fraction of seen arcs whose low band (0–0.6 m) was imaged. The footprint,
    /// and hence the `b` in `Extents.governingHalfWidth`.
    public var lowBand: Double

    /// Bearing, radians in room space, of the centre of the largest unseen run.
    /// `nil` once no run exceeds 15°.
    public var largestGapBearing: Double?

    /// Angular width of that run, radians. 0 when there is no gap.
    public var largestGapWidth: Double

    /// Metres actually translated. Distinguishes walking from spinning.
    public var pathLength: Double

    /// The user returned to a previously visited pose.
    public var hasClosedLoop: Bool

    /// Largest relocalisation jump ARKit made during the scan, metres — a direct
    /// measurement of accumulated drift, and `nil` until a loop has closed.
    /// **0 means no correction was observed, which is weak evidence rather than
    /// proof of no drift.**
    public var loopClosureResidual: Double?

    public var elapsed: TimeInterval

    /// The room is complete enough that "Done scanning" can become primary.
    /// The object-count half of the rung-1 gate is applied by the scanner, which
    /// is the thing that knows how many objects it found.
    public var isReadyToFinish: Bool

    public init(
        perimeter: [UInt8] = Array(repeating: 0, count: CoverageMath.perimeterArcCount),
        interior: Double = 0,
        parallax: Double = 0,
        highBand: Double = 0,
        lowBand: Double = 0,
        largestGapBearing: Double? = nil,
        largestGapWidth: Double = 0,
        pathLength: Double = 0,
        hasClosedLoop: Bool = false,
        loopClosureResidual: Double? = nil,
        elapsed: TimeInterval = 0,
        isReadyToFinish: Bool = false
    ) {
        self.perimeter = perimeter
        self.interior = interior
        self.parallax = parallax
        self.highBand = highBand
        self.lowBand = lowBand
        self.largestGapBearing = largestGapBearing
        self.largestGapWidth = largestGapWidth
        self.pathLength = pathLength
        self.hasClosedLoop = hasClosedLoop
        self.loopClosureResidual = loopClosureResidual
        self.elapsed = elapsed
        self.isReadyToFinish = isReadyToFinish
    }

    /// Fraction of the 72 arcs seen at all.
    public var perimeterSeen: Double {
        guard !perimeter.isEmpty else { return 0 }
        return Double(perimeter.filter { $0 >= 1 }.count) / Double(perimeter.count)
    }

    /// Fraction of the 72 arcs seen from ≥ 2 directions 30° apart.
    public var perimeterTriangulated: Double {
        guard !perimeter.isEmpty else { return 0 }
        return Double(perimeter.filter { $0 >= 2 }.count) / Double(perimeter.count)
    }

    /// The four existing `ScanProgress` tracks, mapped honestly onto camera
    /// coverage so `ScanProgress.overall` keeps working untouched.
    public var wallsTrack: Double { perimeterSeen }
    public var floorTrack: Double { interior }
}

// MARK: - Gates

/// The §6.3 sufficiency thresholds, as data rather than as scattered literals,
/// so the harness can assert against them and a device measurement can move them
/// in one place.
public struct CoverageGate: Hashable, Sendable, Codable {

    public var perimeterSeen: Double
    public var perimeterTriangulated: Double
    public var interior: Double
    public var highBand: Double
    public var pathLength: Double
    public var requiresClosedLoop: Bool
    public var loopClosureResidual: Double
    public var minimumElapsed: TimeInterval
    public var maximumElapsed: TimeInterval

    public init(
        perimeterSeen: Double,
        perimeterTriangulated: Double,
        interior: Double,
        highBand: Double,
        pathLength: Double,
        requiresClosedLoop: Bool,
        loopClosureResidual: Double = 0.25,
        minimumElapsed: TimeInterval = 45,
        maximumElapsed: TimeInterval = 240
    ) {
        self.perimeterSeen = perimeterSeen
        self.perimeterTriangulated = perimeterTriangulated
        self.interior = interior
        self.highBand = highBand
        self.pathLength = pathLength
        self.requiresClosedLoop = requiresClosedLoop
        self.loopClosureResidual = loopClosureResidual
        self.minimumElapsed = minimumElapsed
        self.maximumElapsed = maximumElapsed
    }

    /// Rung 1, "Measured": ±6 % linear, ±10 cm positions.
    public static let measured = CoverageGate(
        perimeterSeen: 0.85, perimeterTriangulated: 0.70, interior: 0.60,
        highBand: 0.60, pathLength: 6, requiresClosedLoop: true)

    /// Rung 2, "Approximate": ±12 %, walls snapped to the dominant normals.
    public static let approximate = CoverageGate(
        perimeterSeen: 0.60, perimeterTriangulated: 0.50, interior: 0.30,
        highBand: 0, pathLength: 3, requiresClosedLoop: false,
        minimumElapsed: 20)

    /// Rung 3, "Plan only": ±20 %, heights from the catalogue.
    public static let planOnly = CoverageGate(
        perimeterSeen: 0.40, perimeterTriangulated: 0, interior: 0.15,
        highBand: 0, pathLength: 1.5, requiresClosedLoop: false,
        minimumElapsed: 0)

    /// Which requirements a summary fails. Empty means it passes.
    public func unmet(_ s: CoverageSummary) -> [Requirement] {
        var out: [Requirement] = []
        if s.perimeterSeen < perimeterSeen { out.append(.perimeterSeen) }
        // Triangulation is a fraction *of what was seen*, which is what makes a
        // spin fail: it sees everything and triangulates none of it.
        if s.parallax < perimeterTriangulated { out.append(.perimeterTriangulated) }
        if s.interior < interior { out.append(.interior) }
        if s.highBand < highBand { out.append(.highBand) }
        if s.pathLength < pathLength { out.append(.pathLength) }
        if requiresClosedLoop {
            if !s.hasClosedLoop { out.append(.closedLoop) }
            else if let r = s.loopClosureResidual, r > loopClosureResidual {
                out.append(.driftResidual)
            }
        }
        if s.elapsed < minimumElapsed { out.append(.elapsed) }
        return out
    }

    public func passes(_ s: CoverageSummary) -> Bool { unmet(s).isEmpty }

    public enum Requirement: String, Codable, Hashable, Sendable, CaseIterable {
        case perimeterSeen, perimeterTriangulated, interior, highBand
        case pathLength, closedLoop, driftResidual, elapsed

        /// Copy for the S-10 detail line — never the name of a variable.
        public var shortfall: String {
            switch self {
            case .perimeterSeen: return "Part of the room's outline was never in view."
            case .perimeterTriangulated:
                return "Some walls were only seen from one spot, so their distance is estimated."
            case .interior: return "The middle of the floor wasn't covered."
            case .highBand: return "The tops of the walls weren't in frame."
            case .pathLength: return "The scan didn't move far enough to judge depth."
            case .closedLoop: return "The walk didn't return to where it started."
            case .driftResidual: return "The room drifted while scanning, so sizes may be off."
            case .elapsed: return "The scan was too short to cover a room."
            }
        }
    }
}

/// Where a scan landed on the honesty ladder (docs/CAMERA-SCAN.md §5.4).
/// 1 is best. Recorded in the sidecar, not only in the UI, so the report can
/// never overclaim.
public enum CoverageRung: Int, Codable, Hashable, Sendable, CaseIterable, Comparable {
    case measured = 1
    case approximate = 2
    case planOnly = 3
    case guidedEntry = 4

    public static func < (a: CoverageRung, b: CoverageRung) -> Bool {
        a.rawValue < b.rawValue
    }

    /// The 1σ linear claim this rung is allowed to make.
    public var relativeUncertainty: Double {
        switch self {
        case .measured: return 0.06
        case .approximate: return 0.12
        case .planOnly: return 0.20
        case .guidedEntry: return 0.25
        }
    }

    public var label: String {
        switch self {
        case .measured: return "Camera scan"
        case .approximate: return "Camera scan · approximate"
        case .planOnly: return "Camera scan · plan only"
        case .guidedEntry: return "Entered by hand"
        }
    }

    /// The highest rung whose gates the scan passes.
    ///
    /// - Parameter objectCount: rung 1 additionally requires at least one object;
    ///   the grid cannot know that, so the scanner supplies it.
    public static func rung(for s: CoverageSummary, objectCount: Int) -> CoverageRung {
        if objectCount >= 1 && CoverageGate.measured.passes(s) { return .measured }
        if CoverageGate.approximate.passes(s) { return .approximate }
        if CoverageGate.planOnly.passes(s) { return .planOnly }
        return .guidedEntry
    }
}

// MARK: - Motion

/// What the pose stream says about how the user is moving. Separated from
/// coverage because the two fail independently: you can cover a room badly while
/// moving perfectly, and you can spin on the spot while covering it beautifully.
public struct MotionSummary: Codable, Hashable, Sendable {

    /// Metres genuinely translated, excluding relocalisation jumps.
    public var pathLength: Double
    /// Smoothed, m/s.
    public var speed: Double
    /// Smoothed, rad/s.
    public var angularSpeed: Double
    /// |accumulated yaw| over the trailing window, radians.
    public var windowYaw: Double
    /// Metres translated over the same trailing window.
    public var windowTranslation: Double
    /// Camera forward azimuth, radians, room space.
    public var heading: Double
    public var elapsed: TimeInterval
    /// The user came back within `loopRadius` of a pose visited long enough ago.
    public var hasClosedLoop: Bool
    /// The largest pose discontinuity seen — ARKit snapping its map back into
    /// place. This *is* accumulated drift, measured. 0 if none was observed.
    public var largestPoseJump: Double
    /// Reported only once the loop has closed, because before that there is
    /// nothing the number would mean.
    public var loopClosureResidual: Double? { hasClosedLoop ? largestPoseJump : nil }
    public var isTracking: Bool
    /// Seconds since tracking was last good. 0 while tracking.
    public var secondsSinceTracking: TimeInterval

    public init(
        pathLength: Double = 0,
        speed: Double = 0,
        angularSpeed: Double = 0,
        windowYaw: Double = 0,
        windowTranslation: Double = 0,
        heading: Double = 0,
        elapsed: TimeInterval = 0,
        hasClosedLoop: Bool = false,
        largestPoseJump: Double = 0,
        isTracking: Bool = true,
        secondsSinceTracking: TimeInterval = 0
    ) {
        self.pathLength = pathLength
        self.speed = speed
        self.angularSpeed = angularSpeed
        self.windowYaw = windowYaw
        self.windowTranslation = windowTranslation
        self.heading = heading
        self.elapsed = elapsed
        self.hasClosedLoop = hasClosedLoop
        self.largestPoseJump = largestPoseJump
        self.isTracking = isTracking
        self.secondsSinceTracking = secondsSinceTracking
    }
}

// MARK: - Shared maths

/// Small, allocation-free helpers shared by the grid, the tracker and the coach.
/// Free functions rather than methods because they are called in the innermost
/// rasterisation loop.
public enum CoverageMath {

    /// 12 bins of 30°.
    public static let azimuthBinCount = 12
    /// 72 arcs of 5°.
    public static let perimeterArcCount = 72

    /// `atan2(z, x)` — the same convention `RawScanGeometry.yaw` recovers, so a
    /// bearing here and a yaw there mean the same thing. Increases clockwise
    /// viewed from above; positive differences are to the user's right.
    @inline(__always)
    public static func azimuth(_ v: SIMD3<Float>) -> Float { atan2(v.z, v.x) }

    @inline(__always)
    public static func azimuth(_ v: SIMD2<Float>) -> Float { atan2(v.y, v.x) }

    /// Wrap to (−π, π].
    @inline(__always)
    public static func wrapSigned(_ a: Double) -> Double {
        var x = a.truncatingRemainder(dividingBy: 2 * .pi)
        if x > .pi { x -= 2 * .pi }
        if x <= -.pi { x += 2 * .pi }
        return x
    }

    /// Wrap to [0, 2π).
    @inline(__always)
    public static func wrapUnsigned(_ a: Double) -> Double {
        let x = a.truncatingRemainder(dividingBy: 2 * .pi)
        return x < 0 ? x + 2 * .pi : x
    }

    /// Which 30° bin an azimuth falls in.
    @inline(__always)
    public static func azimuthBin(_ radians: Float) -> Int {
        let t = wrapUnsigned(Double(radians)) / (2 * .pi) * Double(azimuthBinCount)
        return min(azimuthBinCount - 1, max(0, Int(t)))
    }

    /// Rotate a 12-bit ring left by `k`.
    @inline(__always)
    public static func rotateRing(_ mask: UInt16, by k: Int) -> UInt16 {
        let x = UInt32(mask & 0x0FFF)
        let k = k % azimuthBinCount
        return UInt16(((x << UInt32(k)) | (x >> UInt32(azimuthBinCount - k))) & 0x0FFF)
    }

    /// Do two set bins sit at circular distance ≥ 2, i.e. ≥ 30° apart?
    ///
    /// The research note's one-liner `mask & rotate(mask, 2) != 0` only tests
    /// pairs *exactly* two apart and misses e.g. bins {0, 5}. Testing k = 2…6
    /// covers every circular distance on a 12-ring and is still five ANDs.
    @inline(__always)
    public static func hasTriangulationSpread(_ mask: UInt16) -> Bool {
        let m = mask & 0x0FFF
        if m.nonzeroBitCount < 2 { return false }
        for k in 2...(azimuthBinCount / 2) where m & rotateRing(m, by: k) != 0 {
            return true
        }
        return false
    }

    /// Largest circular distance between any two set bins, in bins. 0 or 1 means
    /// no usable baseline.
    public static func maximumSeparation(_ mask: UInt16) -> Int {
        let m = mask & 0x0FFF
        guard m.nonzeroBitCount >= 2 else { return 0 }
        var best = 0
        for i in 0..<azimuthBinCount where m & (1 << UInt16(i)) != 0 {
            for j in (i + 1)..<azimuthBinCount where m & (1 << UInt16(j)) != 0 {
                let d = j - i
                best = max(best, min(d, azimuthBinCount - d))
            }
        }
        return best
    }

    /// How useful an observation at this range is, 0…1.
    ///
    /// Trapezoid: nothing usable inside 0.5 m (a wall fills the frame and there
    /// is nothing to match), ideal 1.0–3.0 m, and falling to zero by 4.5 m where
    /// the baseline needed for 15° of triangulation has grown past 1.2 m.
    @inline(__always)
    public static func rangeScore(_ r: Float) -> Float {
        if r < 0.5 || r > 4.5 { return 0 }
        if r < 1.0 { return (r - 0.5) / 0.5 }
        if r <= 3.0 { return 1 }
        return (4.5 - r) / 1.5
    }
}
