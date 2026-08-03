import Foundation
import simd

// MARK: - The ARKit-facing boundary of the object path
//
// Nothing in this directory imports ARKit or Vision. Everything the object
// pipeline needs about a frame arrives as the value types below, which the
// (thin, arithmetic-free) session adapter in WP-6 fills from `ARFrame` and
// `GenerateForegroundInstanceMaskRequest`. That is what makes the whole of
// WP-5 testable against geometry whose answers are known to the millimetre —
// the same discipline `CapturedRoomConverter` already follows for RoomPlan.

/// A pinhole camera, in pixels of `imageWidth` × `imageHeight`.
///
/// Matches `ARCamera.intrinsics` exactly: column-major `[[fx,0,0],[0,fy,0],[cx,cy,1]]`
/// over an image whose origin is the **top-left** and whose `v` axis points down.
public struct CameraIntrinsics: Hashable, Sendable {
    public var focalX: Float
    public var focalY: Float
    public var principalX: Float
    public var principalY: Float
    public var imageWidth: Int
    public var imageHeight: Int

    public init(
        focalX: Float, focalY: Float,
        principalX: Float, principalY: Float,
        imageWidth: Int, imageHeight: Int
    ) {
        self.focalX = focalX
        self.focalY = focalY
        self.principalX = principalX
        self.principalY = principalY
        self.imageWidth = imageWidth
        self.imageHeight = imageHeight
    }

    /// A centred pinhole with square pixels, from a horizontal field of view.
    /// The iPhone rear wide camera is ~64° horizontal, which at 1920 px is
    /// `fx ≈ 1500`; the design note's working number is 1450.
    public static func pinhole(
        imageWidth: Int, imageHeight: Int, horizontalFieldOfView: Float = 64 * .pi / 180
    ) -> CameraIntrinsics {
        let f = Float(imageWidth) / (2 * tan(horizontalFieldOfView / 2))
        return CameraIntrinsics(
            focalX: f, focalY: f,
            principalX: Float(imageWidth) / 2, principalY: Float(imageHeight) / 2,
            imageWidth: imageWidth, imageHeight: imageHeight)
    }

    /// Direction, in **camera space**, of the ray through a pixel. Not
    /// normalised; its z is always −1, so `-z` is depth along the optical axis.
    ///
    /// ARKit camera space is +X right, +Y up, −Z forward, while image space is
    /// y-down — hence the single negation, which is the classic place to put a
    /// sign error that silently mirrors every object vertically.
    public func direction(forPixel p: SIMD2<Float>) -> SIMD3<Float> {
        SIMD3((p.x - principalX) / focalX, -(p.y - principalY) / focalY, -1)
    }

    /// Pixel a camera-space point lands on, or nil when it is behind the camera.
    public func pixel(forCameraPoint p: SIMD3<Float>) -> SIMD2<Float>? {
        guard p.z < -1e-5 else { return nil }
        let depth = -p.z
        return SIMD2(principalX + focalX * p.x / depth, principalY - focalY * p.y / depth)
    }

    /// True inside the central fraction of the frame.
    ///
    /// ARKit exposes no distortion coefficients, so a systematic 1–2 % error
    /// from edge distortion would be invisible. Measurements are therefore
    /// restricted to the middle of the frame (design note §3.3).
    public func isCentral(_ p: SIMD2<Float>, fraction: Float = 0.7) -> Bool {
        let w = Float(imageWidth), h = Float(imageHeight)
        let mx = w * (1 - fraction) / 2, my = h * (1 - fraction) / 2
        return p.x >= mx && p.x <= w - mx && p.y >= my && p.y <= h - my
    }
}

/// A ray in world space. `direction` is unit length.
public struct ObjectRay: Sendable {
    public var origin: SIMD3<Float>
    public var direction: SIMD3<Float>

    public init(origin: SIMD3<Float>, direction: SIMD3<Float>) {
        self.origin = origin
        let n = simd_length(direction)
        self.direction = n > 1e-9 ? direction / n : SIMD3(0, 0, -1)
    }

    public func point(at t: Float) -> SIMD3<Float> { origin + direction * t }

    /// The direction projected into the floor plane, unit length, or nil when
    /// the ray is within a degree of vertical.
    public var groundDirection: SIMD2<Float>? {
        let d = SIMD2(direction.x, direction.z)
        let n = simd_length(d)
        return n > 0.017 ? d / n : nil
    }
}

/// Where the camera was, and what it could see, when one frame was analysed.
public struct CameraViewpoint: Sendable {
    /// Camera→world, ARKit convention (+X right, +Y up, −Z forward), metres,
    /// gravity-aligned.
    public var transform: simd_float4x4
    public var intrinsics: CameraIntrinsics
    public var timestamp: TimeInterval

