import Foundation

// MARK: - Never lose the scan

/// Watches ARKit's tracking state and decides when — if ever — to give up.
///
/// The design constraint is a product one, not a technical one: **ARKit
/// relocalises far more often than people expect, and a full-screen takeover
/// turns a three-second hiccup into an abandoned session.** Losing ninety
/// seconds of someone's walk around their bedroom is the worst outcome this
/// feature has, so the escalation is: freeze the HUD, dim the paint, name a
/// physical action — *"point back at something you've already scanned"* — and
/// only after **15 continuous seconds** of failed relocalisation surrender to
/// the existing `.trackingLost` screen (CAMERA-SCAN §6.5).
///
/// A session *interruption* — backgrounding, a phone call — is not a failure at
/// all and does not run the clock: the app is suspended, so wall-clock time
/// there means nothing. The clock starts again when the interruption ends and
/// ARKit begins relocalising.
public struct TrackingMonitor: Sendable {

    public enum Reason: String, Hashable, Sendable {
        case initialising
        case excessiveMotion
        case insufficientFeatures
        case relocalising
        case unknown
    }

    public enum State: Hashable, Sendable {
        case initialising
        case normal
        case limited(Reason)
        case notAvailable
        /// `sessionWasInterrupted` — backgrounded, a call, the camera taken away.
        case interrupted
    }

    public enum Outcome: Hashable, Sendable {
        case none
        /// Show this, keep scanning, keep everything accumulated.
        case coaching(ScanCoaching)
        /// Tracking came back. The session tells its ports, because everything
        /// accumulated across a relocalisation may have moved.
        case recovered(ScanCoaching)
        case fail(ScanError)
    }

    /// Seconds of continuous degraded tracking before the scan is abandoned.
    public var grace: TimeInterval = 15

    public private(set) var state: State = .initialising
    public private(set) var degradedSince: TimeInterval?
    public private(set) var relocalisationCount: Int = 0
    public private(set) var interruptionCount: Int = 0
    public private(set) var didEverTrack: Bool = false

    public init(grace: TimeInterval = 15) {
        self.grace = grace
    }

    /// Only `.normal` frames are geometry. Not down-weighted — discarded.
    public var acceptsGeometry: Bool { state == .normal }

    /// True while the HUD should freeze rather than animate backwards.
    public var isDegraded: Bool { state != .normal }

    public mutating func update(_ new: State, at now: TimeInterval) -> Outcome {
        let old = state
        state = new
        guard old != new else { return .none }

        switch new {
        case .normal:
            degradedSince = nil
            let wasRelocalising: Bool
            if case .limited(.relocalising) = old { wasRelocalising = true }
            else if old == .interrupted { wasRelocalising = true }
            else { wasRelocalising = false }
            if wasRelocalising { relocalisationCount += 1 }
            let first = !didEverTrack
            didEverTrack = true
            if first { return .coaching(CameraScanCoaching.started) }
            return .recovered(CameraScanCoaching.recovered)

        case .interrupted:
            interruptionCount += 1
            // The clock does not run while we are suspended.
            degradedSince = nil
            return .coaching(CameraScanCoaching.interrupted)

        case .initialising:
            degradedSince = degradedSince ?? now
            return .coaching(ScanCoach.preparing)

        case .notAvailable:
            degradedSince = degradedSince ?? now
            return .coaching(CameraScanCoaching.relocalising)

        case .limited(let reason):
            degradedSince = degradedSince ?? now
            switch reason {
            case .initialising:
                return .coaching(ScanCoach.preparing)
            case .excessiveMotion:
                return .coaching(ScanCoach.coaching(for: .slowDown))
            case .insufficientFeatures:
                return .coaching(ScanCoach.coaching(for: .lowTexture))
            case .relocalising, .unknown:
                return .coaching(CameraScanCoaching.relocalising)
            }
        }
    }

    /// Call on the session's periodic tick. This is the only place the scan can
    /// fail for tracking.
    public mutating func tick(at now: TimeInterval) -> Outcome {
        guard let since = degradedSince, state != .interrupted else { return .none }
        guard now - since >= grace else { return .none }
        return .fail(.trackingLost)
    }

    public mutating func reset() {
        self = TrackingMonitor(grace: grace)
    }
}
