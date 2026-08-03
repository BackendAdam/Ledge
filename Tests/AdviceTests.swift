import XCTest
@testable import Ledge

/// Tests for the mitigation layer: the FEMA E-74 advice library, the ASCE 7-16
/// anchorage sizing, and the fix-it plan.
///
/// The advice is the payoff of the whole app — the user has just watched their
/// bedroom destroy itself and now needs to know exactly what to do about it — so
/// these assertions are about *content* as much as about code. A test that only
/// checked "returns a non-empty array" would pass on a library that told
/// everyone to buy "some screws".
final class AdviceTests: XCTestCase {

    // A generic box used for the coverage sweep: tall enough to be interesting,
    // small enough to be plausible for any type in the catalogue.
    private let sweepSize: (w: Float, h: Float, d: Float) = (0.8, 1.2, 0.5)

    private func onlyObject(_ room: ScannedRoom) throws -> ScannedObject {
        try XCTUnwrap(room.objects.first)
    }

    private func object(_ room: ScannedRoom, _ type: ObjectType) throws -> ScannedObject {
        try XCTUnwrap(room.objects.first { $0.type == type },
                      "fixture has no \(type.displayName)")
    }

    // MARK: - Coverage

    func testEveryObjectTypeYieldsAdvice() throws {
        for type in ObjectType.allCases {
            let room = RoomFixtures.isolated(type, size: sweepSize)
            let object = try onlyObject(room)
            let advice = MitigationLibrary.advice(for: object, risk: nil, in: room)
            XCTAssertFalse(
                advice.isEmpty,
                "\(type.rawValue) has no mitigation advice — every object the app can "
                + "name must have something the user can do about it")
        }
    }

    func testEveryPieceOfAdviceIsUsable() throws {
        for mitigation in MitigationLibrary.all {
            XCTAssertFalse(mitigation.title.isEmpty, "\(mitigation.id) has no title")
            XCTAssertFalse(mitigation.summary.isEmpty, "\(mitigation.id) has no summary")
            XCTAssertGreaterThanOrEqual(
                mitigation.steps.count, 2,
                "\(mitigation.id) needs step-by-step instructions, not a slogan")
            XCTAssertTrue(
                mitigation.femaReference.hasPrefix("FEMA E-74"),
                "\(mitigation.id) must cite the standard it comes from")
            XCTAssertFalse(mitigation.symbolName.isEmpty, "\(mitigation.id) has no symbol")
            XCTAssertGreaterThan(mitigation.minutes, 0, "\(mitigation.id) takes no time?")
            XCTAssertGreaterThanOrEqual(
                mitigation.estimatedCostUSD.lowerBound, 0, "\(mitigation.id) has a negative cost")
        }
    }

    func testHardwareIsSpecifiedNotHandWaved() {
        // "Some screws" is how a bookcase ends up attached to plasterboard.
        // Every part must carry a dimension, a rating, or a standard.
        let digits = CharacterSet.decimalDigits
        for mitigation in MitigationLibrary.all {
            for part in mitigation.hardware {
                XCTAssertGreaterThan(part.quantity, 0, "\(part.id) has no quantity")
                XCTAssertFalse(part.specification.isEmpty, "\(part.id) has no specification")
                XCTAssertNotNil(
                    part.specification.rangeOfCharacter(from: digits),
                    "\(part.id) specification '\(part.specification)' has no numbers in it — "
                    + "that is not a specification, that is a hint")
            }
        }
    }

    func testCatalogueIDsAreUnique() {
        let ids = MitigationLibrary.all.map(\.id)
        XCTAssertEqual(Set(ids).count, ids.count, "duplicate mitigation IDs in the catalogue")
        for id in ids {
            XCTAssertNotNil(MitigationLibrary.mitigation(id: id))
        }
    }

    func testAdviceIsDeduplicated() throws {
        for room in RoomFixtures.all {
            for object in room.objects {
                let ids = MitigationLibrary.advice(for: object, risk: nil, in: room).map(\.id)
                XCTAssertEqual(
                    Set(ids).count, ids.count,
                    "\(object.type.rawValue) in \(room.name) gets the same advice twice")
            }
        }
    }

