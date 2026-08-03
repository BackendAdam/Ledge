import Foundation
import simd

/// 2D line fitting in the XZ (plan) plane, which is where the room shell is
/// decided.
///
/// A gravity-aligned world makes the room outline a **2D** problem: a wall is a
/// vertical plane, and a vertical plane projected onto the floor is a line. So
/// the shell fit is "project plane evidence into XZ, fit lines, cluster by
/// angle, snap, intersect, close" — a few hundred lines, deterministic, no model
/// to ship, and exactly what Apple describe RoomPlan itself doing.
///
/// All arithmetic here is `Float` in metres, in world XZ: `SIMD2(x, z)`.
public enum PlaneFitting {

    // MARK: - Samples

    /// One piece of plan evidence: a point on a wall, with how much it should
    /// count.
    public struct Sample: Sendable, Hashable {
        /// World XZ, metres.
        public var point: SIMD2<Float>
        /// Relative weight — usually the length of wall the point stands for
        /// times the plane's confidence.
        public var weight: Float
        /// Which plane anchor it came from, so a fit can report its support.
        public var sourceID: UUID?

        public init(point: SIMD2<Float>, weight: Float = 1, sourceID: UUID? = nil) {
            self.point = point
            self.weight = max(weight, 0)
            self.sourceID = sourceID
        }
    }

    // MARK: - Line

    /// An infinite 2D line, `dot(normal, p) == offset`, `normal` unit length.
    public struct Line: Sendable, Hashable {
        public var normal: SIMD2<Float>
        public var offset: Float

        public init(normal: SIMD2<Float>, offset: Float) {
            let length = simd_length(normal)
            let n = length > 1e-6 ? normal / length : SIMD2<Float>(1, 0)
            self.normal = n
            self.offset = length > 1e-6 ? offset : 0
        }

        public init(normal: SIMD2<Float>, through point: SIMD2<Float>) {
            let length = simd_length(normal)
            let n = length > 1e-6 ? normal / length : SIMD2<Float>(1, 0)
            self.normal = n
            self.offset = simd_dot(n, point)
        }

        public init?(through a: SIMD2<Float>, and b: SIMD2<Float>) {
            let d = b - a
            guard simd_length(d) > 1e-5 else { return nil }
            self.init(normal: SIMD2(-d.y, d.x), through: a)
        }

        /// Unit vector along the line, 90° clockwise from the normal.
        public var direction: SIMD2<Float> { SIMD2(-normal.y, normal.x) }

        /// Direction angle in `(-π, π]`.
        public var angle: Float { atan2(direction.y, direction.x) }

        /// Signed perpendicular distance; positive on the `normal` side.
        public func signedDistance(to p: SIMD2<Float>) -> Float {
            simd_dot(normal, p) - offset
        }

        public func distance(to p: SIMD2<Float>) -> Float { abs(signedDistance(to: p)) }

        /// Coordinate of `p` along the line's own direction.
        public func projection(of p: SIMD2<Float>) -> Float { simd_dot(direction, p) }

        /// The point on the line at arc coordinate `t`.
        public func point(at t: Float) -> SIMD2<Float> { normal * offset + direction * t }

        /// The closest point on the line to `p`.
        public func closestPoint(to p: SIMD2<Float>) -> SIMD2<Float> {
            p - normal * signedDistance(to: p)
        }

        /// The same line with the normal pointing the other way. Line identity is
        /// unchanged; only the sign convention moves.
        public var reversed: Line { Line(normal: -normal, offset: -offset) }

        /// Turns the normal to point towards `p`, which for a wall means "into
        /// the room". Every closure step downstream depends on this convention.
        public func orientedTowards(_ p: SIMD2<Float>) -> Line {
            signedDistance(to: p) >= 0 ? self : reversed
        }

        /// Angle between two lines ignoring direction sense, radians in `[0, π/2]`.
        public func angleBetween(_ other: Line) -> Float {
            let c = abs(simd_dot(normal, other.normal))
            return acos(max(0, min(1, c)))
        }
    }

    // MARK: - Fit result

    public struct Fit: Sendable {
        public var line: Line
        /// Indices into the sample array that supported this line.
        public var inlierIndices: [Int]
        /// Sum of inlier weights.
        public var support: Float
        /// Weighted RMS perpendicular residual, metres.
        public var rmsResidual: Float
        /// Extent of the inliers along the line, in the line's own coordinate.
        public var span: ClosedRange<Float>
        /// Weighted centroid of the inliers — the point a snap should rotate
        /// about, because rotating about the evidence keeps the fit local.
        public var centroid: SIMD2<Float>

        public var length: Float { span.upperBound - span.lowerBound }
        public var endpoints: (SIMD2<Float>, SIMD2<Float>) {
            (line.point(at: span.lowerBound), line.point(at: span.upperBound))
        }
    }

    // MARK: - Total least squares

