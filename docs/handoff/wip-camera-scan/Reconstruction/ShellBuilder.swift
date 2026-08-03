import Foundation
import simd

/// What the shell fit believes, and how much of it it actually saw.
///
/// This is the honesty channel for the room half of a camera scan. Every field
/// is a fact the user is entitled to: how many walls were measured rather than
/// assumed, how far a wall had to be rotated to make the room close, whether the
/// ceiling height is a measurement or a population prior, and whether the free
/// rulers in the room agree with the scan's own scale.
public struct ShellReport: Sendable, Hashable {

    /// Where the floor plane came from.
    public enum FloorSource: String, Sendable, Hashable {
        /// A classified, horizontal `ARPlaneAnchor`. What we want.
        case planeAnchor
        /// The bottom of the wall planes — no floor anchor was ever produced.
        case wallBases
        /// The camera's own height minus a population prior. A guess, labelled.
        case cameraHeight
        case unknown
    }

    /// Where the ceiling height came from.
    public enum CeilingSource: String, Sendable, Hashable {
        case planeAnchor
        /// The tallest wall plane's extent — usually short, because the top of
        /// the wall is the last thing a phone held level ever sees.
        case wallExtent
        /// 2.4 m, the residential median. Not a measurement at all.
        case defaultPrior
    }

    public var wallCount: Int = 0
    public var observedWallCount: Int = 0
    public var inferredWallCount: Int = 0
    /// Bearings, radians in world XZ, of the walls that were never seen — the
    /// coaching layer turns these into "the corner past the bed".
    public var inferredWallBearings: [Float] = []
    /// The largest angle any wall was rotated by to reach the room frame.
    public var maximumSnapDegrees: Float = 0
    public var isManhattan: Bool = false
    /// Planes rejected as mirrors or windows-at-night — a plane seated behind a
    /// wall we already trust.
    public var rejectedPlaneCount: Int = 0
    /// Planes collapsed into a wall further out, e.g. a wardrobe face.
    public var discardedWallCount: Int = 0
    /// Anchors ARKit merged away during the scan.
    public var mergedAwayPlaneCount: Int = 0
    public var floorSource: FloorSource = .unknown
    public var ceilingSource: CeilingSource = .defaultPrior
    public var floorArea: Double = 0
    public var perimeter: Double = 0
    /// Fraction of the finished perimeter that rests on plane evidence, 0…1.
    public var observedPerimeterFraction: Double = 0
    public var ceilingHeight: Double = 2.4
    public var doorCount: Int = 0
    public var windowCount: Int = 0
    /// Free-ruler disagreements: a door 1.3 m wide means the scan's scale is
    /// suspect. **Never used to rescale the room** — that would manufacture the
    /// very size prior this architecture refuses to assume. It is a check.
    public var scaleWarnings: [String] = []
    public var isClosed: Bool = false
    public var isConvex: Bool = false

    public init() {}

    public var scaleIsSuspect: Bool { !scaleWarnings.isEmpty }

    /// One sentence written for a person, for the S-10 detail line and the PDF
    /// methods note.
    public var summary: String {
        guard isClosed else { return "We couldn't close the room outline." }
        var sentence: String
        if inferredWallCount == 0 {
            sentence = "\(observedWallCount) walls measured."
        } else {
            let plural = inferredWallCount == 1 ? "wall" : "walls"
            sentence = "\(observedWallCount) walls measured, "
                + "\(inferredWallCount) \(plural) inferred from the room's shape."
        }
        if ceilingSource == .defaultPrior {
            sentence += " Ceiling height is a typical value, not a measurement."
        }
        if let first = scaleWarnings.first { sentence += " " + first }
        return sentence
    }
}

