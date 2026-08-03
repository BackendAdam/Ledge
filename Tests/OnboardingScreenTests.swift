import XCTest
@testable import Ledge

/// The first-run screens: S-02 onboarding, S-03 sign in, S-04 profile,
/// S-05 permission priming, S-08 device-unsupported / demo rooms.
///
/// Everything asserted here runs without a window server, a camera, or a
/// rendered frame. That is not an accident: the copy, the page graph, the
/// permission ladder, the demo-room catalogue and the delete confirmation are
/// all *values*, precisely so the decisions inside them can be pinned down
/// without a UI test.
@MainActor
final class OnboardingScreenTests: XCTestCase {

    // ─────────────────────────────────────────────────────────────────────
    // MARK: - S-02 the carousel
    // ─────────────────────────────────────────────────────────────────────

    /// Three pages, in the order that makes the argument: scan → shake → fix.
    func testCarouselIsThreePagesInArgumentOrder() {
        XCTAssertEqual(OnboardingPage.allCases, [.scan, .shake, .fix])
        XCTAssertEqual(OnboardingPage.allCases.count, 3)
    }

    /// The page graph is a line with two ends. Nothing wraps: a carousel that
    /// loops back to page 1 from page 3 hides the fact that it has finished.
    func testPageGraphIsALineWithTwoEnds() {
        XCTAssertNil(OnboardingPage.scan.previous)
        XCTAssertEqual(OnboardingPage.scan.next, .shake)
        XCTAssertEqual(OnboardingPage.shake.previous, .scan)
        XCTAssertEqual(OnboardingPage.shake.next, .fix)
        XCTAssertEqual(OnboardingPage.fix.previous, .shake)
        XCTAssertNil(OnboardingPage.fix.next)

        XCTAssertFalse(OnboardingPage.scan.isLast)
        XCTAssertFalse(OnboardingPage.shake.isLast)
        XCTAssertTrue(OnboardingPage.fix.isLast)
    }

    /// SPEC S-02: page 3's primary CTA is "Get started"; the others advance.
    func testOnlyTheLastPageCommits() {
        XCTAssertEqual(OnboardingPage.scan.ctaTitle, "Next")
        XCTAssertEqual(OnboardingPage.shake.ctaTitle, "Next")
        XCTAssertEqual(OnboardingPage.fix.ctaTitle, "Get started")
    }

    /// Every page has real copy — a headline, a body, a described illustration
    /// and a CTA hint. This is the test that fails if someone ships lorem.
    func testEveryPageHasWrittenCopy() {
        for page in OnboardingPage.allCases {
            XCTAssertFalse(page.headline.isEmpty, "\(page) has no headline")
            XCTAssertFalse(page.message.isEmpty, "\(page) has no body copy")
            XCTAssertFalse(page.heroDescription.isEmpty, "\(page) hero is invisible to VoiceOver")
            XCTAssertFalse(page.ctaHint.isEmpty, "\(page) CTA has no VoiceOver hint")
            XCTAssertGreaterThan(page.message.count, 40, "\(page) body copy is a stub")
            // The Zip pattern is a two-line display headline.
            XCTAssertTrue(page.headline.contains("\n"), "\(page) headline is not hard-wrapped")
        }
    }

    /// The headlines carry the three-beat promise. If someone rewrites them into
    /// something abstract, this is the guard.
    func testHeadlinesCarryTheThreeBeatPromise() {
        XCTAssertTrue(OnboardingPage.scan.headline.contains("Your room"))
        XCTAssertTrue(OnboardingPage.shake.headline.lowercased().contains("falls"))
        XCTAssertTrue(OnboardingPage.fix.headline.lowercased().contains("fix"))
    }

    /// Position is published for VoiceOver on every page, 1-based.
    func testPagePositionIsAnnouncedOneBased() {
        XCTAssertEqual(OnboardingPage.scan.positionDescription, "Page 1 of 3")
        XCTAssertEqual(OnboardingPage.fix.positionDescription, "Page 3 of 3")
    }

