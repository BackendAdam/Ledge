import Foundation
import simd

/// Snaps fitted wall lines onto the room's own right-angle frame.
///
/// "Atlanta world" is the useful prior for rooms: **one** vertical direction
/// (gravity, which ARKit hands us) and a small set of horizontal directions that
/// need not be axis-aligned with the world. So the room frame is found from the
/// evidence rather than assumed, and only walls already within a few degrees of
/// it are snapped.
///
/// Two properties matter more than the snapping itself:
///
/// * **The snap magnitude is recorded.** A wall rotated 9° to make the room
///   rectangular is a wall we half-invented, and the report says so.
/// * **Walls beyond tolerance are left alone.** A genuinely 60° wall — a bay, a
///   chamfered corner — stays at 60°. Forcing the whole room onto a Manhattan
///   grid would silently rebuild the wrong room, and the earthquake verdict
///   depends on where things can fall against.
public enum AtlantaSnap {

    public struct SnappedLine: Sendable {
        public var line: PlaneFitting.Line
        /// How far the line was rotated to reach the room frame, degrees. Zero
        /// when it was left alone.
        public var snapDegrees: Float
        public var didSnap: Bool
        /// Which of the four room axes the line's direction landed on, 0…3.
        public var axisIndex: Int?
    }

    public struct Result: Sendable {
        public var lines: [SnappedLine]
        /// The room's dominant horizontal direction, radians in `[0, π/2)`.
        public var dominantAngle: Float
        /// The four unit directions of the room frame, at 90° spacing.
        public var axes: [SIMD2<Float>]
        public var maximumSnapDegrees: Float
        /// True when every line landed on the frame — the room really is a
        /// rectangle (or an L), and the closure can lean on that.
        public var isManhattan: Bool

        public var snappedLines: [PlaneFitting.Line] { lines.map(\.line) }
    }

    /// The room's dominant horizontal direction, as a weighted circular mean
    /// **modulo 90°**.
    ///
    /// Walls come in perpendicular pairs, so averaging raw angles gives the
    /// diagonal of the room rather than its frame. Quadrupling the angle folds
    /// all four wall directions onto one, which is the standard trick and the
    /// only thing that makes this stable for a rectangular room.
    public static func dominantAngle(
        lines: [PlaneFitting.Line], weights: [Float] = []
    ) -> Float {
        var sx: Float = 0, sy: Float = 0
        for (i, line) in lines.enumerated() {
            let w = i < weights.count ? weights[i] : 1
            let a = line.angle
            sx += w * cos(4 * a)
            sy += w * sin(4 * a)
        }
        guard sx * sx + sy * sy > 1e-12 else { return 0 }
        var angle = atan2(sy, sx) / 4
        let quarter = Float.pi / 2
        while angle < 0 { angle += quarter }
        while angle >= quarter { angle -= quarter }
        return angle
    }

    /// The four unit axes of a room frame at `angle`.
    public static func axes(for angle: Float) -> [SIMD2<Float>] {
        (0..<4).map { i -> SIMD2<Float> in
            let a = angle + Float(i) * .pi / 2
            return SIMD2(cos(a), sin(a))
        }
    }

    /// - Parameters:
    ///   - anchors: the point each line should be rotated *about* — its evidence
    ///     centroid. Rotating about the origin instead would slide a wall
    ///     metres sideways for a 5° correction.
    public static func snap(
        lines: [PlaneFitting.Line],
        anchors: [SIMD2<Float>],
        weights: [Float] = [],
        toleranceDegrees: Float = 10
    ) -> Result {
        let dominant = dominantAngle(lines: lines, weights: weights)
        let tolerance = toleranceDegrees * .pi / 180
        let quarter = Float.pi / 2

        var out: [SnappedLine] = []
        var maximum: Float = 0
        var allSnapped = true

        for (i, line) in lines.enumerated() {
            let anchor = i < anchors.count ? anchors[i] : line.closestPoint(to: .zero)
            let a = line.angle
            // Nearest multiple of 90° from the dominant direction.
            let k = (a - dominant) / quarter
            let target = dominant + quarter * k.rounded()
            var delta = target - a
            while delta > .pi { delta -= 2 * .pi }
            while delta < -.pi { delta += 2 * .pi }

            if abs(delta) <= tolerance {
                let c = cos(delta), s = sin(delta)
                let n = line.normal
                let rotated = SIMD2<Float>(n.x * c - n.y * s, n.x * s + n.y * c)
                let snapped = PlaneFitting.Line(normal: rotated, through: anchor)
                let degrees = abs(delta) * 180 / .pi
                maximum = max(maximum, degrees)
                var index = Int(((snapped.angle - dominant) / quarter).rounded()) % 4
                if index < 0 { index += 4 }
                out.append(SnappedLine(
                    line: snapped, snapDegrees: degrees, didSnap: true, axisIndex: index))
            } else {
                allSnapped = false
                out.append(SnappedLine(line: line, snapDegrees: 0, didSnap: false, axisIndex: nil))
            }
        }

        return Result(
            lines: out,
            dominantAngle: dominant,
            axes: axes(for: dominant),
            maximumSnapDegrees: maximum,
            isManhattan: allSnapped && !lines.isEmpty)
    }
}