/// Turns accumulated `ARPlaneAnchor` evidence into the room shell: floor, walls,
/// ceiling height, and whatever doors and windows ARKit classified.
///
/// The recipe is the one Apple describe RoomPlan itself using — project plane
/// evidence into the XZ plane, fit 2D lines, cluster by angle, snap to right
/// angles when within a few degrees, intersect adjacent lines, close the polygon
/// — and it is chosen over a learned layout model for three reasons: the layout
/// literature is entirely **scale-free** (it gets metres only by being handed a
/// camera height, which ARKit already knows), it has no model to ship or
/// license, and it degrades in a way that can be *reported* rather than hidden.
///
/// Output is `RawSurface`, the same struct `CapturedRoomConverter.convert`
/// already consumes and is already tested against. Nothing downstream of that
/// struct changes for a camera scan — which is the single most important
/// architectural constraint on this feature.
public struct ShellBuilder: Sendable {

    // MARK: - Options

    public struct Options: Sendable {
        /// Planes further behind an already-trusted wall than this are mirrors
        /// or night windows, and are dropped.
        public var mirrorRejectionDepth: Float = 0.35
        /// Wall lines closer than this in angle and offset are the same wall.
        public var clusterAngleDegrees: Float = 15
        public var clusterOffsetTolerance: Float = 0.35
        /// Walls within this of the room frame get snapped onto it.
        public var snapToleranceDegrees: Float = 10
        /// Below this much evidence a plane is not a wall.
        public var minimumWallLength: Float = 0.45
        /// A horizontal plane this far below the camera can be the floor; a
        /// table cannot.
        public var minimumCameraToFloor: Float = 0.95
        /// Residential ceiling bounds. Outside them the scan's scale is suspect.
        public var ceilingBounds: ClosedRange<Float> = 2.1...3.2
        /// Interior door leaf, UK/US residential population.
        public var doorWidthBounds: ClosedRange<Float> = 0.65...1.05
        public var doorHeightBounds: ClosedRange<Float> = 1.80...2.25
        public var defaultCeilingHeight: Float = 2.4
        public var closure = PolygonClosure.Options()

        public init() {}
    }

    // MARK: - Result

    public struct Result: Sendable {
        public var walls: [RawSurface] = []
        public var doors: [RawSurface] = []
        public var windows: [RawSurface] = []
        public var floors: [RawSurface] = []
        /// The closed room outline in world XZ, metres.
        public var polygon: [SIMD2<Float>] = []
        /// World Y of the floor plane. The world origin is the device pose at
        /// session start, so this is normally negative — `CapturedRoomConverter`
        /// rebases it to zero exactly as it does for RoomPlan.
        public var floorY: Float = 0
        public var ceilingHeight: Float = 2.4
        public var report = ShellReport()

        /// Enough of a room to build on. Deliberately the same bar
        /// `ScanQualityReport.isUsable` uses.
        public var isUsable: Bool { report.isClosed && walls.count >= 3 }

        /// Hands the shell to the existing converter. Objects come from the
        /// object-lifting package and are passed straight through.
        public func rawCapturedRoom(
            objects: [RawObject] = [], identifier: UUID = UUID()
        ) -> RawCapturedRoom {
            RawCapturedRoom(
                identifier: identifier,
                walls: walls, doors: doors, windows: windows,
                openings: [], floors: floors, objects: objects)
        }
    }

    public var options: Options

    public init(options: Options = Options()) {
        self.options = options
    }

    // MARK: - Build