    /// Every hero loops, and every hero has a *settled* rest frame — the frame
    /// Reduce Motion shows. A rest phase at 0 would freeze on an empty canvas
    /// and silently remove the whole argument for anyone with the setting on.
    func testEveryHeroHasALoopAndASettledRestFrame() {
        for page in OnboardingPage.allCases {
            XCTAssertGreaterThan(page.heroDuration, 1.5, "\(page) hero loops too fast to read")
            XCTAssertLessThan(page.heroDuration, 6, "\(page) hero loops too slowly to notice")
            XCTAssertGreaterThan(page.heroRestPhase, 0.5,
                                 "\(page) rest frame is not the finished state")
            XCTAssertLessThan(page.heroRestPhase, 1.0)
        }
    }

    // ─────────────────────────────────────────────────────────────────────
    // MARK: - The loop clock and the easing
    // ─────────────────────────────────────────────────────────────────────

    func testLoopClockWrapsWithinZeroToOne() {
        let duration = 3.0
        for offset in stride(from: 0.0, to: 12.0, by: 0.37) {
            let date = Date(timeIntervalSinceReferenceDate: offset)
            let phase = LoopClock.phase(at: date, duration: duration)
            XCTAssertGreaterThanOrEqual(phase, 0)
            XCTAssertLessThan(phase, 1)
        }
    }

    func testLoopClockIsPeriodic() {
        let duration = 2.4
        let a = LoopClock.phase(at: Date(timeIntervalSinceReferenceDate: 1.1), duration: duration)
        let b = LoopClock.phase(at: Date(timeIntervalSinceReferenceDate: 1.1 + duration * 5),
                                duration: duration)
        XCTAssertEqual(a, b, accuracy: 1e-9)
    }

    func testLoopClockSurvivesAZeroDuration() {
        XCTAssertEqual(LoopClock.phase(at: Date(), duration: 0), 0)
    }

    func testEasingIsClampedAtBothEnds() {
        XCTAssertEqual(Ease.ramp(-5, 0, 1), 0)
        XCTAssertEqual(Ease.ramp(5, 0, 1), 1)
        XCTAssertEqual(Ease.smooth(-5, 0.2, 0.8), 0)
        XCTAssertEqual(Ease.smooth(5, 0.2, 0.8), 1)
        XCTAssertEqual(Ease.out(0), 0, accuracy: 1e-9)
        XCTAssertEqual(Ease.out(1), 1, accuracy: 1e-9)
        XCTAssertEqual(Ease.fall(0), 0, accuracy: 1e-9)
        XCTAssertEqual(Ease.fall(1), 1, accuracy: 1e-9)
    }

    /// The loop veil hides the restart. It has to be zero at both ends of the
    /// loop and fully open in the middle, or the animation visibly snaps.
    func testLoopVeilClosesAtBothEndsOfTheLoop() {
        XCTAssertEqual(Ease.loopVeil(0), 0, accuracy: 1e-9)
        XCTAssertEqual(Ease.loopVeil(1), 0, accuracy: 1e-9)
        XCTAssertGreaterThan(Ease.loopVeil(0.5), 0.99)
    }

    /// The bookcase starts upright, goes over once, and stays over. It must
    /// never travel backwards — a bookcase that rights itself is a cartoon.
    func testTopplingAngleIsMonotonicUntilItLands() {
        var previous = -1.0
        for step in stride(from: 0.0, through: TopplingHero.fallEnd, by: 0.01) {
            let angle = TopplingHero.angle(at: step)
            XCTAssertGreaterThanOrEqual(angle, previous - 1e-9, "angle went backwards at \(step)")
            previous = angle
        }
        XCTAssertEqual(TopplingHero.angle(at: 0), 0)
        XCTAssertEqual(TopplingHero.angle(at: TopplingHero.fallStart), 0)
        XCTAssertEqual(TopplingHero.angle(at: TopplingHero.fallEnd),
                       TopplingHero.maxAngle, accuracy: 1e-6)
        // Still down at the rest frame Reduce Motion shows.
        XCTAssertGreaterThan(TopplingHero.angle(at: OnboardingPage.shake.heroRestPhase),
                             TopplingHero.maxAngle * 0.99)
    }