    // MARK: - The E-74 table, item by item

    private func adviceText(_ type: ObjectType,
                            size: (w: Float, h: Float, d: Float)? = nil) throws -> String {
        let room = RoomFixtures.isolated(type, size: size ?? sweepSize)
        let object = try onlyObject(room)
        return MitigationLibrary.advice(for: object, risk: nil, in: room)
            .map(\.searchableText).joined(separator: " ").lowercased()
    }

    func testWaterHeatersAlwaysMentionStrapsAndFlexibleConnectors() throws {
        for type in [ObjectType.waterHeater, .waterHeaterGas] {
            let text = try adviceText(type, size: (0.56, 1.5, 0.56))
            XCTAssertTrue(text.contains("strap"),
                          "\(type.rawValue) advice must tell the user to strap it")
            XCTAssertTrue(text.contains("flexible"),
                          "\(type.rawValue) advice must require flexible connectors")
            XCTAssertTrue(text.contains("upper") && text.contains("lower"),
                          "E-74 §6.5.1 requires TWO straps, upper and lower third")
            XCTAssertTrue(text.contains("plumber's tape") || text.contains("24-gauge"),
                          "the strapping specification must be given")
        }
    }

    func testWaterHeaterAdviceStatesTheLegalRequirement() {
        let text = MitigationLibrary.waterHeaterStraps.searchableText.lowercased()
        XCTAssertTrue(text.contains("california"),
                      "strapping is legally required in California — say so")
        XCTAssertTrue(text.contains("19211") || text.contains("p2801.8"),
                      "cite the code, not just the state")
    }

    func testGasRangeAdviceCoversBothTheBracketAndTheConnector() throws {
        let text = try adviceText(.rangeGas, size: (0.76, 0.92, 0.66))
        XCTAssertTrue(text.contains("anti-tip"), "ANSI Z21.1 anti-tip bracket")
        XCTAssertTrue(text.contains("z21.1") || text.contains("ul 858"),
                      "cite the standard the bracket comes from")
        XCTAssertTrue(text.contains("flexible") && text.contains("gas"),
                      "a rigid gas connector on a range that moves is a house fire")
    }

    func testDressersGetAnASTMAntiTipKit() throws {
        let text = try adviceText(.dresser, size: (1.4, 0.85, 0.5))
        XCTAssertTrue(text.contains("f2057"),
                      "clothing storage units are tested to ASTM F2057 — cite it")
        XCTAssertTrue(text.contains("anti-tip"))
    }

    func testCabinetDoorsGetPositiveLatchesAndTheMagneticCatchWarning() {
        let text = MitigationLibrary.doorLatches.searchableText.lowercased()
        XCTAssertTrue(text.contains("positive latch") || text.contains("positive latches"))
        XCTAssertTrue(text.contains("magnetic catch"),
                      "ordinary magnetic catches release under shaking — the user has to be told")
    }

    func testMirrorsAndArtNeverGetASingleOpenHook() {
        let text = MitigationLibrary.closedHooks.searchableText.lowercased()
        XCTAssertTrue(text.contains("closed"), "closed hooks")
        XCTAssertTrue(text.contains("two"), "two-point mounting")
        XCTAssertTrue(text.contains("never a single open hook"),
                      "E-74 §6.4.4's headline instruction must appear verbatim")
    }

    func testLeaningMirrorsAreCalledOut() throws {
        let text = try adviceText(.mirrorLeaning, size: (0.6, 1.7, 0.05))
        XCTAssertTrue(text.contains("leaning"))
        XCTAssertTrue(text.contains("anchor") || text.contains("fix"),
                      "anchor it to the wall or take it out of the bedroom")
    }

    func testShelfContentsGetPuttyLipsAndLatches() {
        let putty = MitigationLibrary.museumPuttyAdvice.searchableText.lowercased()
        XCTAssertTrue(putty.contains("putty") || putty.contains("gel"))
        XCTAssertTrue(putty.contains("5 kg") || putty.contains("4–5 kg"),
                      "putty is rated for the small stuff only — quote the limit")
        let lip = MitigationLibrary.shelfLipAdvice.searchableText.lowercased()
        XCTAssertTrue(lip.contains("lip") || lip.contains("bungee") || lip.contains("bar"))
    }