    /// - Parameters:
    ///   - evidence: every plane ARKit currently believes in, merge-handled.
    ///   - cameraPositions: where the user actually walked. Used to decide which
    ///     side of a wall is "inside", which is not recoverable from the planes
    ///     alone, and to sanity-check the floor against a table top.
    ///   - featurePoints: optional plan-space gap filler. Tier 4 — used only to
    ///     bound an inferred wall, never to seat one.
    public func build(
        evidence: WallEvidence,
        cameraPositions: [SIMD3<Float>] = [],
        featurePoints: [SIMD3<Float>] = []
    ) -> Result {
        var result = Result()
        result.report.mergedAwayPlaneCount = evidence.mergedAwayCount

        let horizontals = evidence.horizontalPlanes
        let candidates = evidence.wallCandidates

        // --- Floor -----------------------------------------------------------
        let (floorY, floorSource) = floorLevel(
            horizontals: horizontals, verticals: candidates, cameras: cameraPositions)
        result.floorY = floorY
        result.report.floorSource = floorSource

        // --- Interior --------------------------------------------------------
        // Which side of a wall is inside the room is not a property of the wall.
        // It is a property of where the person was standing.
        let interior: SIMD2<Float>
        if !cameraPositions.isEmpty {
            var sum = SIMD2<Float>(0, 0)
            for c in cameraPositions { sum += SIMD2(c.x, c.z) }
            interior = sum / Float(cameraPositions.count)
        } else if !candidates.isEmpty {
            var sum = SIMD2<Float>(0, 0)
            for p in candidates { sum += SIMD2(p.centre.x, p.centre.z) }
            interior = sum / Float(candidates.count)
        } else {
            interior = SIMD2(0, 0)
        }

        // --- Mirror rejection ------------------------------------------------
        let (accepted, rejected) = rejectMirrors(candidates, interior: interior)
        result.report.rejectedPlaneCount = rejected

        // --- Ceiling ---------------------------------------------------------
        let (ceilingHeight, ceilingSource) = ceiling(
            horizontals: horizontals, verticals: accepted, floorY: floorY)
        result.ceilingHeight = ceilingHeight
        result.report.ceilingSource = ceilingSource
        result.report.ceilingHeight = Double(ceilingHeight)

        // --- Wall lines ------------------------------------------------------
        let fits = accepted.compactMap { fit(for: $0) }
            .filter { $0.length >= options.minimumWallLength }
        let clustered = PlaneFitting.cluster(
            fits,
            angleToleranceDegrees: options.clusterAngleDegrees,
            offsetTolerance: options.clusterOffsetTolerance)

        guard !clustered.isEmpty else {
            result.floors = [floorSurface(polygon: [], floorY: floorY)].compactMap { $0 }
            return result
        }

        let snapped = AtlantaSnap.snap(
            lines: clustered.map(\.line),
            anchors: clustered.map(\.centroid),
            weights: clustered.map(\.support),
            toleranceDegrees: options.snapToleranceDegrees)
        result.report.maximumSnapDegrees = snapped.maximumSnapDegrees
        result.report.isManhattan = snapped.isManhattan

        var walls: [PolygonClosure.Wall] = []
        for (i, fit) in clustered.enumerated() {
            let line = snapped.lines[i].line
            // Re-project the observed span onto the snapped line so the extent
            // stays attached to the evidence after a rotation.
            let (a, b) = fit.endpoints
            let ta = line.projection(of: a), tb = line.projection(of: b)
            walls.append(PolygonClosure.Wall(
                line: line, span: min(ta, tb)...max(ta, tb),
                support: fit.support, sourceIndex: i))
        }

        var planEvidence = evidence.planEvidence()
        for p in featurePoints where abs(p.y - floorY) < ceilingHeight {
            planEvidence.append(SIMD2(p.x, p.z))
        }

        let closure = PolygonClosure.close(
            walls: walls, interior: interior, evidence: planEvidence,
            axes: snapped.axes, options: options.closure)

        result.report.discardedWallCount = closure.discardedWallCount
        result.report.isConvex = closure.isConvex
        result.report.observedPerimeterFraction = Double(closure.observedPerimeterFraction)

        guard !closure.isDegenerate, closure.corners.count >= 3 else {
            result.floors = [floorSurface(polygon: [], floorY: floorY)].compactMap { $0 }
            return result
        }

        result.polygon = closure.corners
        result.report.isClosed = true
        result.report.floorArea = Double(closure.area)
        result.report.perimeter = Double(closure.perimeter)

        // --- Surfaces --------------------------------------------------------
        for edge in closure.edges {
            guard edge.length > 0.2 else { continue }
            let mid = edge.midpoint
            let confidence: RawConfidence
            if edge.isInferred {
                confidence = .low
            } else {
                confidence = edge.observedFraction >= 0.6 ? .high : .medium
            }
            result.walls.append(RawSurface(
                kind: .wall,
                confidence: confidence,
                transform: RawScanGeometry.planeTransform(
                    centre: SIMD3(mid.x, floorY + ceilingHeight / 2, mid.y),
                    widthDirection: edge.direction),
                dimensions: SIMD3(edge.length, ceilingHeight, 0),
                // ARKit has no notion of a completed edge. Claiming four would
                // silently pass the wall-completeness gate that exists to catch
                // exactly this kind of half-seen wall.
                completedEdgeCount: 0))

            if edge.isInferred {
                result.report.inferredWallCount += 1
                // Bearing from the middle of the room towards the wall we never
                // saw — the coaching layer turns this into a direction to walk.
                let outward = mid - interior
                result.report.inferredWallBearings.append(atan2(outward.y, outward.x))
            } else {
                result.report.observedWallCount += 1
            }
        }
        result.report.wallCount = result.walls.count

        if let floor = floorSurface(polygon: closure.corners, floorY: floorY) {
            result.floors = [floor]
        }

        // --- Openings --------------------------------------------------------
        for opening in evidence.openings {
            guard let surface = openingSurface(opening, closure: closure, floorY: floorY)
            else { continue }
            if opening.classification == .door {
                result.doors.append(surface)
                result.report.doorCount += 1
            } else {
                result.windows.append(surface)
                result.report.windowCount += 1
            }
        }

        // --- Free rulers -----------------------------------------------------
        result.report.scaleWarnings = scaleWarnings(
            doors: result.doors, ceilingHeight: ceilingHeight)

        return result
    }

