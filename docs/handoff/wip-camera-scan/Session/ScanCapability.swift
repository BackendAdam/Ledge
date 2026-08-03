import Foundation

#if canImport(ARKit)
import ARKit
#endif
#if canImport(RoomPlan)
import RoomPlan
#endif

// MARK: - What this device can actually do

/// The scanning capabilities of the device this code is running on.
///
/// **SDK checks only, never a device allow-list.** "iPhone 12 Pro and later Pro
/// models" is the sort of list that is wrong the week a new phone ships and
/// silently wrong for a year afterwards; `RoomCaptureSession.isSupported` and
/// `ARWorldTrackingConfiguration.isSupported` are maintained by the people who
/// build the phones.
///
/// The genuinely surprising fact this type exists to encode: **plane detection
/// and plane classification are not LiDAR-gated.** Classification is gated on an
/// A12 GPU. So a base iPhone 16 hands us `.wall .floor .ceiling .window .door`
/// labels, in metres, gravity-aligned, from vision alone — which is almost the
/// whole `RoomSurface.Kind` vocabulary for free (CAMERA-SCAN §1).
public struct ScanCapability: Hashable, Sendable {

    /// Which scanner the app should run.
    public enum Path: String, Hashable, Sendable {
        /// LiDAR present: RoomPlan, unchanged, 1–3 cm.
        case roomPlan
        /// No LiDAR, but ARKit world tracking: the camera-only path.
        case camera
        /// Neither. Guided manual entry (rung 4) is the honest offer.
        case manual
        /// The Simulator, previews and the demo room (rung 5).
        case demo
    }

    /// `RoomCaptureSession.isSupported` — LiDAR **and** OS **and** not the
    /// Simulator, in one call.
    public var supportsRoomPlan: Bool
    /// `ARWorldTrackingConfiguration.isSupported`. Metric, gravity-aligned VIO.
    public var supportsWorldTracking: Bool
    /// `ARPlaneAnchor.isClassificationSupported`. A12 GPU, not LiDAR.
    public var supportsPlaneClassification: Bool
    /// `.smoothedSceneDepth` — LiDAR. Used opportunistically when present.
    public var supportsSceneDepth: Bool
    /// `.meshWithClassification` — LiDAR. Likewise opportunistic.
    public var supportsSceneReconstruction: Bool
    public var isSimulator: Bool

    public init(
        supportsRoomPlan: Bool = false,
        supportsWorldTracking: Bool = false,
        supportsPlaneClassification: Bool = false,
        supportsSceneDepth: Bool = false,
        supportsSceneReconstruction: Bool = false,
        isSimulator: Bool = false
    ) {
        self.supportsRoomPlan = supportsRoomPlan
        self.supportsWorldTracking = supportsWorldTracking
        self.supportsPlaneClassification = supportsPlaneClassification
        self.supportsSceneDepth = supportsSceneDepth
        self.supportsSceneReconstruction = supportsSceneReconstruction
        self.isSimulator = isSimulator
    }

    /// Whether the camera-only scanner can run here at all.
    ///
    /// Note what is **not** required: LiDAR, plane classification, scene depth.
    /// Classification only decides how much of the labelling we get for free;
    /// without it the shell builder falls back to the normal's verticality,
    /// which is a worse day, not a broken one.
    public var supportsCameraOnlyScan: Bool {
        supportsWorldTracking && !isSimulator
    }

    /// The scanner to run. RoomPlan wins wherever it exists — this feature is
    /// additive to the LiDAR path, never a replacement for it.
    public var recommendedPath: Path {
        if isSimulator { return .demo }
        if supportsRoomPlan { return .roomPlan }
        if supportsCameraOnlyScan { return .camera }
        return .manual
    }

    /// One sentence for the report's methods note and the S-08 copy.
    public var summary: String {
        switch recommendedPath {
        case .roomPlan:
            return "This iPhone has a LiDAR scanner, so measurements come from it directly."
        case .camera:
            return "This iPhone measures the room with its camera and motion sensors."
        case .manual:
            return "This iPhone can't track the room, so sizes are entered by hand."
        case .demo:
            return "Running in the Simulator — the demo room stands in for a scan."
        }
    }

    // MARK: The probe

    public static var current: ScanCapability { probe() }

    static func probe() -> ScanCapability {
        #if targetEnvironment(simulator)
        return ScanCapability(isSimulator: true)
        #else
        var capability = ScanCapability()

        #if canImport(RoomPlan)
        capability.supportsRoomPlan = RoomCaptureSession.isSupported
        #endif

        #if canImport(ARKit)
        capability.supportsWorldTracking = ARWorldTrackingConfiguration.isSupported
        capability.supportsPlaneClassification = ARPlaneAnchor.isClassificationSupported
        capability.supportsSceneDepth =
            ARWorldTrackingConfiguration.supportsFrameSemantics(.smoothedSceneDepth)
        capability.supportsSceneReconstruction =
            ARWorldTrackingConfiguration.supportsSceneReconstruction(.meshWithClassification)
        #endif

        return capability
        #endif
    }
}

// MARK: - Choosing a scanner

/// The camera-aware replacement for `makeRoomScanner`.
///
/// `makeRoomScanner` currently sends every non-LiDAR device to `ReplayScanner`,
/// i.e. to the demo room — a dead end for the majority of iPhones. This routes
/// on measured capability instead:
///
/// ```
/// Simulator                              → ReplayScanner   (until WP-9's SyntheticCameraScanner lands)
/// RoomCaptureSession.isSupported         → RoomPlanScanner (unchanged)
/// ARWorldTrackingConfiguration.isSupported → CameraRoomScanner
/// otherwise                              → ReplayScanner   (and S-08 offers guided entry)
/// ```
///
/// **Integration note.** WP-6 owns the one-line change to
/// `Features/Scan/RoomScanner.swift` that makes `makeRoomScanner` call this;
/// that file belongs to another package's working set right now, so the call is
/// left to the integration commit. Nothing else in the app changes: the scanner
/// this returns conforms to `RoomScanning`, so S-09/S-10/S-11 drive it unaltered.
@MainActor
public func makeCapabilityAwareRoomScanner(
    capability: ScanCapability = .current,
    replaying room: ScannedRoom = RoomFixtures.dangerousBedroom,
    duration: TimeInterval = 20
) -> any RoomScanning {
    switch capability.recommendedPath {
    case .roomPlan:
        // `makeRoomScanner` already picks RoomPlan when it is supported, and
        // keeps its Simulator and belt-and-braces guards.
        return makeRoomScanner(replaying: room, duration: duration)
    case .camera:
        #if canImport(ARKit) && !targetEnvironment(simulator)
        return CameraRoomScanner()
        #else
        return ReplayScanner(room: room, duration: duration)
        #endif
    case .manual, .demo:
        return ReplayScanner(room: room, duration: duration)
    }
}
