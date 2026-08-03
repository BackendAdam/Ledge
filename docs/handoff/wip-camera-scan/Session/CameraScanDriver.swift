import Foundation
import simd

// MARK: - The session, without ARKit

/// Everything the camera scan does between "start" and one terminal event.
///
/// The driver contains no ARKit type and reads no clock. Time arrives with the
/// poses (ARKit's own monotonic timestamps) and through `tick(at:)`, which makes
/// the whole session deterministic and replayable from a synthetic trajectory —
/// the same discipline that lets `CapturedRoomConverter` be tested without
/// LiDAR. `CameraRoomScanner` is the thin adapter that fills it from a live
/// `ARSession`; it has no arithmetic in it.
///
/// Responsibilities, in the order they matter:
///
/// 1. **Terminate exactly once.** Every path — stop, cancel, tracking loss,
///    thermal, duration, nothing captured — ends in a single `.finished` or
///    `.failed`, after which the stream is closed and further calls are no-ops.
/// 2. **Never destroy the scan.** Thermal and duration limits *finalise*, they
///    do not fail. Tracking loss gets 15 seconds of grace first.
/// 3. **Claim only what was measured.** The rung ladder runs on measurements the
///    driver takes itself — path length, keyframes, loop-closure residual — not
///    on the reconstruction's own opinion of itself.
@MainActor
public final class CameraScanDriver {

    // MARK: Configuration

    public struct Configuration: Sendable {
        public var roomName: String = "Room"
        public var roomKind: RoomKind = .other
        public var building: BuildingContext = BuildingContext()
        public var gates = CameraScanGates()
        public var governor = ThermalGovernor()
        public var converterOptions = CapturedRoomConverter.Options.default
        /// Hz at which `.progress` is published. Faster makes the ring shimmer.
        public var progressHz: Double = 8
        /// Seconds before "Done scanning" can light up at all.
        public var minimumUsefulDuration: TimeInterval = 20

        public init() {}
    }

    public enum Phase: Hashable, Sendable { case idle, running, terminated }

    // MARK: State

    public private(set) var phase: Phase = .idle
    public private(set) var telemetry = CameraScanTelemetry()
    public private(set) var rung: CameraScanRung = .guidedEntry

    private let coveragePort: any CameraScanCoveragePort
    private let shellPort: any CameraScanShellPort
    private let objectPort: any CameraScanObjectPort
    private let emit: (ScanEvent) -> Void
    private var configuration: Configuration
    private let ladder: DegradationLadder

    /// WP-4's `CoverageCoach` plugs in here. Until it does, the built-in rules
    /// keep the screen from ever going silent.
    public var coach: ((CameraScanMotion, CameraScanCoverageReading, Bool, TimeInterval) -> ScanCoaching?)?
    private var rules = CameraScanCoachRules()

    private var trajectory = TrajectoryTracker()
    private var keyframes = KeyframeSelector()
    private var tracking = TrackingMonitor()

    private var startedAt: TimeInterval = 0
    private var lastTime: TimeInterval = 0
    private var lastCoverageIngest: TimeInterval = -.infinity
    private var lastVision: TimeInterval = -.infinity
    private var lastGeometry: TimeInterval = -.infinity
    private var lastProgress: TimeInterval = -.infinity
    private var thermal: ProcessInfo.ThermalState = .nominal
    private var rates = ThermalGovernor.nominalRates
    private var lastWarning: String?

    private var cachedShell = CameraScanShellSnapshot()
    private var cachedObjects = CameraScanObjectSnapshot()

    public init(
        coverage: any CameraScanCoveragePort = NullCoveragePort(),
        shell: any CameraScanShellPort = NullShellPort(),
        objects: any CameraScanObjectPort = NullObjectPort(),
        configuration: Configuration = Configuration(),
        emit: @escaping (ScanEvent) -> Void
    ) {
        self.coveragePort = coverage
        self.shellPort = shell
        self.objectPort = objects
        self.configuration = configuration
        self.ladder = DegradationLadder(gates: configuration.gates)
        self.emit = emit
    }

    public var isScanning: Bool { phase == .running }
    /// The rates the adapter should sample at right now. Read by the ARKit
    /// adapter so a hot device stops *copying pixel buffers*, which is where
    /// the cost actually is, rather than copying them and dropping them here.
    public var currentRates: ThermalGovernor.Rates { rates }
    public var elapsed: TimeInterval { max(0, lastTime - startedAt) }
    public var motion: CameraScanMotion { trajectory.motion }
    public var coverage: CameraScanCoverageReading { coveragePort.reading() }