    func testTelevisionsGetTetheredOnFurnitureAndStuddedOnWalls() throws {
        let onFurniture = try adviceText(.television, size: (1.23, 0.78, 0.25))
        XCTAssertTrue(onFurniture.contains("vesa"))
        XCTAssertTrue(onFurniture.contains("strap") || onFurniture.contains("tether"))

        let onWall = try adviceText(.televisionWallMounted, size: (1.23, 0.72, 0.07))
        XCTAssertTrue(onWall.contains("stud"))
        XCTAssertTrue(onWall.contains("4×") || onWall.contains("four times"),
                      "the mount has to be rated for four times the TV's weight")
    }

    func testEveryStructuralAnchorWarnsAboutDrywall() {
        // A drywall toggle carries 200–350 N; a lag into a stud carries ~2700 N.
        // Anywhere the app tells someone to screw into a wall, it must say which.
        let structural = [
            MitigationLibrary.anchorTallFurniture,
            MitigationLibrary.antiTipKitAdvice,
            MitigationLibrary.applianceStrapAdvice,
            MitigationLibrary.tvWallMountAdvice,
            MitigationLibrary.upperCabinetAnchor,
        ]
        for mitigation in structural {
            let warning = (mitigation.warning ?? "").lowercased()
            XCTAssertTrue(
                warning.contains("stud"),
                "\(mitigation.id) must tell the user to find the stud")
            XCTAssertTrue(
                warning.contains("2,700") || warning.contains("2700")
                    || warning.contains("200–350"),
                "\(mitigation.id) must give the numbers: a toggle is not a lag screw")
        }
    }

    func testAnchorSpecifiesRealScrewsNotSomeScrews() {
        let text = MitigationLibrary.anchorTallFurniture.searchableText.lowercased()
        XCTAssertTrue(text.contains("6 mm × 65 mm") || text.contains("¼″ × 2½″"))
        XCTAssertTrue(text.contains("400 mm") || text.contains("16″"),
                      "studs are at 400 mm centres and the user needs to know")
    }

    func testCastoredFurnitureIsToldToLockTheWheels() throws {
        for type in [ObjectType.pianoUpright, .officeChair] {
            let text = try adviceText(type, size: (1.5, 1.3, 0.6))
            XCTAssertTrue(text.contains("castor") || text.contains("wheel"),
                          "\(type.rawValue) rolls — say so")
        }
    }

    func testFloorLampsAndTallPlantsAreToldToMove() throws {
        for type in [ObjectType.floorLamp, .plantPotLarge] {
            let ids = try adviceIDs(type, size: (0.35, 1.65, 0.35))
            XCTAssertTrue(ids.contains("relocate-tall-light"),
                          "\(type.rawValue) should be relocated, not bracketed")
        }
    }

    func testHangingFixturesGetASafetyCable() {
        let text = MitigationLibrary.hangingFixtureCable.searchableText.lowercased()
        XCTAssertTrue(text.contains("safety cable") || text.contains("cable"))
        XCTAssertTrue(text.contains("closed"), "closed hooks on hanging fixtures too")
    }

    func testAquariumsAreCalledOut() throws {
        let text = try adviceText(.aquarium, size: (1.2, 0.6, 0.5))
        XCTAssertTrue(text.contains("strap"))
        XCTAssertTrue(text.contains("stand"), "the tank walking off its stand is the failure mode")
    }

    private func adviceIDs(_ type: ObjectType,
                           size: (w: Float, h: Float, d: Float)? = nil) throws -> [String] {
        let room = RoomFixtures.isolated(type, size: size ?? sweepSize)
        let object = try onlyObject(room)
        return MitigationLibrary.advice(for: object, risk: nil, in: room).map(\.id)
    }

    // MARK: - Nothing heavy above a bed

