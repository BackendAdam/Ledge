import XCTest
@testable import Ledge

/// The app shell: the cold-start gate, the navigation graph, the shared screen
/// state and the preview environment.
///
/// Everything here runs without a window server. The gate is a pure function,
/// the router is a value graph, and the preview environment is built in a
/// throwaway directory — which is the whole reason those three are shaped the
/// way they are.
@MainActor
final class ShellTests: XCTestCase {

    // MARK: - S-01, the cold-start gate

    /// The gate must be a total function: every combination of the five inputs
    /// lands somewhere, and the four reachable phases are all reachable.
    func testGateIsTotalOverEveryCombination() {
        var produced: Set<LaunchPhase> = []
        var combinations = 0

        for onboarded in [false, true] {
            for chosen in [false, true] {
                for camera in CameraAuthorization.allCases {
                    for primed in [false, true] {
                        for canScan in [false, true] {
                            combinations += 1
                            let phase = LaunchPhase.gate(
                                hasCompletedOnboarding: onboarded,
                                hasChosenAccount: chosen,
                                camera: camera,
                                hasPrimedCamera: primed,
                                deviceCanScan: canScan)
                            produced.insert(phase)
                            XCTAssertFalse(
                                phase.isResolving,
                                "The gate must never answer with a resolving phase")
                        }
                    }
                }
            }
        }

        XCTAssertEqual(combinations, 2 * 2 * CameraAuthorization.allCases.count * 2 * 2)
        XCTAssertEqual(produced, [.onboarding, .signIn, .permissionPrimer, .ready])
    }

    /// Onboarding comes first and outranks everything: it is what earns the
    /// permission ask, so nothing may be asked before it.
    func testOnboardingOutranksEveryOtherCondition() {
        for chosen in [false, true] {
            for camera in CameraAuthorization.allCases {
                for primed in [false, true] {
                    for canScan in [false, true] {
                        XCTAssertEqual(
                            LaunchPhase.gate(
                                hasCompletedOnboarding: false,
                                hasChosenAccount: chosen,
                                camera: camera,
                                hasPrimedCamera: primed,
                                deviceCanScan: canScan),
                            .onboarding)
                    }
                }
            }
        }
    }

    /// Having *chosen* is what matters, not having an Apple account. A user who
    /// picked "continue without an account" is never asked again.
    func testSignInIsAskedOnlyUntilAChoiceIsMade() {
        for camera in CameraAuthorization.allCases {
            XCTAssertEqual(
                LaunchPhase.gate(
                    hasCompletedOnboarding: true, hasChosenAccount: false,
                    camera: camera, hasPrimedCamera: true, deviceCanScan: true),
                .signIn)
        }

        XCTAssertEqual(
            LaunchPhase.gate(
                hasCompletedOnboarding: true, hasChosenAccount: true,
                camera: .granted, hasPrimedCamera: true, deviceCanScan: true),
            .ready)
    }

    /// Priming is shown exactly once, only when the system prompt can still be
    /// raised, and only on a device that can actually scan.
    func testPermissionPrimerIsShownOnlyWhenItCanDoSomething() {
        func gate(_ camera: CameraAuthorization, primed: Bool, canScan: Bool) -> LaunchPhase {
            LaunchPhase.gate(
                hasCompletedOnboarding: true, hasChosenAccount: true,
                camera: camera, hasPrimedCamera: primed, deviceCanScan: canScan)
        }

        XCTAssertEqual(gate(.undetermined, primed: false, canScan: true), .permissionPrimer)

        // Already primed: the user answered, do not nag.
        XCTAssertEqual(gate(.undetermined, primed: true, canScan: true), .ready)
        // No LiDAR: never ask for a camera we will not use.
        XCTAssertEqual(gate(.undetermined, primed: false, canScan: false), .ready)
        // Already decided at the system level.
        XCTAssertEqual(gate(.granted, primed: false, canScan: true), .ready)
        XCTAssertEqual(gate(.denied, primed: false, canScan: true), .ready)
        XCTAssertEqual(gate(.restricted, primed: false, canScan: true), .ready)
    }

