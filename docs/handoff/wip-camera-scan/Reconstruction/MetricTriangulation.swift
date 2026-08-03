import CoreGraphics
import Foundation
import simd

/// Two-view triangulation and analytic ray/plane intersection, in metres.
///
/// This is the whole camera-only feature in one file: ARKit's VIO pose is metric
/// because scale comes from the accelerometer, so the midpoint of two
/// back-projected rays is a point in **metres**. Everything else — walls, boxes,
/// dimensions — is bookkeeping on top of it.
///
/// Deliberately free of ARKit so every line can be unit-tested against synthetic
/// cameras whose answers are known to the millimetre (`ReconstructionTests`).
///
/// Depth error from a two-view triangulation goes as `σ_z ≈ z²·σ_px /(f·B)`,
/// where `B` is the *baseline* — the distance the user actually walked. With
/// `f ≈ 1450 px` and a 1 px matching error that is ±37 mm at 4 m with a 0.3 m
/// baseline and ±110 mm with a 0.1 m one. A person standing still and spinning
/// has `B = 0` and reconstructs nothing, which is why `minimumParallaxDegrees`
/// is a gate and not a hint.
public enum MetricTriangulation {

    // MARK: - Inputs

    /// One sighting of a point: where the camera was, what its intrinsics were,
    /// and which pixel the point landed on.
    public struct Sighting: Sendable {
        /// `ARFrame.camera.transform` — camera→world, metres, right-handed,
        /// looking down its own −Z.
        public var cameraTransform: simd_float4x4
        /// `ARFrame.camera.intrinsics`, in pixels, for the native capture buffer.
        public var intrinsics: simd_float3x3
        /// Pixel in the captured image, origin top-left, in the same space the
        /// intrinsics are expressed in (the native landscape buffer, *not* the
        /// rotated view).
        public var pixel: CGPoint

        public init(
            cameraTransform: simd_float4x4,
            intrinsics: simd_float3x3,
            pixel: CGPoint
        ) {
            self.cameraTransform = cameraTransform
            self.intrinsics = intrinsics
            self.pixel = pixel
        }
    }

    /// A triangulated world point, with the two numbers that say whether to
    /// believe it.
    public struct Point: Hashable, Sendable {
        /// World position, metres, in the session frame.
        public var world: SIMD3<Float>
        /// Angle between the two viewing rays. Below ~2° the depth estimate is
        /// numerically worthless however good the pose is.
        public var parallaxDegrees: Float
        /// Half the distance between the rays at closest approach, metres. A
        /// large value means the correspondence was wrong, not that the point
        /// is far away.
        public var residual: Float
        /// Distance from the first camera, metres.
        public var range: Float

        public init(world: SIMD3<Float>, parallaxDegrees: Float, residual: Float, range: Float) {
            self.world = world
            self.parallaxDegrees = parallaxDegrees
            self.residual = residual
            self.range = range
        }
    }

    /// An infinite plane, `dot(normal, p) == offset`, normal unit length.
    public struct Plane: Hashable, Sendable {
        public var normal: SIMD3<Float>
        public var offset: Float

        public init(normal: SIMD3<Float>, offset: Float) {
            let n = simd_length(normal) > 1e-6 ? simd_normalize(normal) : SIMD3<Float>(0, 1, 0)
            self.normal = n
            self.offset = offset
        }

        public init(normal: SIMD3<Float>, through point: SIMD3<Float>) {
            let n = simd_length(normal) > 1e-6 ? simd_normalize(normal) : SIMD3<Float>(0, 1, 0)
            self.normal = n
            self.offset = simd_dot(n, point)
        }

        /// The gravity-aligned floor (or ceiling) plane at height `y`.
        public static func horizontal(y: Float) -> Plane {
            Plane(normal: SIMD3(0, 1, 0), offset: y)
        }

        /// Positive in front of the plane, along `normal`.
        public func signedDistance(to p: SIMD3<Float>) -> Float {
            simd_dot(normal, p) - offset
        }
    }

    // MARK: - Rays

    /// The world-space unit ray for a pixel.
    ///
    /// ARKit's camera looks down its own −Z with +X right and +Y up, while the
    /// captured image has its origin top-left with y growing downward. The sign
    /// flip on the `y` term is that difference; getting it wrong mirrors every
    /// reconstructed point through the optical axis, which looks plausible on
    /// one wall and wrong on the opposite one.
    public static func ray(_ s: Sighting) -> SIMD3<Float>? {
        ray(pixel: s.pixel, intrinsics: s.intrinsics, cameraTransform: s.cameraTransform)
    }

    public static func ray(
        pixel: CGPoint, intrinsics: simd_float3x3, cameraTransform: simd_float4x4
    ) -> SIMD3<Float>? {
        let fx = intrinsics.columns.0.x
        let fy = intrinsics.columns.1.y
        let cx = intrinsics.columns.2.x
        let cy = intrinsics.columns.2.y
        guard fx > 0, fy > 0 else { return nil }

        let x = (Float(pixel.x) - cx) / fx
        let y = -(Float(pixel.y) - cy) / fy
        let dCamera = simd_normalize(SIMD3<Float>(x, y, -1))

        let r = cameraTransform
        let rotation = simd_float3x3(
            SIMD3(r.columns.0.x, r.columns.0.y, r.columns.0.z),
            SIMD3(r.columns.1.x, r.columns.1.y, r.columns.1.z),
            SIMD3(r.columns.2.x, r.columns.2.y, r.columns.2.z))
        let world = rotation * dCamera
        guard simd_length(world) > 1e-6 else { return nil }
        return simd_normalize(world)
    }

