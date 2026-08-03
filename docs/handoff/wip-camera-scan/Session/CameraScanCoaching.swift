import Foundation

// MARK: - Copy the camera path needs and RoomPlan never did

/// The coaching the camera-only path adds.
///
/// It is deliberately expressed as `ScanCoaching` **values** rather than as new
/// `ScanCoach.Cue` cases. `ScanEvent.coaching` carries a `ScanCoaching`, not a
/// cue, so no enum has to grow for the session to say any of this — which keeps
/// the exhaustive `switch`es in `ScanCoach.coaching(for:)` and in every scan
/// screen untouched, and keeps WP-4's HUD package as the single owner of the
/// `Cue` enum. Where a piece of copy already exists, it is read from `ScanCoach`
/// rather than restated here.
///
/// Every line follows the rules the existing copy follows: say what to *do*,
/// never what they did wrong, never a word only an engineer knows, and never
/// leave the screen silent — silence during a scan reads as a freeze.
public enum CameraScanCoaching {

    /// The single most valuable thing this feature says. A person standing still
    /// and sweeping the phone like a panorama has **zero baseline**: the
    /// reconstruction gets nothing, and the app has no way to show them that.
    public static let pureRotation = ScanCoaching(
        headline: "Take a step as you turn",
        detail: "Standing still doesn't give us depth — walk as you sweep.",
        symbolName: "figure.walk.motion",
        tone: .attention)

    /// Band 2 (1.5 m+) is the band that matters most: tall things fall.
    public static let tiltUp = ScanCoaching(
        headline: "Tilt up as you go",
        detail: "We're missing the tops of things — that's where the risk is.",
        symbolName: "arrow.up",
        tone: .nudge)

    /// Band 0 (0–0.6 m) is the footprint, and the footprint is the `b` in the
    /// rocking threshold.
    public static let tiltDown = ScanCoaching(
        headline: "Angle down a little",
        detail: "We need to see where the furniture meets the floor.",
        symbolName: "arrow.down",
        tone: .nudge)

    public static let closeTheLoop = ScanCoaching(
        headline: "Head back to where you started",
        detail: "Finishing the loop keeps everything lined up.",
        symbolName: "arrow.triangle.capsulepath",
        tone: .nudge)

    /// Tracking is degraded. Names a physical action, does not take the screen.
    public static let relocalising = ScanCoaching(
        headline: "Point back at something you've already scanned",
        detail: "We'll pick up where we left off.",
        symbolName: "arrow.uturn.backward",
        tone: .attention)

    public static let interrupted = ScanCoaching(
        headline: "Scan paused",
        detail: "Come back to Ledge and point at the room to carry on.",
        symbolName: "pause.circle",
        tone: .attention)

    public static let recovered = ScanCoaching(
        headline: "Back on track",
        detail: "Nothing was lost — keep going.",
        symbolName: "checkmark.circle.fill",
        tone: .steady)

    public static let started = ScanCoaching(
        headline: "Stand in a corner and point at the far corner",
        detail: "Then walk slowly towards it — moving is what gives us depth.",
        symbolName: "figure.walk",
        tone: .steady)

    /// Named target for a gap, using the object detector's own output. Cheap,
    /// and it is what makes the app sound like a person rather than a map.
    public static func gap(near landmark: String?) -> ScanCoaching {
        if let landmark {
            return ScanCoaching(
                headline: "The corner past the \(landmark) hasn't been scanned",
                detail: "Walk over and point the camera at it.",
                symbolName: "viewfinder",
                tone: .nudge)
        }
        return ScanCoaching(
            headline: "There's a part of the room we haven't seen",
            detail: "Follow the arrow and point the camera there.",
            symbolName: "viewfinder",
            tone: .nudge)
    }
}

// MARK: - Choosing what to say

/// Picks the one thing worth saying, from motion and coverage.
///
/// Pure and hysteresis-damped: a cue must be true for `dwell` seconds before it
/// replaces the one on screen, because a pill that flickers between two
/// instructions is worse than either instruction. WP-4's `CoverageCoach` can
/// replace this wholesale — the session takes it as a closure — but the session
/// is never silent while waiting for it.
public struct CameraScanCoachRules: Sendable {

    /// How long a new cue must hold before it is shown.
    public var dwell: TimeInterval = 2.0
    /// How long between changes at the very least, so nothing strobes.
    public var minimumHold: TimeInterval = 2.5

    private var candidate: ScanCoaching?
    private var candidateSince: TimeInterval = 0
    private var shown: ScanCoaching?
    private var shownAt: TimeInterval = -.infinity

    public init(dwell: TimeInterval = 2.0, minimumHold: TimeInterval = 2.5) {
        self.dwell = dwell
        self.minimumHold = minimumHold
    }

    /// The unfiltered choice, exposed so it can be tested on its own.
    public static func choose(
        motion: CameraScanMotion, coverage: CameraScanCoverageReading, didCloseLoop: Bool
    ) -> ScanCoaching {
        if motion.isTooDark { return ScanCoach.coaching(for: .turnOnLight) }
        // Pure rotation outranks everything except darkness: it is the failure
        // that produces a confident-looking scan with nothing behind it.
        if motion.isPureRotation { return CameraScanCoaching.pureRotation }
        if motion.isTooFast { return ScanCoach.coaching(for: .slowDown) }
        if coverage.perimeterSeen > 0.5 && coverage.highBand < 0.4 {
            return CameraScanCoaching.tiltUp
        }
        if coverage.perimeterSeen > 0.5 && coverage.lowBand < 0.4 {
            return CameraScanCoaching.tiltDown
        }
        if coverage.perimeterSeen >= 0.8 && !didCloseLoop {
            return CameraScanCoaching.closeTheLoop
        }
        if coverage.largestGapBearing != nil && coverage.perimeterSeen > 0.3 {
            return CameraScanCoaching.gap(near: nil)
        }
        if coverage.perimeterSeen > 0.2 { return ScanCoach.coaching(for: .normal) }
        return CameraScanCoaching.started
    }

    /// Returns copy only when it should actually change on screen.
    public mutating func update(
        motion: CameraScanMotion,
        coverage: CameraScanCoverageReading,
        didCloseLoop: Bool,
        at now: TimeInterval
    ) -> ScanCoaching? {
        let wanted = CameraScanCoachRules.choose(
            motion: motion, coverage: coverage, didCloseLoop: didCloseLoop)
        if wanted == shown {
            candidate = nil
            return nil
        }
        if candidate != wanted {
            candidate = wanted
            candidateSince = now
            return nil
        }
        guard now - candidateSince >= dwell, now - shownAt >= minimumHold else { return nil }
        shown = wanted
        shownAt = now
        candidate = nil
        return wanted
    }

    /// Force a piece of copy on screen — used for tracking loss, which is not a
    /// coverage decision and must not wait for the dwell timer.
    public mutating func force(_ coaching: ScanCoaching, at now: TimeInterval) -> ScanCoaching? {
        guard coaching != shown else { return nil }
        shown = coaching
        shownAt = now
        candidate = nil
        return coaching
    }
}