    /// Room metadata, settable up to the moment the scan finishes exactly as
    /// `RoomPlanScanner` allows.
    public func configure(name: String, kind: RoomKind, building: BuildingContext) {
        configuration.roomName = name
        configuration.roomKind = kind
        configuration.building = building
    }

    // MARK: Lifecycle

    public func start(at now: TimeInterval) {
        guard phase == .idle else { return }
        phase = .running
        startedAt = now
        lastTime = now
        trajectory.reset()
        keyframes.reset()
        tracking.reset()
        rules = CameraScanCoachRules()
        coveragePort.reset()
        shellPort.reset()
        objectPort.reset()
        cachedShell = CameraScanShellSnapshot()
        cachedObjects = CameraScanObjectSnapshot()
        telemetry = CameraScanTelemetry()
        rung = .guidedEntry
        emit(.started)
        emit(.coaching(CameraScanCoaching.started))
    }

    /// The user tapped "Done scanning".
    public func stop(at now: TimeInterval) {
        guard phase == .running else { return }
        lastTime = max(lastTime, now)
        finalise(autoFinished: false)
    }

    /// The user backed out.
    public func cancel(at now: TimeInterval) {
        guard phase == .running else { return }
        lastTime = max(lastTime, now)
        terminate(.failed(.cancelled))
    }

    /// A failure the adapter saw and we could not.
    public func fail(_ error: ScanError, at now: TimeInterval) {
        guard phase == .running else { return }
        lastTime = max(lastTime, now)
        terminate(.failed(error))
    }

    // MARK: Input

    /// One pose, at up to the pose rate the governor allows.
    public func ingest(pose: CameraScanPose) {
        guard phase == .running else { return }
        lastTime = max(lastTime, pose.timestamp)

        // Everything before tracking is `.normal` is discarded, not
        // down-weighted: a pre-convergence pose is not a noisy measurement of
        // the room, it is a measurement of a different coordinate frame.
        guard tracking.acceptsGeometry, pose.trackingQuality >= 1.0 else {
            telemetry.discardedPoseCount += 1
            return
        }

        if let correction = trajectory.ingest(pose) {
            // ARKit snapped the world. Tell everything that accumulated
            // geometry, because what they hold may have moved.
            coveragePort.noteCorrection(correction)
            shellPort.invalidate(afterCorrection: correction)
            objectPort.invalidate(afterCorrection: correction)
        }
        keyframes.offer(pose)

        if pose.timestamp - lastCoverageIngest >= 1.0 / max(rates.poseHz, 1) {
            lastCoverageIngest = pose.timestamp
            coveragePort.ingest(pose: pose)
        }

        publishIfDue(at: pose.timestamp)
    }

    /// A frame with pixels, at the governor's analysis rate. The driver enforces
    /// the rate so a hot device cannot be starved by an adapter that forgot to.
    public func ingest(frame: CameraScanFrame) {
        guard phase == .running, tracking.acceptsGeometry else { return }
        let now = frame.pose.timestamp
        guard now - lastVision >= 1.0 / max(rates.visionHz, 0.5) else { return }
        lastVision = now

        objectPort.ingest(frame: frame, floor: cachedShell.floors.first)
        if rates.keepsCrops {
            for crop in objectPort.takeNewCrops() {
                emit(.capturedFrame(objectID: crop.objectID, jpeg: crop.jpeg))
            }
        }
    }

    public func ingest(planes: [CameraScanPlane], pose: CameraScanPose?, at now: TimeInterval) {
        guard phase == .running, !planes.isEmpty else { return }
        lastTime = max(lastTime, now)
        guard tracking.acceptsGeometry else { return }
        shellPort.ingest(planes: planes, pose: pose)
        coveragePort.ingest(planes: planes)
    }

    /// ARKit merges planes by **removing** one anchor and extending the other.
    /// A UUID-keyed evidence list that ignores removal accumulates ghost walls,
    /// so this is not optional plumbing.
    public func remove(planeIDs: [UUID], at now: TimeInterval) {
        guard phase == .running, !planeIDs.isEmpty else { return }
        lastTime = max(lastTime, now)
        shellPort.remove(planeIDs: planeIDs)
    }

    public func update(tracking state: TrackingMonitor.State, at now: TimeInterval) {
        guard phase == .running else { return }
        lastTime = max(lastTime, now)
        switch tracking.update(state, at: now) {
        case .none:
            break
        case .coaching(let coaching):
            if let shown = rules.force(coaching, at: now) { emit(.coaching(shown)) }
        case .recovered(let coaching):
            if let shown = rules.force(coaching, at: now) { emit(.coaching(shown)) }
        case .fail(let error):
            terminate(.failed(error))
        }
    }

