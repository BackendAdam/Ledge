import Foundation
import simd

#if canImport(ARKit)
import ARKit

// MARK: - The ARKit configuration

/// Builds the `ARWorldTrackingConfiguration` the camera scan runs on, and
/// converts ARKit's anchors into the session's own value types.
///
/// Everything here is a guarded field copy. There is no arithmetic in this file
/// beyond folding a plane anchor's centre into its transform, which is the one
/// conversion that cannot be done later without ARKit.
public enum CameraScanSession {

    /// The configuration, with every optional capability guarded.
    ///
    /// Inserting an unsupported `ARFrameSemantics` **throws**, so the depth and
    /// mesh semantics are probed rather than assumed. Writing this as *the*
    /// scanner that quietly gets better on better hardware is worth more than
    /// writing a second scanner — and it gives the LiDAR path a tested fallback
    /// if RoomPlan ever fails on a device that supports it.
    public static func configuration(
        capability: ScanCapability = .current
    ) -> ARWorldTrackingConfiguration {
        let configuration = ARWorldTrackingConfiguration()

        // Gravity, not gravityAndHeading: the compass adds a slow yaw estimate
        // we do not need and a magnetic failure mode we do not want indoors.
        configuration.worldAlignment = .gravity
        configuration.planeDetection = [.horizontal, .vertical]
        configuration.isLightEstimationEnabled = true      // feeds the "turn on a light" cue
        configuration.environmentTexturing = .none         // pure cost for us
        configuration.isAutoFocusEnabled = true

        if capability.supportsSceneDepth,
           ARWorldTrackingConfiguration.supportsFrameSemantics(.smoothedSceneDepth) {
            configuration.frameSemantics.insert(.smoothedSceneDepth)
        }
        if capability.supportsSceneReconstruction,
           ARWorldTrackingConfiguration.supportsSceneReconstruction(.meshWithClassification) {
            configuration.sceneReconstruction = .meshWithClassification
        }
        if let format = preferredVideoFormat() {
            configuration.videoFormat = format
        }
        return configuration
    }

    /// The cheapest format that still gives Vision something to work with.
    ///
    /// 60 fps costs thermal budget and buys nothing — the coverage grid runs at
    /// 15 Hz and the vision pass at 4–6 Hz — so a 30 fps format near 1920 px
    /// wide is the target.
    static func preferredVideoFormat() -> ARConfiguration.VideoFormat? {
        let formats = ARWorldTrackingConfiguration.supportedVideoFormats
        guard !formats.isEmpty else { return nil }
        let thirty = formats.filter { $0.framesPerSecond <= 30 }
        let candidates = thirty.isEmpty ? formats : thirty
        return candidates.min {
            abs($0.imageResolution.width - 1920) < abs($1.imageResolution.width - 1920)
        }
    }

    // MARK: Anchors

    /// `ARPlaneAnchor` → `CameraScanPlane`.
    ///
    /// The anchor's `center` is an offset **in the anchor's own frame** from its
    /// transform to the plane's centroid; folding it in here means every
    /// consumer downstream can treat column 3 as the centroid, which is also
    /// RoomPlan's convention and therefore what `RawSurface` expects.
    public static func plane(from anchor: ARPlaneAnchor, at timestamp: TimeInterval,
                             observedFrom: SIMD3<Float>? = nil) -> CameraScanPlane {
        var transform = anchor.transform
        let centre = anchor.transform * SIMD4<Float>(
            anchor.center.x, anchor.center.y, anchor.center.z, 1)
        transform.columns.3 = centre

        let extent = SIMD3<Float>(
            anchor.planeExtent.width, 0, anchor.planeExtent.height)

        // Boundary vertices are in the anchor's local frame; the shell builder
        // wants world space and has no way back to the anchor.
        let boundary = anchor.geometry.boundaryVertices.map { v -> SIMD3<Float> in
            let p = anchor.transform * SIMD4<Float>(v.x, v.y, v.z, 1)
            return SIMD3(p.x, p.y, p.z)
        }

        return CameraScanPlane(
            id: anchor.identifier,
            kind: kind(of: anchor),
            transform: transform,
            extent: extent,
            boundary: boundary,
            observedFrom: observedFrom,
            timestamp: timestamp)
    }

    /// Plane classification is **not** LiDAR-gated — it is A12-GPU-gated — so
    /// this hands us most of `RoomSurface.Kind` for free on a base iPhone.
    /// Where it is unavailable, verticality is the fallback, which is a worse
    /// day rather than a broken one.
    static func kind(of anchor: ARPlaneAnchor) -> CameraScanPlane.Kind {
        switch anchor.classification {
        case .wall: return .wall
        case .floor: return .floor
        case .ceiling: return .ceiling
        case .door: return .door
        case .window: return .window
        case .table: return .table
        case .seat: return .seat
        case .none:
            return anchor.alignment == .vertical ? .wall : .unknown
        @unknown default:
            return .unknown
        }
    }

    /// `ARCamera.TrackingState` → the session's own state.
    public static func trackingState(_ state: ARCamera.TrackingState) -> TrackingMonitor.State {
        switch state {
        case .normal:
            return .normal
        case .notAvailable:
            return .notAvailable
        case .limited(let reason):
            switch reason {
            case .initializing: return .limited(.initialising)
            case .excessiveMotion: return .limited(.excessiveMotion)
            case .insufficientFeatures: return .limited(.insufficientFeatures)
            case .relocalizing: return .limited(.relocalising)
            @unknown default: return .limited(.unknown)
            }
        @unknown default:
            return .limited(.unknown)
        }
    }

    /// `ARError` → the app's single error vocabulary.
    public static func scanError(from error: any Error) -> ScanError {
        guard let arError = error as? ARError else {
            if error is CancellationError { return .cancelled }
            return .unknown(error.localizedDescription)
        }
        switch arError.code {
        case .unsupportedConfiguration, .invalidConfiguration:
            return .invalidConfiguration
        case .cameraUnauthorized, .microphoneUnauthorized, .locationUnauthorized:
            return .invalidConfiguration
        case .sensorUnavailable, .sensorFailed, .worldTrackingFailed:
            return .trackingLost
        case .insufficientFeatures:
            return .trackingLost
        default:
            return .unknown(arError.localizedDescription)
        }
    }
}

#endif