    /// The books let go while the bookcase is still moving, not after it lands.
    func testBooksDetachDuringTheFall() {
        XCTAssertGreaterThan(TopplingHero.detach, TopplingHero.fallStart)
        XCTAssertLessThan(TopplingHero.detach, TopplingHero.fallEnd)
    }

    // ─────────────────────────────────────────────────────────────────────
    // MARK: - S-02 the real verdict
    // ─────────────────────────────────────────────────────────────────────

    /// Page 3 promises a real result, so it has to be able to produce one. This
    /// runs the same engine call the screen makes and asserts it comes back with
    /// something worth printing.
    func testPageThreeVerdictIsRealAndPrintable() async {
        let verdict = OnboardingVerdict()
        XCTAssertEqual(verdict.phase, .idle)

        verdict.computeIfNeeded()
        XCTAssertEqual(verdict.phase, .computing, "the card must show its working state immediately")

        // The assessment is detached; give the task loop a chance to land.
        var attempts = 0
        while verdict.phase == .computing, attempts < 200 {
            try? await Task.sleep(nanoseconds: 25_000_000)
            attempts += 1
        }

        guard case .ready(let result) = verdict.phase else {
            return XCTFail("The onboarding verdict never resolved: \(verdict.phase)")
        }

        XCTAssertFalse(result.objectName.isEmpty)
        XCTAssertFalse(result.reason.isEmpty)
        XCTAssertFalse(result.fixTitle.isEmpty)
        XCTAssertFalse(result.fixSummary.isEmpty)
        XCTAssertTrue((0...100).contains(result.score))
        // The demo bedroom exists to be alarming. If its worst object ever comes
        // back Low, either the physics or the fixture has regressed.
        XCTAssertGreaterThanOrEqual(result.band, .high,
                                    "the onboarding example is no longer a hazard")
    }

    /// Asking twice does not start a second assessment.
    func testVerdictComputesOnlyOnce() {
        let verdict = OnboardingVerdict()
        verdict.computeIfNeeded()
        let first = verdict.phase
        verdict.computeIfNeeded()
        XCTAssertEqual(verdict.phase, first)
    }

    // ─────────────────────────────────────────────────────────────────────
    // MARK: - S-03 sign in
    // ─────────────────────────────────────────────────────────────────────

    /// "Continue without an account" produces a complete, permanent profile and
    /// satisfies the launch gate. Nothing in the app is gated behind Apple.
    func testContinuingWithoutAnAccountSatisfiesTheGate() {
        let env = LedgeEnvironment.makePreview(signedIn: false, seedsFixtures: false)
        XCTAssertFalse(env.account.hasChosen)
        XCTAssertEqual(LaunchPhase.gate(for: env), .signIn)

        env.account.continueWithoutAccount()

        XCTAssertTrue(env.account.hasChosen)
        XCTAssertFalse(env.account.isSignedIn)
        XCTAssertEqual(env.account.profile?.kind, .anonymous)
        XCTAssertNotEqual(LaunchPhase.gate(for: env), .signIn,
                          "declining an account must not re-ask for one")
    }

    /// Signing in with Apple satisfies the gate the same way, and keeps the name
    /// Apple hands over on the one authorisation that includes it.
    func testSigningInWithAppleSatisfiesTheGateAndKeepsTheName() {
        let env = LedgeEnvironment.makePreview(signedIn: false, seedsFixtures: false)
        env.account.adopt(AppleCredential(
            userIdentifier: "test.user", fullName: "Sam Okafor", email: "sam@example.com"))

        XCTAssertTrue(env.account.isSignedIn)
        XCTAssertEqual(env.account.profile?.displayName, "Sam Okafor")
        XCTAssertNotEqual(LaunchPhase.gate(for: env), .signIn)
    }