    /// The three real first-run screens, driven through the live services in the
    /// order a new user meets them.
    func testGateWalksAFirstRunUserThroughToTheApp() {
        let env = LedgeEnvironment.makePreview(
            capabilities: .scanCapable,
            camera: .undetermined,
            onboarded: false,
            signedIn: false,
            seedsFixtures: false)
        let router = Router()

        XCTAssertEqual(router.phase, .launching)

        router.advanceLaunch(with: env)
        XCTAssertEqual(router.phase, .onboarding)

        env.settings.hasCompletedOnboarding = true
        router.advanceLaunch(with: env)
        XCTAssertEqual(router.phase, .signIn)

        env.account.continueWithoutAccount()
        router.advanceLaunch(with: env)
        XCTAssertEqual(router.phase, .permissionPrimer)

        env.permissions.markPrimed()
        router.advanceLaunch(with: env)
        XCTAssertEqual(router.phase, .ready)
    }

    /// A returning user on a phone with no LiDAR skips priming entirely and
    /// still reaches the app — S-08 takes over from there.
    func testGateSkipsPrimingOnADeviceThatCannotScan() {
        let env = LedgeEnvironment.makePreview(
            capabilities: .scanIncapable,
            camera: .undetermined,
            onboarded: true,
            signedIn: true,
            seedsFixtures: false)

        XCTAssertEqual(LaunchPhase.gate(for: env), .ready)
    }

    // MARK: - The destination graph

    /// Every case of `Route` appears in `allDestinations`, exactly once, with a
    /// unique machine name and a SPEC screen reference.
    ///
    /// Adding a case to `Route` breaks the exhaustive switches in `Router.swift`
    /// at compile time; this fails until the case is also listed and named here.
    func testRouteDestinationsAreExhaustive() {
        let expected: Set<String> = [
            "scan-setup", "demo-rooms", "capture", "scan-review", "processing",
            "stage", "demo-room", "fix-it-plan", "method", "sources", "privacy", "licences",
        ]

        let names = Route.allDestinations.map(\.name)
        XCTAssertEqual(names.count, expected.count, "one entry per case, no duplicates")
        XCTAssertEqual(Set(names), expected)

        for route in Route.allDestinations {
            XCTAssertFalse(route.name.isEmpty)
            XCTAssertTrue(
                route.specScreen.hasPrefix("S-"),
                "\(route.name) must reference the SPEC §1.2 screen it lands on")
        }
    }

    /// A route either draws its own chrome over a camera or a 3D stage, or it
    /// gets a titled bar. There is no third option, and no untitled bar.
    func testEveryNonImmersiveRouteHasATitle() {
        for route in Route.allDestinations {
            if route.isImmersive {
                XCTAssertTrue(route.title.isEmpty, "\(route.name) draws its own chrome")
            } else {
                XCTAssertFalse(route.title.isEmpty, "\(route.name) needs a bar title")
            }
        }
    }

    func testImmersiveRoutesAreExactlyTheFullDisplayOnes() {
        let immersive = Set(Route.allDestinations.filter(\.isImmersive).map(\.name))
        XCTAssertEqual(immersive, ["capture", "processing", "stage", "demo-room"])
    }

    func testSheetAndCoverRoutesAreExhaustiveAndUniquelyIdentified() {
        let sheetNames = SheetRoute.allSheets.map(\.name)
        XCTAssertEqual(Set(sheetNames), ["profile", "object-detail", "share"])
        XCTAssertEqual(Set(SheetRoute.allSheets.map(\.id)).count, sheetNames.count)
        for sheet in SheetRoute.allSheets {
            XCTAssertFalse(sheet.title.isEmpty)
            XCTAssertTrue(sheet.specScreen.hasPrefix("S-"))
        }

        XCTAssertEqual(Set(CoverRoute.allCovers.map(\.name)), ["permission-primer"])
        XCTAssertEqual(CoverRoute.permissionPrimer.specScreen, "S-05")
    }

    /// Identity is per instance for the routes that carry one, so presenting a
    /// second object detail over the first actually swaps the sheet.
    func testIdentifiedRoutesDistinguishTheirSubjects() {
        let a = UUID(), b = UUID()
        XCTAssertNotEqual(SheetRoute.objectDetail(objectID: a).id,
                          SheetRoute.objectDetail(objectID: b).id)
        XCTAssertEqual(SheetRoute.objectDetail(objectID: a),
                       SheetRoute.objectDetail(objectID: a))
        XCTAssertNotEqual(Route.stage(roomID: a), Route.stage(roomID: b))
    }

