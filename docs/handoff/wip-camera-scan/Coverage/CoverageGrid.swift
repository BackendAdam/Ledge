import Foundation
import simd

/// What the scanner has actually seen, as a 2.5D grid of columns over the floor.
///
/// A room is a vertical prism and a person walks in 2D, so the vertical axis
/// collapses from sixty voxels into a three-bit band mask. That loses almost
/// nothing about *coverage* — this structure is not used to reconstruct
/// anything, only to decide where to send the user — and buys a 60× reduction
/// and a structure that draws as a top-down map with no further processing.
///
/// Pure, headless, allocation-free per frame, and free of ARKit. Everything it
/// claims is asserted against synthetic trajectories in `Tests/CoverageTests.swift`.
public struct CoverageGrid {

    // MARK: - Configuration

    public struct Configuration: Hashable, Sendable {

        /// Column size, metres. 10 cm gives 120 × 120 = 14,400 columns = 115 KB.
        public var cellSize: Float = 0.1
        /// Square extent, metres. Rooms beyond this are `sceneTooLarge`, which
        /// is also RoomPlan's limit and already has copy.
        public var extent: Float = 12
        /// World XZ position the grid is centred on.
        public var centre: SIMD2<Float> = .zero
        /// Rays stop here. Beyond 4.5 m an observation scores zero anyway.
        public var maxRange: Float = 6
        /// Boundaries between the three height bands, metres above the floor.
        public var bandBoundaries: SIMD2<Float> = SIMD2(0.6, 1.5)
        /// Where the floor is, world Y. Set once the floor plane is known.
        public var floorHeight: Float = 0
        public var ceilingHeight: Float = 2.4
        /// A band counts as imaged only when this much of it was in frame.
        ///
        /// Calibrated, not derived: at 0.75 a phone held level 0.9 m from a wall
        /// covers band 1 and neither of the others, which is exactly the failure
        /// `.tiltUp` and `.tiltDown` exist to correct. See the honesty note in
        /// `Tests/CoverageTests.swift`.
        public var minimumBandOverlap: Float = 0.75
        /// `bestQuality` at or above which a column counts as seen. 96/255 is
        /// "sharp, within 1–4 m, not glancing".
        public var seenQuality: UInt8 = 96
        /// Fold surface incidence into quality. A wall seen at 80° contributes
        /// nothing to its own depth.
        public var usesIncidence: Bool = true

        public init() {}

        public var side: Int { max(1, Int((extent / cellSize).rounded())) }
        public var originXZ: SIMD2<Float> {
            SIMD2(centre.x - extent / 2, centre.y - extent / 2)
        }
    }

    public private(set) var configuration: Configuration
    public internal(set) var columns: [CoverageColumn]
    public let side: Int
    /// Frames folded in. Poses that were not tracking are not counted.
    public internal(set) var integratedFrameCount: Int = 0

    public init(configuration: Configuration = Configuration()) {
        self.configuration = configuration
        self.side = configuration.side
        self.columns = Array(repeating: CoverageColumn(), count: side * side)
    }

    // MARK: - Indexing

    @inline(__always)
    public func index(x: Float, z: Float) -> Int {
        let o = configuration.originXZ
        let c = configuration.cellSize
        let col = Int((x - o.x) / c)
        let row = Int((z - o.y) / c)
        guard col >= 0, col < side, row >= 0, row < side else { return -1 }
        return row * side + col
    }

    @inline(__always)
    public func centreOfColumn(_ index: Int) -> SIMD2<Float> {
        let o = configuration.originXZ
        let c = configuration.cellSize
        let col = index % side
        let row = index / side
        return SIMD2(o.x + (Float(col) + 0.5) * c, o.y + (Float(row) + 0.5) * c)
    }

    public func column(atWorld p: SIMD2<Float>) -> CoverageColumn? {
        let i = index(x: p.x, z: p.y)
        return i >= 0 ? columns[i] : nil
    }

    /// The best column in the 3 × 3 neighbourhood, by `bestQuality`. Used when
    /// sampling a wall polygon, where a sample can land a cell to either side of
    /// the column the rays actually terminated in.
    public func bestColumn(nearWorld p: SIMD2<Float>) -> CoverageColumn? {
        let o = configuration.originXZ
        let c = configuration.cellSize
        let col = Int((p.x - o.x) / c)
        let row = Int((p.y - o.y) / c)
        var best: CoverageColumn?
        for dr in -1...1 {
            for dc in -1...1 {
                let r = row + dr, k = col + dc
                guard r >= 0, r < side, k >= 0, k < side else { continue }
                let candidate = columns[r * side + k]
                if best == nil || candidate.bestQuality > best!.bestQuality { best = candidate }
            }
        }
        return best
    }

