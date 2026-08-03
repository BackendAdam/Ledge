import Foundation
import simd

/// Closes a set of fitted wall lines into a room outline.
///
/// The hard part is not the geometry — it is being honest about the walls that
/// were never seen. A room whose fourth wall was never observed can still be
/// closed by the right-angle prior, and that is genuinely useful: the earthquake
/// verdict needs to know how far a bookcase can fall and whether it lands on the
/// bed, not the exact position of a wall behind the user's back. But an inferred
/// wall is *not a measurement*, so every edge here carries `isInferred`, and the
/// count travels all the way to the report and the PDF.
public enum PolygonClosure {

    // MARK: - Inputs and outputs

    /// One candidate wall: an infinite line plus the extent of the evidence for
    /// it along that line.
    public struct Wall: Sendable {
        public var line: PlaneFitting.Line
        /// Extent of the observed evidence along `line.direction`.
        public var span: ClosedRange<Float>
        /// Total weight behind it — length × confidence.
        public var support: Float
        /// Index into whatever array the caller built these from, so the caller
        /// can carry its own metadata across the closure.
        public var sourceIndex: Int?

        public init(
            line: PlaneFitting.Line,
            span: ClosedRange<Float>,
            support: Float = 1,
            sourceIndex: Int? = nil
        ) {
            self.line = line
            self.span = span
            self.support = support
            self.sourceIndex = sourceIndex
        }

        public var observedLength: Float { span.upperBound - span.lowerBound }
    }

    public struct Edge: Sendable {
        public var a: SIMD2<Float>
        public var b: SIMD2<Float>
        /// True when no plane evidence supported this wall and it exists only
        /// because the room had to close.
        public var isInferred: Bool
        public var sourceIndex: Int?
        /// How much of the finished edge was actually observed, 0…1.
        public var observedFraction: Float

        public var length: Float { simd_distance(a, b) }
        public var midpoint: SIMD2<Float> { (a + b) / 2 }
        public var direction: SIMD2<Float> {
            let d = b - a
            return simd_length(d) > 1e-6 ? simd_normalize(d) : SIMD2(1, 0)
        }
    }

    public struct Closure: Sendable {
        public var corners: [SIMD2<Float>]
        public var edges: [Edge]
        public var area: Float
        public var perimeter: Float
        public var isConvex: Bool
        /// The closure produced nothing usable — near-parallel neighbours, an
        /// absurd area, or an outline that does not contain the camera path.
        public var isDegenerate: Bool
        /// Walls thrown away as duplicates of a wall further out (a wardrobe
        /// face in front of the wall it stands against).
        public var discardedWallCount: Int

        public var inferredEdgeCount: Int { edges.filter(\.isInferred).count }
        /// Fraction of the perimeter that rests on real evidence.
        public var observedPerimeterFraction: Float {
            guard perimeter > 1e-4 else { return 0 }
            let observed = edges.reduce(Float(0)) { $0 + $1.length * $1.observedFraction }
            return min(1, observed / perimeter)
        }
    }

    public struct Options: Sendable {
        /// Two walls whose outward bearings are within this are the same wall.
        public var duplicateBearingDegrees: Float = 25
        /// A gap wider than this in the ring of outward bearings means a wall
        /// was never seen. 100° rather than 90° so a slightly-off rectangle does
        /// not sprout a fifth wall.
        public var maximumGapDegrees: Float = 100
        /// Neighbouring walls closer to parallel than this cannot be intersected.
        public var minimumCornerAngleDegrees: Float = 20
        public var minimumArea: Float = 1.0
        /// RoomPlan's own limit, and the one `ScanError.sceneTooLarge` has copy for.
        public var maximumArea: Float = 144

        public init() {}
    }

    // MARK: - Primitives

    /// Where two lines cross, or nil if they are too close to parallel to trust.
    public static func intersection(
        _ a: PlaneFitting.Line, _ b: PlaneFitting.Line, minimumAngleDegrees: Float = 5
    ) -> SIMD2<Float>? {
        let cross = a.normal.x * b.normal.y - a.normal.y * b.normal.x
        let limit = sin(minimumAngleDegrees * .pi / 180)
        guard abs(cross) > limit else { return nil }
        // Solve [n_a; n_b] p = [c_a; c_b].
        let x = (a.offset * b.normal.y - b.offset * a.normal.y) / cross
        let y = (b.offset * a.normal.x - a.offset * b.normal.x) / cross
        return SIMD2(x, y)
    }