    // MARK: - Floor and ceiling

    func floorLevel(
        horizontals: [WallEvidence.PlaneObservation],
        verticals: [WallEvidence.PlaneObservation],
        cameras: [SIMD3<Float>]
    ) -> (Float, ShellReport.FloorSource) {
        let cameraY: Float? = cameras.isEmpty
            ? nil
            : cameras.map(\.y).sorted()[cameras.count / 2]

        let upFacing = horizontals.filter { $0.normal.y > 0.9 }
        var floorCandidates = upFacing.filter { plane in
            if plane.classification == .floor { return true }
            guard plane.classification == nil else { return false }
            // A table is a horizontal plane too. Only a plane far enough below
            // the phone can be the floor.
            guard plane.area >= 0.8 else { return false }
            if let y = cameraY { return y - plane.centre.y >= options.minimumCameraToFloor }
            return true
        }
        if floorCandidates.isEmpty { floorCandidates = upFacing }

        if !floorCandidates.isEmpty {
            // The lowest plausible plane, tie-broken by area: a floor is under
            // everything else in the room by definition.
            let lowest = floorCandidates.min { a, b in
                if abs(a.centre.y - b.centre.y) > 0.15 { return a.centre.y < b.centre.y }
                return a.area > b.area
            }
            if let lowest { return (lowest.centre.y, .planeAnchor) }
        }

        if let base = verticals.map({ $0.verticalRange.lowerBound }).min() {
            return (base, .wallBases)
        }
        if let y = cameraY { return (y - 1.45, .cameraHeight) }
        return (0, .unknown)
    }

    func ceiling(
        horizontals: [WallEvidence.PlaneObservation],
        verticals: [WallEvidence.PlaneObservation],
        floorY: Float
    ) -> (Float, ShellReport.CeilingSource) {
        let downFacing = horizontals.filter {
            $0.classification == .ceiling || $0.normal.y < -0.9
        }
        if let ceiling = downFacing.max(by: { $0.area < $1.area }) {
            let height = ceiling.centre.y - floorY
            if options.ceilingBounds.contains(height) { return (height, .planeAnchor) }
        }
        if let top = verticals.map({ $0.verticalRange.upperBound }).max() {
            let height = top - floorY
            if options.ceilingBounds.contains(height) { return (height, .wallExtent) }
        }
        return (options.defaultCeilingHeight, .defaultPrior)
    }

    // MARK: - Mirrors