    /// The weighted total-least-squares line through the samples — the
    /// eigenvector of the 2×2 scatter matrix, which is the right fit for points
    /// with error in *both* coordinates. Ordinary least squares would blow up on
    /// a wall running north–south.
    public static func totalLeastSquares(_ samples: [Sample], indices: [Int]? = nil) -> Fit? {
        let idx = indices ?? Array(samples.indices)
        guard idx.count >= 2 else { return nil }

        var totalWeight: Float = 0
        var centroid = SIMD2<Float>(0, 0)
        for i in idx {
            let s = samples[i]
            centroid += s.point * s.weight
            totalWeight += s.weight
        }
        guard totalWeight > 1e-6 else { return nil }
        centroid /= totalWeight

        var sxx: Float = 0, sxy: Float = 0, syy: Float = 0
        for i in idx {
            let s = samples[i]
            let d = s.point - centroid
            sxx += s.weight * d.x * d.x
            sxy += s.weight * d.x * d.y
            syy += s.weight * d.y * d.y
        }
        // Smaller eigenvalue's eigenvector is the normal.
        let trace = sxx + syy
        let determinant = sxx * syy - sxy * sxy
        let discriminant = max(0, trace * trace / 4 - determinant)
        let smaller = trace / 2 - sqrt(discriminant)

        var normal: SIMD2<Float>
        if abs(sxy) > 1e-9 {
            normal = simd_normalize(SIMD2(sxy, smaller - sxx))
        } else {
            normal = sxx <= syy ? SIMD2<Float>(1, 0) : SIMD2<Float>(0, 1)
        }
        if simd_length(normal) < 1e-6 { normal = SIMD2(1, 0) }

        let line = Line(normal: normal, through: centroid)
        return finish(line: line, samples: samples, indices: idx, centroid: centroid, totalWeight: totalWeight)
    }

    private static func finish(
        line: Line, samples: [Sample], indices: [Int], centroid: SIMD2<Float>, totalWeight: Float
    ) -> Fit {
        var sumSquares: Float = 0
        var lo = Float.greatestFiniteMagnitude
        var hi = -Float.greatestFiniteMagnitude
        for i in indices {
            let s = samples[i]
            let d = line.signedDistance(to: s.point)
            sumSquares += s.weight * d * d
            let t = line.projection(of: s.point)
            lo = min(lo, t)
            hi = max(hi, t)
        }
        if lo > hi { lo = 0; hi = 0 }
        return Fit(
            line: line,
            inlierIndices: indices,
            support: totalWeight,
            rmsResidual: totalWeight > 0 ? sqrt(sumSquares / totalWeight) : 0,
            span: lo...hi,
            centroid: centroid)
    }

    // MARK: - RANSAC

    /// A deterministic 64-bit generator, so a failing reconstruction test can
    /// always be re-run to the same numbers.
    struct RNG {
        private var state: UInt64
        init(seed: UInt64) { state = seed &+ 0x9E37_79B9_7F4A_7C15 }
        mutating func next() -> UInt64 {
            state = state &+ 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
        mutating func int(below n: Int) -> Int {
            guard n > 0 else { return 0 }
            return Int(next() % UInt64(n))
        }
    }

    /// RANSAC line fit, refined by total least squares over the winning inlier
    /// set. Robust to the sofa in front of the wall, which is the case that
    /// breaks a plain least-squares fit.
    public static func ransacLine(
        _ samples: [Sample],
        inlierDistance: Float = 0.06,
        iterations: Int = 240,
        seed: UInt64 = 0x1ED6E
    ) -> Fit? {
        guard samples.count >= 2 else { return nil }
        if samples.count == 2 { return totalLeastSquares(samples) }

        var rng = RNG(seed: seed)
        var bestIndices: [Int] = []
        var bestSupport: Float = 0

        for _ in 0..<iterations {
            let i = rng.int(below: samples.count)
            var j = rng.int(below: samples.count)
            if j == i { j = (j + 1) % samples.count }
            guard let candidate = Line(through: samples[i].point, and: samples[j].point) else { continue }

            var indices: [Int] = []
            var support: Float = 0
            for k in samples.indices where candidate.distance(to: samples[k].point) <= inlierDistance {
                indices.append(k)
                support += samples[k].weight
            }
            if support > bestSupport {
                bestSupport = support
                bestIndices = indices
            }
        }

        guard bestIndices.count >= 2 else { return totalLeastSquares(samples) }
        // Refine on the consensus set, then re-collect inliers once.
        guard let refined = totalLeastSquares(samples, indices: bestIndices) else { return nil }
        var finalIndices: [Int] = []
        for k in samples.indices where refined.line.distance(to: samples[k].point) <= inlierDistance {
            finalIndices.append(k)
        }
        guard finalIndices.count >= bestIndices.count else { return refined }
        return totalLeastSquares(samples, indices: finalIndices) ?? refined
    }

