import Foundation

// MARK: - The rungs

/// How much the app is allowed to claim about a camera scan.
///
/// The rung is recorded in the scan's provenance, not only in the UI, so a
/// report can never overclaim after the fact (CAMERA-SCAN §5.4).
public enum CameraScanRung: Int, Codable, Hashable, Sendable, Comparable, CaseIterable {
    /// Triangulated geometry throughout. ±6 % linear, ±10 cm positions.
    case measured = 1
    /// Walls snapped to the dominant normals; unseen depths from type priors. ±12 %.
    case approximate = 2
    /// 2D layout and footprints; heights from the catalogue. ±20 %.
    case planOnly = 3
    /// Guided manual entry. Not defeat — a first-class 60-second path. ±25 %.
    case guidedEntry = 4
    /// The demo room. Explicit opt-out only.
    case demo = 5

    public static func < (a: CameraScanRung, b: CameraScanRung) -> Bool {
        a.rawValue < b.rawValue
    }

    /// 1σ relative uncertainty on a linear dimension at this rung. These are the
    /// numbers the sensitivity sweep perturbs by, so they are load-bearing.
    public var relativeUncertainty: Double {
        switch self {
        case .measured: return 0.06
        case .approximate: return 0.12
        case .planOnly: return 0.20
        case .guidedEntry: return 0.25
        case .demo: return 0.25
        }
    }

    public var label: String {
        switch self {
        case .measured: return "Camera scan"
        case .approximate: return "Camera scan · approximate"
        case .planOnly: return "Camera scan · layout only"
        case .guidedEntry: return "Entered by hand"
        case .demo: return "Demo room"
        }
    }
}

// MARK: - The gates

/// The sufficiency thresholds from CAMERA-SCAN §6.3, as data rather than as
/// magic numbers scattered through the session.
public struct CameraScanGates: Hashable, Sendable {
    public var perimeterSeenForMeasured: Double = 0.85
    public var perimeterTriangulatedForMeasured: Double = 0.70
    public var highBandForMeasured: Double = 0.60
    public var interiorForMeasured: Double = 0.60
    public var pathLengthForMeasured: Double = 6.0
    public var keyframesForMeasured: Int = 40
    public var elapsedForMeasured: TimeInterval = 45
    public var loopResidualForMeasured: Double = 0.25

    public var perimeterSeenForApproximate: Double = 0.60
    public var perimeterTriangulatedForApproximate: Double = 0.50
    public var perimeterSeenForPlanOnly: Double = 0.40

    /// Interior door leaf width, metres. Outside this the scan's *scale* is
    /// suspect — which is a reason to stop claiming, never a reason to rescale.
    public var doorWidthRange: ClosedRange<Double> = 0.65...1.05
    /// Residential ceiling height, metres.
    public var ceilingHeightRange: ClosedRange<Double> = 2.1...3.2

    public init() {}
}

// MARK: - What was actually achieved

/// Everything the ladder needs, measured. Assembled by the session from the
/// coverage port, the trajectory tracker and the two reconstruction snapshots.
public struct CameraScanSufficiency: Hashable, Sendable {
    public var coverage: CameraScanCoverageReading
    public var pathLength: Double
    public var keyframeCount: Int
    public var elapsed: TimeInterval
    public var didCloseLoop: Bool
    public var loopClosureResidual: Double?
    public var wallCount: Int
    public var inferredWallCount: Int
    public var doorCount: Int
    public var objectCount: Int
    /// Measured door leaf width, metres, when a door was found. A free ruler.
    public var measuredDoorWidth: Double?
    /// Measured ceiling height, metres, when a ceiling or full-height wall was
    /// found. The other free ruler.
    public var measuredCeilingHeight: Double?

    public init(
        coverage: CameraScanCoverageReading = CameraScanCoverageReading(),
        pathLength: Double = 0,
        keyframeCount: Int = 0,
        elapsed: TimeInterval = 0,
        didCloseLoop: Bool = false,
        loopClosureResidual: Double? = nil,
        wallCount: Int = 0,
        inferredWallCount: Int = 0,
        doorCount: Int = 0,
        objectCount: Int = 0,
        measuredDoorWidth: Double? = nil,
        measuredCeilingHeight: Double? = nil
    ) {
        self.coverage = coverage
        self.pathLength = pathLength
        self.keyframeCount = keyframeCount
        self.elapsed = elapsed
        self.didCloseLoop = didCloseLoop
        self.loopClosureResidual = loopClosureResidual
        self.wallCount = wallCount
        self.inferredWallCount = inferredWallCount
        self.doorCount = doorCount
        self.objectCount = objectCount
        self.measuredDoorWidth = measuredDoorWidth
        self.measuredCeilingHeight = measuredCeilingHeight
    }
}

// MARK: - The ladder

/// Assigns the highest rung whose gates the scan actually passes, and says why
/// it did not get further.
///
/// The reasons are not diagnostics for us — they are the disclosure sentence the
/// library card, the findings screen and the PDF all read from. A scan that says
/// "3 walls closed, 1 inferred from the room's shape" is making a stronger, more
/// useful statement than a scan that says "done".
public struct DegradationLadder: Sendable {