    /// Twice the signed area; positive for a counter-clockwise ring.
    public static func signedArea(_ corners: [SIMD2<Float>]) -> Float {
        guard corners.count >= 3 else { return 0 }
        var twice: Float = 0
        for i in corners.indices {
            let a = corners[i], b = corners[(i + 1) % corners.count]
            twice += a.x * b.y - b.x * a.y
        }
        return twice / 2
    }

    public static func area(_ corners: [SIMD2<Float>]) -> Float { abs(signedArea(corners)) }

    public static func perimeter(_ corners: [SIMD2<Float>]) -> Float {
        guard corners.count >= 2 else { return 0 }
        var total: Float = 0
        for i in corners.indices {
            total += simd_distance(corners[i], corners[(i + 1) % corners.count])
        }
        return total
    }

    public static func isConvex(_ corners: [SIMD2<Float>]) -> Bool {
        guard corners.count >= 3 else { return false }
        var positive = false, negative = false
        for i in corners.indices {
            let a = corners[i]
            let b = corners[(i + 1) % corners.count]
            let c = corners[(i + 2) % corners.count]
            let cross = (b.x - a.x) * (c.y - b.y) - (b.y - a.y) * (c.x - b.x)
            if cross > 1e-4 { positive = true }
            if cross < -1e-4 { negative = true }
        }
        return !(positive && negative)
    }

    public static func contains(_ p: SIMD2<Float>, in corners: [SIMD2<Float>]) -> Bool {
        guard corners.count >= 3 else { return false }
        var inside = false
        var j = corners.count - 1
        for i in corners.indices {
            let a = corners[i], b = corners[j]
            if (a.y > p.y) != (b.y > p.y) {
                let t = (p.y - a.y) / (b.y - a.y)
                if p.x < a.x + t * (b.x - a.x) { inside.toggle() }
            }
            j = i
        }
        return inside
    }

    // MARK: - Closure