    /// A build with no Sign in with Apple entitlement must hide the button
    /// rather than offer one that cannot work — and the local path must still be
    /// there, or the screen becomes a dead end.
    func testSignInScreenSurvivesAMissingEntitlement() {
        let env = LedgeEnvironment.makePreview(signedIn: false, seedsFixtures: false)
        XCTAssertTrue(env.account.isSignInWithAppleAvailable)

        env.account.markSignInWithAppleUnavailable()

        XCTAssertFalse(env.account.isSignInWithAppleAvailable)
        env.account.continueWithoutAccount()
        XCTAssertTrue(env.account.hasChosen)
    }

    // ─────────────────────────────────────────────────────────────────────
    // MARK: - S-04 profile
    // ─────────────────────────────────────────────────────────────────────

    /// Delete is gated on the exact word, in the right case. "delete" is not it.
    func testDeleteConfirmationRequiresTheExactWord() {
        XCTAssertTrue(ProfileSheetView.confirmationMatches("DELETE"))
        XCTAssertTrue(ProfileSheetView.confirmationMatches("  DELETE  "),
                      "a trailing space is still a decision")
        XCTAssertFalse(ProfileSheetView.confirmationMatches("delete"))
        XCTAssertFalse(ProfileSheetView.confirmationMatches("Delete"))
        XCTAssertFalse(ProfileSheetView.confirmationMatches("DELET"))
        XCTAssertFalse(ProfileSheetView.confirmationMatches(""))
        XCTAssertFalse(ProfileSheetView.confirmationMatches("DELETE EVERYTHING"))
    }

    /// The email row never lies and never shows a placeholder. Apple only hands
    /// over an address on the first authorisation, so "no address" is a normal
    /// state that needs its own sentence.
    func testEmailRowExplainsEveryCase() {
        let relayed = Profile(kind: .apple, email: "x@privaterelay.appleid.com")
        XCTAssertEqual(ProfileSheetView.emailDescription(for: relayed),
                       "x@privaterelay.appleid.com")

        let appleWithoutEmail = Profile(kind: .apple)
        let hidden = ProfileSheetView.emailDescription(for: appleWithoutEmail)
        XCTAssertTrue(hidden.contains("Apple"))
        XCTAssertFalse(hidden.isEmpty)

        let anonymous = Profile(kind: .anonymous)
        let none = ProfileSheetView.emailDescription(for: anonymous)
        XCTAssertFalse(none.isEmpty)
        XCTAssertNotEqual(none, hidden, "an anonymous profile is not a hidden Apple address")
    }

    /// Deleting the account erases the profile *and* the library, and leaves the
    /// app in a state the launch gate can handle rather than a broken one.
    func testDeletingEverythingErasesTheProfileAndTheLibrary() async throws {
        let env = LedgeEnvironment.makePreview(signedIn: true, seedsFixtures: false)
        _ = try await env.rooms.save(RoomFixtures.dangerousBedroom)
        let before = try await env.rooms.list()
        XCTAssertFalse(before.isEmpty)

        await env.account.deleteAccount(alsoErasing: env.rooms)

        let after = try await env.rooms.list()
        XCTAssertTrue(after.isEmpty, "rooms survived a delete-everything")
        XCTAssertNil(env.account.profile)
        XCTAssertFalse(env.account.hasChosen)
        XCTAssertEqual(LaunchPhase.gate(for: env), .signIn,
                       "after a full delete the app starts over rather than breaking")
    }

    // ─────────────────────────────────────────────────────────────────────
    // MARK: - S-05 permission priming
    // ─────────────────────────────────────────────────────────────────────

    /// Every authorisation state, from both entry points, produces written copy
    /// and at least one way forward. This is the anti-dead-end assertion.
    func testEveryPermissionStateHasCopyAndAWayForward() {
        for camera in CameraAuthorization.allCases {
            for isFirstRun in [true, false] {
                let model = PermissionPrimerModel.make(camera: camera, isFirstRun: isFirstRun)
                XCTAssertFalse(model.title.isEmpty, "\(camera)/\(isFirstRun) has no title")
                XCTAssertGreaterThan(model.message.count, 40,
                                     "\(camera)/\(isFirstRun) copy is a stub")
                XCTAssertFalse(model.symbolName.isEmpty)

                let hasPrimary = model.primaryTitle?.isEmpty == false
                let hasSecondary = !model.secondaryTitle.isEmpty
                XCTAssertTrue(hasPrimary || hasSecondary,
                              "\(camera)/\(isFirstRun) is a dead end")
                if hasPrimary {
                    XCTAssertFalse(model.primaryHint?.isEmpty ?? true,
                                   "\(camera)/\(isFirstRun) primary has no VoiceOver hint")
                }
            }
        }
    }

