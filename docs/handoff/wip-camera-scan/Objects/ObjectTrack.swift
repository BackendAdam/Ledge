import Foundation
import simd

/// One thing in the room, accumulated across the frames it was seen in.
///
/// The field that matters most is `azimuthMask` — the twelve 30° bins this
/// object has been *looked at from*. The floor coverage grid's mask certifies
/// parallax on the floor; this one certifies parallax about this specific
/// object, and it is what decides whether the object's depth may be called
/// measured at all (design note §4.2, §6.1 addition 1). Everything else here is
/// bookkeeping.
public struct ObjectTrack: Identifiable, Sendable {

    /// One frame's contribution.
    public struct Sighting: Sendable {
        public var frameID: UInt64
        public var timestamp: TimeInterval
        public var cameraPosition: SIMD3<Float>
        /// Camera → object, in the floor plane, unit length.
        public var viewDirection: SIMD2<Float>
        /// Ground-contact points, world metres, on whichever horizontal plane
        /// the object was found to stand on.
        public var contactPoints: [SIMD3<Float>]
        /// Rays through the bottom silhouette, paired by image column with
        /// `topRays`. Kept so the contact plane can be re-solved once the
        /// object turns out to be standing on something.
        public var bottomRays: [ObjectRay]
        public var topRays: [ObjectRay]
        /// Extreme left and right silhouette directions in the floor plane.
        public var bearingLeft: SIMD2<Float>
        public var bearingRight: SIMD2<Float>
        public var label: String?
        public var labelConfidence: Float
        /// Sharpness × framing × centrality, 0…1. Ranks crops for the
        /// identification pipeline; never weights geometry.
        public var quality: Float
        public var isClippedAbove: Bool
        public var isClippedLaterally: Bool

        /// Bearing *from the object to the camera*, radians, which is the
        /// convention the azimuth bins use.
        public func bearing(from centre: SIMD2<Float>) -> Float {
            let d = SIMD2(cameraPosition.x, cameraPosition.z) - centre
            return atan2(d.y, d.x)
        }
    }

    public let id: UUID
    public private(set) var sightings: [Sighting] = []
    /// Running footprint centre, world XZ.
    public private(set) var footprintCentre: SIMD2<Float>
    /// The horizontal plane the object's base was found on, world Y.
    public var baseHeight: Float
    /// Twelve 30° bins, as seen from the object.
    public private(set) var azimuthMask: UInt16 = 0
    /// Label → summed confidence, for the majority vote.
    public private(set) var labelVotes: [String: Float] = [:]

    /// Most sightings kept per azimuth bin. Four per 30° is far more than the
    /// geometry needs and bounds a track at 48 sightings however long the user
    /// stares at the sofa.
    public static let sightingsPerBin = 4

    public init(id: UUID = UUID(), footprintCentre: SIMD2<Float>, baseHeight: Float) {
        self.id = id
        self.footprintCentre = footprintCentre
        self.baseHeight = baseHeight
    }

    // MARK: - Accumulation

    public mutating func add(_ sighting: Sighting) {
        let bin = ObjectTrack.bin(for: sighting.bearing(from: footprintCentre))
        if sightings.filter({ ObjectTrack.bin(for: $0.bearing(from: footprintCentre)) == bin }).count
            >= ObjectTrack.sightingsPerBin {
            // Keep the best of the bin rather than the first or the last.
            if let worst = sightings.indices
                .filter({ ObjectTrack.bin(for: sightings[$0].bearing(from: footprintCentre)) == bin })
                .min(by: { sightings[$0].quality < sightings[$1].quality }),
                sightings[worst].quality < sighting.quality {
                sightings[worst] = sighting
            }
        } else {
            sightings.append(sighting)
        }

        if let label = sighting.label, sighting.labelConfidence > 0 {
            labelVotes[ObjectCategoryMapper.normalise(label), default: 0] += sighting.labelConfidence
        }

        // Re-centre on the running mean of every contact point, then re-derive
        // the mask about the new centre — bearings are measured *from the
        // object*, so a moving centre moves the bins.
        var sum = SIMD2<Float>.zero
        var n: Float = 0
        for s in sightings {
            for p in s.contactPoints {
                sum += SIMD2(p.x, p.z)
                n += 1
            }
        }
        if n > 0 { footprintCentre = sum / n }
        azimuthMask = ObjectTrack.mask(of: sightings, about: footprintCentre)
    }

    // MARK: - Azimuth

    /// Bin index 0…11 for a bearing in radians.
    public static func bin(for bearing: Float) -> Int {
        let twoPi = Float.pi * 2
        var a = bearing.truncatingRemainder(dividingBy: twoPi)
        if a < 0 { a += twoPi }
        return min(11, Int(a / (twoPi / 12)))
    }

    public static func mask(of sightings: [Sighting], about centre: SIMD2<Float>) -> UInt16 {
        var mask: UInt16 = 0
        for s in sightings { mask |= UInt16(1) << UInt16(bin(for: s.bearing(from: centre))) }
        return mask
    }

    public var azimuthBinCount: Int { azimuthMask.nonzeroBitCount }

    /// The design note's one-instruction parallax certificate: two set bits with
    /// at least one unset bin between them are at least 30° apart, whatever the
    /// exact bearings were.
    public static func hasSeparatedBins(_ mask: UInt16, minimumGap: Int = 2) -> Bool {
        let bits = (0..<12).filter { mask & (UInt16(1) << UInt16($0)) != 0 }
        guard bits.count >= 2 else { return false }
        for i in 0..<bits.count {
            for j in (i + 1)..<bits.count {
                let raw = bits[j] - bits[i]
                if min(raw, 12 - raw) >= minimumGap { return true }
            }
        }
        return false
    }

    /// The largest angle, in radians, between any two directions this object was
    /// viewed from. Measured from the bearings themselves rather than from the
    /// bins, because it is the number the honesty gate turns on and rounding it
    /// to 30° steps would let a 29° pair through.
    public var azimuthSpread: Float {
        let bearings = sightings.map { $0.bearing(from: footprintCentre) }
        guard bearings.count >= 2 else { return 0 }
        var widest: Float = 0
        for i in 0..<bearings.count {
            for j in (i + 1)..<bearings.count {
                var d = abs(bearings[i] - bearings[j])
                if d > .pi { d = 2 * .pi - d }
                widest = max(widest, d)
            }
        }
        return widest
    }

    // MARK: - Crops

    /// The frames whose crops are worth sending to `Core/Understanding`, best
    /// first. Three of them, because multi-view agreement is what turns an
    /// asserted `IdentificationProvenance.confidence` into a measured one
    /// (WP-7) — and a camera walk-around produces those views for free.
    public func bestFrames(_ count: Int = 3) -> [UInt64] {
        sightings.sorted { $0.quality > $1.quality }.prefix(count).map(\.frameID)
    }

    /// Summed confidence winner, or nil when nothing was ever labelled.
    public var votedLabel: (label: String, confidence: Float)? {
        guard let best = labelVotes.max(by: { $0.value < $1.value }) else { return nil }
        let total = labelVotes.values.reduce(0, +)
        guard total > 0 else { return nil }
        // Agreement across views raises confidence; disagreement lowers it.
        let agreement = best.value / total
        let mean = best.value / Float(max(sightings.count, 1))
        return (best.key, min(1, mean * (0.5 + 0.5 * agreement)))
    }
}
