import XCTest
import simd
@testable import Ledge

/// End-to-end assertions on the whole assessment stack: fixture room → mass
/// estimation → friction → ensemble of analytic solutions → risk score.
///
/// These are the tests that decide whether the app is *right*, as opposed to
/// whether it runs. Each one encodes a claim about the real world that an
/// earthquake engineer would recognise and sign off on.
final class RiskEngineTests: XCTestCase {

    let engine = RiskEngine()

    private func risk(_ room: ScannedRoom, _ type: ObjectType,
                      at intensity: MercalliIntensity) throws -> ObjectRisk {
        let assessment = engine.assess(room: room, intensity: intensity)
        let object = try XCTUnwrap(room.objects.first { $0.type == type },
                                   "fixture has no \(type.displayName)")
        return try XCTUnwrap(assessment.risk(for: object.id))
    }

    // MARK: - The headline scenario

    func testTallLoadedBookcaseBesideABedIsSevere() throws {
        // The archetypal furniture-tipover fatality: a 1.9 m loaded bookcase
        // within tipping distance of a pillow. Its base half-width is 0.15 m and
        // its centre of mass is near 1 m, so it starts rocking around 0.15 g —
        // reached at MMI VI, which is "the strongest shaking most people ever
        // feel". At MMI VIII it must be unambiguous.
        let r = try risk(RoomFixtures.dangerousBedroom, .bookshelfTall, at: .viii)
        XCTAssertEqual(r.band, .severe, "score was \(r.score)")
        XCTAssertGreaterThan(r.likelihood, 0.9)
        XCTAssertEqual(r.dominantBehaviour, .overturned)
        XCTAssertTrue(r.endangers.contains("Bed"),
                      "the bookcase must be recognised as reaching the bed")
    }

    func testTheBookcaseIsAlreadyDangerousAtModerateShaking() throws {
        // Its rocking threshold is around 0.15 g, and MMI VI spans 0.092–0.18 g.
        // The app would be lying if it called this safe at VI.
        let r = try risk(RoomFixtures.dangerousBedroom, .bookshelfTall, at: .vi)
        XCTAssertGreaterThanOrEqual(r.band, .high, "score was \(r.score)")
    }

    func testPictureHungAboveTheBedIsForcedHigh() throws {
        // FEMA E-74's single strongest piece of advice is that nothing goes
        // above where someone sleeps. A 4 kg picture would never score High on
        // energy alone, so this must come from the override.
        let r = try risk(RoomFixtures.dangerousBedroom, .framedPicture, at: .vii)
        XCTAssertGreaterThanOrEqual(r.band, .high)
        XCTAssertTrue(r.hasRegulatoryOverride)
        XCTAssertNotNil(r.overrideReason)
    }

    func testLeaningMirrorIsAlwaysAtLeastHigh() throws {
        let r = try risk(RoomFixtures.dangerousBedroom, .mirrorLeaning, at: .v)
        XCTAssertGreaterThanOrEqual(r.band, .high)
        XCTAssertTrue(r.hasRegulatoryOverride)
    }

    // MARK: - The other direction: not crying wolf

    func testLivingRoomOfSquatFurnitureStaysCalm() throws {
        let assessment = engine.assess(room: RoomFixtures.safeLivingRoom, intensity: .vi)
        let sofa = try XCTUnwrap(assessment.objectRisks.first {
            RoomFixtures.safeLivingRoom.object(id: $0.objectID)?.type == .sofa
        })
        let table = try XCTUnwrap(assessment.objectRisks.first {
            RoomFixtures.safeLivingRoom.object(id: $0.objectID)?.type == .coffeeTable
        })
        XCTAssertEqual(sofa.band, .low, "a sofa scored \(sofa.score)")
        XCTAssertEqual(table.band, .low, "a coffee table scored \(table.score)")
    }

    func testCorrectlyWallMountedTVIsNotTreatedAsATippingHazard() throws {
        let r = try risk(RoomFixtures.safeLivingRoom, .televisionWallMounted, at: .vii)
        XCTAssertNotEqual(r.dominantBehaviour, .overturned)
        XCTAssertLessThan(r.band, .severe)
    }