    /// Sequential RANSAC: pull out the strongest line, remove its inliers,
    /// repeat. Returns fits in descending order of support.
    public static func ransacLines(
        _ samples: [Sample],
        maximumLines: Int = 8,
        inlierDistance: Float = 0.06,
        minimumSupport: Float = 0.4,
        minimumLength: Float = 0.4,
        seed: UInt64 = 0x1ED6E
    ) -> [Fit] {
        var remaining = Array(samples.indices)
        var fits: [Fit] = []

        for round in 0..<maximumLines {
            guard remaining.count >= 2 else { break }
            let subset = remaining.map { samples[$0] }
            guard let fit = ransacLine(
                subset, inlierDistance: inlierDistance,
                iterations: 240, seed: seed &+ UInt64(round) &* 0x9E37) else { break }
            guard fit.support >= minimumSupport, fit.length >= minimumLength else { break }

            // Map the subset's indices back onto the original array.
            let mapped = fit.inlierIndices.map { remaining[$0] }
            fits.append(Fit(
                line: fit.line, inlierIndices: mapped, support: fit.support,
                rmsResidual: fit.rmsResidual, span: fit.span, centroid: fit.centroid))
            let consumed = Set(mapped)
            remaining.removeAll { consumed.contains($0) }
        }
        return fits.sorted { $0.support > $1.support }
    }

    // MARK: - Merging

    /// Weighted circular mean of line directions **modulo π** — a wall's
    /// direction and its reverse are the same wall, so averaging the raw angles
    /// would put a line at 179° and one at −179° on opposite sides of the room.
    public static func meanAngleModuloPi(_ angles: [Float], weights: [Float]) -> Float {
        var sx: Float = 0, sy: Float = 0
        for (i, a) in angles.enumerated() {
            let w = i < weights.count ? weights[i] : 1
            sx += w * cos(2 * a)
            sy += w * sin(2 * a)
        }
        guard sx * sx + sy * sy > 1e-12 else { return angles.first ?? 0 }
        return atan2(sy, sx) / 2
    }

    /// Fuses several fits of the same physical wall into one line, weighting by
    /// support, and unions their spans.
    public static func merge(_ fits: [Fit]) -> Fit? {
        guard let first = fits.first else { return nil }
        guard fits.count > 1 else { return first }

        // Align every line's normal with the first one before averaging offsets,
        // or two views of the same wall cancel each other out.
        let reference = first.line.normal
        var angles: [Float] = []
        var weights: [Float] = []
        var offsetSum: Float = 0
        var weightSum: Float = 0
        var centroid = SIMD2<Float>(0, 0)
        var indices: [Int] = []
        var residualSum: Float = 0

        for fit in fits {
            let aligned = simd_dot(fit.line.normal, reference) >= 0 ? fit.line : fit.line.reversed
            angles.append(aligned.angle)
            weights.append(fit.support)
            offsetSum += aligned.offset * fit.support
            weightSum += fit.support
            centroid += fit.centroid * fit.support
            indices.append(contentsOf: fit.inlierIndices)
            residualSum += fit.rmsResidual * fit.support
        }
        guard weightSum > 1e-6 else { return first }
        centroid /= weightSum

        let angle = meanAngleModuloPi(angles, weights: weights)
        var normal = SIMD2<Float>(-sin(angle), cos(angle))
        if simd_dot(normal, reference) < 0 { normal = -normal }
        // Re-derive the offset from the weighted centroid rather than from the
        // averaged offset, so a direction change cannot slide the line sideways.
        let line = Line(normal: normal, through: centroid)

        var lo = Float.greatestFiniteMagnitude, hi = -Float.greatestFiniteMagnitude
        for fit in fits {
            let (a, b) = fit.endpoints
            for p in [a, b] {
                let t = line.projection(of: p)
                lo = min(lo, t); hi = max(hi, t)
            }
        }
        if lo > hi { lo = 0; hi = 0 }

        return Fit(
            line: line, inlierIndices: indices, support: weightSum,
            rmsResidual: residualSum / weightSum, span: lo...hi, centroid: centroid)
    }

    /// Groups fits that describe the same wall: near-parallel *and* nearly
    /// coincident. Two walls of a corridor are parallel but 2 m apart, so the
    /// offset test is not optional.
    public static func cluster(
        _ fits: [Fit],
        angleToleranceDegrees: Float = 15,
        offsetTolerance: Float = 0.35
    ) -> [Fit] {
        let tolerance = angleToleranceDegrees * .pi / 180
        var groups: [[Fit]] = []

        for fit in fits.sorted(by: { $0.support > $1.support }) {
            var placed = false
            for i in groups.indices {
                guard let representative = groups[i].first else { continue }
                guard representative.line.angleBetween(fit.line) <= tolerance else { continue }
                // Distance measured between the two lines at the candidate's
                // own centroid, which is where the evidence actually is.
                guard representative.line.distance(to: fit.centroid) <= offsetTolerance else { continue }
                groups[i].append(fit)
                placed = true
                break
            }
            if !placed { groups.append([fit]) }
        }
        return groups.compactMap { merge($0) }.sorted { $0.support > $1.support }
    }
}
