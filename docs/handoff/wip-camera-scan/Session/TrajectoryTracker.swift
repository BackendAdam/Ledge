import Foundation
import simd

// MARK: - What the phone actually did

/// A three-second summary of how the phone is moving. Everything the coaching
/// layer needs to know, and nothing about geometry.
public struct CameraScanMotion: Hashable, Sendable {
    /// Metres per second, smoothed over the window.
    public var speed: Double
    /// Radians per second of heading change.
    public var yawRate: Double
    /// Metres translated inside the window.
    public var translationInWindow: Double
    /// Total unsigned heading swept inside the window, radians.
    public var yawSweepInWindow: Double
    /// Mean camera pitch inside the window, radians. Positive is up.
    public var pitch: Double
    /// Lux, when the session reported it.
    public var ambientIntensity: Double?

    public init(
        speed: Double = 0,
        yawRate: Double = 0,
        translationInWindow: Double = 0,
        yawSweepInWindow: Double = 0,
        pitch: Double = 0,
        ambientIntensity: Double? = nil
    ) {
        self.speed = speed
        self.yawRate = yawRate
        self.translationInWindow = translationInWindow
        self.yawSweepInWindow = yawSweepInWindow
        self.pitch = pitch
        self.ambientIntensity = ambientIntensity
    }

    /// ≥ 60° of sweep with < 15 cm of translation: a panorama.
    ///
    /// This is the single most valuable thing the session can detect. It is
    /// invisible to the user, it is the default output of a naive "sweep it like
    /// a panorama" interaction, and it reconstructs to **nothing** — no
    /// baseline, and almost no inertial excitation, so metric scale itself
    /// coasts on whatever it converged to at initialisation (CAMERA-SCAN §3.1).
    public var isPureRotation: Bool {
        yawSweepInWindow >= 60 * .pi / 180 && translationInWindow < 0.15
    }

    /// Faster than 0.6 m/s or 30°/s degrades every measurement.
    public var isTooFast: Bool { speed > 0.6 || yawRate > 30 * .pi / 180 }

    /// Below ~120 lux the camera's exposure lengthens and every frame smears.
    public var isTooDark: Bool { (ambientIntensity ?? 1000) < 120 }
}

// MARK: - The trajectory

/// Accumulates path length, keyframe spacing, pose corrections and loop closure
/// from the pose stream alone.
///
/// **Why pose corrections are a measurement and not bookkeeping.** We cannot see
/// our own drift — that is what drift means. But when ARKit relocalises against
/// its own map it *snaps* the world, and that snap is a step in the pose stream
/// larger than any physical motion could produce in one frame interval. Its
/// magnitude is a direct, in-session, ground-truth-free measurement of the drift
/// that had accumulated. That number is `loopClosureResidual`, it gates rung 1
/// at 0.25 m (CAMERA-SCAN §3.2a), and it is the only honest scale check
/// available without a tape measure.
public struct TrajectoryTracker: Sendable {

    /// Metres of translation the tracker believes in per second. Above this a
    /// step is a correction, not a walk. A brisk indoor walk is ~1.4 m/s; 3 m/s
    /// leaves headroom for a swung arm without swallowing a small relocalisation.
    public var maximumPlausibleSpeed: Double = 3.0
    /// A correction must be at least this big to be recorded at all, so ordinary
    /// VIO jitter is not counted.
    public var minimumCorrection: Double = 0.08
    /// How close a revisit has to be to count as the loop closing.
    public var revisitRadius: Double = 1.0
    /// How old the revisited point must be, so standing still does not "close".
    public var minimumLoopAge: TimeInterval = 12
    /// How far the user must have walked before a revisit means anything.
    public var minimumLoopPath: Double = 4.0
    /// The motion window.
    public var window: TimeInterval = 3.0

    public private(set) var pathLength: Double = 0
    public private(set) var poseCount: Int = 0
    /// Poses discarded because tracking was not `.normal`. Discarded, not
    /// down-weighted: a pose from a limited-tracking frame is not a worse
    /// measurement, it is a different room.
    public private(set) var discardedPoseCount: Int = 0
    public private(set) var largestCorrection: Double = 0
    public private(set) var correctionCount: Int = 0
    public private(set) var didCloseLoop: Bool = false
    /// Metres. `nil` until the loop closes. Zero means the loop closed and
    /// ARKit made no correction at all, which is the best case, not a missing
    /// measurement.
    public private(set) var loopClosureResidual: Double?
    public private(set) var firstTimestamp: TimeInterval?
    public private(set) var lastTimestamp: TimeInterval?