    func testAnythingAboveABedIsToldToMoveItFirst() throws {
        // The framed picture in the dangerous bedroom hangs directly over the
        // pillow. FEMA's single strongest instruction has to be the first thing
        // the app says, ahead of any bracket.
        let room = RoomFixtures.dangerousBedroom
        let picture = try object(room, .framedPicture)
        XCTAssertTrue(MitigationLibrary.isAboveSleepingPlace(picture, in: room),
                      "the fixture's picture is meant to be above the bed")

        let advice = MitigationLibrary.advice(for: picture, risk: nil, in: room)
        let first = try XCTUnwrap(advice.first)
        XCTAssertEqual(first.id, "remove-above-bed",
                       "got '\(first.id)' — moving it must come before anchoring it")
        XCTAssertTrue(first.effect.relocates)
        XCTAssertTrue(first.isFree, "the best advice in the app is also the free one")
    }

    func testTheMoveItAdviceSurvivesAFullAssessment() throws {
        let room = RoomFixtures.dangerousBedroom
        let assessment = RiskEngine(ensembleSize: 6).assess(room: room, intensity: .viii)
        let picture = try object(room, .framedPicture)
        let risk = try XCTUnwrap(assessment.risk(for: picture.id))
        let advice = MitigationLibrary.advice(for: picture, risk: risk, in: room)
        XCTAssertEqual(advice.first?.id, "remove-above-bed")
    }

    func testBedsThemselvesAreToldToKeepTheWallAboveThemBare() throws {
        let ids = try adviceIDs(.bed, size: (1.55, 0.6, 2.05))
        XCTAssertTrue(ids.contains("keep-above-bed-clear"))
        let text = MitigationLibrary.keepAboveBedClear.searchableText.lowercased()
        XCTAssertTrue(text.contains("nothing heavy above a bed")
                        || text.contains("no shelf, no picture"),
                      "state the rule plainly")
    }

    func testABookcaseBesideABedIsToldToMoveBeforeItIsToldToAnchor() throws {
        let room = RoomFixtures.dangerousBedroom
        let bookcase = try object(room, .bookshelfTall)
        let advice = MitigationLibrary.advice(for: bookcase, risk: nil, in: room)
        let ids = advice.map(\.id)
        let moveIndex = try XCTUnwrap(ids.firstIndex(of: "relocate-away-from-bed"),
                                      "rearranging the room is free and is the better fix")
        let anchorIndex = try XCTUnwrap(ids.firstIndex(of: "anchor-tall-furniture"))
        XCTAssertLessThan(moveIndex, anchorIndex)
    }

    // MARK: - Anchorage sizing (ASCE 7-16 Eq. 13.3-1)

    func testWorkedExampleFromTheSpec() {
        // §7.3.1: a 140 kg loaded bookcase on the second floor of a 2-storey
        // house (z/h = 0.5, S_DS = 1.0) needs 0.533 × 140 × 9.81 = 732 N,
        // split over two brackets = 366 N each.
        let requirement = AnchorageCalculator.worked140kgBookcaseOnSecondFloor
        XCTAssertEqual(requirement.heightRatio, 0.5, accuracy: 1e-9)
        XCTAssertEqual(requirement.seismicCoefficient, 0.5333, accuracy: 0.0005)
        XCTAssertEqual(requirement.designForceNewtons, 732, accuracy: 3)
        XCTAssertEqual(requirement.forcePerFixingNewtons, 366, accuracy: 2)
        XCTAssertEqual(requirement.fixingCount, 2)
    }

    func testGroundFloorIsGovernedByTheLowerBound() {
        // z/h = 0 gives 0.4 × 1.0 × 1.0 / 1.5 = 0.267, and the code floor of
        // 0.30·S_DS·I_p takes over.
        let ground = AnchorageCalculator.requirement(
            massKg: 140, context: BuildingContext(floor: 0, totalStoreys: 2))
        XCTAssertEqual(ground.seismicCoefficient, 0.30, accuracy: 1e-9)
        XCTAssertTrue(ground.lowerBoundGoverned)
        XCTAssertEqual(ground.designForceNewtons, 0.30 * 140 * Physics.g, accuracy: 0.5)
    }

