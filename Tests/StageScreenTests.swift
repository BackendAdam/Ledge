import XCTest
import SwiftUI
import simd
@testable import Ledge

/// S-12 · S-13 · S-14 · S-15 — the one screen that carries the product.
///
/// Two things are worth testing here without a window server, and they are
/// exactly the two things that would be embarrassing to get wrong:
///
///  1. **The sheet's geometry.** Four detents over a persistent stage, and a
///     drag that must always land somewhere legal. A drag that settles at a
///     detent the current sheet state does not allow is a stuck screen.
///  2. **The copy.** Every sentence the user reads while frightened is produced
///     by a pure function, so every sentence can be pinned down: units present,
///     no jargon, correct plurals, and a branch for every enum case rather than
///     a `default` that quietly says the wrong thing.
///
@MainActor
final class StageScreenTests: XCTestCase {

    /// iPhone 15 Pro portrait, which is the size the detent fractions are
    /// specified against.
    private let screenHeight: CGFloat = 852

    // ─────────────────────────────────────────────────────────────────────
    // MARK: - Detents (SPEC §2.7.4)
    // ─────────────────────────────────────────────────────────────────────

    func testDetentHeightsFollowTheSpecification() {
        XCTAssertEqual(StageDetent.hidden.height(in: screenHeight), 0)
        XCTAssertEqual(StageDetent.peek.height(in: screenHeight), 180)
        XCTAssertEqual(StageDetent.medium.height(in: screenHeight),
                       (screenHeight * 0.58).rounded())
        XCTAssertEqual(StageDetent.large.height(in: screenHeight),
                       min(screenHeight * 0.92, screenHeight - 44).rounded())
    }

    /// The peek detent is fixed in points, not a fraction — the same 180 pt on
    /// every device, because what it holds is the same on every device.
    func testPeekIsFixedAcrossScreenSizesAndLargeAlwaysLeavesStageVisible() {
        for height in [568.0, 667.0, 852.0, 932.0] as [CGFloat] {
            XCTAssertEqual(StageDetent.peek.height(in: height), 180)
            let large = StageDetent.large.height(in: height)
            XCTAssertLessThanOrEqual(large, height - StageDetent.largeTopInset,
                                     "The stage must stay visible behind the report")
            XCTAssertGreaterThan(large, StageDetent.medium.height(in: height))
        }
    }

    func testDetentHeightsAreStrictlyOrdered() {
        let heights = [StageDetent.hidden, .peek, .medium, .large]
            .map { $0.height(in: screenHeight) }
        XCTAssertEqual(heights, heights.sorted())
        XCTAssertEqual(Set(heights).count, heights.count)
    }

    func testDegenerateScreenHeightProducesNoSheet() {
        for detent in StageDetent.allCases {
            XCTAssertEqual(detent.height(in: 0), 0)
        }
    }

    /// A fixed-height detent is the one that can clip at large text sizes, so
    /// it grows — but never past the cap the type ramp already enforces.
    func testPeekHeightGrowsWithDynamicTypeAndIsBounded() {
        let base = StageDetent.peekHeight(for: .large)
        let accessible = StageDetent.peekHeight(for: .accessibility5)
        XCTAssertEqual(base, StageDetent.peekHeight)
        XCTAssertGreaterThan(accessible, base)
        XCTAssertLessThanOrEqual(accessible, base * LedgeTypeSpec.textCap + 1)
    }

    /// A room that has already been simulated carries a second pill, so its
    /// peek is taller. Otherwise the CTA is half off the bottom of the detent.
    func testViewerPeekMakesRoomForTheSecondPill() {
        let plain = StageViewerSheet.peekHeight(hasAssessment: false, dynamicTypeSize: .large)
        let simulated = StageViewerSheet.peekHeight(hasAssessment: true, dynamicTypeSize: .large)
        XCTAssertEqual(plain, StageDetent.peekHeight)
        XCTAssertGreaterThanOrEqual(simulated - plain, LedgeSize.buttonMedium)
    }

    func testScrimAppearsOnlyAtTheLargeDetent() {
        XCTAssertFalse(StageDetent.hidden.showsScrim)
        XCTAssertFalse(StageDetent.peek.showsScrim)
        XCTAssertFalse(StageDetent.medium.showsScrim)
        XCTAssertTrue(StageDetent.large.showsScrim)
    }

