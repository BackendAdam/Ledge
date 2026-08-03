import Foundation
import simd

/// The metric arithmetic the object path needs: rays against the floor plane,
/// two-view triangulation with an explicit parallax gate, and the vertical-line
/// intersection that turns a silhouette's top edge into a height.
///
/// Deliberately viewport-free. `ARSession.raycast(_:)` and `ARView.raycastQuery`
/// both need a live view and cannot be run headless, so every measurement here
/// is built from `CameraViewpoint` and closed-form geometry instead — which is
/// what lets §9's harness assert millimetres.
public enum ObjectRayGeometry {

    // MARK: - Rays against a horizontal plane

    /// Intersection of a ray with the horizontal plane `y = height`.
    ///
    /// Returns nil when the ray is parallel to the plane, points away from it,
    /// or lands beyond `maximumRange`. The grazing-angle guard matters: a ray
    /// within a couple of degrees of horizontal hits the floor tens of metres
    /// away, and that point is noise, not a measurement.
    public static func intersectHorizontalPlane(
        ray: ObjectRay,
        height: Float,
        maximumRange: Float = 6,
        minimumSlope: Float = 0.035          // ≈ 2°
    ) -> SIMD3<Float>? {
        let dy = ray.direction.y
        let gap = height - ray.origin.y
        // The ray must travel *towards* the plane.
        guard abs(dy) > minimumSlope else { return nil }
        let t = gap / dy
        guard t.isFinite, t > 0.05, t <= maximumRange else { return nil }
        return ray.point(at: t)
    }

    // MARK: - Two-view triangulation

    public struct TriangulatedPoint: Sendable {
        public var point: SIMD3<Float>
        /// Angle between the two rays at the point, radians. The single number
        /// that says whether this measurement is worth anything.
        public var parallax: Float
        /// Half the distance between the two closest points on the skew rays,
        /// metres. A large residual means the two sightings are not of the same
        /// physical point.
        public var residual: Float
    }

    /// Midpoint of the common perpendicular of two rays.
    ///
    /// `σ_z ≈ z²·σ_px/(f·B)`, so the useful quantity is the parallax angle, not
    /// the baseline: at 3 m, 15° of parallax and a 1 px matching error is ~9 mm.
    /// Below `minimumParallax` the answer is dominated by noise and is refused
    /// rather than returned with a caveat nobody reads.
    public static func triangulate(
        _ a: ObjectRay, _ b: ObjectRay, minimumParallax: Float = 15 * .pi / 180
    ) -> TriangulatedPoint? {
        let d1 = a.direction, d2 = b.direction
        let w0 = a.origin - b.origin
        let aa = simd_dot(d1, d1)                 // 1
        let bb = simd_dot(d1, d2)
        let cc = simd_dot(d2, d2)                 // 1
        let dd = simd_dot(d1, w0)
        let ee = simd_dot(d2, w0)
        let denominator = aa * cc - bb * bb
        guard denominator > 1e-7 else { return nil }

        let s = (bb * ee - cc * dd) / denominator
        let t = (aa * ee - bb * dd) / denominator
        guard s > 0.05, t > 0.05, s.isFinite, t.isFinite else { return nil }

        let p1 = a.point(at: s), p2 = b.point(at: t)
        let parallax = acos(min(max(abs(bb), -1), 1))
        guard parallax >= minimumParallax else { return nil }
        return TriangulatedPoint(
            point: (p1 + p2) / 2,
            parallax: parallax,
            residual: simd_distance(p1, p2) / 2)
    }

    // MARK: - Heights

    /// Height above `floorHeight` of the point where `ray` passes over the
    /// vertical line through `groundPoint`.
    ///
    /// This is how a silhouette's top edge becomes a metre height from a single
    /// frame, given that the same silhouette's ground contact has already been
    /// measured. Exact when the top and bottom silhouette points at a given
    /// image column lie on the same vertical face — which is the common case,
    /// and the case `ObjectLifter` arranges by choosing the near or far
    /// footprint boundary according to whether the ray descends or climbs.
    public static func heightOverVerticalLine(
        ray: ObjectRay, groundPoint: SIMD2<Float>, floorHeight: Float
    ) -> Float? {
        let dxz = SIMD2(ray.direction.x, ray.direction.z)
        let horizontal = simd_length(dxz)
        guard horizontal > 1e-4 else { return nil }
        let toPoint = groundPoint - SIMD2(ray.origin.x, ray.origin.z)
        let t = simd_dot(toPoint, dxz) / (horizontal * horizontal)
        guard t.isFinite, t > 0.05 else { return nil }
        let y = ray.origin.y + ray.direction.y * t
        return y - floorHeight
    }

    /// Where a horizontal ray enters and leaves a convex polygon, as distances
    /// along the ray. Used to decide whether a top-edge sighting belongs over
    /// the near or the far side of the object's footprint.
    public static func slab(
        of polygon: [SIMD2<Float>], along origin: SIMD2<Float>, direction: SIMD2<Float>
    ) -> (near: Float, far: Float)? {
        guard polygon.count >= 3 else { return nil }
        let n = simd_length(direction)
        guard n > 1e-6 else { return nil }
        let d = direction / n
        var lo = Float.greatestFiniteMagnitude
        var hi = -Float.greatestFiniteMagnitude
        for p in polygon {
            let t = simd_dot(p - origin, d)
            lo = min(lo, t)
            hi = max(hi, t)
        }
        guard hi > lo else { return nil }
        return (lo, hi)
    }
}