    /// SPEC S-05: the prompt is never triggered cold. Only the undetermined
    /// state offers the button that raises it.
    func testOnlyTheUndeterminedStateOffersTheSystemPrompt() {
        let undetermined = PermissionPrimerModel.make(camera: .undetermined, isFirstRun: true)
        XCTAssertEqual(undetermined.primaryTitle, "Allow camera access")
        XCTAssertFalse(undetermined.showsSettingsSteps)

        for camera in CameraAuthorization.allCases where camera != .undetermined {
            let model = PermissionPrimerModel.make(camera: camera, isFirstRun: true)
            XCTAssertNotEqual(model.primaryTitle, "Allow camera access",
                              "\(camera) must not re-offer a prompt iOS will not show")
        }
    }

    /// Denied deep-links to Settings *and* prints the route, because the button
    /// alone lands some users at the root of Settings with nothing to do.
    func testDeniedOffersSettingsWithInstructionsAndAnAlternative() {
        let model = PermissionPrimerModel.make(camera: .denied, isFirstRun: false)
        XCTAssertEqual(model.primaryTitle, "Open Settings")
        XCTAssertTrue(model.showsSettingsSteps)
        XCTAssertEqual(model.secondaryTitle, "Use a demo room")
        XCTAssertEqual(PermissionPrimerModel.settingsSteps.count, 3)
        for step in PermissionPrimerModel.settingsSteps {
            XCTAssertFalse(step.isEmpty)
        }
    }

    /// Restricted is not recoverable by the user, so there is no primary button
    /// to press — offering "Open Settings" to someone under Screen Time is a
    /// button that does nothing. The demo room is the way forward instead.
    func testRestrictedHidesTheCallToActionAndStillMovesOn() {
        let model = PermissionPrimerModel.make(camera: .restricted, isFirstRun: false)
        XCTAssertNil(model.primaryTitle)
        XCTAssertFalse(model.showsSettingsSteps)
        XCTAssertEqual(model.secondaryTitle, "Use a demo room")
        XCTAssertTrue(model.message.contains("Screen Time"))
    }

    /// Coming back from Settings with the camera on is its own state, and it
    /// says so rather than repeating the ask.
    func testGrantedConfirmsRatherThanAsksAgain() {
        let cover = PermissionPrimerModel.make(camera: .granted, isFirstRun: false)
        XCTAssertEqual(cover.primaryTitle, "Scan a room")
        XCTAssertEqual(cover.tone, .granted)

        let firstRun = PermissionPrimerModel.make(camera: .granted, isFirstRun: true)
        XCTAssertEqual(firstRun.primaryTitle, "Continue")
        XCTAssertTrue(firstRun.secondaryTitle.isEmpty,
                      "there is nothing to decline once the camera is already on")
    }

    /// Meaning is not carried by colour alone: each state has its own glyph and
    /// its own tone, and no two states share both.
    func testEachPermissionStateIsDistinguishableWithoutColour() {
        let symbols = CameraAuthorization.allCases.map {
            PermissionPrimerModel.make(camera: $0, isFirstRun: true).symbolName
        }
        XCTAssertEqual(Set(symbols).count, symbols.count, "two states share a glyph")
    }

    /// Answering the primer either way records the answer, so nobody is asked
    /// the same full-screen question on every cold start.
    func testPrimingIsRememberedSoTheAskIsNeverRepeated() {
        let permissions = PermissionsStore.stub(.undetermined, primed: false)
        XCTAssertFalse(permissions.hasPrimedCamera)
        XCTAssertEqual(
            LaunchPhase.gate(hasCompletedOnboarding: true, hasChosenAccount: true,
                             camera: .undetermined, hasPrimedCamera: false, deviceCanScan: true),
            .permissionPrimer)

        permissions.markPrimed()

        XCTAssertTrue(permissions.hasPrimedCamera)
        XCTAssertEqual(
            LaunchPhase.gate(hasCompletedOnboarding: true, hasChosenAccount: true,
                             camera: .undetermined, hasPrimedCamera: true, deviceCanScan: true),
            .ready)
    }