    // MARK: - Occupancy (from plane anchors and object footprints)

    /// Mark a wall/floor segment as a surface, with its outward normal, so rays
    /// stop there and glancing views of it are discounted.
    ///
    /// Takes plain world geometry rather than a plane-anchor type: the shell
    /// builder owns that vocabulary, and taking it here would couple two work
    /// packages that have no other reason to meet.
    public mutating func markSurface(
        from a: SIMD2<Float>, to b: SIMD2<Float>, normal: SIMD2<Float>
    ) {
        let packed = Self.pack(normal: normal)
        let length = simd_distance(a, b)
        let steps = max(1, Int(length / (configuration.cellSize * 0.5)))
        for i in 0...steps {
            let t = Float(i) / Float(steps)
            let p = a + (b - a) * t
            let idx = index(x: p.x, z: p.y)
            guard idx >= 0 else { continue }
            columns[idx].occupancy = max(columns[idx].occupancy, 2)
            columns[idx].packedNormal = packed
        }
    }

    /// Mark an object footprint as opaque interior. Rays stop at its boundary.
    public mutating func markVolume(polygon: [SIMD2<Float>]) {
        guard polygon.count >= 3 else { return }
        var lo = polygon[0], hi = polygon[0]
        for p in polygon { lo = simd_min(lo, p); hi = simd_max(hi, p) }
        let c = configuration.cellSize
        var z = lo.y
        while z <= hi.y {
            var x = lo.x
            while x <= hi.x {
                if Self.contains(polygon, SIMD2(x, z)) {
                    let idx = index(x: x, z: z)
                    if idx >= 0 { columns[idx].occupancy = max(columns[idx].occupancy, 3) }
                }
                x += c
            }
            z += c
        }
    }

    // MARK: - The per-frame update

