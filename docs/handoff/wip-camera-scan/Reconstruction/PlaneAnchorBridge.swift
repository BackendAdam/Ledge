import Foundation
import simd

#if canImport(ARKit)
import ARKit
#endif

/// The ARKit → reconstruction boundary, and the only file in this package that
/// imports ARKit.
///
/// It is deliberately thin and does no reconstruction: everything that could be
/// *wrong* about the shell — line fitting, snapping, closure, mirror rejection —
/// lives in the ARKit-free files beside it, where the synthetic harness can put
/// numbers on it. That is the same discipline `CapturedRoomConverter+RoomPlan`
/// already follows, and for the same reason: `ARPlaneAnchor` cannot be
/// constructed in a test, and `ARWorldTrackingConfiguration` does not run in the
/// Simulator.
///
/// The two frameworks disagree about basis, and that disagreement is the only
/// hard part:
///
/// | | ARKit `ARPlaneAnchor` | RoomPlan / `RawSurface` |
/// |---|---|---|
/// | Plane lies in | local **x–z** | local **x–y** |
/// | Normal is | local **+Y** | local **+Z** |
/// | `center` | in the anchor's own frame | column 3 of the transform, world |
///
/// Rather than trust ARKit to have put "up" on a particular in-plane axis, the
/// wall basis is rebuilt from the world normal and gravity, which is robust to a
/// plane anchor a degree or two off plumb — the normal case on a phone with no
/// depth sensor.
public enum PlaneAnchorBridge {

    /// Planes more than this far from vertical are not walls.
    public static let wallToleranceDegrees: Float = 12

    // MARK: - Basis maths (ARKit-free, so it is testable)

    /// The world-space extent of a plane whose rectangle is `extent`, rotated by
    /// `rotationOnYAxis` about the plane normal, measured in the gravity-derived
    /// (horizontal, vertical) basis this package uses.
    ///
    /// ARKit changed the semantics in iOS 16: the framework no longer rotates
    /// the anchor, and instead exposes the angle in `rotationOnYAxis` for the
    /// app to apply. Miss that and every wall is rotated wrongly by up to 90°.
    public static func extent(
        axisX: SIMD3<Float>,
        axisZ: SIMD3<Float>,
        rotationOnYAxis: Float,
        extentWidth: Float,
        extentHeight: Float,
        horizontal: SIMD3<Float>,
        vertical: SIMD3<Float>
    ) -> SIMD2<Float> {
        let c = cos(rotationOnYAxis), s = sin(rotationOnYAxis)
        let extentU = axisX * c - axisZ * s          // `planeExtent.width` axis
        let extentV = axisX * s + axisZ * c          // `planeExtent.height` axis
        let halfU = extentWidth / 2
        let halfV = extentHeight / 2
        // Axis-aligned bounds of the rotated rectangle in our own basis. When
        // the plane really is vertical one dot product in each line is ~0 and
        // this reduces to a straight relabelling.
        let halfWidth = abs(halfU * simd_dot(extentU, horizontal))
            + abs(halfV * simd_dot(extentV, horizontal))
        let halfHeight = abs(halfU * simd_dot(extentU, vertical))
            + abs(halfV * simd_dot(extentV, vertical))
        return SIMD2(halfWidth * 2, halfHeight * 2)
    }

    /// The gravity-derived in-plane basis for a wall: horizontal first, then
    /// what is left of world-up once the normal is removed.
    public static func wallBasis(normal: SIMD3<Float>) -> (horizontal: SIMD3<Float>, vertical: SIMD3<Float>, normal: SIMD3<Float>)? {
        let up = SIMD3<Float>(0, 1, 0)
        var n = simd_length(normal) > 1e-6 ? simd_normalize(normal) : return_nil()
        guard simd_length(n) > 1e-6 else { return nil }
        var horizontal = simd_cross(up, n)
        guard simd_length(horizontal) > 1e-4 else { return nil }
        horizontal = simd_normalize(horizontal)
        let vertical = simd_normalize(simd_cross(n, horizontal))
        // Re-orthogonalise so the basis is exactly orthonormal even if the
        // anchor was a degree off plumb.
        n = simd_cross(horizontal, vertical)
        return (horizontal, vertical, n)
    }

    private static func return_nil() -> SIMD3<Float> { SIMD3(0, 0, 0) }

    /// A `RawSurface` in RoomPlan's conventions from a wall's world basis.
    public static func rawSurface(
        identifier: UUID,
        kind: RoomSurface.Kind,
        centre: SIMD3<Float>,
        normal: SIMD3<Float>,
        extent: SIMD2<Float>,
        confidence: RawConfidence
    ) -> RawSurface? {
        guard let basis = wallBasis(normal: normal) else { return nil }
        let transform = simd_float4x4(
            SIMD4(basis.horizontal.x, basis.horizontal.y, basis.horizontal.z, 0),
            SIMD4(basis.vertical.x, basis.vertical.y, basis.vertical.z, 0),
            SIMD4(basis.normal.x, basis.normal.y, basis.normal.z, 0),
            SIMD4(centre.x, centre.y, centre.z, 1))
        return RawSurface(
            identifier: identifier,
            kind: kind,
            confidence: confidence,
            transform: transform,
            dimensions: SIMD3(extent.x, extent.y, 0),
            // ARKit has no notion of a "completed edge"; claiming four would
            // silently pass the wall-completeness gate that exists to catch
            // exactly this kind of half-seen wall.
            completedEdgeCount: 0)
    }
}

