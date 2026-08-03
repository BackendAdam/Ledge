import Foundation

/// Typical depth, in metres, for each `ObjectType`.
///
/// This exists for one reason: `Extents.governingHalfWidth` is `min(width,
/// depth)/2`, and for most furniture that minimum **is** the depth. Depth is
/// also the one dimension a silhouette cannot see. When a track was never
/// viewed from two directions, the honest move is to say so and use the type's
/// prior — not to hand the physics an unbounded silhouette hull, which would
/// over-state `b`, under-state slenderness, and make a bookcase look safer than
/// it is.
///
/// The numbers are the depths of the same manufacturer-spec archetypes the mass
/// catalogue's densities and `RoomFixtures`' dimensions are drawn from. They are
/// *priors*, never corrections: nothing here is ever applied to a measured
/// depth except as the clamp documented on `clamped(_:for:)`.
public enum ObjectDepthPrior {

    /// Typical depth for the type, metres.
    public static func depth(for type: ObjectType) -> Float {
        switch type {
        // Storage: the wardrobe/bookcase split at ~0.45 m is the load-bearing
        // one — a wardrobe has to fit a coat hanger, a bookcase only a book.
        case .bookshelfTall: return 0.30
        case .bookshelfShort: return 0.30
        case .wardrobe: return 0.58
        case .dresser: return 0.48
        case .nightstand: return 0.40
        case .highboy: return 0.46
        case .chinaCabinet: return 0.45
        case .filingCabinet: return 0.60
        case .kitchenCabinetUpper: return 0.33
        case .trunk: return 0.45
        case .storageBin: return 0.40

        case .desk: return 0.70
        case .diningTable: return 0.90
        case .coffeeTable: return 0.55
        case .diningChair: return 0.48
        case .officeChair: return 0.62
        case .sofa: return 0.90
        case .armchair: return 0.85
        case .bed: return 2.00
        case .crib: return 0.70

        case .television: return 0.22
        case .televisionWallMounted: return 0.07
        case .computerMonitor: return 0.20
        case .speaker: return 0.28

        case .refrigerator: return 0.70
        case .dishwasher: return 0.60
        case .rangeElectric: return 0.65
        case .rangeGas: return 0.65
        case .oven: return 0.60
        case .microwave: return 0.40
        case .washingMachine: return 0.60
        case .clothesDryer: return 0.60
        case .waterHeater: return 0.55
        case .waterHeaterGas: return 0.55

        case .sink: return 0.55
        case .toilet: return 0.70
        case .bathtub: return 0.75
        case .fireplace: return 0.40
        case .stairs: return 1.00

        case .floorLamp: return 0.35
        case .tableLamp: return 0.25
        case .mirrorWall: return 0.05
        case .mirrorLeaning: return 0.06
        case .framedPicture: return 0.05
        case .vaseCeramic: return 0.16
        case .vaseGlass: return 0.14
        case .plantPotLarge: return 0.50
        case .plantPotSmall: return 0.25
        case .books: return 0.25
        case .aquarium: return 0.50
        case .pianoUpright: return 0.65

        case .unknown: return 0.45
        }
    }

    /// The prior depth for a type, kept sane against a measured width: nothing
    /// is deeper than it is wide by more than a factor of three, except a bed,
    /// which is exactly that shape and is handled by its own prior.
    public static func depth(for type: ObjectType, width: Float) -> Float {
        let prior = depth(for: type)
        guard type != .bed, type != .crib, width > 0.05 else { return prior }
        return min(prior, width * 3)
    }

    /// Bounds a *measured* depth by the type's prior.
    ///
    /// A silhouette hull is an upper bound, and from a narrow azimuth spread it
    /// can be an absurd one — a 2.4 m deep bookcase. Rather than publish that,
    /// the measurement is clamped to twice the prior and the caller records
    /// that it happened, which downgrades the axis to `.cameraApprox`. Clamping
    /// upward is never done: a genuinely shallow measurement is real
    /// information and the prior has no business overriding it.
    public static func clamped(_ measured: Float, for type: ObjectType) -> (depth: Float, wasClamped: Bool) {
        let ceiling = depth(for: type) * 2
        return measured > ceiling ? (ceiling, true) : (measured, false)
    }
}