    /// Fold one pose into the grid.
    ///
    /// Polar rasterisation rather than "fill the footprint then DDA each column":
    /// one march per azimuth ray gives occlusion for free, shares its prefix
    /// with itself rather than being recomputed per column, and costs
    /// `rays × steps` instead of `columns × depth`. At 6 m, 0.1 m cells and a
    /// 52° fan that is ~55 rays × 120 half-steps.
    @discardableResult
    public mutating func integrate(_ pose: PoseSample) -> Bool {
        guard pose.isTracking else { return false }

        let forward = pose.forward
        // Looking straight up or straight down makes the floor azimuth fan
        // meaningless. Rare, and honestly reported as "this frame told us
        // nothing about the plan" rather than smeared across the grid.
        guard abs(forward.y) < 0.98 else { return false }

        let right = pose.right
        let up = pose.up
        let position = pose.position
        let tx = tan(min(max(pose.fieldOfView.x, 0.05), 2.6) / 2)
        let ty = tan(min(max(pose.fieldOfView.y, 0.05), 2.6) / 2)
        let centreAzimuth = CoverageMath.azimuth(forward)

        var azLo = Float.greatestFiniteMagnitude
        var azHi = -Float.greatestFiniteMagnitude
        var elLo = Float.greatestFiniteMagnitude
        var elHi = -Float.greatestFiniteMagnitude
        for corner in 0..<4 {
            let sx = (corner & 1) == 0 ? -tx : tx
            let sy = (corner & 2) == 0 ? -ty : ty
            let d = simd_normalize(forward + right * sx + up * sy)
            let delta = Float(CoverageMath.wrapSigned(
                Double(CoverageMath.azimuth(d) - centreAzimuth)))
            azLo = min(azLo, delta)
            azHi = max(azHi, delta)
            let el = asin(min(max(d.y, -1), 1))
            elLo = min(elLo, el)
            elHi = max(elHi, el)
        }
        // A steeply pitched camera has an enormous azimuth footprint near the
        // camera and a tiny one far away; clamp rather than sweep the whole ring.
        azLo = max(azLo, -1.4)
        azHi = min(azHi, 1.4)
        guard azHi > azLo else { return false }

        let cfg = configuration
        let cell = cfg.cellSize
        let step = cell * 0.5
        let span = azHi - azLo
        let angularStep = cell / cfg.maxRange
        let rayCount = min(512, max(8, Int((span / angularStep).rounded(.up)) + 1))

        // Precomputed band geometry for this frame.
        let tanLo = tan(min(max(elLo, -1.45), 1.45))
        let tanHi = tan(min(max(elHi, -1.45), 1.45))
        let bandLo = cfg.floorHeight
        let bandMid0 = cfg.floorHeight + cfg.bandBoundaries.x
        let bandMid1 = cfg.floorHeight + cfg.bandBoundaries.y
        let bandHi = cfg.floorHeight + cfg.ceilingHeight
        let camY = position.y
        let sharpness = min(max(pose.sharpness, 0), 1)

        // Captured locally so the rasterisation loop never touches `self` while
        // the buffer holds exclusive access to `columns`.
        let origin = cfg.originXZ
        let gridSide = side
        columns.withUnsafeMutableBufferPointer { buffer in
            for i in 0..<rayCount {
                let t = rayCount == 1 ? 0 : Float(i) / Float(rayCount - 1)
                let a = centreAzimuth + azLo + span * t
                let dx = cos(a), dz = sin(a)
                // Bearing from the column back to the camera: the direction the
                // column was observed *from*, which is what parallax is about.
                let bin = CoverageMath.azimuthBin(a + .pi)
                let binBit = UInt16(1) << UInt16(bin)

                var r = cell * 0.5
                var lastIndex = -1
                while r <= cfg.maxRange {
                    let wx = position.x + dx * r
                    let wz = position.z + dz * r
                    let col = Int((wx - origin.x) / cell)
                    let row = Int((wz - origin.y) / cell)
                    let idx = (col >= 0 && col < gridSide && row >= 0 && row < gridSide)
                        ? row * gridSide + col : -1
                    if idx < 0 { break }
                    if idx != lastIndex {
                        lastIndex = idx
                        var column = buffer[idx]

                        var quality = sharpness * CoverageMath.rangeScore(r)
                        if cfg.usesIncidence, column.occupancy == 2,
                           let n = Self.unpackNormal(column.packedNormal) {
                            // cos of the angle between the incoming ray and the
                            // surface normal. Glancing views score near zero.
                            let cosIncidence = abs(n.x * dx + n.y * dz)
                            quality *= cosIncidence
                        }
                        let q = UInt8(min(255, max(0, quality * 255)))

                        if column.observations < 255 { column.observations += 1 }
                        if q > column.bestQuality { column.bestQuality = q }
                        if column.occupancy == 0 { column.occupancy = 1 }

                        if q >= cfg.seenQuality {
                            column.directionMask |= binBit
                            // World-Y range this frame imaged at this range.
                            let yLo = camY + r * tanLo
                            let yHi = camY + r * tanHi
                            column.bandMask |= Self.bands(
                                yLo: yLo, yHi: yHi,
                                b0: bandLo, b1: bandMid0, b2: bandMid1, b3: bandHi,
                                minimumOverlap: cfg.minimumBandOverlap)
                        }

                        buffer[idx] = column
                        if column.occupancy >= 2 { break }
                    }
                    r += step
                }
            }
        }
        integratedFrameCount += 1
        return true
    }

    // MARK: - Derived shell

    /// The room outline, when nobody has given us a better one.
    ///
    /// Convex hull of the columns marked as surface, falling back to the hull of
    /// every observed column. The shell builder's fitted polygon is strictly
    /// better and should be passed to `summary(shell:)` whenever it exists; this
    /// keeps the dial alive in the first fifteen seconds, before any wall has
    /// been fitted.
    public func derivedShell() -> [SIMD2<Float>] {
        var points: [SIMD2<Float>] = []
        points.reserveCapacity(512)
        for (i, column) in columns.enumerated() where column.occupancy >= 2 {
            points.append(centreOfColumn(i))
        }
        if points.count < 8 {
            points.removeAll(keepingCapacity: true)
            for (i, column) in columns.enumerated()
            where column.bestQuality >= configuration.seenQuality {
                points.append(centreOfColumn(i))
            }
        }
        return Self.convexHull(points)
    }

    // MARK: - Summary