    func testAnchoredObjectsAreReportedAsStable() throws {
        let r = try risk(RoomFixtures.kitchen, .dishwasher, at: .ix)
        XCTAssertEqual(r.dominantBehaviour, .restrained)
        XCTAssertLessThan(r.likelihood, 0.15)
        XCTAssertEqual(r.reasons.first, "It's anchored, so it stays where it is.")
    }

    func testNothingMovesInAWeakEarthquake() throws {
        // MMI III is 0.0017–0.014 g. Nothing in a house has a movement threshold
        // that low. If anything reports moving here, a threshold is wrong.
        for room in RoomFixtures.all {
            let assessment = engine.assess(room: room, intensity: .iii)
            for risk in assessment.objectRisks {
                let object = room.object(id: risk.objectID)!
                XCTAssertTrue(
                    [.stable, .restrained].contains(risk.dominantBehaviour),
                    "\(object.type.displayName) in \(room.name) reported \(risk.dominantBehaviour.rawValue) at MMI III")
            }
        }
    }

    // MARK: - Regulatory overrides

    func testUnstrappedGasWaterHeaterIsForcedHigh() throws {
        // California Health & Safety Code §19211 requires strapping; over half
        // the residential fires after Northridge 1994 began at one of these.
        // Its in-room injury score alone would land it in Moderate.
        let r = try risk(RoomFixtures.garage, .waterHeaterGas, at: .vii)
        XCTAssertGreaterThanOrEqual(r.band, .high)
        XCTAssertTrue(r.hasRegulatoryOverride)
        XCTAssertTrue(r.overrideReason?.contains("strapped") ?? false)
    }

    func testGasRangeIsForcedHigh() throws {
        let r = try risk(RoomFixtures.kitchen, .rangeGas, at: .vi)
        XCTAssertGreaterThanOrEqual(r.band, .high)
        XCTAssertTrue(r.hasRegulatoryOverride)
    }

    // MARK: - Physical monotonicity, end to end

    func testEveryObjectsRiskIsEffectivelyMonotonicInIntensity() {
        // Stronger shaking must not make anything meaningfully safer: users
        // sweep the intensity slider constantly, and a visible inversion reads
        // as a bug.
        //
        // The tolerance is not slop. Overturning of a rocking block is genuinely
        // NON-monotonic in ground-motion amplitude — a larger pulse can leave a
        // block standing that a smaller one topples, because the block's
        // response depends on the phasing of the pulse against its own rocking
        // period (Makris & Roussos 2000, "Rocking response of rigid blocks under
        // near-source ground motions"; Zhang & Makris 2001). Demanding strict
        // monotonicity would be demanding something physically false. What the
        // app must guarantee is that no object's score wanders far enough for
        // the user to see it move backwards, and that the *band* never falls —
        // which is what this asserts.
        for room in RoomFixtures.all {
            var previousScore: [UUID: Double] = [:]
            var previousBand: [UUID: RiskBand] = [:]
            for intensity in MercalliIntensity.allCases {
                let assessment = engine.assess(room: room, intensity: intensity)
                for risk in assessment.objectRisks {
                    let name = room.object(id: risk.objectID)!.type.displayName
                    if let was = previousScore[risk.objectID] {
                        // Never more than 5% of the previous score, and never
                        // more than 4 points in absolute terms.
                        let allowed = min(max(was * 0.05, 1.0), 4.0)
                        XCTAssertGreaterThanOrEqual(
                            risk.score, was - allowed,
                            "\(name) in \(room.name) fell from \(was) to \(risk.score) going up to MMI \(intensity.roman)")
                    }
                    if let band = previousBand[risk.objectID] {
                        XCTAssertGreaterThanOrEqual(
                            risk.band, band,
                            "\(name) in \(room.name) dropped a band going up to MMI \(intensity.roman)")
                    }
                    previousScore[risk.objectID] = risk.score
                    previousBand[risk.objectID] = risk.band
                }
            }
        }
    }

