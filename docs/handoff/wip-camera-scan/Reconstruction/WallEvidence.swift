import Foundation
import simd

/// The accumulated plane evidence a camera-only scan collects, in a form that
/// contains no ARKit.
///
/// The type that crosses the ARKit boundary is `PlaneObservation`, and it is
/// deliberately dumb: positions, a normal, an extent, an optional classification
/// and a confidence. Everything that could be *wrong* — basis conversion, wall
/// fitting, closure — lives on this side of the boundary where it can be tested
/// against synthetic geometry (`ReconstructionTests`), which is the same
/// discipline `CapturedRoomConverter` already follows for RoomPlan.
///
/// **Plane merging is the bug this type exists to prevent.** When ARKit decides
/// two anchors describe one surface it *removes* one and extends the other. A
/// dictionary keyed by anchor UUID that ignores removal accumulates ghost walls,
/// and a ghost wall parallel to a real one either doubles a room's width or
/// hands the closure two lines it cannot intersect.
public struct WallEvidence: Sendable {

    // MARK: - The ARKit-facing value type

    public enum Alignment: String, Sendable, Hashable, CaseIterable {
        case horizontal, vertical
    }

    /// One plane as the scanner currently believes it. Replaced wholesale on
    /// every ARKit update, because ARKit's own estimate is already temporally
    /// filtered and re-averaging it here would only add lag.
    public struct PlaneObservation: Sendable, Identifiable, Hashable {
        /// The anchor identifier, so updates and removals land on the right one.
        public var id: UUID
        public var alignment: Alignment
        /// `.wall .floor .ceiling .window .door` where ARKit classified it
        /// (A12+, and *not* LiDAR-gated — the surprise win of this whole path).
        /// `nil` means unclassified, which is a fact worth keeping rather than
        /// papering over.
        public var classification: RoomSurface.Kind?
        /// Centre of the plane's extent rectangle, world metres.
        public var centre: SIMD3<Float>
        /// Unit surface normal, world.
        public var normal: SIMD3<Float>
        /// Full extent in the plane: `x` along the plane's horizontal axis,
        /// `y` along its other axis (vertical, for a wall).
        public var extent: SIMD2<Float>
        /// ARKit's boundary polygon in world space, when there is one. Much
        /// better evidence than the extent rectangle, because it says how much
        /// of the wall was really swept.
        public var boundary: [SIMD3<Float>]
        public var confidence: RawConfidence
        /// Session time of the most recent update.
        public var timestamp: TimeInterval
        /// How many times ARKit has updated this anchor.
        public var updateCount: Int

        public init(
            id: UUID = UUID(),
            alignment: Alignment,
            classification: RoomSurface.Kind? = nil,
            centre: SIMD3<Float>,
            normal: SIMD3<Float>,
            extent: SIMD2<Float>,
            boundary: [SIMD3<Float>] = [],
            confidence: RawConfidence = .medium,
            timestamp: TimeInterval = 0,
            updateCount: Int = 1
        ) {
            self.id = id
            self.alignment = alignment
            self.classification = classification
            self.centre = centre
            let length = simd_length(normal)
            self.normal = length > 1e-6 ? normal / length : SIMD3(0, 1, 0)
            self.extent = SIMD2(max(extent.x, 0), max(extent.y, 0))
            self.boundary = boundary
            self.confidence = confidence
            self.timestamp = timestamp
            self.updateCount = updateCount
        }

        public var area: Float { extent.x * extent.y }

        /// Unit horizontal in-plane axis. For a wall this is the direction the
        /// wall runs; it is derived from gravity rather than from whichever
        /// in-plane axis ARKit happened to choose, which is robust to a plane
        /// anchor a degree or two off plumb.
        public var horizontalAxis: SIMD3<Float> {
            let up = SIMD3<Float>(0, 1, 0)
            let candidate = simd_cross(up, normal)
            if simd_length(candidate) > 1e-4 { return simd_normalize(candidate) }
            // A horizontal plane has no unique horizontal axis; any will do.
            return SIMD3(1, 0, 0)
        }