    /// Collapse the grid into the small value type the HUD and the gates read.
    ///
    /// - Parameters:
    ///   - shell: the fitted room polygon, when the shell builder has one.
    ///     Passing `nil` uses `derivedShell()`.
    ///   - motion: what the pose stream says about walking versus spinning.
    public func summary(
        shell: [SIMD2<Float>]? = nil,
        motion: MotionSummary = MotionSummary()
    ) -> CoverageSummary {

        let polygon = shell ?? derivedShell()
        let arcCount = CoverageMath.perimeterArcCount
        var perimeter = [UInt8](repeating: 0, count: arcCount)
        var arcBands = [UInt8](repeating: 0, count: arcCount)

        if polygon.count >= 3 {
            var centroid = SIMD2<Float>.zero
            for p in polygon { centroid += p }
            centroid /= Float(polygon.count)

            let sampleSpacing: Float = 0.25
            for i in 0..<polygon.count {
                let a = polygon[i]
                let b = polygon[(i + 1) % polygon.count]
                let length = simd_distance(a, b)
                let steps = max(1, Int(length / sampleSpacing))
                for s in 0...steps {
                    let t = Float(s) / Float(steps)
                    let p = a + (b - a) * t
                    // Sample a touch inside the wall: rays terminate in the wall
                    // column, but a polygon sample can land in the cell beyond it.
                    let inward = simd_length(centroid - p) > 1e-4
                        ? simd_normalize(centroid - p) * (configuration.cellSize * 0.5)
                        : SIMD2<Float>.zero
                    guard let column = bestColumn(nearWorld: p + inward) else { continue }
                    let bearing = CoverageMath.azimuth(p - centroid)
                    let arc = min(arcCount - 1, max(0, Int(
                        CoverageMath.wrapUnsigned(Double(bearing))
                        / (2 * .pi) * Double(arcCount))))
                    var state: UInt8 = 0
                    if column.isSeen(threshold: configuration.seenQuality) {
                        state = column.isTriangulated ? 2 : 1
                        arcBands[arc] |= column.bandMask
                    }
                    perimeter[arc] = max(perimeter[arc], state)
                }
            }
        }

        let seenArcs = perimeter.filter { $0 >= 1 }.count
        let triangulatedArcs = perimeter.filter { $0 >= 2 }.count
        let parallax = seenArcs > 0 ? Double(triangulatedArcs) / Double(seenArcs) : 0

        var highArcs = 0, lowArcs = 0
        for i in 0..<arcCount where perimeter[i] >= 1 {
            if arcBands[i] & 0b100 != 0 { highArcs += 1 }
            if arcBands[i] & 0b001 != 0 { lowArcs += 1 }
        }
        let highBand = seenArcs > 0 ? Double(highArcs) / Double(seenArcs) : 0
        let lowBand = seenArcs > 0 ? Double(lowArcs) / Double(seenArcs) : 0

        let interior = interiorCoverage(polygon: polygon)
        let (gapBearing, gapWidth) = Self.largestGap(in: perimeter)

        var summary = CoverageSummary(
            perimeter: perimeter,
            interior: interior,
            parallax: parallax,
            highBand: highBand,
            lowBand: lowBand,
            largestGapBearing: gapBearing,
            largestGapWidth: gapWidth,
            pathLength: motion.pathLength,
            hasClosedLoop: motion.hasClosedLoop,
            loopClosureResidual: motion.loopClosureResidual,
            elapsed: motion.elapsed,
            isReadyToFinish: false)
        summary.isReadyToFinish = CoverageGate.measured.passes(summary)
        return summary
    }

    /// Fraction of in-shell columns observed well enough to count.
    public func interiorCoverage(polygon: [SIMD2<Float>]) -> Double {
        guard polygon.count >= 3 else { return 0 }
        var lo = polygon[0], hi = polygon[0]
        for p in polygon { lo = simd_min(lo, p); hi = simd_max(hi, p) }
        let c = configuration.cellSize
        var inside = 0, observed = 0
        var z = lo.y
        while z <= hi.y {
            var x = lo.x
            while x <= hi.x {
                let p = SIMD2(x, z)
                if Self.contains(polygon, p) {
                    inside += 1
                    let idx = index(x: x, z: z)
                    if idx >= 0,
                       columns[idx].isSeen(threshold: configuration.seenQuality) {
                        observed += 1
                    }
                }
                x += c
            }
            z += c
        }
        return inside > 0 ? Double(observed) / Double(inside) : 0
    }

    // MARK: - Statistics, for tests and diagnostics

    public var seenColumnCount: Int {
        columns.filter { $0.isSeen(threshold: configuration.seenQuality) }.count
    }

    public var triangulatedColumnCount: Int {
        columns.filter {
            $0.isSeen(threshold: configuration.seenQuality) && $0.isTriangulated
        }.count
    }

    /// Total set direction bins across every seen column — the cheapest single
    /// measure of how much viewpoint diversity a trajectory produced.
    public var directionBinTotal: Int {
        columns.reduce(0) { $0 + Int(($1.directionMask & 0x0FFF).nonzeroBitCount) }
    }

    // MARK: - Geometry helpers