    func testRoomScoreIsMonotonicInIntensity() {
        for room in RoomFixtures.all {
            var previous = -1.0
            for intensity in MercalliIntensity.allCases {
                let score = engine.assess(room: room, intensity: intensity).overallScore
                XCTAssertGreaterThanOrEqual(score, previous - 0.5,
                                            "\(room.name) fell at MMI \(intensity.roman)")
                previous = score
            }
        }
    }

    func testUpperFloorsAreMoreDangerousThanTheGroundFloor() throws {
        // ASCE 7-16 §13.3.1: the top floor sees three times the ground
        // acceleration. The same bookcase must score worse up there.
        var ground = RoomFixtures.dangerousBedroom
        ground.building = BuildingContext(floor: 0, totalStoreys: 12, soil: .firm, floorSurface: .hardwood)
        var top = RoomFixtures.dangerousBedroom
        top.building = BuildingContext(floor: 12, totalStoreys: 12, soil: .firm, floorSurface: .hardwood)

        let groundScore = engine.assess(room: ground, intensity: .v).overallScore
        let topScore = engine.assess(room: top, intensity: .v).overallScore
        XCTAssertGreaterThan(topScore, groundScore)
    }

    func testCarpetProtectsAgainstSlidingButNotAgainstTipping() throws {
        // Carpet raises friction from 0.30 to 0.70, which stops a squat heavy
        // object sliding. It does nothing for a slender one, whose failure mode
        // is rotation — a distinction the app must get right, because "put it on
        // a rug" is advice people actually give each other.
        let squat = (w: Float(0.90), h: Float(0.50), d: Float(0.45))
        let slender = (w: Float(0.40), h: Float(1.90), d: Float(0.30))

        let squatHard = try firstRisk(RoomFixtures.isolated(.trunk, size: squat, floor: .laminate), .viii)
        let squatSoft = try firstRisk(RoomFixtures.isolated(.trunk, size: squat, floor: .carpet), .viii)
        XCTAssertLessThan(squatSoft.slidingDisplacement, squatHard.slidingDisplacement)

        let slenderHard = try firstRisk(
            RoomFixtures.isolated(.bookshelfTall, size: slender, loading: .full, floor: .laminate), .viii)
        let slenderSoft = try firstRisk(
            RoomFixtures.isolated(.bookshelfTall, size: slender, loading: .full, floor: .carpet), .viii)
        XCTAssertEqual(slenderHard.dominantBehaviour, .overturned)
        XCTAssertEqual(slenderSoft.dominantBehaviour, .overturned,
                       "carpet must not be allowed to 'save' a slender bookcase")
    }

    func testLoadingAShelfMakesItWorse() throws {
        let size = (w: Float(0.80), h: Float(1.90), d: Float(0.30))
        let empty = try firstRisk(
            RoomFixtures.isolated(.bookshelfTall, size: size, loading: .empty), .vii)
        let full = try firstRisk(
            RoomFixtures.isolated(.bookshelfTall, size: size, loading: .full), .vii)
        XCTAssertGreaterThan(full.impactEnergy, empty.impactEnergy)
        XCTAssertGreaterThanOrEqual(full.score, empty.score)
    }

    func testSoftSoilRaisesRisk() throws {
        var firm = RoomFixtures.dangerousBedroom
        firm.building.soil = .rock
        var soft = RoomFixtures.dangerousBedroom
        soft.building.soil = .soft
        XCTAssertGreaterThanOrEqual(
            engine.assess(room: soft, intensity: .vi).overallScore,
            engine.assess(room: firm, intensity: .vi).overallScore)
    }

    // MARK: - Stacking

    func testTelevisionOnADresserRaisesTheDressersCentreOfMass() {
        let room = RoomFixtures.dangerousBedroom
        let dresser = room.objects.first { $0.type == .dresser }!
        let tv = room.objects.first { $0.type == .television }!

        let stacked = MassEstimator.objectsStacked(on: dresser, in: room)
        XCTAssertTrue(stacked.contains { $0.id == tv.id },
                      "the TV must be resolved as sitting on the dresser")

        let combined = MassEstimator.combinedCentreOfMassHeight(base: dresser, stacked: stacked)
        XCTAssertGreaterThan(combined, dresser.centreOfMassHeight,
                             "stacking must raise the combined centre of mass")
    }