    /// Content scrolls only at the top detents; below that a drag has to move
    /// the sheet or the user cannot get back out of it.
    func testOnlyTheTallDetentsScroll() {
        XCTAssertFalse(StageDetent.hidden.scrolls)
        XCTAssertFalse(StageDetent.peek.scrolls)
        XCTAssertTrue(StageDetent.medium.scrolls)
        XCTAssertTrue(StageDetent.large.scrolls)
    }

    // ─────────────────────────────────────────────────────────────────────
    // MARK: - Phase ↔ detent
    // ─────────────────────────────────────────────────────────────────────

    func testEachSheetStateOpensAtTheDetentTheSpecificationNames() {
        XCTAssertEqual(StageDetent.resting(for: .viewer, hasSelection: false), .peek)
        XCTAssertEqual(StageDetent.resting(for: .configurator, hasSelection: false), .medium)
        XCTAssertEqual(StageDetent.resting(for: .running, hasSelection: false), .hidden)
        XCTAssertEqual(StageDetent.resting(for: .results, hasSelection: false), .large)
    }

    /// SPEC S-12 *Object selected*: the sheet expands to `medium` and shows the
    /// object summary.
    func testSelectingAnObjectExpandsTheViewerToMedium() {
        XCTAssertEqual(StageDetent.resting(for: .viewer, hasSelection: true), .medium)
    }

    func testEveryStateRestsAtADetentItAllows() {
        for phase in AppState.StagePhase.allCases {
            for selected in [false, true] {
                let resting = StageDetent.resting(for: phase, hasSelection: selected)
                XCTAssertTrue(StageDetent.allowed(for: phase).contains(resting),
                              "\(phase) rests at \(resting), which it does not allow")
            }
        }
    }

    /// S-14 has no sheet at all: the transport bar replaces it.
    func testRunningAllowsNothingButTheHiddenDetent() {
        XCTAssertEqual(StageDetent.allowed(for: .running), [.hidden])
    }

    /// The report may be pulled down to see the room it is about, but never
    /// down to a peek — there is nothing meaningful to show in 180 pt of report.
    func testTheReportNeverCollapsesBelowMedium() {
        XCTAssertFalse(StageDetent.allowed(for: .results).contains(.peek))
        XCTAssertFalse(StageDetent.allowed(for: .results).contains(.hidden))
    }

    // ─────────────────────────────────────────────────────────────────────
    // MARK: - Drag settlement
    // ─────────────────────────────────────────────────────────────────────

    /// The important property: whatever a drag does, the screen is left in a
    /// legal state. No drag can strand the user in a detent its sheet state
    /// cannot render.
    func testEveryDragFromEveryStateSettlesSomewhereLegal() {
        for phase in AppState.StagePhase.allCases {
            for height in stride(from: CGFloat(-200), through: 1200, by: 25) {
                let settlement = StageDetent.settle(
                    dragHeight: height, phase: phase, screenHeight: screenHeight)
                XCTAssertTrue(
                    StageDetent.allowed(for: settlement.phase).contains(settlement.detent),
                    "Dragging \(phase) to \(height) settled at \(settlement.detent) in \(settlement.phase)")
            }
        }
    }

    func testDraggingTheViewerUpOpensItAndDownClosesIt() {
        let up = StageDetent.settle(dragHeight: 500, phase: .viewer, screenHeight: screenHeight)
        XCTAssertEqual(up, StageSettlement(phase: .viewer, detent: .medium))

        let down = StageDetent.settle(dragHeight: 60, phase: .viewer, screenHeight: screenHeight)
        XCTAssertEqual(down, StageSettlement(phase: .viewer, detent: .peek))
    }

    /// Dragging the configurator to the floor is a request to leave it, not a
    /// request for a 180 pt configurator. It hands back to the room viewer.
    func testDraggingTheConfiguratorDownReturnsToTheRoomViewer() {
        let settlement = StageDetent.settle(
            dragHeight: 40, phase: .configurator, screenHeight: screenHeight)
        XCTAssertEqual(settlement, StageSettlement(phase: .viewer, detent: .peek))
    }

    func testDraggingTheReportDownRevealsTheRoomWithoutLeavingTheReport() {
        let settlement = StageDetent.settle(
            dragHeight: 0, phase: .results, screenHeight: screenHeight)
        XCTAssertEqual(settlement, StageSettlement(phase: .results, detent: .medium))
    }

