import Foundation
import simd

// MARK: - Which frames are worth keeping

/// Chooses the frames the reconstruction actually needs.
///
/// The rule is baseline, not time. Two frames taken 40 ms apart from the same
/// spot triangulate to nothing — `σ_z ≈ z²·σ_px /(f·B)` blows up as `B → 0` —
/// and cost exactly as much to process as two useful ones. So a frame is kept
/// when it is ≥ 20 cm or ≥ 15° away from the last one kept, which is the
/// sufficiency threshold in CAMERA-SCAN §6.3 restated as an admission policy.
///
/// The consequence worth naming: **a user standing still and spinning produces
/// keyframes** (rotation passes the gate) **but no baseline**. That is why the
/// keyframe count is never on its own evidence of a good scan, and why
/// `TrajectoryTracker.pathLength` and the coverage grid's triangulated fraction
/// are separate gates.
public struct KeyframeSelector: Sendable {

    public struct Keyframe: Hashable, Sendable {
        public var position: SIMD3<Float>
        public var heading: Float
        public var timestamp: TimeInterval
    }

    /// Metres of translation that admit a new keyframe.
    public var minimumTranslation: Float
    /// Radians of heading change that admit a new keyframe.
    public var minimumRotation: Float
    /// Floor on the interval, so a fast walk cannot flood the vision pass.
    public var minimumInterval: TimeInterval
    /// How many keyframes are retained for revisit checks. Positions only —
    /// 40 bytes each, never a frame.
    public var capacity: Int

    public private(set) var keyframes: [Keyframe] = []
    /// Total admitted, including any dropped from the ring.
    public private(set) var count: Int = 0

    public init(
        minimumTranslation: Float = 0.20,
        minimumRotation: Float = 15 * .pi / 180,
        minimumInterval: TimeInterval = 0.2,
        capacity: Int = 400
    ) {
        self.minimumTranslation = minimumTranslation
        self.minimumRotation = minimumRotation
        self.minimumInterval = minimumInterval
        self.capacity = capacity
    }

    public var last: Keyframe? { keyframes.last }

    /// Offers a pose. Returns true when it was admitted as a keyframe.
    @discardableResult
    public mutating func offer(_ pose: CameraScanPose) -> Bool {
        let candidate = Keyframe(
            position: pose.position, heading: pose.heading, timestamp: pose.timestamp)

        guard let previous = keyframes.last else {
            admit(candidate)
            return true
        }
        guard candidate.timestamp - previous.timestamp >= minimumInterval else { return false }

        let translated = simd_distance(candidate.position, previous.position)
        let turned = abs(KeyframeSelector.angleDelta(previous.heading, candidate.heading))
        guard translated >= minimumTranslation || turned >= minimumRotation else { return false }

        admit(candidate)
        return true
    }

    private mutating func admit(_ keyframe: Keyframe) {
        keyframes.append(keyframe)
        count += 1
        if keyframes.count > capacity { keyframes.removeFirst(keyframes.count - capacity) }
    }

    public mutating func reset() {
        keyframes.removeAll(keepingCapacity: true)
        count = 0
    }

    /// Signed shortest angular difference, radians, in (−π, π].
    public static func angleDelta(_ a: Float, _ b: Float) -> Float {
        var d = b - a
        while d > .pi { d -= 2 * .pi }
        while d <= -.pi { d += 2 * .pi }
        return d
    }
}
