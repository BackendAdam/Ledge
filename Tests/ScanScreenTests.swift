import XCTest
import simd
@testable import Ledge

/// S-09 (live capture), S-10 (review and quality gate) and S-11 (processing).
///
/// Everything here runs without a window server and without a camera: the
/// capture is driven by `ReplayScanner`, the drawing is a pure projection, the
/// copy is pure functions, and the processing pipeline runs against the
/// fixture-backed preview environment in a throwaway directory.
@MainActor
final class ScanScreenTests: XCTestCase {

    // MARK: - Helpers

    /// A preview environment whose replay scanner finishes in a fraction of a
    /// second, so a whole capture is a fast test rather than a slow one.
    private func makeEnvironment(online: Bool = true) -> LedgeEnvironment {
        var env = LedgeEnvironment.makePreview(online: online, seedsFixtures: false)
        env.scannerFactory = { room in
            ReplayScanner(room: room, duration: 0.2, emitsCrops: false)
        }
        return env
    }

    private func waitUntil(
        _ description: String,
        timeout: TimeInterval = 20,
        _ condition: @MainActor () -> Bool
    ) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() > deadline {
                XCTFail("Timed out waiting for \(description)")
                return
            }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
    }

    // MARK: - Copy

    func testInventoryReadsAsASentence() {
        let quality = ScanQualityReport(
            wallCount: 4, floorCount: 1, openingCount: 1, objectCount: 14)
        XCTAssertEqual(ScanFlowCopy.inventory(quality), "14 objects, 4 walls and 1 door or window")
    }

    /// Singulars matter: "1 objects, 1 walls" is the tell that nobody read the
    /// screen out loud.
    func testInventorySingularises() {
        let quality = ScanQualityReport(
            wallCount: 1, floorCount: 1, openingCount: 1, objectCount: 1)
        XCTAssertEqual(ScanFlowCopy.inventory(quality), "1 object, 1 wall and 1 door or window")
    }

    /// Zero doors is not a fact worth stating.
    func testInventoryOmitsOpeningsWhenThereAreNone() {
        let quality = ScanQualityReport(
            wallCount: 4, floorCount: 1, openingCount: 0, objectCount: 9)
        XCTAssertEqual(ScanFlowCopy.inventory(quality), "9 objects and 4 walls")
    }

    func testInventoryFromARoomMatchesItsGeometry() {
        let room = RoomFixtures.dangerousBedroom
        let text = ScanFlowCopy.inventory(room)
        XCTAssertTrue(text.contains("\(room.objects.count) objects"), text)
    }

    func testElapsedIsMinutesAndSeconds() {
        XCTAssertEqual(ScanFlowCopy.elapsed(0), "0:00")
        XCTAssertEqual(ScanFlowCopy.elapsed(9), "0:09")
        XCTAssertEqual(ScanFlowCopy.elapsed(134), "2:14")
        XCTAssertEqual(ScanFlowCopy.elapsed(-4), "0:00")
    }

    /// The caption under a disabled "Done scanning" must disappear the instant
    /// the button becomes usable, or it reads as a permanent scolding.
    func testDoneRequirementDisappearsOnceTheScanIsUsable() {
        let notReady = ScanCoach.progress(
            walls: 1, completeWalls: 0, floors: 0, openings: 0, objects: 0, elapsed: 10)
        XCTAssertNotNil(ScanFlowCopy.doneRequirement(notReady))

        let ready = ScanCoach.progress(
            walls: 3, completeWalls: 3, floors: 1, openings: 1, objects: 2, elapsed: 60)
        XCTAssertNil(ScanFlowCopy.doneRequirement(ready))
    }

    func testFloorAreaIsSilentWhenTheFloorWasNeverClosed() {
        XCTAssertNil(ScanFlowCopy.floorArea(0, units: .metric))
        XCTAssertEqual(ScanFlowCopy.floorArea(12.4, units: .metric), "about 12 m² of floor")
        XCTAssertEqual(ScanFlowCopy.floorArea(12.4, units: .imperial), "about 133 sq ft of floor")
    }

    // MARK: - S-10 quality checks

    /// Four checks, always, whatever the report says — a checklist that grows
    /// and shrinks tells the user nothing about what was measured.
    func testChecklistAlwaysHasTheFourSpecChecks() {
        for issues in [[], [ScanQualityReport.Issue.roomShape],
                       ScanQualityReport.Issue.allCases] {
            let quality = ScanQualityReport(objectCount: 3, issues: issues)
            let checks = ScanQualityCheck.checks(for: quality)
            XCTAssertEqual(checks.count, 4)
            XCTAssertEqual(Set(checks.map(\.issue)), Set(ScanQualityReport.Issue.allCases))
        }
    }

    func testChecklistPassesExactlyTheIssuesThatAreAbsent() {
        let quality = ScanQualityReport(
            wallCount: 3, floorCount: 1, objectCount: 4,
            completeWallFraction: 0.5, highConfidenceFraction: 0.5,
            issues: [.wallCompleteness, .confidence])
        let checks = ScanQualityCheck.checks(for: quality)
        let failed = Set(checks.filter { !$0.passed }.map(\.issue))
        XCTAssertEqual(failed, [.wallCompleteness, .confidence])
        for check in checks where !check.passed {
            XCTAssertEqual(check.detail, check.issue.message)
        }
        for check in checks where check.passed {
            XCTAssertFalse(check.detail.isEmpty, "A passing check still says what it found")
        }
    }

    /// Deleting the last spurious object must reopen the "no furniture" check;
    /// adding one must close it again.
    func testAdjustedQualityTracksObjectEdits() {
        let original = ScanQualityReport(
            wallCount: 4, floorCount: 1, objectCount: 1,
            completeWallFraction: 0.5, issues: [.wallCompleteness])

        let emptied = ScanReviewView.adjusted(original, objectCount: 0)
        XCTAssertTrue(emptied.issues.contains(.noObjects))
        XCTAssertTrue(emptied.issues.contains(.wallCompleteness))
        XCTAssertEqual(emptied.objectCount, 0)

        let refilled = ScanReviewView.adjusted(emptied, objectCount: 2)
        XCTAssertFalse(refilled.issues.contains(.noObjects))
        XCTAssertTrue(refilled.issues.contains(.wallCompleteness))
    }

    /// Adding a wardrobe by hand must not launder a badly scanned room into a
    /// well scanned one.
    func testAdjustedQualityNeverClearsCaptureIssues() {
        let bad = ScanQualityReport(
            wallCount: 2, floorCount: 0, objectCount: 0,
            issues: [.roomShape, .wallCompleteness, .confidence, .noObjects])
        let edited = ScanReviewView.adjusted(bad, objectCount: 3)
        XCTAssertEqual(Set(edited.issues), [.roomShape, .wallCompleteness, .confidence])
        XCTAssertFalse(edited.passes)
    }

    // MARK: - Adding a missed object

    func testAddedObjectIsPlacedInTheRoomAndPricedByTheCatalogue() {
        let room = RoomFixtures.dangerousBedroom
        let bounds = IsometricRoomGeometry.bounds(of: room)

        for type in ScanObjectFactory.offered {
            let object = ScanObjectFactory.make(type, in: room)
            XCTAssertEqual(object.type, type)
            XCTAssertEqual(object.provenance.source, .user)

            // Inside the room it was added to, standing on the floor.
            XCTAssertGreaterThanOrEqual(object.placement.centre.x, bounds.min.x - 0.01)
            XCTAssertLessThanOrEqual(object.placement.centre.x, bounds.max.x + 0.01)
            XCTAssertEqual(Double(object.placement.centre.y),
                           Double(bounds.min.y + object.extents.height / 2), accuracy: 0.01)

            // And a mass the physics will accept.
            XCTAssertTrue(type.massRange.contains(object.mass),
                          "\(type) mass \(object.mass) outside \(type.massRange)")
        }
    }

    // MARK: - The drawing

    /// The framing is measured from the projected corners, so every corner of
    /// every room lands inside the frame at every rotation. This is the bug that
    /// clips a long thin corridor.
    func testEveryRoomCornerProjectsInsideTheFrame() {
        let size = CGSize(width: 320, height: 200)
        let padding: CGFloat = 8
        for room in RoomFixtures.all {
            let bounds = IsometricRoomGeometry.bounds(of: room)
            for azimuth in stride(from: 0.0, to: 6.2, by: 0.7) {
                let projection = IsometricRoomProjection(
                    bounds: bounds, size: size, padding: padding, azimuth: azimuth)
                for xs in [bounds.min.x, bounds.max.x] {
                    for ys in [bounds.min.y, bounds.max.y] {
                        for zs in [bounds.min.z, bounds.max.z] {
                            let point = projection.point(SIMD3(xs, ys, zs))
                            XCTAssertGreaterThanOrEqual(point.x, -0.5)
                            XCTAssertLessThanOrEqual(point.x, size.width + 0.5)
                            XCTAssertGreaterThanOrEqual(point.y, -0.5)
                            XCTAssertLessThanOrEqual(point.y, size.height + 0.5)
                        }
                    }
                }
            }
        }
    }

    /// Painter's algorithm only works if "nearer" is a total order. A point
    /// further along +x and +z must always sort later.
    func testDepthIncreasesTowardsTheViewer() {
        let bounds = IsometricRoomGeometry.bounds(of: RoomFixtures.dangerousBedroom)
        let projection = IsometricRoomProjection(
            bounds: bounds, size: CGSize(width: 200, height: 200))
        let far = SIMD3<Float>(-1, 0, -1)
        let near = SIMD3<Float>(1, 0, 1)
        XCTAssertLessThan(projection.depth(far), projection.depth(near))
    }

    func testProjectionIsDeterministic() {
        let bounds = IsometricRoomGeometry.bounds(of: RoomFixtures.kitchen)
        let size = CGSize(width: 200, height: 140)
        let a = IsometricRoomProjection(bounds: bounds, size: size, azimuth: 0.3)
        let b = IsometricRoomProjection(bounds: bounds, size: size, azimuth: 0.3)
        XCTAssertEqual(a, b)
        XCTAssertEqual(a.point(SIMD3(0, 1, 0)), b.point(SIMD3(0, 1, 0)))
    }

    /// A scan with nothing in it yet is an ordinary state, not a divide by zero.
    func testBoundsFallBackToAPlausibleRoom() {
        let empty = IsometricRoomGeometry.bounds(of: nil)
        XCTAssertLessThan(empty.min.x, empty.max.x)
        XCTAssertLessThan(empty.min.y, empty.max.y)

        var bare = RoomFixtures.dangerousBedroom
        bare.surfaces = []
        bare.objects = []
        let bareBounds = IsometricRoomGeometry.bounds(of: bare)
        XCTAssertLessThan(bareBounds.min.x, bareBounds.max.x)
    }

    func testBoundsContainEveryObject() {
        let room = RoomFixtures.dangerousBedroom
        let bounds = IsometricRoomGeometry.bounds(of: room)
        for object in room.objects {
            XCTAssertGreaterThanOrEqual(object.placement.centre.x, bounds.min.x)
            XCTAssertLessThanOrEqual(object.placement.centre.x, bounds.max.x)
            XCTAssertGreaterThanOrEqual(object.placement.centre.z, bounds.min.z)
            XCTAssertLessThanOrEqual(object.placement.centre.z, bounds.max.z)
        }
    }

    /// The drawing is not decoration: VoiceOver has to be told what is in it.
    func testDrawingDescribesItselfForVoiceOver() {
        XCTAssertEqual(IsometricRoomFigure.describe(nil), "Nothing captured yet")
        var partial = RoomFixtures.dangerousBedroom
        partial.surfaces = partial.surfaces.filter { $0.kind == .wall }
        partial.objects = Array(partial.objects.prefix(1))
        let text = IsometricRoomFigure.describe(partial)
        XCTAssertTrue(text.contains("1 object"), text)
        XCTAssertTrue(text.contains("walls"), text)
    }

    // MARK: - S-09 session

    func testEveryRoomKindHasAReplayFixture() {
        for kind in RoomKind.allCases {
            let fixture = ScanSessionModel.fixture(for: kind)
            XCTAssertFalse(fixture.objects.isEmpty, "\(kind) replays an empty room")
            XCTAssertFalse(fixture.surfaces.isEmpty, "\(kind) replays a room with no walls")
        }
    }

    /// The whole S-09 lifecycle: preparing, scanning, a result on the draft, and
    /// a terminal phase — driven by the same event stream the real scanner emits.
    func testCaptureRunsToAFinishedResult() async {
        let env = makeEnvironment()
        let appState = AppState(env: env)
        appState.beginScan(kind: .bedroom)

        let model = ScanSessionModel()
        var finishedCount = 0
        model.onFinished = { finishedCount += 1 }
        model.start(env: env, appState: appState)
        XCTAssertEqual(model.phase, .preparing)

        await waitUntil("the capture to finish") { model.phase == .finished }
        XCTAssertEqual(finishedCount, 1)
        XCTAssertNotNil(appState.draft?.result)
        XCTAssertGreaterThan(appState.draft?.progress.objectCount ?? 0, 0)
        XCTAssertTrue(appState.draft?.progress.isReadyToFinish ?? false)
        XCTAssertNil(appState.draft?.error)
    }

    /// Backing out mid-capture writes nothing and reports nothing: a cancel is a
    /// decision, not a failure.
    func testCancellingACaptureIsNotAFailure() async {
        let env = makeEnvironment()
        let appState = AppState(env: env)
        appState.beginScan(kind: .livingRoom)

        let model = ScanSessionModel()
        model.start(env: env, appState: appState)
        model.cancel()

        XCTAssertEqual(model.phase, .idle)
        try? await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertNil(appState.draft?.result)
        if case .failed = model.phase { XCTFail("A cancel must never surface as an error") }
    }

    /// Reaching S-09 with no scan in progress is a state, not a crash.
    func testCaptureWithoutADraftFailsCleanly() {
        let env = makeEnvironment()
        let appState = AppState(env: env)
        let model = ScanSessionModel()
        model.start(env: env, appState: appState)
        XCTAssertEqual(model.phase, .failed(.nothingCaptured))
        XCTAssertTrue(model.phase.isTerminal)
    }

    /// Backgrounding mid-scan must be surfaced, because ARKit stopped tracking
    /// while we were away and continuing silently produces a worse room.
    func testBackgroundingMidCaptureRaisesTheInterruption() async {
        let env = makeEnvironment()
        let appState = AppState(env: env)
        appState.beginScan()

        let model = ScanSessionModel()
        model.start(env: env, appState: appState)
        await waitUntil("geometry to start flowing") { model.phase == .scanning }

        model.noteBackgrounded()
        model.noteForegrounded()
        XCTAssertEqual(model.phase, .interrupted)

        model.resume()
        XCTAssertEqual(model.phase, .scanning)
        model.cancel()
    }

    /// A foreground event with no preceding background must not invent an
    /// interruption — that would show the paused card every time the app is
    /// merely re-activated.
    func testForegroundingWithoutBackgroundingChangesNothing() async {
        let env = makeEnvironment()
        let appState = AppState(env: env)
        appState.beginScan()

        let model = ScanSessionModel()
        model.start(env: env, appState: appState)
        model.noteForegrounded()
        XCTAssertNotEqual(model.phase, .interrupted)
        model.cancel()
    }

    // MARK: - S-11 processing

    func testProcessingRunsEveryStepAndSavesTheRoom() async {
        let env = makeEnvironment()
        let appState = AppState(env: env)
        let fixtureRoomID = RoomFixtures.dangerousBedroom.id
        appState.draft = ScanFlowFixture.draft(result: ScanFlowFixture.cleanResult())

        let model = ProcessingModel()
        var savedID: UUID?
        model.onFinished = { savedID = $0 }
        model.run(env: env, appState: appState, reduceMotion: true)

        await waitUntil("processing to finish") { model.isFinished }

        XCTAssertNil(model.failure)
        XCTAssertTrue(model.states.allSatisfy { $0 == .done })
        for step in ProcessingModel.Step.allCases {
            XCTAssertFalse(model.details[step.rawValue].isEmpty,
                           "Step \(step) finished without saying what it found")
        }

        // Every object was revealed, so the drawing filled in completely.
        XCTAssertEqual(model.revealedObjectIDs.count, model.room?.objects.count)

        // A scan is a new room. Replaying a bundled fixture must never
        // overwrite the bundled room in the library.
        XCTAssertNotNil(savedID)
        XCTAssertNotEqual(savedID, fixtureRoomID)

        let stored = try? await env.rooms.load(id: savedID ?? UUID())
        XCTAssertNotNil(stored)
        XCTAssertEqual(stored?.name, "Bedroom")
        XCTAssertNotNil(appState.assessment)
        XCTAssertEqual(appState.assessment?.roomID, savedID)
    }

    /// The physics has to have something to act on. No objects at all is the one
    /// hard failure S-11 is allowed to show.
    func testProcessingFailsHonestlyWithNoObjects() async {
        let env = makeEnvironment()
        let appState = AppState(env: env)
        appState.draft = ScanFlowFixture.draft(result: ScanFlowFixture.emptyResult())

        let model = ProcessingModel()
        model.run(env: env, appState: appState, reduceMotion: true)

        await waitUntil("the failure to surface") { model.failure != nil }
        XCTAssertFalse(model.isFinished)
        XCTAssertNotNil(model.failure)
        XCTAssertFalse(model.failure?.isEmpty ?? true)
    }

    /// Arriving at S-11 with no scan in progress is a state with a way out, not
    /// an empty screen.
    func testProcessingWithoutADraftFailsCleanly() async {
        let env = makeEnvironment()
        let appState = AppState(env: env)

        let model = ProcessingModel()
        model.run(env: env, appState: appState, reduceMotion: true)

        await waitUntil("the failure to surface") { model.failure != nil }
        XCTAssertNotNil(model.failure)
    }

    /// Offline is not an error: the report still builds, and the screen says why
    /// the extra detail is missing.
    func testProcessingOfflineDegradesWithANoteRatherThanAnError() async {
        let env = makeEnvironment(online: false)
        let appState = AppState(env: env)
        appState.draft = ScanFlowFixture.draft(result: ScanFlowFixture.cleanResult())

        let model = ProcessingModel()
        model.run(env: env, appState: appState, reduceMotion: true)

        await waitUntil("processing to finish") { model.isFinished }
        XCTAssertNil(model.failure)
        XCTAssertFalse(model.isCloudRequested)
        XCTAssertEqual(model.cloudNote, "You're offline, so Ledge used its own estimates.")
    }

    /// The skip only exists while there is cloud work to skip, and only after
    /// the twenty seconds SPEC allows it.
    func testSkipIsOnlyOfferedWhileThereIsSomethingToSkip() async {
        let env = makeEnvironment(online: false)
        let appState = AppState(env: env)
        appState.draft = ScanFlowFixture.draft(result: ScanFlowFixture.cleanResult())

        let model = ProcessingModel()
        XCTAssertFalse(model.showsSkip)
        model.run(env: env, appState: appState, reduceMotion: true)
        await waitUntil("processing to finish") { model.isFinished }
        XCTAssertFalse(model.showsSkip)
        XCTAssertFalse(model.showsSlowNotice)
    }

    func testProgressReachesOneOnlyWhenEveryStepIsDone() async {
        let env = makeEnvironment()
        let appState = AppState(env: env)
        appState.draft = ScanFlowFixture.draft(result: ScanFlowFixture.cleanResult())

        let model = ProcessingModel()
        XCTAssertEqual(model.progress, 0)
        model.run(env: env, appState: appState, reduceMotion: true)
        await waitUntil("processing to finish") { model.isFinished }
        XCTAssertEqual(model.progress, 1, accuracy: 0.001)
    }

    func testShakingSummaryNamesTheWorstObject() {
        let room = RoomFixtures.dangerousBedroom
        let assessment = RiskEngine(ensembleSize: 4).assess(room: room, intensity: .viii)
        let summary = ProcessingModel.shakingSummary(assessment, room: room)
        XCTAssertTrue(summary.contains("g at your floor"), summary)
        if let worst = assessment.risksNeedingAction.first,
           let object = room.object(id: worst.objectID) {
            XCTAssertTrue(summary.contains(object.type.displayName), summary)
        }
    }

    // MARK: - Fixtures used by the previews

    func testPreviewFixturesRepresentTheStatesTheyClaim() {
        XCTAssertTrue(ScanFlowFixture.cleanResult().quality.passes)

        let degraded = ScanFlowFixture.degradedResult().quality
        XCTAssertFalse(degraded.passes)
        XCTAssertTrue(degraded.isUsable, "The user must still be able to continue anyway")
        XCTAssertEqual(ScanQualityCheck.checks(for: degraded).filter { !$0.passed }.count, 2)

        let empty = ScanFlowFixture.emptyResult()
        XCTAssertTrue(empty.room.objects.isEmpty)
        XCTAssertTrue(empty.quality.issues.contains(.noObjects))
    }

    /// The draft's own definition of "ready to build a report" has to agree with
    /// what S-10 offers: pass, or fail-but-knowingly-continued.
    func testDraftReadinessMatchesWhatTheGateOffers() {
        var clean = ScanFlowFixture.draft(result: ScanFlowFixture.cleanResult())
        XCTAssertTrue(clean.isReadyToProcess)

        var degraded = ScanFlowFixture.draft(result: ScanFlowFixture.degradedResult())
        XCTAssertFalse(degraded.isReadyToProcess)
        degraded.acceptedDegradedQuality = true
        XCTAssertTrue(degraded.isReadyToProcess)

        clean.result = nil
        XCTAssertFalse(clean.isReadyToProcess)
    }
}