        /// The four corners of the extent rectangle, world space. Used when
        /// ARKit gave no boundary polygon.
        public var extentCorners: [SIMD3<Float>] {
            let u = horizontalAxis
            let v = simd_normalize(simd_cross(normal, u))
            let a = u * (extent.x / 2), b = v * (extent.y / 2)
            return [centre - a - b, centre + a - b, centre + a + b, centre - a + b]
        }

        /// Boundary if there is one, otherwise the extent rectangle.
        public var outline: [SIMD3<Float>] {
            boundary.count >= 3 ? boundary : extentCorners
        }

        /// True when the plane stands close enough to vertical to be a wall.
        public var isVertical: Bool { abs(normal.y) < 0.2 }
        public var isHorizontal: Bool { abs(normal.y) > 0.9 }

        /// Lowest and highest world Y the plane reaches.
        public var verticalRange: ClosedRange<Float> {
            let ys = outline.map(\.y)
            let lo = ys.min() ?? centre.y
            let hi = ys.max() ?? centre.y
            return lo...max(hi, lo)
        }
    }

    // MARK: - Accumulation

    /// Insertion-ordered so a reconstruction is byte-identical between runs; a
    /// dictionary's iteration order is not, and a non-deterministic RANSAC seed
    /// order would make every error budget in the test suite flaky.
    private var order: [UUID] = []
    private var planes: [UUID: PlaneObservation] = [:]

    public private(set) var removedCount = 0
    /// Anchors removed after having been seen — ARKit merging two planes into
    /// one. Reported, because it is the difference between a room with four
    /// walls and a room with seven.
    public private(set) var mergedAwayCount = 0

    public init() {}

    public init(_ observations: [PlaneObservation]) {
        for o in observations { update(o) }
    }

    /// Add or replace. Safe to call at ARKit's `didAdd`/`didUpdate` rate.
    public mutating func update(_ observation: PlaneObservation) {
        if planes[observation.id] == nil { order.append(observation.id) }
        planes[observation.id] = observation
    }

    /// `session(_:didRemove:)`. Never optional — see the type's documentation.
    public mutating func remove(_ id: UUID) {
        guard planes.removeValue(forKey: id) != nil else { return }
        order.removeAll { $0 == id }
        removedCount += 1
        mergedAwayCount += 1
    }

    public mutating func apply(
        added: [PlaneObservation] = [],
        updated: [PlaneObservation] = [],
        removed: [UUID] = []
    ) {
        for o in added { update(o) }
        for o in updated { update(o) }
        for id in removed { remove(id) }
    }

    public subscript(id: UUID) -> PlaneObservation? { planes[id] }

    public var count: Int { order.count }
    public var isEmpty: Bool { order.isEmpty }

    /// Every current plane, in the order it was first seen.
    public var all: [PlaneObservation] { order.compactMap { planes[$0] } }

    public var verticalPlanes: [PlaneObservation] {
        all.filter { $0.alignment == .vertical || $0.isVertical }
    }

    public var horizontalPlanes: [PlaneObservation] {
        all.filter { $0.alignment == .horizontal || $0.isHorizontal }
    }

    /// Vertical planes ARKit labelled as an opening.
    public var openings: [PlaneObservation] {
        all.filter { $0.classification == .door || $0.classification == .window }
    }

    /// Vertical planes that are candidate walls — anything not labelled a door
    /// or window. An unclassified vertical plane is a wall candidate, because
    /// classification needs an A12 GPU and a blank wall often never gets one.
    public var wallCandidates: [PlaneObservation] {
        verticalPlanes.filter { $0.classification != .door && $0.classification != .window }
    }

    /// Every plan-space point the scan produced. Bounds an inferred wall.
    public func planEvidence() -> [SIMD2<Float>] {
        var points: [SIMD2<Float>] = []
        for plane in all {
            for p in plane.outline { points.append(SIMD2(p.x, p.z)) }
        }
        return points
    }
}