    func testDraggingDoesNothingWhileTheEarthquakeIsRunning() {
        for height in [CGFloat(0), 200, 900] {
            XCTAssertEqual(
                StageDetent.settle(dragHeight: height, phase: .running, screenHeight: screenHeight),
                StageSettlement(phase: .running, detent: .hidden))
        }
    }

    /// The settlement must respect the *actual* peek height, not the nominal
    /// one, or a drag at accessibility text sizes snaps to the wrong detent.
    func testSettlementUsesTheSuppliedPeekHeight() {
        let tallPeek: CGFloat = 260
        let settlement = StageDetent.settle(
            dragHeight: 250, phase: .viewer, screenHeight: screenHeight, peek: tallPeek)
        XCTAssertEqual(settlement.detent, .peek)
    }

    // ─────────────────────────────────────────────────────────────────────
    // MARK: - S-13 inputs
    // ─────────────────────────────────────────────────────────────────────

    func testTheIntensitySliderCoversTheRangeThatMattersInAHouse() {
        XCTAssertEqual(StageModel.intensityRange.lowerBound, 5)
        XCTAssertEqual(StageModel.intensityRange.upperBound, 10)
        XCTAssertEqual(StageModel.intensity(fromSliderValue: 5), .v)
        XCTAssertEqual(StageModel.intensity(fromSliderValue: 10), .x)
        XCTAssertEqual(StageModel.intensity(fromSliderValue: 7.4), .vii)
        XCTAssertEqual(StageModel.intensity(fromSliderValue: 7.6), .viii)
    }

    func testIntensitySliderValuesOutsideTheScaleAreClamped() {
        XCTAssertEqual(StageModel.intensity(fromSliderValue: -40), .iii)
        XCTAssertEqual(StageModel.intensity(fromSliderValue: 400), .x)
    }

    /// The gradient under the thumb never goes backwards as the shaking gets
    /// worse — colour is a second channel for severity, so it must agree.
    func testTheSliderBandNeverDecreasesAsIntensityRises() {
        var previous = LedgeRiskBand.low
        for value in stride(from: 5.0, through: 10.0, by: 0.5) {
            let band = StageModel.band(forSliderValue: value)
            XCTAssertGreaterThanOrEqual(
                LedgeRiskBand.allCases.firstIndex(of: band) ?? 0,
                LedgeRiskBand.allCases.firstIndex(of: previous) ?? 0,
                "Band went backwards at \(value)")
            previous = band
        }
        XCTAssertEqual(StageModel.band(forSliderValue: 10), .severe)
    }

    /// The slider's chip and the intensity pill sit on the same line, so they
    /// must agree: "Severe" shaking cannot be labelled "High" beside it.
    func testTheSliderBandAgreesWithTheMercalliShakingLabel() {
        for value in stride(from: 5.0, through: 10.0, by: 1.0) {
            let level = StageModel.intensity(fromSliderValue: value)
            let band = StageModel.band(forSliderValue: value)
            if level.shakingLabel == "Severe" || level.rawValue > 8 {
                XCTAssertEqual(band, .severe, "MMI \(level.roman)")
            }
        }
        XCTAssertEqual(StageModel.band(forSliderValue: 8), .severe)
        XCTAssertEqual(StageModel.band(forSliderValue: 7), .high)
    }

    func testMagnitudeAndDistanceBandsRunInOppositeDirections() {
        XCTAssertEqual(StageConfiguratorSheet.magnitudeBand(5.2), .low)
        XCTAssertEqual(StageConfiguratorSheet.magnitudeBand(8.2), .severe)
        // Closer is worse.
        XCTAssertEqual(StageConfiguratorSheet.distanceBand(4), .severe)
        XCTAssertEqual(StageConfiguratorSheet.distanceBand(90), .low)
    }

    /// Every record has to move the seed, or the picker is a lie: switching
    /// records has to produce a different shake.
    func testEveryGroundMotionRecordProducesADistinctSeed() {
        let offsets = StageGroundMotion.allCases.map(\.seedOffset)
        XCTAssertEqual(Set(offsets).count, offsets.count)
        XCTAssertEqual(StageGroundMotion.synthetic.seedOffset, 0)
    }