    // MARK: - The router

    func testEachTabKeepsItsOwnStack() {
        let router = Router()

        router.push(.method)
        XCTAssertEqual(router.roomsPath, [.method])
        XCTAssertTrue(router.settingsPath.isEmpty)

        router.select(.settings)
        XCTAssertTrue(router.path.isEmpty, "the settings tab starts at its own root")

        router.push(.sources)
        XCTAssertEqual(router.settingsPath, [.sources])

        router.select(.rooms)
        XCTAssertEqual(router.path, [.method], "the rooms tab kept where it was")
    }

    func testReselectingTheActiveTabPopsItToItsRoot() {
        let router = Router()
        router.push(.method)
        router.push(.sources)
        XCTAssertEqual(router.path.count, 2)

        router.select(.rooms)
        XCTAssertTrue(router.path.isEmpty)
    }

    func testPushingOntoAnotherTabSwitchesToIt() {
        let router = Router()
        router.push(.privacy, on: .settings)

        XCTAssertEqual(router.tab, .settings)
        XCTAssertEqual(router.settingsPath, [.privacy])
        XCTAssertTrue(router.roomsPath.isEmpty)
    }

    func testPopIsSafeAtTheRoot() {
        let router = Router()
        router.pop()
        router.popToRoot()
        XCTAssertTrue(router.path.isEmpty)
    }

    /// The scan flow's whole point: once the report exists, the capture screens
    /// are gone. Swiping back from the stage reaches the library, never a
    /// processing screen with nothing left to process.
    func testFinishingAScanLeavesOnlyTheStageOnTheStack() {
        let router = Router()
        let roomID = UUID()

        router.startScan(deviceCanScan: true)
        XCTAssertEqual(router.roomsPath, [.scanSetup])

        router.beginCapture()
        router.reviewScan()
        XCTAssertEqual(router.roomsPath, [.scanSetup, .capture, .scanReview])

        router.processScan()
        XCTAssertEqual(router.roomsPath, [.processing])

        router.openRoom(roomID)
        XCTAssertEqual(router.roomsPath, [.stage(roomID: roomID)])
    }

    /// "Scan a room" on a phone without LiDAR must reach the demo rooms, not a
    /// camera that cannot open.
    func testScanIntentRoutesToTheDemoRoomsWhenTheDeviceCannotScan() {
        let router = Router()
        router.startScan(deviceCanScan: false)
        XCTAssertEqual(router.roomsPath, [.demoRooms])
    }

    func testOpeningARoomAlwaysLandsOnTheRoomsTab() {
        let router = Router()
        let roomID = UUID()
        router.select(.settings)
        router.push(.sources)

        router.openRoom(roomID)

        XCTAssertEqual(router.tab, .rooms)
        XCTAssertEqual(router.roomsPath, [.stage(roomID: roomID)])
        XCTAssertEqual(router.settingsPath, [.sources], "settings kept its place")
    }

    func testTabBarStandsDownOnlyForImmersiveScreens() {
        let router = Router()
        XCTAssertFalse(router.hidesTabBar)

        router.push(.scanSetup)
        XCTAssertFalse(router.hidesTabBar)

        router.push(.capture)
        XCTAssertTrue(router.hidesTabBar)

        router.pop()
        XCTAssertFalse(router.hidesTabBar)

        router.push(.stage(roomID: UUID()))
        XCTAssertTrue(router.hidesTabBar)
    }

    func testSheetsAndCoversPresentAndDismiss() {
        let router = Router()
        let objectID = UUID()

        router.openObject(objectID)
        XCTAssertEqual(router.sheet, .objectDetail(objectID: objectID))

        router.dismissSheet()
        XCTAssertNil(router.sheet)

        router.present(.permissionPrimer)
        XCTAssertEqual(router.cover, .permissionPrimer)
        router.dismissCover()
        XCTAssertNil(router.cover)
    }

    func testCancellingAScanReturnsToTheLibraryRoot() {
        let router = Router()
        router.startScan(deviceCanScan: true)
        router.beginCapture()

        router.cancelScan()

        XCTAssertEqual(router.tab, .rooms)
        XCTAssertTrue(router.roomsPath.isEmpty)
    }

    // MARK: - The preview environment