    func testForceGrowsWithHeightInTheBuilding() {
        let masses = 100.0
        let ground = AnchorageCalculator.designForceNewtons(
            massKg: masses, context: BuildingContext(floor: 0, totalStoreys: 4))
        let top = AnchorageCalculator.designForceNewtons(
            massKg: masses, context: BuildingContext(floor: 3, totalStoreys: 4))
        XCTAssertGreaterThan(top, ground * 1.5,
                             "the same bookcase on the top floor needs materially more anchorage")
    }

    func testBothUnitSystemsAreReported() {
        // The user buys hardware labelled in pounds.
        let requirement = AnchorageCalculator.worked140kgBookcaseOnSecondFloor
        XCTAssertEqual(
            requirement.designForcePoundsForce,
            requirement.designForceNewtons / 4.4482216152605, accuracy: 0.01)
        XCTAssertEqual(requirement.designForcePoundsForce, 164.6, accuracy: 1.0)
        XCTAssertTrue(requirement.summary.contains("lbf"))
    }

    func testALagScrewIntoAStudIsAdequateAndADrywallToggleIsNot() throws {
        let requirement = AnchorageCalculator.worked140kgBookcaseOnSecondFloor
        let lag = try XCTUnwrap(requirement.verdicts.first { $0.fixing == .lagScrewIntoStud })
        XCTAssertTrue(lag.isAdequate, "2.7 kN against a 366 N demand is comfortable")
        XCTAssertGreaterThan(lag.utilisation, 5)

        let toggle = try XCTUnwrap(requirement.verdicts.first { $0.fixing == .drywallToggle })
        XCTAssertFalse(toggle.isAdequate, "a 200 N toggle cannot carry 366 N")
        XCTAssertEqual(requirement.recommendedFixing, .lagScrewIntoStud)

        let warning = try XCTUnwrap(requirement.plasterboardWarning)
        XCTAssertTrue(warning.lowercased().contains("stud"))
    }

    func testDrywallCapacitiesMatchTheCitedRange() {
        // §7.3.1 quotes a drywall toggle at 0.2–0.35 kN and a ¼" lag into a
        // stud at ~2.7 kN. Those numbers are what the app's verdicts rest on.
        XCTAssertEqual(FixingType.drywallToggle.capacityNewtons, 200, accuracy: 1)
        XCTAssertEqual(FixingType.drywallSnapToggle.capacityNewtons, 350, accuracy: 1)
        XCTAssertEqual(FixingType.lagScrewIntoStud.capacityNewtons, 2700, accuracy: 1)
        XCTAssertFalse(FixingType.drywallToggle.reachesStructure)
        XCTAssertTrue(FixingType.lagScrewIntoStud.reachesStructure)
    }

    func testWideOrHeavyPiecesGetMoreFixings() throws {
        let room = RoomFixtures.dangerousBedroom

        // 0.45 m wide, 18 kg: two brackets at the top corners is the E-74 minimum
        // and is all it needs.
        let nightstand = try object(room, .nightstand)
        XCTAssertEqual(AnchorageCalculator.recommendedFixingCount(for: nightstand), 2)

        // 0.80 m wide but 210 kg loaded: the load has to be split further.
        let bookcase = try object(room, .bookshelfTall)
        XCTAssertGreaterThanOrEqual(
            AnchorageCalculator.recommendedFixingCount(for: bookcase), 3,
            "a 200 kg bookcase needs more than two fixings")

        // 1.40 m wide: it crosses more than two studs, so use them.
        let dresser = try object(room, .dresser)
        XCTAssertGreaterThanOrEqual(
            AnchorageCalculator.recommendedFixingCount(for: dresser), 3,
            "a 1.4 m wide piece crosses more than two studs")

        // More fixings means less force on each one.
        let one = AnchorageCalculator.requirement(massKg: 140, context: room.building, fixings: 2)
        let many = AnchorageCalculator.requirement(massKg: 140, context: room.building, fixings: 4)
        XCTAssertEqual(one.designForceNewtons, many.designForceNewtons, accuracy: 1e-9)
        XCTAssertLessThan(many.forcePerFixingNewtons, one.forcePerFixingNewtons)
    }