    // MARK: - Determinism and reproducibility

    func testAssessmentIsFullyDeterministic() {
        for room in RoomFixtures.all {
            let a = engine.assess(room: room, intensity: .vii, seed: 4242)
            let b = engine.assess(room: room, intensity: .vii, seed: 4242)
            XCTAssertEqual(a.objectRisks.map(\.score), b.objectRisks.map(\.score),
                           "\(room.name) is not reproducible")
        }
    }

    func testEnsembleSizeDoesNotMoveTheAnswerMuch() {
        // If doubling the ensemble moves scores materially, 20 realisations is
        // too few and the reported likelihood is noise.
        let small = RiskEngine(ensembleSize: 20).assess(
            room: RoomFixtures.dangerousBedroom, intensity: .vii)
        let large = RiskEngine(ensembleSize: 60).assess(
            room: RoomFixtures.dangerousBedroom, intensity: .vii)
        for risk in small.objectRisks {
            let other = large.risk(for: risk.objectID)!
            XCTAssertEqual(risk.score, other.score, accuracy: 12.0,
                           "\(RoomFixtures.dangerousBedroom.object(id: risk.objectID)!.type.displayName) moved from \(risk.score) to \(other.score)")
        }
    }

    // MARK: - Output completeness

    func testEveryRiskCarriesAnExplanation() {
        for room in RoomFixtures.all {
            for risk in engine.assess(room: room, intensity: .vii).objectRisks {
                let name = room.object(id: risk.objectID)!.type.displayName
                XCTAssertFalse(risk.reasons.isEmpty, "\(name) has no explanation")
                XCTAssertTrue(risk.reasons.allSatisfy { !$0.isEmpty })
                XCTAssertFalse(risk.score.isNaN, "\(name) scored NaN")
                XCTAssertTrue((0...100).contains(risk.score), "\(name) scored \(risk.score)")
                XCTAssertTrue((0...1).contains(risk.likelihood))
            }
        }
    }

    func testConsequenceWeightsSumToOne() {
        let w = ConsequenceBreakdown.weights
        let total = w.impactEnergy + w.occupantExposure + w.fallHeight
            + w.egressBlockage + w.breakage + w.mass + w.secondaryHazard
        XCTAssertEqual(total, 1.0, accuracy: 1e-9)
    }

    func testRoomScoreIsDrivenByItsWorstObject() {
        // Ten safe chairs must not dilute one lethal bookcase.
        let bedroom = engine.assess(room: RoomFixtures.dangerousBedroom, intensity: .viii)
        XCTAssertEqual(bedroom.overallBand, .severe)
        XCTAssertGreaterThan(bedroom.overallScore, 70)
    }

    func testBandBoundariesAreExact() {
        XCTAssertEqual(RiskBand(score: 24.9), .low)
        XCTAssertEqual(RiskBand(score: 25.0), .moderate)
        XCTAssertEqual(RiskBand(score: 49.9), .moderate)
        XCTAssertEqual(RiskBand(score: 50.0), .high)
        XCTAssertEqual(RiskBand(score: 74.9), .high)
        XCTAssertEqual(RiskBand(score: 75.0), .severe)
    }

    // MARK: - Mass estimation

    func testEstimatedMassesAreRealistic() {
        // Spot-check against the manufacturer-spec table the catalogue is
        // built from. A loaded 0.80×0.30×1.90 bookcase is about 140 kg.
        let bookcase = MassEstimator.mass(
            type: .bookshelfTall,
            extents: Extents(width: 0.80, height: 1.90, depth: 0.30),
            loading: .partial)
        XCTAssertEqual(bookcase, 140, accuracy: 25)

        // The same unit empty is about 32 kg, and packed is about 210 kg.
        let empty = MassEstimator.mass(
            type: .bookshelfTall,
            extents: Extents(width: 0.80, height: 1.90, depth: 0.30),
            loading: .empty)
        XCTAssertEqual(empty, 35, accuracy: 12)

        // A French-door refrigerator, 0.91×1.78×0.78, is about 150 kg.
        let fridge = MassEstimator.mass(
            type: .refrigerator,
            extents: Extents(width: 0.91, height: 1.78, depth: 0.78))
        XCTAssertEqual(fridge, 150, accuracy: 40)

        // A 3-seat sofa, 2.10×0.85×0.90, is about 75 kg.
        let sofa = MassEstimator.mass(
            type: .sofa,
            extents: Extents(width: 2.10, height: 0.85, depth: 0.90))
        XCTAssertEqual(sofa, 75, accuracy: 25)
    }