    func testShufflingTheSeedActuallyChangesIt() {
        let model = StageModel()
        let before = model.resolvedSeed
        model.shuffleSeed()
        XCTAssertNotEqual(model.resolvedSeed, before)
    }

    func testChangingTheRecordChangesTheResolvedSeed() {
        let model = StageModel()
        let synthetic = model.resolvedSeed
        model.record = .kobe
        XCTAssertNotEqual(model.resolvedSeed, synthetic)
    }

    /// In magnitude mode the intensity is *derived*, not chosen — and the
    /// derivation has to be monotone in distance or the readout is nonsense.
    func testMagnitudeModeDerivesAWeakerShakeFurtherAway() {
        let model = StageModel()
        model.mode = .magnitude
        model.magnitude = 7.0
        model.distanceKm = 5
        let near = model.groundPGAInG
        model.distanceKm = 80
        let far = model.groundPGAInG
        XCTAssertGreaterThan(near, far)
        XCTAssertGreaterThan(model.selectedIntensity.rawValue, 0)
    }

    /// The floor value is the one the user acts on, and it is always the ground
    /// value times the building's own amplification — never re-derived.
    func testFloorAccelerationIsTheGroundValueTimesTheBuildingAmplification() async {
        let model = StageModel()
        var room = RoomFixtures.dangerousBedroom
        room.building = BuildingContext(floor: 3, totalStoreys: 4, soil: .soft, floorSurface: .carpet)
        await model.prepare(room: room, assessment: nil, defaultIntensity: .viii)

        XCTAssertEqual(model.floorAmplification, room.building.floorAmplification, accuracy: 1e-9)
        XCTAssertEqual(model.floorPGAInG,
                       model.groundPGAInG * room.building.floorAmplification,
                       accuracy: 1e-9)
        XCTAssertGreaterThan(model.floorPGAInG, model.groundPGAInG)
    }

    // ─────────────────────────────────────────────────────────────────────
    // MARK: - Copy
    // ─────────────────────────────────────────────────────────────────────

    func testHazardCountsAreCountedInEnglish() {
        XCTAssertEqual(StageModel.hazardCountPhrase(0), "Nothing falls")
        XCTAssertEqual(StageModel.hazardCountPhrase(1), "1 hazard")
        XCTAssertEqual(StageModel.hazardCountPhrase(2), "2 hazards")
        XCTAssertEqual(StageModel.hazardCountPhrase(11), "11 hazards")
    }

    /// SPEC §1.1: numbers always carry units and context.
    func testEveryAccelerationReadoutCarriesItsUnit() {
        for value in [0.0, 0.013, 0.34, 1.24, 2.0] {
            let label = StageModel.pgaLabel(value)
            XCTAssertTrue(label.hasSuffix(" g"), "\(label) has no unit")
            XCTAssertNotNil(Double(label.replacingOccurrences(of: " g", with: "")))
        }
    }

    func testIntensityPhraseNamesTheNumeralAndTheFeeling() {
        let phrase = StageModel.intensityPhrase(.viii)
        XCTAssertTrue(phrase.contains("VIII"))
        XCTAssertTrue(phrase.contains("severe"))
        XCTAssertFalse(phrase.contains("MMI"), "Never show the acronym to a user")
    }

    /// The ground floor is not amplified, and claiming it is would be the
    /// single most persuasive *false* sentence in the app.
    func testTheAmplificationSentenceIsHonestOnTheGroundFloor() {
        let ground = StageModel.amplificationSentence(floor: 0, factor: 1.0)
        XCTAssertTrue(ground.contains("ground floor"))
        XCTAssertFalse(ground.contains("×"))

        let upper = StageModel.amplificationSentence(floor: 3, factor: 1.9)
        XCTAssertTrue(upper.contains("1.9×"))
    }

    func testRoomSubtitleReadsAsTheSpecificationWritesIt() {
        let building = BuildingContext(floor: 0, totalStoreys: 2,
                                       soil: .firm, floorSurface: .hardwood)
        XCTAssertEqual(
            StageModel.roomSubtitle(objectCount: 12, building: building),
            "12 objects · Ground floor of 2 · Hardwood")
        XCTAssertEqual(
            StageModel.roomSubtitle(objectCount: 1, building: building),
            "1 object · Ground floor of 2 · Hardwood")
    }