    func testRealObjectAnchorageIsFinite() throws {
        for room in RoomFixtures.all {
            for object in room.objects {
                let requirement = AnchorageCalculator.requirement(for: object, in: room)
                XCTAssertTrue(requirement.designForceNewtons.isFinite)
                XCTAssertGreaterThan(requirement.designForceNewtons, 0)
                XCTAssertGreaterThanOrEqual(requirement.fixingCount, 2)
            }
        }
    }

    // MARK: - The fix-it plan

    private let planEngine = RiskEngine(ensembleSize: 6)

    private func plan(_ room: ScannedRoom, at intensity: MercalliIntensity = .viii) -> FixItPlan {
        let assessment = planEngine.assess(room: room, intensity: intensity)
        return Checklist.plan(for: assessment, room: room, engine: planEngine)
    }

    func testTheProjectedScoreIsAlwaysBetterThanTheCurrentOne() {
        // The before-and-after number is the single most motivating thing the
        // app can show, so it must never be a downgrade — and for a room with
        // real problems it must be a genuine improvement.
        for room in RoomFixtures.all {
            let p = plan(room)
            XCTAssertLessThanOrEqual(
                p.projectedScore, p.currentScore,
                "\(room.name): fixing things made the room worse")
            if !p.isEmpty {
                XCTAssertLessThan(
                    p.projectedScore, p.currentScore,
                    "\(room.name): \(p.items.count) fixes bought back nothing")
            }
        }
    }

    func testTheDangerousBedroomGetsAPlanThatChangesItsBand() {
        let p = plan(RoomFixtures.dangerousBedroom)
        XCTAssertFalse(p.isEmpty)
        XCTAssertGreaterThanOrEqual(p.currentBand, .high,
                                    "the fixture room is supposed to be dangerous")
        XCTAssertLessThan(p.projectedBand, p.currentBand,
                          "\(p.beforeAndAfter) — anchoring the bookcase has to move the band")
        XCTAssertGreaterThan(p.pointsSaved, 10)
    }

    func testTheBookcaseIsTheFirstThingInTheBedroomPlan() throws {
        let room = RoomFixtures.dangerousBedroom
        let p = plan(room)
        let bookcase = try object(room, .bookshelfTall)
        let first = try XCTUnwrap(p.items.first)
        XCTAssertEqual(first.objectID, bookcase.id,
                       "the plan leads with '\(first.objectName)' rather than the bookcase")
    }

    func testEveryHighRiskObjectAppearsInThePlan() {
        for room in RoomFixtures.all {
            let assessment = planEngine.assess(room: room, intensity: .viii)
            let p = Checklist.plan(for: assessment, room: room, engine: planEngine)
            let planned = Set(p.items.map(\.objectID))
            for risk in assessment.risksNeedingAction {
                XCTAssertTrue(
                    planned.contains(risk.objectID),
                    "\(room.name): a \(risk.band.displayName) object has no entry in the plan")
            }
        }
    }

    func testTheWaterHeaterIsAtTheTopOfTheGaragePlan() throws {
        let room = RoomFixtures.garage
        let p = plan(room)
        let heater = try object(room, .waterHeaterGas)
        let entry = try XCTUnwrap(p.items.first { $0.objectID == heater.id })
        XCTAssertEqual(entry.mitigation.id, "water-heater-straps")
        XCTAssertTrue(entry.isPrimary)
        XCTAssertLessThan(entry.projectedScore, entry.currentScore)
    }

    func testThePlanIsGroupedIntoTripsAndTotalled() {
        let p = plan(RoomFixtures.dangerousBedroom)
        XCTAssertFalse(p.trips.isEmpty)

        // Every item belongs to exactly one trip.
        let tripItems = p.trips.flatMap(\.itemIDs)
        XCTAssertEqual(Set(tripItems), Set(p.items.map(\.id)))
        XCTAssertEqual(tripItems.count, p.items.count)

        // The totals are the sum of the parts.
        let expectedMinutes = p.items.reduce(0) { $0 + $1.mitigation.minutes }
        XCTAssertEqual(p.totalMinutes, expectedMinutes)
        let expectedLow = p.items.reduce(0.0) { $0 + $1.mitigation.estimatedCostUSD.lowerBound }
        XCTAssertEqual(p.estimatedCostUSD.lowerBound, expectedLow, accuracy: 0.001)

        XCTAssertFalse(p.headline.isEmpty)
        XCTAssertTrue(p.headline.contains("fix"))
        XCTAssertFalse(p.shoppingList.isEmpty)
    }

