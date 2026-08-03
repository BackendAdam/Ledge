import Foundation
import simd

/// Plan-view geometry: the convex region a set of silhouettes proves the
/// object's footprint lies inside, and the smallest rectangle around it.
///
/// Every view contributes three facts about the footprint, all of them
/// half-planes in the floor plane:
///
/// 1. it lies left of the mask's rightmost silhouette ray,
/// 2. it lies right of the mask's leftmost silhouette ray,
/// 3. it lies **beyond** the nearest point of its own ground-contact line
///    (that point is on the near chain of a convex footprint, so nothing can be
///    closer to the camera than it is).
///
/// Intersecting those from two views ≥ 30° apart in azimuth bounds the
/// footprint in both axes. From one view the region is unbounded along the
/// viewing direction — which is exactly the "we cannot see how deep this is"
/// case that §4.2 says must never be reported as measured.
public enum SilhouetteHull {

    // MARK: - Half-planes

    /// `{ p : dot(normal, p) ≤ offset }`.
    public struct HalfPlane: Sendable {
        public var normal: SIMD2<Float>
        public var offset: Float

        public init(normal: SIMD2<Float>, offset: Float) {
            self.normal = normal
            self.offset = offset
        }

        /// The half-plane on the far side of `point` when looking along
        /// `direction` — i.e. `{ p : dot(direction, p) ≥ dot(direction, point) }`.
        public static func beyond(_ point: SIMD2<Float>, along direction: SIMD2<Float>) -> HalfPlane {
            let d = simd_normalize(direction)
            return HalfPlane(normal: -d, offset: -simd_dot(d, point))
        }

        /// The half-plane bounded by the ray `origin + t·direction`, keeping the
        /// side that `interior` is on.
        public static func bounded(
            by origin: SIMD2<Float>, direction: SIMD2<Float>, keeping interior: SIMD2<Float>
        ) -> HalfPlane? {
            let d = simd_normalize(direction)
            var n = SIMD2(d.y, -d.x)                       // rotate −90°
            var offset = simd_dot(n, origin)
            if simd_dot(n, interior) > offset {
                n = -n
                offset = -offset
            }
            guard n.x.isFinite, n.y.isFinite, offset.isFinite else { return nil }
            return HalfPlane(normal: n, offset: offset)
        }

        public func contains(_ p: SIMD2<Float>, tolerance: Float = 1e-4) -> Bool {
            simd_dot(normal, p) <= offset + tolerance
        }
    }

    // MARK: - Convex clipping

    /// Sutherland–Hodgman clip of a convex polygon by a half-plane.
    public static func clip(_ polygon: [SIMD2<Float>], by plane: HalfPlane) -> [SIMD2<Float>] {
        guard polygon.count >= 3 else { return [] }
        var out: [SIMD2<Float>] = []
        out.reserveCapacity(polygon.count + 1)
        for i in 0..<polygon.count {
            let a = polygon[i]
            let b = polygon[(i + 1) % polygon.count]
            let da = simd_dot(plane.normal, a) - plane.offset
            let db = simd_dot(plane.normal, b) - plane.offset
            if da <= 0 { out.append(a) }
            if (da < 0 && db > 0) || (da > 0 && db < 0) {
                let t = da / (da - db)
                out.append(a + (b - a) * t)
            }
        }
        return out
    }

    /// A square of side `2 · halfSize` centred on `centre`, counter-clockwise.
    /// The starting region every clip begins from, and the thing that keeps a
    /// single-view region finite so it can still be measured — a region that
    /// still touches this bound after clipping is *unbounded in fact*, which
    /// `ObjectLifter` detects and reports rather than measures.
    public static func square(centre: SIMD2<Float>, halfSize: Float) -> [SIMD2<Float>] {
        [SIMD2(centre.x - halfSize, centre.y - halfSize),
         SIMD2(centre.x + halfSize, centre.y - halfSize),
         SIMD2(centre.x + halfSize, centre.y + halfSize),
         SIMD2(centre.x - halfSize, centre.y + halfSize)]
    }

    public static func area(_ polygon: [SIMD2<Float>]) -> Float {
        guard polygon.count >= 3 else { return 0 }
        var twice: Float = 0
        for i in 0..<polygon.count {
            let a = polygon[i], b = polygon[(i + 1) % polygon.count]
            twice += a.x * b.y - b.x * a.y
        }
        return abs(twice) / 2
    }

