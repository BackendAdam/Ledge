import Foundation
import simd

/// A source of relative depth for a frame, if one ever exists.
///
/// v1 ships `NullDepthHint`. The design note (§2.4) defers the bundled monocular
/// depth model deliberately: it contributes nothing to *scale* (scale is the
/// accelerometer's), it competes with ARKit for the ANE on the cheapest device
/// in the line-up, and its per-frame scale fit degrades on exactly the blank
/// matte walls where we would want it. The seam is here so WP-10 is a new
/// conformer and not a rewrite — `ObjectLifter` asks the hint for a depth at a
/// pixel and uses it only to *bound* a silhouette hull, never to set scale.
public protocol DepthHint: AnyObject {
    /// Metres along the ray through `pixel`, or nil when unavailable.
    func depth(atPixel pixel: SIMD2<Float>, frameID: UInt64) -> Float?
    /// 1σ relative uncertainty of what `depth(atPixel:frameID:)` returns.
    var relativeUncertainty: Float { get }
}

/// The v1 implementation: there is no depth model, and it says so.
public final class NullDepthHint: DepthHint {
    public init() {}
    public func depth(atPixel pixel: SIMD2<Float>, frameID: UInt64) -> Float? { nil }
    public var relativeUncertainty: Float { .infinity }
}