#if canImport(ARKit)
@available(iOS 16.0, *)
extension PlaneAnchorBridge {

    /// The scan model's surface kind for a classified plane. Everything ARKit
    /// cannot classify comes back `nil`, which the shell builder treats as "a
    /// wall candidate" rather than as "not a wall" — classification needs an
    /// A12 GPU and a blank wall often never gets one.
    public static func kind(for anchor: ARPlaneAnchor) -> RoomSurface.Kind? {
        switch anchor.classification {
        case .wall: return .wall
        case .floor: return .floor
        case .ceiling: return .ceiling
        case .window: return .window
        case .door: return .door
        case .table, .seat, .none: return nil
        @unknown default: return nil
        }
    }

    /// A plane anchor carries no confidence value, so one has to be invented —
    /// honestly. Area is a decent proxy for how much of the surface was actually
    /// swept, and a boundary polygon with many vertices means ARKit grew the
    /// plane from real observations rather than from one lucky patch.
    public static func confidence(for anchor: ARPlaneAnchor) -> RawConfidence {
        let area = anchor.planeExtent.width * anchor.planeExtent.height
        let vertices = anchor.geometry.boundaryVertices.count
        switch (area, vertices) {
        case let (a, v) where a >= 2.0 && v >= 8: return .high
        case let (a, _) where a >= 0.8: return .medium
        default: return .low
        }
    }

    /// The bridge the camera scanner actually calls, once per `didAdd` /
    /// `didUpdate`.
    public static func observation(
        from anchor: ARPlaneAnchor, timestamp: TimeInterval, updateCount: Int = 1
    ) -> WallEvidence.PlaneObservation? {
        let m = anchor.transform
        let axisX = SIMD3<Float>(m.columns.0.x, m.columns.0.y, m.columns.0.z)
        let axisY = SIMD3<Float>(m.columns.1.x, m.columns.1.y, m.columns.1.z)
        let axisZ = SIMD3<Float>(m.columns.2.x, m.columns.2.y, m.columns.2.z)
        guard simd_length(axisY) > 1e-5 else { return nil }
        let normal = simd_normalize(axisY)

        let centre4 = m * SIMD4<Float>(anchor.center.x, anchor.center.y, anchor.center.z, 1)
        let centre = SIMD3<Float>(centre4.x, centre4.y, centre4.z)

        let alignment: WallEvidence.Alignment =
            anchor.alignment == .vertical ? .vertical : .horizontal

        let horizontal: SIMD3<Float>
        let vertical: SIMD3<Float>
        if alignment == .vertical {
            guard let basis = wallBasis(normal: normal) else { return nil }
            horizontal = basis.horizontal
            vertical = basis.vertical
        } else {
            horizontal = simd_length(axisX) > 1e-5 ? simd_normalize(axisX) : SIMD3(1, 0, 0)
            vertical = simd_normalize(simd_cross(normal, horizontal))
        }

        let extent = self.extent(
            axisX: simd_normalize(axisX), axisZ: simd_normalize(axisZ),
            rotationOnYAxis: anchor.planeExtent.rotationOnYAxis,
            extentWidth: anchor.planeExtent.width,
            extentHeight: anchor.planeExtent.height,
            horizontal: horizontal, vertical: vertical)
        guard extent.x > 0.04, extent.y > 0.04 else { return nil }

        // `boundaryVertices` are in the anchor's own frame, and are much better
        // evidence than the extent rectangle because they say how much of the
        // surface was really swept.
        let boundary = anchor.geometry.boundaryVertices.map { v -> SIMD3<Float> in
            let w = m * SIMD4<Float>(v.x, v.y, v.z, 1)
            return SIMD3(w.x, w.y, w.z)
        }

        return WallEvidence.PlaneObservation(
            id: anchor.identifier,
            alignment: alignment,
            classification: kind(for: anchor),
            centre: centre,
            normal: normal,
            extent: extent,
            boundary: boundary,
            confidence: confidence(for: anchor),
            timestamp: timestamp,
            updateCount: updateCount)
    }

    /// A plane anchor straight through to the surface the converter consumes,
    /// bypassing the shell fit. Used only for the live `.geometry` preview
    /// during a scan, where showing the raw planes is more honest than showing a
    /// half-fitted room.
    public static func rawSurface(from anchor: ARPlaneAnchor) -> RawSurface? {
        guard anchor.alignment == .vertical else { return nil }
        guard let observation = observation(from: anchor, timestamp: 0) else { return nil }
        guard abs(observation.normal.y) < cos((90 - wallToleranceDegrees) * .pi / 180)
        else { return nil }
        return rawSurface(
            identifier: observation.id,
            kind: observation.classification ?? .wall,
            centre: observation.centre,
            normal: observation.normal,
            extent: observation.extent,
            confidence: observation.confidence)
    }
}
#endif