    /// A mirror — or a window at night — produces a *virtual* feature cloud
    /// behind the wall, and ARKit will happily seat a plane anchor metres too
    /// far back. Left in, it makes the room bigger than it is, which is the
    /// unsafe direction for a fall-distance verdict.
    ///
    /// The test is geometric and needs no image analysis: a plane parallel to a
    /// wall we already trust, sitting *behind* that wall relative to where the
    /// user was standing, is not a wall.
    func rejectMirrors(
        _ planes: [WallEvidence.PlaneObservation], interior: SIMD2<Float>
    ) -> ([WallEvidence.PlaneObservation], Int) {
        guard planes.count > 1 else { return (planes, 0) }
        let parallelLimit = cos(25 * Float.pi / 180)

        var accepted: [WallEvidence.PlaneObservation] = []
        var rejected = 0

        for plane in planes {
            guard planLine(for: plane) != nil else { continue }
            var isBehind = false

            for other in planes where other.id != plane.id {
                guard other.confidence != .low, other.area >= 0.8 else { continue }
                guard let otherLine = planLine(for: other) else { continue }
                let nA = SIMD2(plane.normal.x, plane.normal.z)
                let nB = SIMD2(other.normal.x, other.normal.z)
                guard simd_length(nA) > 1e-4, simd_length(nB) > 1e-4 else { continue }
                guard abs(simd_dot(simd_normalize(nA), simd_normalize(nB))) > parallelLimit
                else { continue }

                let otherInward = otherLine.orientedTowards(interior)
                let centre = SIMD2(plane.centre.x, plane.centre.z)
                // Negative means the candidate is on the far side of `other`
                // from the room. A real opposite wall is strongly positive.
                if otherInward.signedDistance(to: centre) < -options.mirrorRejectionDepth {
                    isBehind = true
                    break
                }
            }

            if isBehind {
                rejected += 1
            } else {
                accepted.append(plane)
            }
        }
        return (accepted, rejected)
    }

    // MARK: - Plane → plan line

    func planLine(for plane: WallEvidence.PlaneObservation) -> PlaneFitting.Line? {
        let n = SIMD2<Float>(plane.normal.x, plane.normal.z)
        guard simd_length(n) > 1e-3 else { return nil }
        return PlaneFitting.Line(
            normal: n, through: SIMD2(plane.centre.x, plane.centre.z))
    }

    /// One vertical plane as a plan-space line fit, weighted by how much wall it
    /// stands for and how much ARKit trusts it.
    func fit(for plane: WallEvidence.PlaneObservation) -> PlaneFitting.Fit? {
        guard let line = planLine(for: plane) else { return nil }
        let points = plane.outline.map { SIMD2<Float>($0.x, $0.z) }
        guard !points.isEmpty else { return nil }

        var lo = Float.greatestFiniteMagnitude, hi = -Float.greatestFiniteMagnitude
        var centroid = SIMD2<Float>(0, 0)
        var residual: Float = 0
        for p in points {
            let t = line.projection(of: p)
            lo = min(lo, t); hi = max(hi, t)
            centroid += p
            let d = line.signedDistance(to: p)
            residual += d * d
        }
        centroid /= Float(points.count)
        guard hi >= lo else { return nil }

        let length = hi - lo
        return PlaneFitting.Fit(
            line: PlaneFitting.Line(normal: line.normal, through: centroid),
            inlierIndices: [],
            support: length * Float(plane.confidence.score),
            rmsResidual: sqrt(residual / Float(points.count)),
            span: lo...hi,
            centroid: centroid)
    }

    // MARK: - Surfaces

