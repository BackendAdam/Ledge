import Foundation

// MARK: - What the scan knows about itself

/// Everything measured about *the scan*, as opposed to about the room.
///
/// This is the session's half of the honesty story. It is deliberately a plain
/// `Codable` value with no dependency on the reconstruction packages, so it can
/// be written to the room package's sidecar as-is or folded into WP-0's
/// `CameraScanDiagnostics` / `ScanProvenance` by a single adapter function
/// (`ScanProvenance(roomID:method:.camera, rung: telemetry.rung.rawValue,
/// diagnostics: …, disclosure: telemetry.disclosure)`).
///
/// It never travels on `ScannedRoom`. `ScannedRoom` is the domain model and must
/// not know how it was measured — and adding a property to it would make every
/// already-saved `room.json` fail to decode, because Swift's synthesised
/// `Codable` does not fall back to default values for missing keys
/// (CAMERA-SCAN §5.2).
public struct CameraScanTelemetry: Codable, Hashable, Sendable {

    // Trajectory
    /// Metres actually translated, corrections excluded.
    public var pathLength: Double = 0
    public var poseCount: Int = 0
    /// Poses thrown away because tracking was not `.normal`.
    public var discardedPoseCount: Int = 0
    public var keyframeCount: Int = 0
    public var didCloseLoop: Bool = false
    /// Metres of pose correction at the loop closure — a direct, in-session
    /// measurement of accumulated drift. `nil` when the loop never closed.
    public var loopClosureResidual: Double?
    /// The largest single correction anywhere in the scan.
    public var largestCorrection: Double = 0
    public var correctionCount: Int = 0

    // Session health
    public var relocalisationCount: Int = 0
    public var interruptionCount: Int = 0
    /// `ProcessInfo.ThermalState` raw value at its worst.
    public var peakThermalState: Int = 0
    public var elapsed: TimeInterval = 0
    public var didAutoFinish: Bool = false

    // Coverage
    public var perimeterSeen: Double = 0
    public var perimeterTriangulated: Double = 0
    public var interiorCoverage: Double = 0
    public var highBandCoverage: Double = 0
    public var lowBandCoverage: Double = 0

    // Reconstruction
    public var wallCount: Int = 0
    public var inferredWallCount: Int = 0
    public var openingCount: Int = 0
    public var doorCount: Int = 0
    public var objectCount: Int = 0
    /// Objects whose depth came from the catalogue, not from two views.
    public var approximateDepthObjectCount: Int = 0
    public var droppedObjectCount: Int = 0
    public var measuredDoorWidth: Double?
    public var measuredCeilingHeight: Double?
    public var scaleIsSuspect: Bool = false

    // Verdict about the scan
    public var rung: CameraScanRung = .guidedEntry
    /// Why it did not reach a higher rung, in the user's language.
    public var reasons: [String] = []
    /// One sentence, already written for a human.
    public var disclosure: String = ""

    public init() {}

    /// 1σ relative uncertainty on a linear dimension, per the rung.
    public var relativeUncertainty: Double { rung.relativeUncertainty }

    /// The methods paragraph for the PDF report.
    public var methodsNote: String {
        var parts: [String] = [disclosure]
        parts.append(String(
            format: "The scan lasted %.0f seconds over %.1f m of walking, from %d viewpoints.",
            elapsed, pathLength, keyframeCount))
        if didCloseLoop, let residual = loopClosureResidual {
            parts.append(String(
                format: "Returning to the starting point showed %.0f cm of tracking drift.",
                residual * 100))
        } else {
            parts.append("The scan did not return to its starting point, so drift could not be measured.")
        }
        if inferredWallCount > 0 {
            parts.append("\(inferredWallCount) wall\(inferredWallCount == 1 ? "" : "s") could not be seen and \(inferredWallCount == 1 ? "was" : "were") inferred from the room's shape.")
        }
        if approximateDepthObjectCount > 0 {
            parts.append("\(approximateDepthObjectCount) object\(approximateDepthObjectCount == 1 ? "" : "s") \(approximateDepthObjectCount == 1 ? "was" : "were") only seen from one side, so \(approximateDepthObjectCount == 1 ? "its" : "their") depth is a typical value rather than a measurement.")
        }
        if droppedObjectCount > 0 {
            parts.append("\(droppedObjectCount) detection\(droppedObjectCount == 1 ? " was" : "s were") dropped for low confidence rather than guessed at.")
        }
        return parts.joined(separator: " ")
    }
}