    /// A phone with no LiDAR is never asked for a camera it will not use.
    func testAPhoneThatCannotScanIsNeverAskedForTheCamera() {
        XCTAssertEqual(
            LaunchPhase.gate(hasCompletedOnboarding: true, hasChosenAccount: true,
                             camera: .undetermined, hasPrimedCamera: false, deviceCanScan: false),
            .ready)
    }

    // ─────────────────────────────────────────────────────────────────────
    // MARK: - S-08 device unsupported / demo rooms
    // ─────────────────────────────────────────────────────────────────────

    /// Three rooms, one recommended, all distinct, all written up.
    func testDemoCatalogueIsThreeDistinctWrittenUpRooms() {
        let options = DemoRoomCatalogue.all
        XCTAssertEqual(options.count, 3)
        XCTAssertEqual(Set(options.map(\.id)).count, 3)
        XCTAssertEqual(options.filter(\.isRecommended).count, 1)
        XCTAssertTrue(options.first?.isRecommended == true,
                      "the recommended room should be the first one offered")

        for option in options {
            XCTAssertFalse(option.name.isEmpty)
            XCTAssertGreaterThan(option.blurb.count, 60, "\(option.name) blurb is a stub")
            XCTAssertFalse(option.metadata.isEmpty)
            XCTAssertGreaterThan(option.floorArea, 5, "\(option.name) has no floor")
            XCTAssertFalse(option.room.objects.isEmpty, "\(option.name) is empty")
        }
    }

    /// The catalogue covers both directions: a room that is dangerous and a room
    /// that is not. A demo that only ever says "severe" teaches the user to
    /// distrust the app.
    func testDemoCatalogueContainsBothADangerousAndASafeRoom() async {
        let engine = RiskEngine(ensembleSize: 6)
        let bedroom = engine.assess(room: RoomFixtures.dangerousBedroom, intensity: .viii)
        let living = engine.assess(room: RoomFixtures.safeLivingRoom, intensity: .viii)
        XCTAssertGreaterThan(bedroom.overallBand, living.overallBand)
    }

    /// The three headline variants are genuinely different situations, and the
    /// one shown to a capable device does not tell them their iPhone can't scan.
    func testIntroCopyMatchesWhyTheUserIsHere() {
        let noLiDAR = DemoRoomsIntro.headline(capabilities: .scanIncapable)
        XCTAssertTrue(noLiDAR.contains("LiDAR"))

        let simulator = DemoRoomsIntro.headline(
            capabilities: DeviceCapabilities(supportsRoomScanning: false, isSimulator: true))
        XCTAssertTrue(simulator.contains("Simulator"))

        let capable = DemoRoomsIntro.headline(capabilities: .scanCapable)
        XCTAssertFalse(capable.contains("doesn't"),
                       "a capable iPhone must not be told it can't scan")
        XCTAssertFalse(capable.contains("can't"))

        for capabilities in [DeviceCapabilities.scanIncapable, .scanCapable] {
            XCTAssertGreaterThan(DemoRoomsIntro.message(capabilities: capabilities).count, 60)
        }
        XCTAssertGreaterThan(DemoRoomsIntro.assurance.count, 60)
    }

    /// The device explanation is accurate: LiDAR is a Pro-line sensor, and we
    /// say so rather than vaguely blaming "your device".
    func testDeviceExplanationNamesTheHardware() {
        let message = DemoRoomsIntro.message(capabilities: .scanIncapable)
        XCTAssertTrue(message.contains("LiDAR"))
        XCTAssertTrue(message.contains("Pro"))
        XCTAssertTrue(message.contains("12 Pro"))
    }