    /// Orders walls around the room, fills the gaps where a wall was never seen,
    /// and intersects neighbours into corners.
    ///
    /// - Parameters:
    ///   - interior: a point known to be inside the room — the centroid of the
    ///     camera path. This is what orients every wall's normal, and without it
    ///     "inside" is undefined.
    ///   - evidence: every plan point the scan produced, including the floor
    ///     plane's boundary. An inferred wall is placed at the **furthest
    ///     evidence in its direction**, so the room is never invented larger
    ///     than what was seen — under-stating an unseen wall is the safe
    ///     direction, because it shortens fall distances rather than lengthening
    ///     them.
    ///   - axes: the room frame from `AtlantaSnap`, which supplies the possible
    ///     directions for an inferred wall.
    public static func close(
        walls: [Wall],
        interior: SIMD2<Float>,
        evidence: [SIMD2<Float>],
        axes: [SIMD2<Float>],
        options: Options = Options()
    ) -> Closure {
        let empty = Closure(
            corners: [], edges: [], area: 0, perimeter: 0,
            isConvex: false, isDegenerate: true, discardedWallCount: 0)
        guard !walls.isEmpty else { return empty }

        // 1. Orient every wall's normal inward, and index it by outward bearing.
        struct Ordered {
            var wall: Wall
            var line: PlaneFitting.Line     // normal points inward
            var bearing: Float              // of the OUTWARD normal, [0, 2π)
            var isInferred: Bool
        }

        func bearing(of v: SIMD2<Float>) -> Float {
            var a = atan2(v.y, v.x)
            if a < 0 { a += 2 * .pi }
            return a
        }

        var ordered: [Ordered] = walls.map { wall in
            let line = wall.line.orientedTowards(interior)
            return Ordered(wall: wall, line: line, bearing: bearing(of: -line.normal), isInferred: false)
        }
        ordered.sort { $0.bearing < $1.bearing }

        // 2. Collapse walls that face the same way. The one further from the
        //    interior wins: a wardrobe standing against a wall produces a plane
        //    a half-metre inside the real one, and the room is bounded by the
        //    wall, not by the wardrobe. (A *mirror* produces the opposite
        //    failure — a plane too far out — and must be rejected before this
        //    point, which is `ShellBuilder`'s job.)
        var collapsed: [Ordered] = []
        var discarded = 0
        let duplicateTolerance = options.duplicateBearingDegrees * .pi / 180
        for candidate in ordered {
            if let i = collapsed.firstIndex(where: {
                var delta = abs($0.bearing - candidate.bearing)
                if delta > .pi { delta = 2 * .pi - delta }
                return delta <= duplicateTolerance
            }) {
                discarded += 1
                let existing = collapsed[i]
                let existingDistance = abs(existing.line.signedDistance(to: interior))
                let candidateDistance = abs(candidate.line.signedDistance(to: interior))
                if candidateDistance > existingDistance { collapsed[i] = candidate }
            } else {
                collapsed.append(candidate)
            }
        }

        // 3. Fill the gaps. A missing wall shows up as a wide gap in the ring of
        //    outward bearings — for a rectangle, 180° instead of 90°.
        let gapLimit = options.maximumGapDegrees * .pi / 180
        var filled: [Ordered] = []
        let count = collapsed.count

        func inferredWall(bearing outward: Float) -> Ordered? {
            let direction = SIMD2<Float>(cos(outward), sin(outward))
            // Furthest evidence along the outward direction bounds the room.
            var furthest = -Float.greatestFiniteMagnitude
            for p in evidence { furthest = max(furthest, simd_dot(p, direction)) }
            guard furthest > -Float.greatestFiniteMagnitude / 2 else { return nil }
            // Inward normal is the opposite of the outward bearing.
            let line = PlaneFitting.Line(normal: -direction, offset: -furthest)
            guard line.signedDistance(to: interior) > 0.2 else { return nil }
            return Ordered(
                wall: Wall(line: line, span: 0...0, support: 0, sourceIndex: nil),
                line: line, bearing: outward, isInferred: true)
        }

        let axisBearings = axes.map { bearing(of: $0) }

        for i in 0..<count {
            let current = collapsed[i]
            filled.append(current)
            let next = collapsed[(i + 1) % count]
            var gap = next.bearing - current.bearing
            if count == 1 { gap = 2 * .pi }
            while gap <= 0 { gap += 2 * .pi }
            guard gap > gapLimit else { continue }

            // Candidate directions are the room frame's own axes lying strictly
            // inside the gap.
            let margin = Float(20) * .pi / 180
            var candidates: [Float] = []
            for axis in axisBearings {
                var delta = axis - current.bearing
                while delta < 0 { delta += 2 * .pi }
                while delta >= 2 * .pi { delta -= 2 * .pi }
                if delta > margin && delta < gap - margin { candidates.append(current.bearing + delta) }
            }
            if candidates.isEmpty { candidates = [current.bearing + gap / 2] }
            candidates.sort()
            for b in candidates {
                if let wall = inferredWall(bearing: b.truncatingRemainder(dividingBy: 2 * .pi)) {
                    filled.append(wall)
                }
            }
        }

        guard filled.count >= 3 else { return empty }

        // 4. Corners: neighbour ∩ neighbour.
        var corners: [SIMD2<Float>] = []
        corners.reserveCapacity(filled.count)
        for i in filled.indices {
            let a = filled[i].line
            let b = filled[(i + 1) % filled.count].line
            guard let p = intersection(a, b, minimumAngleDegrees: options.minimumCornerAngleDegrees)
            else { return empty }
            guard p.x.isFinite, p.y.isFinite else { return empty }
            corners.append(p)
        }

        // 5. Edges. `corners[i]` closes wall i against wall i+1, so wall i runs
        //    from `corners[i-1]` to `corners[i]`.
        var edges: [Edge] = []
        for i in filled.indices {
            let previous = corners[(i + filled.count - 1) % filled.count]
            let current = corners[i]
            let length = simd_distance(previous, current)
            let observed = filled[i].isInferred
                ? 0
                : (length > 1e-4 ? min(1, filled[i].wall.observedLength / length) : 0)
            edges.append(Edge(
                a: previous, b: current,
                isInferred: filled[i].isInferred,
                sourceIndex: filled[i].wall.sourceIndex,
                observedFraction: observed))
        }

        let a = area(corners)
        let degenerate = a < options.minimumArea
            || a > options.maximumArea
            || !contains(interior, in: corners)
            || edges.contains { !$0.length.isFinite || $0.length > 24 }

        return Closure(
            corners: corners,
            edges: edges,
            area: a,
            perimeter: perimeter(corners),
            isConvex: isConvex(corners),
            isDegenerate: degenerate,
            discardedWallCount: discarded)
    }
}