    public static func origin(_ s: Sighting) -> SIMD3<Float> {
        origin(of: s.cameraTransform)
    }

    public static func origin(of cameraTransform: simd_float4x4) -> SIMD3<Float> {
        SIMD3(cameraTransform.columns.3.x,
              cameraTransform.columns.3.y,
              cameraTransform.columns.3.z)
    }

    /// The exact inverse of `ray`: where a world point lands in the image.
    ///
    /// Used by the object lifter to score a re-projection, and by the synthetic
    /// harness to manufacture sightings. `nil` when the point is behind the
    /// camera.
    public static func project(
        _ world: SIMD3<Float>, cameraTransform: simd_float4x4, intrinsics: simd_float3x3
    ) -> CGPoint? {
        let inverse = cameraTransform.inverse
        let p = inverse * SIMD4<Float>(world.x, world.y, world.z, 1)
        let depth = -p.z
        guard depth > 1e-4 else { return nil }
        let fx = intrinsics.columns.0.x
        let fy = intrinsics.columns.1.y
        let cx = intrinsics.columns.2.x
        let cy = intrinsics.columns.2.y
        guard fx > 0, fy > 0 else { return nil }
        return CGPoint(
            x: CGFloat(cx + fx * p.x / depth),
            y: CGFloat(cy - fy * p.y / depth))
    }

    // MARK: - Ray / plane intersection

    /// Where a ray meets a plane. Single frame, no baseline needed — this is the
    /// most accurate measurement the camera path takes, which is why openings
    /// and object ground-contact lines both go through here rather than through
    /// `triangulate`.
    public static func intersect(
        rayOrigin: SIMD3<Float>, direction: SIMD3<Float>, with plane: Plane
    ) -> (point: SIMD3<Float>, range: Float)? {
        let d = simd_length(direction) > 1e-6 ? simd_normalize(direction) : direction
        let denominator = simd_dot(plane.normal, d)
        // Grazing incidence: the intersection exists but its position is
        // dominated by pose noise, so refuse it rather than return a point
        // tens of metres away.
        guard abs(denominator) > 0.02 else { return nil }
        let t = (plane.offset - simd_dot(plane.normal, rayOrigin)) / denominator
        guard t > 0, t.isFinite else { return nil }
        return (rayOrigin + d * t, t)
    }

    /// A pixel raycast onto a known plane. Viewport-free by design: ARKit's own
    /// `raycastQuery(from:...)` needs an `ARView` and is therefore untestable.
    public static func intersect(_ s: Sighting, with plane: Plane) -> (point: SIMD3<Float>, range: Float)? {
        guard let d = ray(s) else { return nil }
        return intersect(rayOrigin: origin(s), direction: d, with: plane)
    }

    // MARK: - Triangulation

    /// Midpoint of the common perpendicular between two viewing rays.
    ///
    /// - Parameter minimumParallaxDegrees: reject correspondences seen from
    ///   nearly the same direction. At 2° a 1 cm pose error becomes a ~30 cm
    ///   depth error, so keeping them would be worse than having nothing.
    public static func triangulate(
        _ a: Sighting,
        _ b: Sighting,
        minimumParallaxDegrees: Float = 2
    ) -> Point? {
        guard let da = ray(a), let db = ray(b) else { return nil }
        return triangulate(
            originA: origin(a), directionA: da,
            originB: origin(b), directionB: db,
            minimumParallaxDegrees: minimumParallaxDegrees)
    }

    public static func triangulate(
        originA oa: SIMD3<Float>, directionA da: SIMD3<Float>,
        originB ob: SIMD3<Float>, directionB db: SIMD3<Float>,
        minimumParallaxDegrees: Float = 2
    ) -> Point? {
        let cosine = max(-1, min(1, simd_dot(da, db)))
        let parallax = acos(cosine) * 180 / .pi
        guard parallax >= minimumParallaxDegrees else { return nil }

        let w = oa - ob
        let a11 = simd_dot(da, da)
        let a12 = simd_dot(da, db)
        let a22 = simd_dot(db, db)
        let b1 = simd_dot(da, w)
        let b2 = simd_dot(db, w)
        let denominator = a11 * a22 - a12 * a12
        guard abs(denominator) > 1e-8 else { return nil }

        let ta = (a12 * b2 - a22 * b1) / denominator
        let tb = (a11 * b2 - a12 * b1) / denominator
        // Both points must be in front of their own camera.
        guard ta > 0, tb > 0 else { return nil }

        let pa = oa + da * ta
        let pb = ob + db * tb
        return Point(
            world: (pa + pb) / 2,
            parallaxDegrees: parallax,
            residual: simd_distance(pa, pb) / 2,
            range: ta)
    }

    /// Parallax, in degrees, that two camera positions subtend at a point.
    /// The quantity the coverage grid's azimuth ring is a cheap proxy for.
    public static func parallaxDegrees(
        at point: SIMD3<Float>, from a: SIMD3<Float>, to b: SIMD3<Float>
    ) -> Float {
        let da = point - a, db = point - b
        guard simd_length(da) > 1e-5, simd_length(db) > 1e-5 else { return 0 }
        let cosine = max(-1, min(1, simd_dot(simd_normalize(da), simd_normalize(db))))
        return acos(cosine) * 180 / .pi
    }
}