    public init(
        transform: simd_float4x4, intrinsics: CameraIntrinsics, timestamp: TimeInterval = 0
    ) {
        self.transform = transform
        self.intrinsics = intrinsics
        self.timestamp = timestamp
    }

    public var position: SIMD3<Float> {
        SIMD3(transform.columns.3.x, transform.columns.3.y, transform.columns.3.z)
    }

    /// The optical axis in world space, unit length.
    public var forward: SIMD3<Float> {
        simd_normalize(-SIMD3(transform.columns.2.x, transform.columns.2.y, transform.columns.2.z))
    }

    /// World-space ray through an image pixel.
    public func worldRay(through pixel: SIMD2<Float>) -> ObjectRay {
        let d = intrinsics.direction(forPixel: pixel)
        let world = transform * SIMD4<Float>(d.x, d.y, d.z, 0)
        return ObjectRay(origin: position, direction: SIMD3(world.x, world.y, world.z))
    }

    /// Where a world point lands in the image, or nil when it is behind.
    public func project(_ world: SIMD3<Float>) -> SIMD2<Float>? {
        let inverse = transform.inverse
        let p = inverse * SIMD4<Float>(world.x, world.y, world.z, 1)
        return intrinsics.pixel(forCameraPoint: SIMD3(p.x, p.y, p.z))
    }

    /// A viewpoint at `position` looking at `target`, with world +Y up. The
    /// constructor the harness and the previews use.
    public static func lookingAt(
        _ target: SIMD3<Float>,
        from position: SIMD3<Float>,
        intrinsics: CameraIntrinsics,
        timestamp: TimeInterval = 0
    ) -> CameraViewpoint {
        let forward = simd_normalize(target - position)
        var up = SIMD3<Float>(0, 1, 0)
        if abs(simd_dot(forward, up)) > 0.999 { up = SIMD3(0, 0, 1) }
        let right = simd_normalize(simd_cross(forward, up))
        let trueUp = simd_cross(right, forward)
        let m = simd_float4x4(
            SIMD4(right.x, right.y, right.z, 0),
            SIMD4(trueUp.x, trueUp.y, trueUp.z, 0),
            SIMD4(-forward.x, -forward.y, -forward.z, 0),
            SIMD4(position.x, position.y, position.z, 1))
        return CameraViewpoint(transform: m, intrinsics: intrinsics, timestamp: timestamp)
    }
}

/// The fitted floor, as the object path needs it: one horizontal plane at a
/// known world height. Produced by WP-3's `ShellBuilder`; the harness states it
/// directly.
public struct FloorReference: Sendable, Hashable {
    /// World Y of the floor plane, metres. Negative in a real ARKit session,
    /// because the world origin is the device pose at session start.
    public var height: Float
    /// 1σ uncertainty on that height, metres. Folded into the reported
    /// dimensional uncertainty rather than ignored.
    public var heightSigma: Float

    public init(height: Float, heightSigma: Float = 0.02) {
        self.height = height
        self.heightSigma = heightSigma
    }
}

// MARK: - One instance mask, in one frame

/// A single Vision instance mask, reduced to the only three things the lifter
/// needs from it: where the object meets the floor, where its top edge is, and
/// how far left and right it extends.
///
/// Storing profiles rather than a bitmap is deliberate. The lowest ~5 % of a
/// mask is the highest-information part of the silhouette (it is the only part
/// whose depth is knowable from one frame), and a per-column bottom/top profile
/// is ~200 floats instead of a megabyte — so a track can keep every sighting.
public struct MaskObservation: Sendable {
    /// The frame this came from, so crops can be pulled for `Core/Understanding`
    /// without the lifter ever holding pixel data.
    public var frameID: UInt64
    public var viewpoint: CameraViewpoint
    /// Whatever the on-device classifier called it, if anything.
    public var label: String?
    /// 0…1.
    public var labelConfidence: Float

    /// Pixel bounds of the mask: (minX, minY, maxX, maxY), y down.
    public var minX: Float
    public var minY: Float
    public var maxX: Float
    public var maxY: Float

    /// The bottom edge of the mask, sampled left to right, in pixels.
    public var bottomProfile: [SIMD2<Float>]
    /// The top edge of the mask, sampled left to right, in pixels. Same columns
    /// as `bottomProfile` where both exist.
    public var topProfile: [SIMD2<Float>]

    /// The mask runs off the bottom of the frame — its ground contact is not
    /// visible, so nothing may be raycast from it.
    public var isClippedBelow: Bool
    /// The mask runs off the top of the frame — its height is a lower bound.
    public var isClippedAbove: Bool
    /// The mask touches a side edge — its width is a lower bound and its
    /// silhouette wedge is not a bound at all.
    public var isClippedLaterally: Bool