    private struct Sample {
        var position: SIMD3<Float>
        var heading: Float
        var pitch: Float
        var timestamp: TimeInterval
        var pathAt: Double
    }

    private var recent: [Sample] = []          // the motion window
    private var trail: [Sample] = []           // decimated, for revisit checks
    private var lastAccepted: Sample?
    private var ambient: Double?
    /// Corrections seen recently, so a revisit can claim the one that belongs
    /// to it rather than one from two minutes ago.
    private var recentCorrections: [(magnitude: Double, timestamp: TimeInterval)] = []

    public init() {}

    public var elapsed: TimeInterval {
        guard let first = firstTimestamp, let last = lastTimestamp else { return 0 }
        return max(0, last - first)
    }

    public mutating func reset() {
        self = TrajectoryTracker()
    }

    /// Feeds one pose. Returns the correction magnitude if this pose was a
    /// relocalisation snap rather than motion.
    @discardableResult
    public mutating func ingest(_ pose: CameraScanPose) -> Double? {
        guard pose.trackingQuality >= 1.0 else {
            discardedPoseCount += 1
            return nil
        }

        poseCount += 1
        ambient = pose.ambientIntensity ?? ambient
        if firstTimestamp == nil { firstTimestamp = pose.timestamp }
        lastTimestamp = pose.timestamp

        let sample = Sample(
            position: pose.position, heading: pose.heading, pitch: pose.pitch,
            timestamp: pose.timestamp, pathAt: pathLength)

        var correction: Double?
        if let previous = lastAccepted {
            let dt = max(1e-3, pose.timestamp - previous.timestamp)
            let step = Double(simd_distance(pose.position, previous.position))
            let plausible = maximumPlausibleSpeed * dt
            if step > max(minimumCorrection, plausible) {
                // A jump. It is not distance walked, so it must not enter the
                // path length — counting it would inflate the "you have walked
                // far enough" gate with the very error it is measuring.
                correction = step
                largestCorrection = max(largestCorrection, step)
                correctionCount += 1
                recentCorrections.append((step, pose.timestamp))
            } else {
                pathLength += step
            }
        }

        var stored = sample
        stored.pathAt = pathLength
        lastAccepted = stored
        recent.append(stored)
        recent.removeAll { pose.timestamp - $0.timestamp > window }
        recentCorrections.removeAll { pose.timestamp - $0.timestamp > 6 }

        // Decimate the trail at 25 cm so a two-minute walk is a few hundred
        // points rather than two thousand.
        if trail.last.map({ simd_distance($0.position, stored.position) > 0.25 }) ?? true {
            trail.append(stored)
        }

        checkLoopClosure(at: stored)
        return correction
    }

    private mutating func checkLoopClosure(at sample: Sample) {
        guard !didCloseLoop, pathLength >= minimumLoopPath else { return }
        let revisited = trail.first { old in
            sample.timestamp - old.timestamp >= minimumLoopAge
                && sample.pathAt - old.pathAt >= minimumLoopPath
                && Double(simd_distance(old.position, sample.position)) <= revisitRadius
        }
        guard revisited != nil else { return }

        didCloseLoop = true
        // The correction that belongs to this revisit: the largest one in the
        // last few seconds, because ARKit snaps at the moment it recognises the
        // place. No snap means no accumulated error worth correcting.
        loopClosureResidual = recentCorrections
            .filter { sample.timestamp - $0.timestamp <= 6 }
            .map(\.magnitude)
            .max() ?? 0
    }

    /// The current motion window summary.
    public var motion: CameraScanMotion {
        guard let first = recent.first, let last = recent.last, recent.count >= 2 else {
            return CameraScanMotion(ambientIntensity: ambient)
        }
        let span = max(1e-3, last.timestamp - first.timestamp)

        var translation = 0.0
        var sweep = 0.0
        var pitch = 0.0
        for i in 1..<recent.count {
            translation += Double(simd_distance(recent[i].position, recent[i - 1].position))
            sweep += Double(abs(KeyframeSelector.angleDelta(
                recent[i - 1].heading, recent[i].heading)))
        }
        for s in recent { pitch += Double(s.pitch) }

        return CameraScanMotion(
            speed: translation / span,
            yawRate: sweep / span,
            translationInWindow: translation,
            yawSweepInWindow: sweep,
            pitch: pitch / Double(recent.count),
            ambientIntensity: ambient)
    }
}