    /// A bundled room enters the pipeline with a quality report that *passes* —
    /// the gate is satisfied, not skipped — and the report is derived from the
    /// room, so a fixture that lost a wall would report honestly.
    func testEveryDemoRoomPassesTheRealQualityGate() {
        for option in DemoRoomCatalogue.all {
            let quality = DemoRoomCatalogue.quality(for: option.room)
            XCTAssertTrue(quality.passes, "\(option.name) would fail the quality gate")
            XCTAssertTrue(quality.isUsable)
            XCTAssertTrue(quality.issues.isEmpty)
            XCTAssertEqual(quality.objectCount, option.room.objects.count)
            XCTAssertEqual(quality.wallCount,
                           option.room.surfaces.filter { $0.kind == .wall }.count)
            XCTAssertGreaterThan(quality.floorArea, 0)
            XCTAssertEqual(quality.highConfidenceFraction, 1)
        }
    }

    /// The draft a demo room produces is indistinguishable from a finished
    /// capture, which is what lets S-11 onwards run untouched.
    func testChoosingADemoRoomProducesAProcessableDraft() {
        let env = LedgeEnvironment.makePreview(capabilities: .scanIncapable, seedsFixtures: false)
        let appState = AppState(env: env)
        let option = DemoRoomCatalogue.all[0]

        appState.beginScan(kind: option.room.kind, isDemo: true)
        appState.updateDraft { draft in
            draft.name = option.room.name
            draft.building = option.room.building
            draft.preview = option.room
            draft.progress = DemoRoomCatalogue.progress(for: option.room)
            draft.result = ScanResult(
                room: option.room,
                quality: DemoRoomCatalogue.quality(for: option.room),
                elapsed: 0)
        }

        let draft = try? XCTUnwrap(appState.draft)
        XCTAssertNotNil(draft)
        XCTAssertTrue(appState.draft?.isDemo == true)
        XCTAssertTrue(appState.draft?.isReadyToProcess == true,
                      "a demo room must be ready to process without a quality override")
        XCTAssertFalse(appState.draft?.acceptedDegradedQuality == true,
                       "a demo room must not need the degraded-quality escape hatch")
        XCTAssertEqual(appState.draft?.result?.room.objects.count, option.room.objects.count)
        // The fixture's own building context wins over the profile default,
        // because the physics of the demo belongs to the demo.
        XCTAssertEqual(appState.draft?.building, option.room.building)
        XCTAssertTrue(appState.draft?.progress.isReadyToFinish == true)
    }

    /// "Scan a room" on a device that cannot scan goes to the demo picker rather
    /// than to a camera that will fail. SPEC S-08: not a dead end.
    func testAnIncapableDeviceIsRoutedToTheDemoPickerNotTheCamera() {
        let router = Router()
        router.startScan(deviceCanScan: false)
        XCTAssertEqual(router.roomsPath, [.demoRooms])
        XCTAssertEqual(router.tab, .rooms)

        router.processScan()
        XCTAssertEqual(router.roomsPath, [.processing],
                       "choosing a demo room replaces the picker, so back goes to the library")
    }

    /// The plan sketch is drawn from real geometry, so it needs real bounds for
    /// every room it will ever be asked to draw — including the ones it does not
    /// offer, since the same view is reusable.
    func testPlanSketchHasBoundsForEveryFixture() {
        for room in RoomFixtures.all {
            let bounds = RoomPlanSketch.bounds(of: room)
            XCTAssertNotNil(bounds, "\(room.name) has no drawable bounds")
            XCTAssertGreaterThan(bounds?.width ?? 0, 1)
            XCTAssertGreaterThan(bounds?.height ?? 0, 1)
        }
    }

    /// A room with nothing in it must not crash the sketch — it returns no
    /// bounds and the canvas draws nothing.
    func testPlanSketchToleratesARoomWithNoSurfaces() {
        let empty = ScannedRoom(id: UUID(), name: "Empty", kind: .other,
                                building: BuildingContext(), surfaces: [], objects: [])
        XCTAssertNil(RoomPlanSketch.bounds(of: empty))
    }
}