    func testRoomSubtitleNamesEveryStoreyCorrectly() {
        for (floor, expected) in [(0, "Ground floor"), (1, "1st floor"),
                                  (2, "2nd floor"), (3, "3rd floor"), (7, "7th floor")] {
            let building = BuildingContext(floor: floor, totalStoreys: 10)
            XCTAssertTrue(
                StageModel.roomSubtitle(objectCount: 3, building: building).contains(expected),
                "Floor \(floor) should read \(expected)")
        }
    }

    /// The live caption is the present progressive — what is happening now, in
    /// the words a person would use. Every ending gets its own sentence.
    func testTheLiveCaptionCoversEveryEndingAndUsesNoJargon() {
        let banned = ["overturn", "nonstructural", "displacement", "coefficient", "MMI"]
        for ending in DisplayContract.Ending.allCases {
            let marker = FailureMarker(objectID: UUID(), displayName: "Tall bookcase",
                                       time: 2.4, ending: ending, band: .severe)
            let caption = StageModel.liveCaption(for: marker)
            XCTAssertTrue(caption.hasPrefix("The tall bookcase is "), caption)
            for word in banned {
                XCTAssertFalse(caption.lowercased().contains(word.lowercased()),
                               "\(caption) contains jargon")
            }
        }
        let toppling = FailureMarker(objectID: UUID(), displayName: "Tall bookcase",
                                     time: 2.4, ending: .topples, band: .severe)
        XCTAssertEqual(StageModel.liveCaption(for: toppling), "The tall bookcase is going over")
    }

    func testTheTickerLineNamesWhatFellAndWhen() {
        let marker = FailureMarker(objectID: UUID(), displayName: "Tall bookcase",
                                   time: 2.44, ending: .topples, band: .severe)
        XCTAssertEqual(StageModel.tickerLine(for: marker), "Tall bookcase toppled — 2.4 s")
    }

    /// Mid-sentence a name is lower-cased — except when it is an acronym or a
    /// brand, where lower-casing it would look like a typo.
    func testNamesAreLoweredMidSentenceButAcronymsSurvive() {
        XCTAssertEqual(StageModel.spokenName("Tall bookcase"), "tall bookcase")
        XCTAssertEqual(StageModel.spokenName("TV"), "TV")
        XCTAssertEqual(StageModel.spokenName(""), "")
    }

    func testHazardSubtitlesCoverEveryBehaviour() {
        for behaviour in [RigidBlockSolver.Behaviour.stable, .slid, .rocked,
                          .overturned, .fellOffSupport, .restrained] {
            let text = StageModel.hazardSubtitle(
                behaviour: behaviour, impactEnergy: 1360, endangers: ["Bed"])
            XCTAssertFalse(text.isEmpty, "\(behaviour) has no subtitle")
            XCTAssertEqual(text.first?.isUppercase, true)
        }
    }

    /// Only the behaviours that actually put something on the floor get the
    /// "onto the …" clause and the impact energy. "Stays put onto the bed" is
    /// what a template writes and a person never does.
    func testOnlyFallingObjectsAreDescribedAsLandingOnSomething() {
        let toppling = StageModel.hazardSubtitle(
            behaviour: .overturned, impactEnergy: 1360, endangers: ["Bed"])
        XCTAssertEqual(toppling, "Topples onto the bed · 1360 J of impact")

        for quiet in [RigidBlockSolver.Behaviour.stable, .slid, .rocked, .restrained] {
            let text = StageModel.hazardSubtitle(
                behaviour: quiet, impactEnergy: 1360, endangers: ["Bed"])
            XCTAssertFalse(text.contains("onto"), "\(quiet): \(text)")
            XCTAssertFalse(text.contains("J of impact"), "\(quiet): \(text)")
        }

        XCTAssertEqual(
            StageModel.hazardSubtitle(behaviour: .stable, impactEnergy: 0, endangers: []),
            "Stays put")
        XCTAssertEqual(
            StageModel.hazardSubtitle(behaviour: .overturned, impactEnergy: 0, endangers: []),
            "Topples")
    }

    // ─────────────────────────────────────────────────────────────────────
    // MARK: - Camera
    // ─────────────────────────────────────────────────────────────────────