    func floorSurface(polygon: [SIMD2<Float>], floorY: Float) -> RawSurface? {
        guard polygon.count >= 3 else { return nil }
        var minX = Float.greatestFiniteMagnitude, maxX = -Float.greatestFiniteMagnitude
        var minZ = Float.greatestFiniteMagnitude, maxZ = -Float.greatestFiniteMagnitude
        for p in polygon {
            minX = min(minX, p.x); maxX = max(maxX, p.x)
            minZ = min(minZ, p.y); maxZ = max(maxZ, p.y)
        }
        let centre = SIMD3<Float>((minX + maxX) / 2, floorY, (minZ + maxZ) / 2)
        // The floor's local frame is rotated: local +Z is the vertical normal
        // and local +X/+Y span the plane, which is what `RawScanGeometry.world`
        // and `CapturedRoomConverter.floorArea` both assume.
        let corners = polygon.map { SIMD3<Float>($0.x - centre.x, $0.y - centre.z, 0) }
        return RawSurface(
            kind: .floor,
            confidence: .medium,
            transform: RawScanGeometry.floorTransform(centre: centre),
            dimensions: SIMD3(maxX - minX, maxZ - minZ, 0),
            completedEdgeCount: 0,
            polygonCorners: corners)
    }

    /// Seats a classified door or window into the wall it belongs to.
    ///
    /// A door plane and its wall are the same surface, so the opening is
    /// projected onto the closed wall line rather than left wherever ARKit's
    /// anchor happened to sit. Egress is the one thing this app must never get
    /// wrong by a metre.
    func openingSurface(
        _ plane: WallEvidence.PlaneObservation,
        closure: PolygonClosure.Closure,
        floorY: Float
    ) -> RawSurface? {
        let centre = SIMD2<Float>(plane.centre.x, plane.centre.z)
        var best: PolygonClosure.Edge?
        var bestDistance = Float.greatestFiniteMagnitude
        for edge in closure.edges {
            let d = distance(from: centre, toSegment: edge.a, edge.b)
            if d < bestDistance { bestDistance = d; best = edge }
        }
        guard let edge = best, bestDistance < 1.0 else { return nil }

        guard let line = PlaneFitting.Line(through: edge.a, and: edge.b) else { return nil }
        let seated = line.closestPoint(to: centre)
        let width = max(plane.extent.x, 0.05)
        let height = max(plane.extent.y, 0.05)
        let range = plane.verticalRange
        let centreY = (range.lowerBound + range.upperBound) / 2

        return RawSurface(
            kind: plane.classification ?? .window,
            isOpen: false,
            confidence: plane.confidence,
            transform: RawScanGeometry.planeTransform(
                centre: SIMD3(seated.x, centreY, seated.y),
                widthDirection: edge.direction),
            dimensions: SIMD3(width, height, 0),
            completedEdgeCount: 0)
    }

    func distance(from p: SIMD2<Float>, toSegment a: SIMD2<Float>, _ b: SIMD2<Float>) -> Float {
        let ab = b - a
        let lengthSquared = simd_length_squared(ab)
        guard lengthSquared > 1e-8 else { return simd_distance(p, a) }
        let t = max(0, min(1, simd_dot(p - a, ab) / lengthSquared))
        return simd_distance(p, a + ab * t)
    }

    // MARK: - Free rulers

    /// Two objects of known population distribution are in nearly every room,
    /// and they cost nothing to check.
    ///
    /// **This is a check, never a correction.** Rescaling the room to make a
    /// door 0.82 m would silently manufacture a size prior, and would be wrong
    /// in every house with a wide doorway.
    func scaleWarnings(doors: [RawSurface], ceilingHeight: Float) -> [String] {
        var warnings: [String] = []
        for door in doors {
            let width = door.dimensions.x
            if !options.doorWidthBounds.contains(width) {
                warnings.append(String(
                    format: "The doorway measured %.2f m across, which is unusual — the room's size may be off.",
                    width))
                break
            }
        }
        for door in doors {
            let height = door.dimensions.y
            if height > 0.5 && !options.doorHeightBounds.contains(height) {
                warnings.append(String(
                    format: "The doorway measured %.2f m tall, which is unusual for a room door.",
                    height))
                break
            }
        }
        if !options.ceilingBounds.contains(ceilingHeight) {
            warnings.append(String(
                format: "The ceiling measured %.2f m, which is outside the usual range for a home.",
                ceilingHeight))
        }
        return warnings
    }
}