    public struct Assessment: Hashable, Sendable {
        public var rung: CameraScanRung
        /// Why it is not on a higher rung, in the user's language. Empty at rung 1.
        public var reasons: [String]
        /// The scan's own scale looks wrong. Never used to rescale anything.
        public var scaleIsSuspect: Bool

        public init(rung: CameraScanRung, reasons: [String] = [], scaleIsSuspect: Bool = false) {
            self.rung = rung
            self.reasons = reasons
            self.scaleIsSuspect = scaleIsSuspect
        }
    }

    public var gates: CameraScanGates

    public init(gates: CameraScanGates = CameraScanGates()) {
        self.gates = gates
    }

    public func assess(_ s: CameraScanSufficiency) -> Assessment {
        var reasons: [String] = []
        let c = s.coverage

        // --- Free rulers. A check, never a correction (CAMERA-SCAN §3.2b). ---
        var scaleIsSuspect = false
        if let width = s.measuredDoorWidth, !gates.doorWidthRange.contains(width) {
            scaleIsSuspect = true
            reasons.append(String(
                format: "The doorway measured %.2f m across, which is unusual — the room's size may be off.",
                width))
        }
        if let height = s.measuredCeilingHeight, !gates.ceilingHeightRange.contains(height) {
            scaleIsSuspect = true
            reasons.append(String(
                format: "The ceiling measured %.2f m, which is unusual — the room's size may be off.",
                height))
        }

        // --- Rung 1 -------------------------------------------------------
        var blocksMeasured: [String] = []
        if c.perimeterSeen < gates.perimeterSeenForMeasured {
            blocksMeasured.append("Some of the room's edge wasn't scanned.")
        }
        if c.perimeterTriangulated < gates.perimeterTriangulatedForMeasured {
            blocksMeasured.append("Not enough of the room was seen from two directions, so some sizes are estimated.")
        }
        if c.highBand < gates.highBandForMeasured {
            blocksMeasured.append("The tops of things weren't fully seen, so heights are estimated.")
        }
        if s.pathLength < gates.pathLengthForMeasured {
            blocksMeasured.append("There wasn't enough walking to measure depth properly.")
        }
        if s.keyframeCount < gates.keyframesForMeasured {
            blocksMeasured.append("Too few usable views of the room.")
        }
        if s.elapsed < gates.elapsedForMeasured {
            blocksMeasured.append("The scan was short.")
        }
        if !s.didCloseLoop {
            blocksMeasured.append("The scan didn't return to where it started, so drift couldn't be checked.")
        } else if let residual = s.loopClosureResidual, residual > gates.loopResidualForMeasured {
            blocksMeasured.append(String(
                format: "Tracking drifted about %.0f cm over the walk.", residual * 100))
        }
        if s.objectCount < 1 {
            blocksMeasured.append("No furniture was found.")
        }
        if scaleIsSuspect {
            blocksMeasured.append("The room's overall scale looks unusual.")
        }

        if blocksMeasured.isEmpty {
            return Assessment(rung: .measured, reasons: reasons, scaleIsSuspect: false)
        }
        reasons.append(contentsOf: blocksMeasured)

        // --- Rung 2 -------------------------------------------------------
        if c.perimeterSeen >= gates.perimeterSeenForApproximate
            && c.perimeterTriangulated >= gates.perimeterTriangulatedForApproximate
            && s.wallCount >= 2 {
            return Assessment(rung: .approximate, reasons: reasons, scaleIsSuspect: scaleIsSuspect)
        }

        // --- Rung 3 -------------------------------------------------------
        // "Perimeter ≥ 40 %, or triangulated < 50 %" — the second clause is the
        // spin: plenty seen, none of it with a baseline. A plan view with
        // catalogue heights is still worth having, because tip-over risk is
        // dominated by slenderness and by distance to where someone sleeps.
        if c.perimeterSeen >= gates.perimeterSeenForPlanOnly || s.wallCount >= 3 {
            return Assessment(rung: .planOnly, reasons: reasons, scaleIsSuspect: scaleIsSuspect)
        }

        // --- Rung 4 -------------------------------------------------------
        return Assessment(rung: .guidedEntry, reasons: reasons, scaleIsSuspect: scaleIsSuspect)
    }

    /// One sentence for the room card, the findings screen and the PDF.
    public static func disclosure(
        rung: CameraScanRung, sufficiency: CameraScanSufficiency, reasons: [String]
    ) -> String {
        let uncertainty = Int((rung.relativeUncertainty * 100).rounded())
        switch rung {
        case .measured:
            return "Measured with the camera and motion sensors — sizes are typically within ±\(uncertainty)%."
        case .approximate:
            var sentence = "Measured with the camera — sizes are approximate, typically within ±\(uncertainty)%."
            if sufficiency.inferredWallCount > 0 {
                sentence += " \(sufficiency.inferredWallCount) wall\(sufficiency.inferredWallCount == 1 ? " was" : "s were") worked out from the room's shape rather than seen."
            }
            return sentence
        case .planOnly:
            return "The camera captured the room's layout but not enough depth to measure heights — those come from typical sizes, so figures are within about ±\(uncertainty)%."
        case .guidedEntry:
            return "The room's sizes were entered by hand rather than measured, so figures are within about ±\(uncertainty)%."
        case .demo:
            return "This is a demo room, not a scan of your home."
        }
    }
}