    func testCameraInterpolationHitsBothEndpoints() {
        let a = StageCameraState(yaw: 0.2, pitch: 0.1, distance: 4,
                                 target: SIMD3(0, 1, 0))
        let b = StageCameraState(yaw: 1.4, pitch: 0.5, distance: 9,
                                 target: SIMD3(2, 0.5, -1))
        let start = StageModel.interpolate(a, b, 0)
        let end = StageModel.interpolate(a, b, 1)
        XCTAssertEqual(start.distance, a.distance, accuracy: 1e-5)
        XCTAssertEqual(end.distance, b.distance, accuracy: 1e-5)
        XCTAssertEqual(end.target.x, b.target.x, accuracy: 1e-5)
        XCTAssertEqual(end.yaw, b.yaw, accuracy: 1e-4)
    }

    /// A pan takes the shortest way round; without this a camera at +170°
    /// heading to −170° sweeps 340° through the whole room.
    func testCameraPanTakesTheShortestWayRound() {
        let a = StageCameraState(yaw: 3.0)
        let b = StageCameraState(yaw: -3.0)
        let mid = StageModel.interpolate(a, b, 0.5)
        XCTAssertGreaterThan(abs(mid.yaw), 3.0,
                             "The pan went the long way round through zero")
    }

    func testInterpolationClampsOutsideZeroToOne() {
        let a = StageCameraState(distance: 3)
        let b = StageCameraState(distance: 8)
        XCTAssertEqual(StageModel.interpolate(a, b, -5).distance, a.distance, accuracy: 1e-5)
        XCTAssertEqual(StageModel.interpolate(a, b, 5).distance, b.distance, accuracy: 1e-5)
    }

    func testEaseOutStaysInsideItsRangeAndIsMonotone() {
        var previous = -1.0
        for t in stride(from: -0.5, through: 1.5, by: 0.05) {
            let value = StageModel.easeOut(t)
            XCTAssertGreaterThanOrEqual(value, 0)
            XCTAssertLessThanOrEqual(value, 1)
            XCTAssertGreaterThanOrEqual(value, previous - 1e-9)
            previous = value
        }
    }

    /// The taller the sheet, the further the camera drops its look-at point and
    /// the further back it sits — otherwise the report covers the room it is
    /// describing.
    func testTheCameraGetsOutOfTheSheetsWayAsItGrows() {
        let small = StageModel.cameraDrop(forSheetFraction: 0.2, distance: 9)
        let large = StageModel.cameraDrop(forSheetFraction: 0.92, distance: 9)
        XCTAssertGreaterThan(large, small)
        XCTAssertEqual(StageModel.cameraDrop(forSheetFraction: 0, distance: 9), 0)

        XCTAssertEqual(StageModel.cameraPullback(forSheetFraction: 0),
                       StageModel.cameraBaseMargin, accuracy: 1e-9)
        XCTAssertGreaterThan(StageModel.cameraBaseMargin, 1,
                             "The room must never run out to the screen edge")
        XCTAssertGreaterThan(StageModel.cameraPullback(forSheetFraction: 0.92),
                             StageModel.cameraPullback(forSheetFraction: 0.2))
    }

    /// The drop is not a magic constant: it is the world distance that moves the
    /// subject up by half the sheet's own fraction of the display, which is what
    /// centres it in the strip the sheet leaves behind.
    func testTheCameraDropIsHalfTheSheetFractionOfTheVisibleWorld() {
        let distance = 9.0
        let verticalExtent = 2 * distance * tan(50.0 * .pi / 360)
        for fraction in [0.1, 0.24, 0.58, 0.92] {
            XCTAssertEqual(
                Double(StageModel.cameraDrop(forSheetFraction: fraction, distance: distance)),
                fraction / 2 * verticalExtent * StageModel.cameraDropDamping,
                accuracy: 1e-4)
        }
    }

    /// Full centring lifts the room out of the top of the frame once the sheet
    /// passes half the screen, so the shift is deliberately damped.
    func testTheCameraDropIsDampedRatherThanFullyCentring() {
        XCTAssertGreaterThan(StageModel.cameraDropDamping, 0)
        XCTAssertLessThan(StageModel.cameraDropDamping, 1)
        let distance = 9.0
        let full = 0.58 / 2 * 2 * distance * tan(50.0 * .pi / 360)
        XCTAssertLessThan(
            Double(StageModel.cameraDrop(forSheetFraction: 0.58, distance: distance)),
            full)
    }

