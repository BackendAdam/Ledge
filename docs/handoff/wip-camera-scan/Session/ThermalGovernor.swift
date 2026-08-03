import Foundation

// MARK: - Thermal and duration budget

/// Decides how much work the camera scan is allowed to do, and when it must
/// stop.
///
/// A camera-only scan is **hotter** than a LiDAR one, not cooler: ARKit is
/// running full visual-inertial odometry, plane detection and a Vision pass on
/// the cheapest device in the lineup, with no depth sensor to short-cut any of
/// it. The research budget expects `.fair` by roughly 90 s and `.serious` by
/// roughly 4 minutes (CAMERA-SCAN §6.5).
///
/// Two rules, both non-negotiable:
///
/// 1. **We shed our own work before iOS sheds ARKit's.** Once ARKit starts
///    dropping frames, tracking quality collapses and the scan is worth less
///    than the frames we spent to keep it. The vision pass, the geometry
///    republish rate and finally the crop encoder go first; pose ingestion,
///    which is what keeps the coverage grid and the trajectory honest, goes last.
/// 2. **Never destroy the scan.** Every limit here ends in *finish with what you
///    have*, routed to S-10, and never in `.failed`. Losing ninety seconds of
///    someone's walk is the worst outcome this feature has.
public struct ThermalGovernor: Sendable {

    /// The rates the session runs its three loops at, in Hz.
    public struct Rates: Hashable, Sendable {
        /// Coverage grid and trajectory. Pose only — no pixels, no copies.
        public var poseHz: Double
        /// Vision: instance masks, rectangles, crops. The expensive one.
        public var visionHz: Double
        /// `.geometry` republish, which re-runs the converter.
        public var geometryHz: Double
        /// Whether camera crops are still being encoded for the identity pass.
        public var keepsCrops: Bool

        public init(poseHz: Double, visionHz: Double, geometryHz: Double, keepsCrops: Bool) {
            self.poseHz = poseHz
            self.visionHz = visionHz
            self.geometryHz = geometryHz
            self.keepsCrops = keepsCrops
        }
    }

    /// What the session should do about the current state.
    public enum Action: Hashable, Sendable {
        case none
        /// Show the warning; keep scanning.
        case warn(String)
        /// Stop now and finalise with whatever exists.
        case autoFinish(Reason)

        public enum Reason: String, Hashable, Sendable {
            case thermalCritical
            case durationLimit
        }
    }

    /// Seconds after which the user is nudged to wrap up. RoomPlan's own
    /// guidance is 270 s; the camera path is hotter, so this moves to 210 s.
    public var warnAfter: TimeInterval
    /// Seconds after which the scan finalises itself.
    public var autoFinishAfter: TimeInterval

    public init(warnAfter: TimeInterval = 210, autoFinishAfter: TimeInterval = 300) {
        self.warnAfter = warnAfter
        self.autoFinishAfter = autoFinishAfter
    }

    /// Nominal rates, before any backoff: 15 Hz coverage (the grid changes far
    /// slower than the display, and halving 30 buys the headroom the vision pass
    /// needs), 6 Hz vision, 4 Hz geometry.
    public static let nominalRates = Rates(
        poseHz: 15, visionHz: 6, geometryHz: 4, keepsCrops: true)

    public func rates(thermal: ProcessInfo.ThermalState, elapsed: TimeInterval = 0) -> Rates {
        var rates: Rates
        switch thermal {
        case .nominal:
            rates = ThermalGovernor.nominalRates
        case .fair:
            // Vision first: it is ~70 % of our own cost and the least
            // time-critical, because objects are re-observed constantly.
            rates = Rates(poseHz: 15, visionHz: 4, geometryHz: 3, keepsCrops: true)
        case .serious:
            rates = Rates(poseHz: 10, visionHz: 2, geometryHz: 2, keepsCrops: true)
        case .critical:
            // Still 5 Hz of pose: the scan is about to finalise, and the
            // trajectory must stay continuous until it does or the loop-closure
            // residual becomes unmeasurable.
            rates = Rates(poseHz: 5, visionHz: 1, geometryHz: 1, keepsCrops: false)
        @unknown default:
            rates = Rates(poseHz: 10, visionHz: 2, geometryHz: 2, keepsCrops: true)
        }

        // A long scan is a hot scan even when `thermalState` has not caught up:
        // the state is sampled coarsely and lags real die temperature.
        if elapsed > warnAfter {
            rates.visionHz = min(rates.visionHz, 2)
            rates.geometryHz = min(rates.geometryHz, 2)
        }
        return rates
    }

    public func action(
        thermal: ProcessInfo.ThermalState, elapsed: TimeInterval
    ) -> Action {
        if elapsed >= autoFinishAfter { return .autoFinish(.durationLimit) }
        if thermal == .critical { return .autoFinish(.thermalCritical) }
        if thermal == .serious { return .warn(ScanCoach.thermalWarning) }
        if let warning = ScanCoach.elapsedWarning(for: elapsed) { return .warn(warning) }
        if elapsed >= warnAfter { return .warn(ThermalGovernor.durationWarning) }
        return .none
    }

    /// Deliberately not the same string as `ScanCoach.elapsedWarning`, which
    /// fires at 270 s and talks about five minutes. This one fires at 210 s.
    public static let durationWarning =
        "Long scans get warm and lose accuracy — wrap up when you can."
}
