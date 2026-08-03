import Foundation

/// Where one object's measurements came from, and how much to trust each axis.
///
/// This is the object path's own record, produced alongside every `RawObject`.
/// It is deliberately *not* a property on `ScannedObject`: adding a stored
/// property to a frozen `Codable` model would make every already-saved
/// `room.json` fail to decode, because Swift's synthesised `init(from:)` does
/// not fall back to default values for missing keys. Provenance travels in the
/// sidecar `provenance.json` instead (design note §5.2), and WP-0's
/// `DimensionalProvenance` is the shape it lands in — the `Source` raw values
/// here match it exactly so the bridge is one line per field and no arithmetic.
public struct ObjectDimensionProvenance: Codable, Hashable, Sendable {

    public enum Source: String, Codable, Sendable {
        /// RoomPlan.                                          σ ≈ 0.02
        case lidar
        /// Triangulated from ≥ 2 azimuth-separated views.     σ ≈ 0.06
        case camera
        /// One direction only, or bounded by a silhouette.    σ ≈ 0.20
        case cameraApprox
        /// The type's prior. Not measured at all.             σ ≈ 0.20
        case catalogue
        /// Entered or corrected by hand.                      σ ≈ 0.08
        case user
    }

    /// The weakest source of the three axes — what the object as a whole may
    /// claim.
    public var source: Source
    /// 1σ relative uncertainty, per linear dimension.
    public var relativeUncertainty: Double
    public var widthSigma: Double?
    public var heightSigma: Double?
    public var depthSigma: Double?

    // MARK: Detail the sidecar keeps and the bridge may drop

    public var widthSource: Source
    public var heightSource: Source
    /// Almost always the worst axis: it is both the `b` in
    /// `Extents.governingHalfWidth` and the one dimension a silhouette cannot
    /// see (§4.2).
    public var depthSource: Source
    /// True when depth came from a silhouette hull, which *bounds* the object
    /// and therefore over-estimates `b` — the direction that makes something
    /// look **more** stable than it is. The sensitivity sweep perturbs depth
    /// asymmetrically downward for exactly these objects.
    public var depthMayBeOverestimated: Bool
    /// Largest angular separation, in degrees, between two views of this
    /// object about its own footprint centre. The number that decides whether
    /// depth may be called measured.
    public var azimuthSpreadDegrees: Double
    /// How many frames contributed.
    public var sightingCount: Int
    /// One sentence, already written for a person, for S-15 and the PDF.
    public var disclosure: String

    public init(
        source: Source,
        relativeUncertainty: Double,
        widthSigma: Double? = nil,
        heightSigma: Double? = nil,
        depthSigma: Double? = nil,
        widthSource: Source = .camera,
        heightSource: Source = .camera,
        depthSource: Source = .cameraApprox,
        depthMayBeOverestimated: Bool = false,
        azimuthSpreadDegrees: Double = 0,
        sightingCount: Int = 0,
        disclosure: String = ""
    ) {
        self.source = source
        self.relativeUncertainty = relativeUncertainty
        self.widthSigma = widthSigma
        self.heightSigma = heightSigma
        self.depthSigma = depthSigma
        self.widthSource = widthSource
        self.heightSource = heightSource
        self.depthSource = depthSource
        self.depthMayBeOverestimated = depthMayBeOverestimated
        self.azimuthSpreadDegrees = azimuthSpreadDegrees
        self.sightingCount = sightingCount
        self.disclosure = disclosure
    }

    /// The 1σ figures the design note's error budget commits to.
    public static func sigma(for source: Source) -> Double {
        switch source {
        case .lidar: return 0.02
        case .camera: return 0.12
        case .cameraApprox: return 0.20
        case .catalogue: return 0.20
        case .user: return 0.08
        }
    }

    /// The weaker of two sources, used to describe an object by its worst axis.
    public static func weaker(_ a: Source, _ b: Source) -> Source {
        func rank(_ s: Source) -> Int {
            switch s {
            case .lidar: return 0
            case .user: return 1
            case .camera: return 2
            case .cameraApprox: return 3
            case .catalogue: return 4
            }
        }
        return rank(a) >= rank(b) ? a : b
    }
}