    /// A pitch that is too low puts the near wall across the bottom third of
    /// every shot; too high and the room reads as a floor plan.
    func testTheViewerPitchIsAboveTheDefaultFramingAngleAndBelowTopDown() {
        XCTAssertGreaterThan(StageModel.viewerPitch, 0.42)
        XCTAssertLessThan(StageModel.viewerPitch, 0.9)
        XCTAssertEqual(StageCameraState.clampPitch(StageModel.viewerPitch),
                       StageModel.viewerPitch)
    }

    func testTheMediumShotFramesTheObjectItIsAbout() {
        let room = RoomFixtures.dangerousBedroom
        let scenario = SimulationScenario.build(room: room, assessment: nil, intensity: .viii)
        guard let body = scenario.bodies.first else { return XCTFail("No bodies") }

        let shot = StageModel.mediumShot(of: body, from: StageCameraState())
        XCTAssertEqual(shot.target.x, body.placement.centre.x, accuracy: 1e-5)
        XCTAssertEqual(shot.target.z, body.placement.centre.z, accuracy: 1e-5)
        XCTAssertFalse(shot.isUserControlled)
        XCTAssertGreaterThanOrEqual(shot.distance, 1.6)
    }

    func testDirectorCueTimesMatchTheSpecification() {
        XCTAssertEqual(StageModel.directorWideSeconds, 2.0)
        XCTAssertEqual(StageModel.directorCloseSeconds, 2.5)
        XCTAssertEqual(StageModel.countdownStepSeconds, 0.25)
        XCTAssertEqual(StageModel.settleSeconds, 0.5)
    }

    // ─────────────────────────────────────────────────────────────────────
    // MARK: - Model lifecycle
    // ─────────────────────────────────────────────────────────────────────

    /// S-12 idle: the stage builds, and it builds *without* an assessment, so
    /// nothing is tinted and nothing shakes until the user asks for it.
    func testPreparingTheIdleStageBuildsAnUntintedScene() async {
        let model = StageModel()
        let room = RoomFixtures.dangerousBedroom
        await model.prepare(room: room, assessment: nil, defaultIntensity: .vii)

        XCTAssertEqual(model.sceneState, .ready)
        XCTAssertNotNil(model.controller.stage)
        XCTAssertNil(model.controller.assessment,
                     "The idle stage must not carry a verdict")
        XCTAssertFalse(model.controller.isPlaying)
        XCTAssertEqual(model.runPhase, .idle)
    }

    func testPreparingSeedsTheConfiguratorFromTheUsersDefaultIntensity() async {
        let model = StageModel()
        await model.prepare(room: RoomFixtures.kitchen, assessment: nil, defaultIntensity: .vi)
        XCTAssertEqual(model.selectedIntensity, .vi)
    }

    /// A room that already has a report opens the configurator at the intensity
    /// it was judged at, not at a default that would silently change the answer.
    func testPreparingSeedsFromAnExistingAssessmentInsteadOfTheDefault() async {
        let model = StageModel()
        let room = RoomFixtures.dangerousBedroom
        let assessment = RiskEngine(ensembleSize: 2).assess(room: room, intensity: .ix)
        await model.prepare(room: room, assessment: assessment, defaultIntensity: .vi)
        XCTAssertEqual(model.selectedIntensity, .ix)
        XCTAssertEqual(model.resolvedSeed, assessment.seed)
    }

    /// "Run again returns to S-13 with state preserved and no reprocessing."
    /// Preparing the same room twice must not rebuild the scene.
    func testPreparingTheSameRoomTwiceDoesNotRebuildTheStage() async {
        let model = StageModel()
        let room = RoomFixtures.dangerousBedroom
        await model.prepare(room: room, assessment: nil, defaultIntensity: .vii)
        let firstStage = model.controller.stage
        model.intensityValue = 10
        await model.prepare(room: room, assessment: nil, defaultIntensity: .vii)

        XCTAssertTrue(firstStage === model.controller.stage,
                      "The stage must not be rebuilt for a room already on it")
        XCTAssertEqual(model.selectedIntensity, .x,
                       "Re-entering must not reset what the user chose")
    }