    /// Fraction of the frame the mask covers, 0…1.
    public var areaFraction: Float
    /// Frame sharpness at capture, 0…1. Used to rank crops, never to weight
    /// geometry.
    public var sharpness: Float

    public init(
        frameID: UInt64,
        viewpoint: CameraViewpoint,
        label: String? = nil,
        labelConfidence: Float = 0,
        minX: Float, minY: Float, maxX: Float, maxY: Float,
        bottomProfile: [SIMD2<Float>],
        topProfile: [SIMD2<Float>],
        isClippedBelow: Bool = false,
        isClippedAbove: Bool = false,
        isClippedLaterally: Bool = false,
        areaFraction: Float = 0,
        sharpness: Float = 1
    ) {
        self.frameID = frameID
        self.viewpoint = viewpoint
        self.label = label
        self.labelConfidence = labelConfidence
        self.minX = minX
        self.minY = minY
        self.maxX = maxX
        self.maxY = maxY
        self.bottomProfile = bottomProfile
        self.topProfile = topProfile
        self.isClippedBelow = isClippedBelow
        self.isClippedAbove = isClippedAbove
        self.isClippedLaterally = isClippedLaterally
        self.areaFraction = areaFraction
        self.sharpness = sharpness
    }

    public var pixelWidth: Float { max(maxX - minX, 0) }
    public var pixelHeight: Float { max(maxY - minY, 0) }
    public var pixelCentre: SIMD2<Float> { SIMD2((minX + maxX) / 2, (minY + maxY) / 2) }

    /// Whether a pixel falls inside the bounding box, optionally dilated by a
    /// fraction of its own size. Used for track association.
    public func boundsContain(_ p: SIMD2<Float>, dilated: Float = 0) -> Bool {
        let dx = pixelWidth * dilated, dy = pixelHeight * dilated
        return p.x >= minX - dx && p.x <= maxX + dx && p.y >= minY - dy && p.y <= maxY + dy
    }

    // MARK: Building one from a bitmap

    /// Extracts the profiles from a raw instance mask.
    ///
    /// `mask[y * width + x] != 0` means "this pixel belongs to the instance".
    /// This is the shape `VNPixelBufferObservation`'s mask arrives in, and the
    /// only place in the object path that ever touches per-pixel data — the
    /// session adapter calls it once per instance per analysed frame and throws
    /// the bitmap away.
    ///
    /// Returns nil for a mask too small or too thin to measure.
    public static func fromBitmap(
        _ mask: [UInt8],
        width: Int,
        height: Int,
        frameID: UInt64,
        viewpoint: CameraViewpoint,
        label: String? = nil,
        labelConfidence: Float = 0,
        sharpness: Float = 1,
        columns: Int = 24,
        minimumPixels: Int = 64
    ) -> MaskObservation? {
        guard width > 1, height > 1, mask.count >= width * height else { return nil }

        var minX = width, maxX = -1, minY = height, maxY = -1
        var count = 0
        // Per-column first/last set row.
        var top = [Int](repeating: -1, count: width)
        var bottom = [Int](repeating: -1, count: width)
        for y in 0..<height {
            let row = y * width
            for x in 0..<width where mask[row + x] != 0 {
                count += 1
                if x < minX { minX = x }
                if x > maxX { maxX = x }
                if y < minY { minY = y }
                if y > maxY { maxY = y }
                if top[x] < 0 { top[x] = y }
                bottom[x] = y
            }
        }
        guard count >= minimumPixels, maxX >= minX, maxY >= minY else { return nil }

        var bottomProfile: [SIMD2<Float>] = []
        var topProfile: [SIMD2<Float>] = []
        let span = maxX - minX
        let steps = max(2, min(columns, span + 1))
        bottomProfile.reserveCapacity(steps)
        topProfile.reserveCapacity(steps)
        for i in 0..<steps {
            let x = span == 0 ? minX : minX + (span * i) / (steps - 1)
            guard bottom[x] >= 0 else { continue }
            let u = Float(x) + 0.5
            bottomProfile.append(SIMD2(u, Float(bottom[x]) + 0.5))
            topProfile.append(SIMD2(u, Float(top[x]) + 0.5))
        }
        guard bottomProfile.count >= 2 else { return nil }

        return MaskObservation(
            frameID: frameID,
            viewpoint: viewpoint,
            label: label,
            labelConfidence: labelConfidence,
            minX: Float(minX), minY: Float(minY),
            maxX: Float(maxX) + 1, maxY: Float(maxY) + 1,
            bottomProfile: bottomProfile,
            topProfile: topProfile,
            isClippedBelow: maxY >= height - 1,
            isClippedAbove: minY <= 0,
            isClippedLaterally: minX <= 0 || maxX >= width - 1,
            areaFraction: Float(count) / Float(width * height),
            sharpness: sharpness)
    }
}