    public static func centroid(_ polygon: [SIMD2<Float>]) -> SIMD2<Float> {
        guard !polygon.isEmpty else { return .zero }
        guard polygon.count >= 3 else {
            return polygon.reduce(SIMD2<Float>.zero, +) / Float(polygon.count)
        }
        var twice: Float = 0
        var c = SIMD2<Float>.zero
        for i in 0..<polygon.count {
            let a = polygon[i], b = polygon[(i + 1) % polygon.count]
            let cross = a.x * b.y - b.x * a.y
            twice += cross
            c += (a + b) * cross
        }
        guard abs(twice) > 1e-9 else {
            return polygon.reduce(SIMD2<Float>.zero, +) / Float(polygon.count)
        }
        return c / (3 * twice)
    }

    // MARK: - Convex hull

    /// Andrew's monotone chain. Counter-clockwise, no collinear points.
    public static func convexHull(_ points: [SIMD2<Float>]) -> [SIMD2<Float>] {
        guard points.count >= 3 else { return points }
        let sorted = points.sorted { $0.x == $1.x ? $0.y < $1.y : $0.x < $1.x }
        func cross(_ o: SIMD2<Float>, _ a: SIMD2<Float>, _ b: SIMD2<Float>) -> Float {
            (a.x - o.x) * (b.y - o.y) - (a.y - o.y) * (b.x - o.x)
        }
        var lower: [SIMD2<Float>] = []
        for p in sorted {
            while lower.count >= 2, cross(lower[lower.count - 2], lower[lower.count - 1], p) <= 0 {
                lower.removeLast()
            }
            lower.append(p)
        }
        var upper: [SIMD2<Float>] = []
        for p in sorted.reversed() {
            while upper.count >= 2, cross(upper[upper.count - 2], upper[upper.count - 1], p) <= 0 {
                upper.removeLast()
            }
            upper.append(p)
        }
        lower.removeLast()
        upper.removeLast()
        let hull = lower + upper
        return hull.count >= 3 ? hull : points
    }

    // MARK: - Rectangles

    public struct Rectangle: Sendable, Hashable {
        public var centre: SIMD2<Float>
        /// Extent along the axis at `yaw`.
        public var alongYaw: Float
        /// Extent along the perpendicular axis.
        public var acrossYaw: Float
        /// Radians, in the same convention `Placement` uses: the axis points
        /// along `(cos yaw, sin yaw)` in the XZ plane.
        public var yaw: Float

        public init(centre: SIMD2<Float>, alongYaw: Float, acrossYaw: Float, yaw: Float) {
            self.centre = centre
            self.alongYaw = alongYaw
            self.acrossYaw = acrossYaw
            self.yaw = yaw
        }

        public var area: Float { alongYaw * acrossYaw }
    }

    /// Extents of a polygon measured on the axes at `yaw`.
    public static func rectangle(_ polygon: [SIMD2<Float>], yaw: Float) -> Rectangle? {
        guard !polygon.isEmpty else { return nil }
        let u = SIMD2<Float>(cos(yaw), sin(yaw))
        let v = SIMD2<Float>(-sin(yaw), cos(yaw))
        var minU = Float.greatestFiniteMagnitude, maxU = -Float.greatestFiniteMagnitude
        var minV = Float.greatestFiniteMagnitude, maxV = -Float.greatestFiniteMagnitude
        for p in polygon {
            let a = simd_dot(p, u), b = simd_dot(p, v)
            minU = min(minU, a); maxU = max(maxU, a)
            minV = min(minV, b); maxV = max(maxV, b)
        }
        guard minU <= maxU, minV <= maxV else { return nil }
        let centre = u * ((minU + maxU) / 2) + v * ((minV + maxV) / 2)
        return Rectangle(
            centre: centre, alongYaw: maxU - minU, acrossYaw: maxV - minV, yaw: yaw)
    }

    /// Rotating calipers: the smallest-area enclosing rectangle of a convex
    /// polygon. Its orientation is the furniture's yaw, because furniture is
    /// box-shaped and its plan hull's tightest rectangle sits on its own faces.
    public static func minimumAreaRectangle(_ polygon: [SIMD2<Float>]) -> Rectangle? {
        let hull = convexHull(polygon)
        guard hull.count >= 3 else { return nil }
        var best: Rectangle?
        for i in 0..<hull.count {
            let a = hull[i], b = hull[(i + 1) % hull.count]
            let edge = b - a
            guard simd_length(edge) > 1e-5 else { continue }
            let yaw = atan2(edge.y, edge.x)
            guard let r = rectangle(hull, yaw: yaw) else { continue }
            if best == nil || r.area < best!.area { best = r }
        }
        return best
    }
}