    /// "See the report" loads the risk-tinted settled stage, and it does it
    /// without replaying anything.
    func testPreparingResultsTintsTheStageAndLandsFinished() async {
        let model = StageModel()
        let room = RoomFixtures.dangerousBedroom
        let assessment = RiskEngine(ensembleSize: 2).assess(room: room, intensity: .viii)
        await model.prepareResults(room: room, assessment: assessment)

        XCTAssertEqual(model.sceneState, .ready)
        XCTAssertEqual(model.controller.assessment?.id, assessment.id)
        XCTAssertEqual(model.runPhase, .finished)
        XCTAssertFalse(model.controller.isPlaying)
    }

    /// The screen starts a run when it lands in `.running` with nothing
    /// playing, so `run` has to claim the model **synchronously** — otherwise
    /// the phase change that follows it starts a second run over the first.
    func testStartingARunClaimsTheModelBeforeItSuspends() async {
        let model = StageModel()
        let room = RoomFixtures.dangerousBedroom
        await model.prepare(room: room, assessment: nil, defaultIntensity: .viii)

        model.run(room: room, assessment: nil, reduceMotion: true,
                  hapticsEnabled: false, onFinish: {})
        XCTAssertNotEqual(model.runPhase, .idle,
                          "A second caller would see an idle model and start again")
        XCTAssertTrue(model.runPhase.isCounting)
        model.cancelRun()
    }

    func testCancellingARunLeavesTheStageAtRest() async {
        let model = StageModel()
        await model.prepare(room: RoomFixtures.dangerousBedroom,
                            assessment: nil, defaultIntensity: .viii)
        model.cancelRun()
        XCTAssertEqual(model.runPhase, .idle)
        XCTAssertFalse(model.controller.isPlaying)
        XCTAssertEqual(model.reachedAccelerationInG, 0)
        XCTAssertTrue(model.liveCaption.isEmpty)
    }

    /// A room with no walls and no objects cannot make a mesh worth showing —
    /// and SPEC S-12 says that is a floor-plan fallback, never an error screen.
    func testAnEmptyRoomStillLeavesTheScreenUsable() async {
        let model = StageModel()
        var room = RoomFixtures.dangerousBedroom
        room.objects = []
        room.surfaces = []
        await model.prepare(room: room, assessment: nil, defaultIntensity: .vii)
        XCTAssertNotEqual(model.runPhase, .playing)
        XCTAssertEqual(model.roomSubtitle,
                       StageModel.roomSubtitle(objectCount: 0, building: room.building))
    }

    func testTheMeterIsNormalisedAndNeverEscapesItsTrack() async {
        let model = StageModel()
        await model.prepare(room: RoomFixtures.dangerousBedroom,
                            assessment: nil, defaultIntensity: .viii)
        XCTAssertGreaterThanOrEqual(model.meterFraction, 0)
        XCTAssertLessThanOrEqual(model.meterFraction, 1)
        XCTAssertGreaterThanOrEqual(model.meterPeakFraction, 0)
        XCTAssertLessThanOrEqual(model.meterPeakFraction, 1)
    }

    // ─────────────────────────────────────────────────────────────────────
    // MARK: - Floor-plan fallback
    // ─────────────────────────────────────────────────────────────────────

    /// The fallback has to fit the room inside the view whatever shape either
    /// of them is, or the "error" state is worse than the error.
    func testTheFloorPlanFitsTheRoomInsideTheViewport() {
        let room = RoomFixtures.dangerousBedroom
        for size in [CGSize(width: 393, height: 852), CGSize(width: 852, height: 393)] {
            let plan = StagePlanGeometry(room: room, size: size)
            for object in room.objects {
                let rect = plan.rect(centre: object.placement.centre,
                                     width: object.extents.width,
                                     depth: object.extents.depth)
                XCTAssertGreaterThan(rect.midX, 0)
                XCTAssertLessThan(rect.midX, size.width)
                XCTAssertGreaterThan(rect.midY, 0)
                XCTAssertLessThan(rect.midY, size.height)
            }
        }
    }

    func testTheFloorPlanSurvivesARoomWithNothingInIt() {
        let plan = StagePlanGeometry(room: nil, size: CGSize(width: 393, height: 852))
        let point = plan.point(x: 0, z: 0)
        XCTAssertEqual(point.x, 393 / 2, accuracy: 1e-6)
        XCTAssertEqual(point.y, 852 / 2, accuracy: 1e-6)
        XCTAssertFalse(plan.scale.isNaN)
    }
}