    func testMassIsAlwaysClampedIntoThePlausibleRange() {
        // The clamp is what makes it safe to put a language model in front of
        // this: a wrong *type* is recoverable, an absurd *mass* is not.
        for type in ObjectType.allCases {
            let huge = MassEstimator.mass(
                type: type, extents: Extents(width: 10, height: 10, depth: 10), loading: .full)
            let tiny = MassEstimator.mass(
                type: type, extents: Extents(width: 0.01, height: 0.01, depth: 0.01), loading: .empty)
            XCTAssertTrue(type.massRange.contains(huge), "\(type) overflowed to \(huge) kg")
            XCTAssertTrue(type.massRange.contains(tiny), "\(type) underflowed to \(tiny) kg")
        }
    }

    func testEveryObjectTypeHasCoherentPriors() {
        for type in ObjectType.allCases {
            XCTAssertGreaterThan(type.densityPrior, 0, "\(type) has no density")
            XCTAssertLessThan(type.massRange.lowerBound, type.massRange.upperBound)
            XCTAssertTrue((0.1...0.9).contains(type.centreOfMassFraction),
                          "\(type) has an implausible centre of mass at \(type.centreOfMassFraction)")
            XCTAssertFalse(type.displayName.isEmpty)
            XCTAssertFalse(type.symbolName.isEmpty)
        }
    }

    func testEveryRoomPlanCategoryMapsToSomething() {
        let roomPlanCategories = [
            "storage", "refrigerator", "stove", "bed", "sink", "washerDryer",
            "toilet", "bathtub", "oven", "dishwasher", "table", "sofa", "chair",
            "fireplace", "television", "stairs",
        ]
        for raw in roomPlanCategories {
            let candidates = ObjectType.candidates(forRoomPlanCategory: raw)
            XCTAssertFalse(candidates.isEmpty, "\(raw) maps to nothing")
            XCTAssertNotEqual(ObjectType.fallback(forRoomPlanCategory: raw), .unknown,
                              "\(raw) has no sensible fallback")
        }
        XCTAssertEqual(ObjectType.fallback(forRoomPlanCategory: "nonsense"), .unknown)
    }

    // MARK: - Fixtures themselves

    func testFixturesAreGeometricallySane() {
        for room in RoomFixtures.all {
            XCTAssertFalse(room.surfaces.isEmpty, "\(room.name) has no walls")
            XCTAssertFalse(room.objects.isEmpty, "\(room.name) is empty")
            XCTAssertFalse(room.egressOpenings.isEmpty, "\(room.name) has no way out")
            XCTAssertGreaterThan(room.floorArea, 4, "\(room.name) is implausibly small")
            XCTAssertTrue((2.0...4.0).contains(room.ceilingHeight), "\(room.name) ceiling")

            for object in room.objects {
                XCTAssertGreaterThan(object.mass, 0, "\(object.type) has no mass")
                XCTAssertTrue(object.type.massRange.contains(object.mass))
                XCTAssertGreaterThan(object.centreOfMassHeight, 0)
                XCTAssertLessThanOrEqual(object.centreOfMassHeight, Double(object.extents.height))
                // Nothing may be floating or buried.
                let base = Double(object.placement.centre.y) - Double(object.extents.height) / 2
                if object.mounting == .freestanding {
                    XCTAssertEqual(base, object.supportHeight, accuracy: 0.01,
                                   "\(object.type.displayName) in \(room.name) is not resting on its support")
                }
            }
        }
    }

    func testFixturesRoundTripThroughJSON() throws {
        for room in RoomFixtures.all {
            let data = try JSONEncoder().encode(room)
            let restored = try JSONDecoder().decode(ScannedRoom.self, from: data)
            XCTAssertEqual(room, restored, "\(room.name) did not survive a round trip")
        }
    }