    @inline(__always)
    static func bands(
        yLo: Float, yHi: Float, b0: Float, b1: Float, b2: Float, b3: Float,
        minimumOverlap: Float
    ) -> UInt8 {
        // Unrolled and allocation-free: this runs once per marked column per
        // frame, which is ~2,000 × 15 times a second.
        @inline(__always)
        func covers(_ lo: Float, _ hi: Float) -> Bool {
            let height = hi - lo
            guard height > 1e-4 else { return false }
            return (min(yHi, hi) - max(yLo, lo)) / height >= minimumOverlap
        }
        var mask: UInt8 = 0
        if covers(b0, b1) { mask |= 0b001 }
        if covers(b1, b2) { mask |= 0b010 }
        if covers(b2, b3) { mask |= 0b100 }
        return mask
    }

    @inline(__always)
    static func pack(normal: SIMD2<Float>) -> UInt16 {
        let n = simd_length(normal) > 1e-6 ? simd_normalize(normal) : SIMD2<Float>(1, 0)
        let turns = CoverageMath.wrapUnsigned(Double(CoverageMath.azimuth(n))) / (2 * .pi)
        return 0x8000 | UInt16(min(255, max(0, Int(turns * 256))))
    }

    @inline(__always)
    static func unpackNormal(_ packed: UInt16) -> SIMD2<Float>? {
        guard packed & 0x8000 != 0 else { return nil }
        let a = Float(packed & 0x00FF) / 256 * 2 * .pi
        return SIMD2(cos(a), sin(a))
    }

    /// Even-odd point-in-polygon over the XZ plane.
    static func contains(_ polygon: [SIMD2<Float>], _ p: SIMD2<Float>) -> Bool {
        guard polygon.count >= 3 else { return false }
        var inside = false
        var j = polygon.count - 1
        for i in 0..<polygon.count {
            let a = polygon[i], b = polygon[j]
            if (a.y > p.y) != (b.y > p.y) {
                let t = (p.y - a.y) / (b.y - a.y)
                if p.x < a.x + t * (b.x - a.x) { inside.toggle() }
            }
            j = i
        }
        return inside
    }

    /// Monotone chain. Deterministic, allocation-light, and good enough for a
    /// fallback shell — the fitted polygon from the shell builder replaces it.
    static func convexHull(_ points: [SIMD2<Float>]) -> [SIMD2<Float>] {
        guard points.count >= 3 else { return points }
        let sorted = points.sorted { $0.x == $1.x ? $0.y < $1.y : $0.x < $1.x }
        func cross(_ o: SIMD2<Float>, _ a: SIMD2<Float>, _ b: SIMD2<Float>) -> Float {
            (a.x - o.x) * (b.y - o.y) - (a.y - o.y) * (b.x - o.x)
        }
        var lower: [SIMD2<Float>] = []
        for p in sorted {
            while lower.count >= 2,
                  cross(lower[lower.count - 2], lower[lower.count - 1], p) <= 0 {
                lower.removeLast()
            }
            lower.append(p)
        }
        var upper: [SIMD2<Float>] = []
        for p in sorted.reversed() {
            while upper.count >= 2,
                  cross(upper[upper.count - 2], upper[upper.count - 1], p) <= 0 {
                upper.removeLast()
            }
            upper.append(p)
        }
        lower.removeLast()
        upper.removeLast()
        return lower + upper
    }

    /// Centre bearing and width of the largest run of unseen arcs.
    /// `nil` once no run exceeds 15° — below that there is nothing worth sending
    /// a user across a room for.
    static func largestGap(in perimeter: [UInt8]) -> (Double?, Double) {
        let n = perimeter.count
        guard n > 0, perimeter.contains(where: { $0 == 0 }) else { return (nil, 0) }
        if !perimeter.contains(where: { $0 > 0 }) { return (nil, 2 * .pi) }

        var bestStart = 0, bestLength = 0
        var i = 0
        // Start from an arc that is seen, so a run wrapping the origin is not
        // split into two.
        while i < n && perimeter[i] == 0 { i += 1 }
        let offset = i
        var run = 0, runStart = 0
        for k in 0..<n {
            let idx = (offset + k) % n
            if perimeter[idx] == 0 {
                if run == 0 { runStart = idx }
                run += 1
                if run > bestLength { bestLength = run; bestStart = runStart }
            } else {
                run = 0
            }
        }
        let arcWidth = 2 * Double.pi / Double(n)
        let width = Double(bestLength) * arcWidth
        guard width >= 15 * .pi / 180 else { return (nil, width) }
        let centre = (Double(bestStart) + Double(bestLength) / 2) * arcWidth
        return (CoverageMath.wrapSigned(centre), width)
    }
}