    public func update(thermal state: ProcessInfo.ThermalState, at now: TimeInterval) {
        guard phase == .running else { return }
        lastTime = max(lastTime, now)
        thermal = state
        telemetry.peakThermalState = max(telemetry.peakThermalState, state.rawValue)
        rates = configuration.governor.rates(thermal: state, elapsed: elapsed)
    }

    /// The session's heartbeat: the only place time can pass without a pose, and
    /// therefore the only place tracking loss and the duration limit can fire.
    public func tick(at now: TimeInterval) {
        guard phase == .running else { return }
        lastTime = max(lastTime, now)

        if case .fail(let error) = tracking.tick(at: now) {
            terminate(.failed(error))
            return
        }

        rates = configuration.governor.rates(thermal: thermal, elapsed: elapsed)
        switch configuration.governor.action(thermal: thermal, elapsed: elapsed) {
        case .none:
            break
        case .warn(let message):
            if message != lastWarning {
                lastWarning = message
                emit(.coaching(ScanCoaching(
                    headline: message, symbolName: "thermometer.medium", tone: .attention)))
            }
        case .autoFinish:
            // Never destroy the scan. Auto-finish routes to S-10 with whatever
            // exists, exactly as if the user had pressed Done.
            telemetry.didAutoFinish = true
            finalise(autoFinished: true)
            return
        }

        publishIfDue(at: now)
    }

    // MARK: Publishing

    private func publishIfDue(at now: TimeInterval) {
        if now - lastGeometry >= 1.0 / max(rates.geometryHz, 0.5) {
            lastGeometry = now
            cachedShell = shellPort.snapshot()
            cachedObjects = objectPort.snapshot()
            let raw = rawRoom(shell: cachedShell, objects: cachedObjects)
            if !raw.isEmpty {
                let converted = CapturedRoomConverter.convert(
                    raw,
                    name: configuration.roomName,
                    kind: configuration.roomKind,
                    building: configuration.building,
                    options: configuration.converterOptions)
                emit(.geometry(converted.room))
            }
        }

        guard now - lastProgress >= 1.0 / max(configuration.progressHz, 1) else { return }
        lastProgress = now

        let sufficiency = self.sufficiency()
        let assessment = ladder.assess(sufficiency)
        rung = assessment.rung

        var progress = ScanCoach.progress(
            walls: cachedShell.walls.count,
            completeWalls: cachedShell.completeWallCount,
            floors: cachedShell.floors.count,
            openings: cachedShell.openingCount,
            objects: cachedObjects.objects.count,
            elapsed: elapsed)
        // The camera path's readiness is a coverage question, not a count
        // question: three walls found by standing still is not a scan.
        progress.isReadyToFinish = assessment.rung <= .planOnly
            && elapsed >= configuration.minimumUsefulDuration
            && (cachedShell.walls.count >= 3 || cachedObjects.objects.count >= 1)
        emit(.progress(progress))

        let coaching: ScanCoaching?
        if let coach {
            coaching = coach(trajectory.motion, sufficiency.coverage, trajectory.didCloseLoop, now)
                .flatMap { rules.force($0, at: now) }
        } else {
            coaching = rules.update(
                motion: trajectory.motion,
                coverage: sufficiency.coverage,
                didCloseLoop: trajectory.didCloseLoop,
                at: now)
        }
        if let coaching { emit(.coaching(coaching)) }
    }

    // MARK: Measurement

    public func sufficiency() -> CameraScanSufficiency {
        CameraScanSufficiency(
            coverage: coveragePort.reading(),
            pathLength: trajectory.pathLength,
            keyframeCount: keyframes.count,
            elapsed: elapsed,
            didCloseLoop: trajectory.didCloseLoop,
            loopClosureResidual: trajectory.loopClosureResidual,
            wallCount: cachedShell.walls.count,
            inferredWallCount: cachedShell.inferredWallCount,
            doorCount: cachedShell.doors.count,
            objectCount: cachedObjects.objects.count,
            measuredDoorWidth: cachedShell.doors.map { Double($0.dimensions.x) }.max(),
            measuredCeilingHeight: measuredCeilingHeight(cachedShell))
    }

    private func measuredCeilingHeight(_ shell: CameraScanShellSnapshot) -> Double? {
        if let ceiling = shell.ceilingHeight { return Double(ceiling) }
        guard let tallest = shell.walls.map({ $0.dimensions.y }).max(), tallest > 0.1 else {
            return nil
        }
        return Double(tallest)
    }