    // MARK: - Helpers

    private func firstRisk(_ room: ScannedRoom, _ intensity: MercalliIntensity) throws -> ObjectRisk {
        try XCTUnwrap(engine.assess(room: room, intensity: intensity).objectRisks.first)
    }
}

/// The geometry contract every other layer depends on.
final class PlacementTests: XCTestCase {

    func testYawRoundTripsThroughTheTransform() {
        // `Placement.transform` and `Placement(transform:)` must be exact
        // inverses. When they disagreed by a sign, every object with a yaw that
        // was not a multiple of π/2 was drawn mirrored on the 3D stage — and it
        // stayed invisible because the test fixtures are all axis-aligned, where
        // a mirrored box is the same box.
        for degrees in stride(from: -180.0, through: 180.0, by: 7.5) {
            let yaw = Float(degrees * .pi / 180)
            let original = Placement(centre: SIMD3(1.5, 0.8, -2.25), yaw: yaw)
            let restored = Placement(transform: original.transform)
            XCTAssertEqual(restored.centre.x, original.centre.x, accuracy: 1e-5)
            XCTAssertEqual(restored.centre.y, original.centre.y, accuracy: 1e-5)
            XCTAssertEqual(restored.centre.z, original.centre.z, accuracy: 1e-5)
            // Compare as a direction so ±π compares equal.
            XCTAssertEqual(cos(restored.yaw), cos(yaw), accuracy: 1e-5,
                           "yaw \(degrees)° did not round trip")
            XCTAssertEqual(sin(restored.yaw), sin(yaw), accuracy: 1e-5,
                           "yaw \(degrees)° did not round trip")
        }
    }

    func testLocalAxesPointWhereTheYawSaysTheyDo() {
        // yaw = 0: width along +X, depth along +Z.
        let identity = Placement(centre: .zero, yaw: 0)
        XCTAssertEqual(identity.transform.columns.0.x, 1, accuracy: 1e-6)
        XCTAssertEqual(identity.transform.columns.2.z, 1, accuracy: 1e-6)

        // yaw = 90°: the width axis has swung round to +Z.
        let quarter = Placement(centre: .zero, yaw: .pi / 2)
        XCTAssertEqual(quarter.transform.columns.0.z, 1, accuracy: 1e-6)
        XCTAssertEqual(quarter.transform.columns.0.x, 0, accuracy: 1e-6)
    }

    func testTransformIsRigid() {
        // No scale, no shear, right-handed — anything else would silently
        // resize furniture when the stage applies it.
        for degrees in stride(from: 0.0, to: 360.0, by: 15.0) {
            let m = Placement(centre: SIMD3(3, 1, 2), yaw: Float(degrees * .pi / 180)).transform
            let basis = simd_float3x3(
                SIMD3(m.columns.0.x, m.columns.0.y, m.columns.0.z),
                SIMD3(m.columns.1.x, m.columns.1.y, m.columns.1.z),
                SIMD3(m.columns.2.x, m.columns.2.y, m.columns.2.z))
            XCTAssertEqual(simd_length(basis.columns.0), 1, accuracy: 1e-5)
            XCTAssertEqual(simd_length(basis.columns.2), 1, accuracy: 1e-5)
            XCTAssertEqual(simd_dot(basis.columns.0, basis.columns.2), 0, accuracy: 1e-5)
            XCTAssertEqual(simd_determinant(basis), 1, accuracy: 1e-5)
        }
    }

    func testRotationQuaternionMatchesTheTransform() {
        for degrees in stride(from: -180.0, through: 180.0, by: 11.25) {
            let p = Placement(centre: .zero, yaw: Float(degrees * .pi / 180))
            let viaQuaternion = p.rotation.act(SIMD3<Float>(1, 0, 0))
            let m = p.transform
            let viaMatrix = SIMD3(m.columns.0.x, m.columns.0.y, m.columns.0.z)
            XCTAssertEqual(simd_distance(viaQuaternion, viaMatrix), 0, accuracy: 1e-5)
        }
    }
}