    /// The contract that makes every `#Preview` in the app safe to run: the
    /// preview environment must not be able to see, or damage, the real one.
    func testPreviewEnvironmentNeverTouchesTheRealContainer() async {
        let env = LedgeEnvironment.makePreview(seedsFixtures: false)
        let root = await env.rooms.root

        XCTAssertTrue(env.isPreview)
        XCTAssertNotEqual(root, RoomStore.defaultRoot())
        XCTAssertTrue(
            root.path.hasPrefix(FileManager.default.temporaryDirectory.path),
            "the preview library must live in a throwaway directory")
        XCTAssertFalse(root.path.contains("Documents/Ledge"))

        // A fresh preview settings store, not the user's.
        XCTAssertFalse(env.settings === AppSettings.shared)
        let realUnits = AppSettings.shared.units
        env.settings.units = realUnits == .metric ? .imperial : .metric
        XCTAssertEqual(AppSettings.shared.units, realUnits,
                       "writing preview settings must not reach the real ones")

        // Two preview environments are independent.
        let other = LedgeEnvironment.makePreview(seedsFixtures: false)
        let otherRoot = await other.rooms.root
        XCTAssertNotEqual(root, otherRoot)
    }

    func testPreviewEnvironmentIsFullyFormed() async throws {
        let env = LedgeEnvironment.makePreview()

        XCTAssertTrue(env.account.hasChosen)
        XCTAssertTrue(env.settings.hasCompletedOnboarding)
        XCTAssertEqual(env.permissions.camera, .granted)
        XCTAssertTrue(env.network.isOnline)
        XCTAssertEqual(LaunchPhase.gate(for: env), .ready)

        // The scanner factory always vends something usable, on any device.
        let scanner = env.makeScanner()
        XCTAssertTrue(scanner.isAvailable)
        XCTAssertFalse(scanner.isScanning)
    }

    func testPreviewEnvironmentCanBeShapedForEachFirstRunState() {
        let firstRun = LedgeEnvironment.makePreview(
            camera: .undetermined, onboarded: false, signedIn: false, seedsFixtures: false)
        XCTAssertEqual(LaunchPhase.gate(for: firstRun), .onboarding)

        let offline = LedgeEnvironment.makePreview(online: false, seedsFixtures: false)
        XCTAssertFalse(offline.network.isOnline)
        XCTAssertTrue(offline.network.hasResolved, "a stubbed monitor answers immediately")

        let noLiDAR = LedgeEnvironment.makePreview(
            capabilities: .scanIncapable, seedsFixtures: false)
        XCTAssertFalse(noLiDAR.capabilities.supportsRoomScanning)
    }

    /// The seeded preview library is the one every screen preview reads.
    func testPreviewEnvironmentSeedsTheFixtureRooms() async throws {
        let env = LedgeEnvironment.makePreview(seedsFixtures: false)
        _ = try await env.rooms.seedSamplesIfNeeded()

        let rooms = try await env.rooms.list()
        XCTAssertEqual(rooms.count, RoomFixtures.all.count)
        XCTAssertTrue(rooms.allSatisfy(\.isSample))
        XCTAssertFalse(rooms.contains(where: \.isDamaged))
    }

    // MARK: - Permissions

    func testPermissionStoreRemembersThatItHasPrimed() {
        let suite = "ai.skarmy.Ledge.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = PermissionsStore(
            defaults: defaults, probe: { .undetermined }, requester: { .granted })
        XCTAssertFalse(store.hasPrimedCamera)

        store.markPrimed()
        XCTAssertTrue(store.hasPrimedCamera)