    private func rawRoom(
        shell: CameraScanShellSnapshot, objects: CameraScanObjectSnapshot
    ) -> RawCapturedRoom {
        RawCapturedRoom(
            walls: shell.walls,
            doors: shell.doors,
            windows: shell.windows,
            openings: shell.openings,
            floors: shell.floors,
            objects: objects.objects)
    }

    // MARK: Finishing

    private func finalise(autoFinished: Bool) {
        guard phase == .running else { return }

        cachedShell = shellPort.snapshot()
        cachedObjects = objectPort.snapshot()
        let raw = rawRoom(shell: cachedShell, objects: cachedObjects)

        let sufficiency = self.sufficiency()
        let assessment = ladder.assess(sufficiency)
        rung = assessment.rung

        let converted = CapturedRoomConverter.convert(
            raw,
            name: configuration.roomName,
            kind: configuration.roomKind,
            building: configuration.building,
            options: configuration.converterOptions)

        var quality = converted.quality
        quality.droppedObjectCount += cachedObjects.discardedTrackCount

        // A missed door is an egress false negative, which is the worst error
        // this app can make: it is the difference between "your exit is clear"
        // and a claim we never had the evidence for. It fails loudly, on the
        // existing `.roomShape` check — no new `Issue` case, because the S-10
        // checklist is asserted to be exactly four checks covering
        // `Issue.allCases` (`Tests/ScanScreenTests.swift:99`).
        if cachedShell.doors.isEmpty && !quality.issues.contains(.roomShape) {
            quality.issues.append(.roomShape)
        }
        if assessment.rung >= .planOnly && !quality.issues.contains(.confidence) {
            quality.issues.append(.confidence)
        }

        telemetry = makeTelemetry(sufficiency: sufficiency, assessment: assessment, quality: quality)

        guard quality.isUsable else {
            terminate(.failed(.nothingCaptured))
            return
        }

        // No re-keying problem here, unlike the RoomPlan path: our identifiers
        // are ours and nothing regenerates them behind our back, so the
        // converter's own source map is exact.
        var crops: [UUID: Data] = [:]
        for (source, jpeg) in cachedObjects.crops {
            if let objectID = converted.objectIDsBySource[source] { crops[objectID] = jpeg }
        }

        terminate(.finished(ScanResult(
            room: converted.room,
            quality: quality,
            crops: crops,
            sourceIdentifiers: converted.sourceIdentifiers,
            elapsed: elapsed)))
    }

    private func makeTelemetry(
        sufficiency: CameraScanSufficiency,
        assessment: DegradationLadder.Assessment,
        quality: ScanQualityReport
    ) -> CameraScanTelemetry {
        var t = telemetry
        t.pathLength = trajectory.pathLength
        t.poseCount = trajectory.poseCount
        t.discardedPoseCount = max(t.discardedPoseCount, trajectory.discardedPoseCount)
        t.keyframeCount = keyframes.count
        t.didCloseLoop = trajectory.didCloseLoop
        t.loopClosureResidual = trajectory.loopClosureResidual
        t.largestCorrection = trajectory.largestCorrection
        t.correctionCount = trajectory.correctionCount
        t.relocalisationCount = tracking.relocalisationCount
        t.interruptionCount = tracking.interruptionCount
        t.elapsed = elapsed
        t.perimeterSeen = sufficiency.coverage.perimeterSeen
        t.perimeterTriangulated = sufficiency.coverage.perimeterTriangulated
        t.interiorCoverage = sufficiency.coverage.interior
        t.highBandCoverage = sufficiency.coverage.highBand
        t.lowBandCoverage = sufficiency.coverage.lowBand
        t.wallCount = quality.wallCount
        t.inferredWallCount = sufficiency.inferredWallCount
        t.openingCount = quality.openingCount
        t.doorCount = sufficiency.doorCount
        t.objectCount = quality.objectCount
        t.approximateDepthObjectCount = cachedObjects.approximateDepthIDs.count
        t.droppedObjectCount = quality.droppedObjectCount
        t.measuredDoorWidth = sufficiency.measuredDoorWidth
        t.measuredCeilingHeight = sufficiency.measuredCeilingHeight
        t.scaleIsSuspect = assessment.scaleIsSuspect
        t.rung = assessment.rung
        t.reasons = assessment.reasons
        t.disclosure = DegradationLadder.disclosure(
            rung: assessment.rung, sufficiency: sufficiency, reasons: assessment.reasons)
        return t
    }

    private func terminate(_ event: ScanEvent) {
        guard phase == .running else { return }
        phase = .terminated
        emit(event)
    }
}
