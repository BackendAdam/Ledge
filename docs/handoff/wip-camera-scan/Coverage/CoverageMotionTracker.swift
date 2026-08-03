import Foundation
import simd

/// Turns a pose stream into the small set of facts the guidance engine needs:
/// how far the user has actually walked, how fast they are turning, whether they
/// have come back to where they started, and how much ARKit corrected itself
/// when they did.
///
/// Separate from `CoverageGrid` because motion and coverage fail independently.
/// A user can cover a room beautifully while spinning (which reconstructs to
/// nothing) and can walk perfectly while pointing at the ceiling.
public struct CoverageMotionTracker {

    public struct Configuration: Hashable, Sendable {
        /// Trailing window the pure-rotation test runs over.
        public var window: TimeInterval = 3.0
        /// How close counts as "back where you started".
        public var loopRadius: Double = 1.0
        /// How long ago that pose must have been, so standing still is not a loop.
        public var loopMinimumAge: TimeInterval = 15
        /// And how far they must have walked in between.
        public var loopMinimumPath: Double = 4
        /// Trail decimation. One breadcrumb every 25 cm.
        public var trailSpacing: Double = 0.25
        public var trailCapacity: Int = 1024
        /// Above this, a frame-to-frame translation is a relocalisation jump,
        /// not a person. Nobody walks at 3 m/s holding a phone at a wall.
        public var maximumPlausibleSpeed: Double = 3.0
        /// Exponential smoothing constant for the reported speeds, seconds.
        public var smoothing: TimeInterval = 0.35
        public init() {}
    }

    public private(set) var configuration: Configuration

    private struct Breadcrumb {
        var position: SIMD3<Float>
        var timestamp: TimeInterval
        var pathLength: Double
    }

    private var trail: [Breadcrumb] = []
    private var history: [(t: TimeInterval, position: SIMD3<Float>, heading: Double)] = []

    private var last: PoseSample?
    private var startTime: TimeInterval?
    private var smoothedSpeed: Double = 0
    private var smoothedAngularSpeed: Double = 0

    public private(set) var pathLength: Double = 0
    public private(set) var hasClosedLoop = false
    public private(set) var largestPoseJump: Double = 0
    private var lastTrackedTime: TimeInterval?
    private var lastTime: TimeInterval?
    private var isTracking = true

    public init(configuration: Configuration = Configuration()) {
        self.configuration = configuration
    }

    // MARK: - Ingest

    public mutating func ingest(_ pose: PoseSample) {
        if startTime == nil { startTime = pose.timestamp }
        lastTime = pose.timestamp

        guard pose.isTracking else {
            isTracking = false
            // A pose that is not tracking is discarded, not down-weighted. The
            // next tracked pose is treated as a fresh start for the velocity
            // estimate so a relocalisation jump does not read as a sprint.
            last = nil
            return
        }
        isTracking = true
        lastTrackedTime = pose.timestamp

        defer {
            last = pose
            appendHistory(pose)
        }

        guard let previous = last else { return }
        let dt = pose.timestamp - previous.timestamp
        guard dt > 1e-4 else { return }

        let delta = Double(simd_distance(pose.position, previous.position))
        let plausible = configuration.maximumPlausibleSpeed * dt + 0.02

        if delta > plausible {
            // ARKit relocalised and snapped its map back into place. The size of
            // the snap is a direct measurement of the drift that had accumulated
            // — the one free, in-session number we get about our own accuracy.
            largestPoseJump = max(largestPoseJump, delta)
            smoothedSpeed = 0
            return
        }

        pathLength += delta
        let headingDelta = abs(CoverageMath.wrapSigned(pose.heading - previous.heading))

        let alpha = min(1, dt / max(configuration.smoothing, 1e-3))
        smoothedSpeed += (delta / dt - smoothedSpeed) * alpha
        smoothedAngularSpeed += (headingDelta / dt - smoothedAngularSpeed) * alpha

        updateTrail(pose)
        checkLoopClosure(pose)
    }

    private mutating func appendHistory(_ pose: PoseSample) {
        history.append((pose.timestamp, pose.position, pose.heading))
        let cutoff = pose.timestamp - configuration.window
        if history.count > 8, history[0].t < cutoff {
            var drop = 0
            while drop < history.count - 1 && history[drop].t < cutoff { drop += 1 }
            history.removeFirst(drop)
        }
    }

    private mutating func updateTrail(_ pose: PoseSample) {
        if let tail = trail.last,
           Double(simd_distance(tail.position, pose.position)) < configuration.trailSpacing {
            return
        }
        trail.append(Breadcrumb(position: pose.position,
                                timestamp: pose.timestamp,
                                pathLength: pathLength))
        if trail.count > configuration.trailCapacity { trail.removeFirst() }
    }

    private mutating func checkLoopClosure(_ pose: PoseSample) {
        guard !hasClosedLoop, pathLength >= configuration.loopMinimumPath else { return }
        for crumb in trail {
            guard pose.timestamp - crumb.timestamp >= configuration.loopMinimumAge else { break }
            guard pathLength - crumb.pathLength >= configuration.loopMinimumPath else { break }
            if Double(simd_distance(crumb.position, pose.position)) <= configuration.loopRadius {
                hasClosedLoop = true
                return
            }
        }
    }

    // MARK: - Output

    public var summary: MotionSummary {
        let now = lastTime ?? 0
        let elapsed = startTime.map { now - $0 } ?? 0

        // Accumulated yaw and net translation over the trailing window. Yaw is
        // summed as absolute increments so a sweep left-then-right still counts
        // as rotation; translation is measured end-to-end so a shuffle in place
        // does not read as walking.
        var windowYaw: Double = 0
        var windowTranslation: Double = 0
        if history.count >= 2 {
            for i in 1..<history.count {
                windowYaw += abs(CoverageMath.wrapSigned(
                    history[i].heading - history[i - 1].heading))
            }
            windowTranslation = Double(simd_distance(
                history[0].position, history[history.count - 1].position))
        }

        return MotionSummary(
            pathLength: pathLength,
            speed: smoothedSpeed,
            angularSpeed: smoothedAngularSpeed,
            windowYaw: windowYaw,
            windowTranslation: windowTranslation,
            heading: last?.heading ?? history.last?.heading ?? 0,
            elapsed: elapsed,
            hasClosedLoop: hasClosedLoop,
            largestPoseJump: largestPoseJump,
            isTracking: isTracking,
            secondsSinceTracking: isTracking ? 0 : max(0, now - (lastTrackedTime ?? now)))
    }

    /// The decimated breadcrumb trail, for the AR path overlay and for restoring
    /// a scan after a phone call.
    public var breadcrumbs: [SIMD3<Float>] { trail.map(\.position) }
}