        // A new launch reads it back, so the ask happens once and only once.
        let relaunched = PermissionsStore(
            defaults: defaults, probe: { .undetermined }, requester: { .granted })
        XCTAssertTrue(relaunched.hasPrimedCamera)
    }

    func testRequestingCameraAccessRecordsTheAnswer() async {
        let store = PermissionsStore.stub(.undetermined, primed: false, grants: .denied)
        XCTAssertFalse(store.hasPrimedCamera)

        let result = await store.requestCameraAccess()

        XCTAssertEqual(result, .denied)
        XCTAssertEqual(store.camera, .denied)
        XCTAssertTrue(store.hasPrimedCamera)
        XCTAssertFalse(store.isRequesting)
    }

    func testRefreshingAResolvedStatusCountsAsPrimed() {
        let store = PermissionsStore.stub(.granted, primed: false)
        store.refresh()
        XCTAssertTrue(store.hasPrimedCamera, "the system prompt has clearly been answered")
    }

    // MARK: - AppState

    private func makeAppState(
        _ environment: LedgeEnvironment? = nil
    ) -> (AppState, LedgeEnvironment) {
        let env = environment ?? .makePreview(seedsFixtures: false)
        return (AppState(env: env), env)
    }

    func testOpeningARoomLoadsItAndItsLatestAssessment() async throws {
        let (state, env) = makeAppState()
        var room = RoomFixtures.dangerousBedroom
        room.id = UUID()
        room.name = "Test bedroom"
        _ = try await env.rooms.save(room)

        let assessment = env.risk.assess(room: room, intensity: .viii)
        try await env.rooms.saveAssessment(assessment)

        state.openRoom(id: room.id)
        XCTAssertEqual(state.loadPhase, .loading)
        await waitUntilLoaded(state)

        XCTAssertEqual(state.loadPhase, .loaded)
        XCTAssertEqual(state.room?.id, room.id)
        XCTAssertEqual(state.assessment?.id, assessment.id)
        XCTAssertEqual(state.stagePhase, .viewer, "a room always opens on S-12")
    }

    func testOpeningAMissingRoomFailsWithCopyAPersonCanRead() async throws {
        let (state, _) = makeAppState()

        state.openRoom(id: UUID())
        await waitUntilSettled(state)

        let message = try XCTUnwrap(state.loadPhase.failureMessage)
        XCTAssertFalse(message.isEmpty)
        XCTAssertFalse(message.contains("Error Domain"), "never surface a Foundation string")
        XCTAssertNil(state.room)
    }

    func testClosingARoomReleasesEverything() async throws {
        let (state, env) = makeAppState()
        var room = RoomFixtures.safeLivingRoom
        room.id = UUID()
        _ = try await env.rooms.save(room)

        state.openRoom(id: room.id)
        await waitUntilLoaded(state)
        state.selectedObjectID = room.objects.first?.id

        state.closeRoom()

        XCTAssertNil(state.room)
        XCTAssertNil(state.assessment)
        XCTAssertNil(state.selectedObjectID)
        XCTAssertEqual(state.loadPhase, .idle)
        XCTAssertEqual(state.stagePhase, .viewer)
    }

    func testAssessingStoresTheResultAndPersistsIt() async throws {
        let (state, env) = makeAppState()
        var room = RoomFixtures.dangerousBedroom
        room.id = UUID()
        _ = try await env.rooms.save(room)

        state.openRoom(id: room.id)
        await waitUntilLoaded(state)

        state.assess(intensity: .ix)
        await state.waitForAssessment()

        XCTAssertFalse(state.isAssessing)
        XCTAssertEqual(state.assessment?.intensity, .ix)
        XCTAssertEqual(state.assessment?.objectRisks.count, room.objects.count)

        let persisted = await env.rooms.latestAssessment(for: room.id)
        XCTAssertEqual(persisted?.id, state.assessment?.id)
    }

    func testScanDraftSeedsFromTheProfileAndFoldsScannerEvents() {
        let (state, env) = makeAppState()
        env.account.setHomeBuilding(
            BuildingContext(floor: 4, totalStoreys: 9, soil: .soft, floorSurface: .tile))

        state.beginScan(kind: .nursery)
        let draft = try? XCTUnwrap(state.draft)
        XCTAssertEqual(draft?.building.floor, 4)
        XCTAssertEqual(draft?.kind, .nursery)
        XCTAssertEqual(draft?.name, RoomKind.nursery.displayName)

        state.apply(.progress(ScanProgress(walls: 0.5, objectCount: 3)))
        XCTAssertEqual(state.draft?.progress.objectCount, 3)

        state.apply(.coaching(ScanCoach.coaching(for: .slowDown)))
        XCTAssertNotNil(state.draft?.coaching)

        state.apply(.failed(.trackingLost))
        XCTAssertEqual(state.draft?.error, .trackingLost)
    }

    /// A scanner event arriving after the user backed out must not resurrect a
    /// scan that no longer exists.
    func testScannerEventsAfterACancelAreIgnored() {
        let (state, _) = makeAppState()
        state.beginScan()
        state.cancelScan()

        state.apply(.progress(ScanProgress(objectCount: 9)))

        XCTAssertNil(state.draft)
    }

    func testCommittingAScanWritesTheRoomWithItsContext() async throws {
        let (state, env) = makeAppState()
        var scanned = RoomFixtures.dangerousBedroom
        scanned.id = UUID()

        state.beginScan(kind: .bedroom)
        state.updateDraft {
            $0.name = "  Sam's room  "
            $0.building = BuildingContext(floor: 3, totalStoreys: 5,
                                          soil: .soft, floorSurface: .carpet)
            $0.result = ScanResult(
                room: scanned,
                quality: ScanQualityReport(
                    wallCount: 4, floorCount: 1, openingCount: 1,
                    objectCount: scanned.objects.count, completeWallFraction: 1,
                    highConfidenceFraction: 1, lowConfidenceFraction: 0,
                    floorArea: 18, issues: []))
        }

        let saved = try await state.commitScan()

        XCTAssertEqual(saved.name, "Sam's room", "the name is trimmed, not stored raw")
        XCTAssertEqual(saved.building.floor, 3)
        XCTAssertEqual(saved.kind, .bedroom)

        let reloaded = try await env.rooms.load(id: saved.id)
        XCTAssertEqual(reloaded.name, "Sam's room")
        XCTAssertEqual(reloaded.building.floorSurface, .carpet)
    }

    func testCommittingWithoutAFinishedScanThrowsRatherThanSavingNothing() async {
        let (state, _) = makeAppState()
        state.beginScan()

        do {
            _ = try await state.commitScan()
            XCTFail("committing an unfinished scan must throw")
        } catch {
            XCTAssertFalse(AppState.message(for: error).isEmpty)
        }
    }

    func testAnEmptyDraftNameFallsBackToTheRoomKind() async throws {
        let (state, _) = makeAppState()
        var scanned = RoomFixtures.kitchen
        scanned.id = UUID()

        state.beginScan(kind: .kitchen)
        state.updateDraft {
            $0.name = "   "
            $0.result = ScanResult(
                room: scanned,
                quality: ScanQualityReport(
                    wallCount: 4, floorCount: 1, openingCount: 1, objectCount: 2,
                    completeWallFraction: 1, highConfidenceFraction: 1,
                    lowConfidenceFraction: 0, floorArea: 12, issues: []))
        }

        let saved = try await state.commitScan()
        XCTAssertEqual(saved.name, RoomKind.kitchen.displayName)
    }

    func testDraftReadinessRequiresEitherAPassOrAKnowingOverride() {
        let (state, _) = makeAppState()
        var scanned = RoomFixtures.dangerousBedroom
        scanned.id = UUID()

        let failing = ScanQualityReport(
            wallCount: 2, floorCount: 1, openingCount: 0, objectCount: 3,
            completeWallFraction: 0.4, highConfidenceFraction: 0.5,
            lowConfidenceFraction: 0.4, floorArea: 14,
            issues: [.wallCompleteness])

        state.beginScan()
        state.updateDraft { $0.result = ScanResult(room: scanned, quality: failing) }
        XCTAssertFalse(state.draft?.isReadyToProcess ?? true)

        state.updateDraft { $0.acceptedDegradedQuality = true }
        XCTAssertTrue(state.draft?.isReadyToProcess ?? false)
    }

    func testToastsAreRaisedOnTheSharedState() {
        let (state, _) = makeAppState()
        XCTAssertNil(state.toast)

        state.post("Room saved", message: "Bedroom is in your library.")
        XCTAssertEqual(state.toast?.title, "Room saved")

        state.post(LedgeToastMessage("Couldn't save", style: .error))
        XCTAssertEqual(state.toast?.style, .error)
    }

    // MARK: - Helpers

    private func waitUntilLoaded(
        _ state: AppState, file: StaticString = #filePath, line: UInt = #line
    ) async {
        await waitUntilSettled(state)
        XCTAssertEqual(state.loadPhase, .loaded, "room never finished loading",
                       file: file, line: line)
    }

    /// The load runs in a `Task`; yield until it has left the loading state.
    private func waitUntilSettled(_ state: AppState) async {
        for _ in 0..<400 {
            if state.loadPhase != .loading, state.loadPhase != .idle { return }
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
    }
}