    func testFreeFixesAreIdentifiedAsFree() {
        let p = plan(RoomFixtures.dangerousBedroom)
        for item in p.freeItems {
            XCTAssertEqual(item.mitigation.costBand, .free)
            XCTAssertEqual(item.mitigation.venue, .nothingToBuy)
        }
        XCTAssertFalse(p.freeItems.isEmpty,
                       "a room this bad must have at least one free rearrangement to offer")
    }

    func testPlanIDsAreStableAcrossRuns() {
        let room = RoomFixtures.nursery
        let a = plan(room)
        let b = plan(room)
        XCTAssertEqual(a.items.map(\.id), b.items.map(\.id))
        XCTAssertEqual(a.projectedScore, b.projectedScore, accuracy: 1e-9)
    }

    func testASafeRoomProducesASmallPlanAndNoPanic() {
        let p = plan(RoomFixtures.safeLivingRoom, at: .vi)
        XCTAssertLessThanOrEqual(p.projectedScore, p.currentScore)
        XCTAssertLessThan(p.currentBand, .severe,
                          "the living room must not cry wolf at moderate shaking")
    }

    func testAnItemThatCannotBeScoredSaysSoRatherThanInventingANumber() {
        // Latching a cabinet door genuinely helps, but nothing in a rigid-block
        // solution knows about china. The plan must not pretend otherwise.
        let p = plan(RoomFixtures.kitchen)
        for item in p.items where !item.isPrimary {
            XCTAssertFalse(item.isScored)
            XCTAssertEqual(item.projectedScore, item.currentScore, accuracy: 1e-9)
        }
    }

    // MARK: - Applying an effect

    func testAnchoringAnObjectStopsItMoving() {
        let room = RoomFixtures.dangerousBedroom
        let bookcase = room.objects.first { $0.type == .bookshelfTall }!
        let fixed = Checklist.apply(
            MitigationEffect(setsAnchored: true), to: bookcase, in: room)
        XCTAssertTrue(fixed.isAnchored)
        XCTAssertFalse(fixed.canMove)
    }

    func testLoadingTheBottomShelfLowersTheCentreOfMass() {
        let room = RoomFixtures.dangerousBedroom
        let bookcase = room.objects.first { $0.type == .bookshelfTall }!
        let fixed = Checklist.apply(
            MitigationLibrary.loadBottomFirst.effect, to: bookcase, in: room)
        XCTAssertLessThan(fixed.centreOfMassHeight, bookcase.centreOfMassHeight)
        XCTAssertGreaterThan(fixed.centreOfMassHeight, 0)
        // A lower centre of mass raises the shaking it takes to start rocking.
        let before = MassEstimator.block(for: bookcase, in: room)
        let after = MassEstimator.block(for: fixed, in: room)
        XCTAssertGreaterThan(after.rockingThresholdInG, before.rockingThresholdInG)
    }

    func testRelocatingMovesAnObjectAwayFromTheBed() {
        let room = RoomFixtures.dangerousBedroom
        let picture = room.objects.first { $0.type == .framedPicture }!
        let moved = Checklist.relocated(picture, in: room)
        XCTAssertNotEqual(moved.placement.centre, picture.placement.centre)
        XCTAssertFalse(MitigationLibrary.isAboveSleepingPlace(moved, in: room),
                       "after relocating it must no longer hang over the bed")
    }

    // MARK: - Codable

    func testThePlanRoundTripsThroughJSON() throws {
        let p = plan(RoomFixtures.nursery)
        let data = try JSONEncoder().encode(p)
        let decoded = try JSONDecoder().decode(FixItPlan.self, from: data)
        XCTAssertEqual(decoded.items.map(\.id), p.items.map(\.id))
        XCTAssertEqual(decoded.projectedScore, p.projectedScore, accuracy: 1e-9)
    }
}
