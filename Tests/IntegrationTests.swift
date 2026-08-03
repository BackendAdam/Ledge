import RealityKit
import XCTest
import simd
@testable import Ledge

/// Cross-workstream invariants.
///
/// Every other test file verifies one module against its own contract. These
/// verify the *seams* — the places where two independently written modules have
/// to agree about the same physical fact, and where a disagreement is silent
/// rather than a compile error. Each of them is here because it caught, or
/// pins, a real divergence between two workstreams.
@MainActor
final class IntegrationTests: XCTestCase {

    // MARK: - Seam 1: the scan path and the frozen core's seating convention
    //
    // `ScannedObject` states an object's vertical position twice: once as
    // `placement.centre` (which `SceneBuilder` uses to put a RealityKit body in
    // the world) and once as `supportHeight` (which the risk engine and the
    // rigid-block solver use for fall height and `topHeight`). Nothing in the
    // frozen model type enforces that the two agree. `RoomFixtures` — the core's
    // own construction path, and therefore the app's convention — always does:
    //
    //     freestanding:  centre.y == supportHeight + height / 2
    //     wall-mounted:  centre.y == supportHeight        (the fixtures record
    //                                                      the centre for these)
    //
    // The converter used to resolve `supportHeight` (snapping a near-floor
    // object to zero, snapping a stacked object to its host's top) without
    // moving the centroid, so a scanned room could break the invariant that
    // every fixture room keeps.

    private func assertSeating(
        _ room: ScannedRoom, _ label: String,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        for object in room.objects {
            let centreY = Double(object.placement.centre.y)
            let half = Double(object.extents.height) / 2
            switch object.mounting {
            case .wallMounted, .suspended:
                XCTAssertEqual(
                    centreY, object.supportHeight, accuracy: 1e-5,
                    "\(label): \(object.type.displayName) is hung from above, so its "
                        + "centre height and its support height are the same number",
                    file: file, line: line)
            case .freestanding, .anchored, .leaning:
                XCTAssertEqual(
                    centreY - half, object.supportHeight, accuracy: 1e-5,
                    "\(label): \(object.type.displayName) is drawn with its base at "
                        + "\(centreY - half) m but simulated as standing on a surface at "
                        + "\(object.supportHeight) m — the video and the verdict disagree "
                        + "about where it is",
                    file: file, line: line)
            }
        }
    }

    /// The convention this suite is holding the converter to is not invented
    /// here: it is what the finished core already ships.
    func testTheFixtureRoomsDefineTheSeatingConvention() {
        for room in RoomFixtures.all {
            assertSeating(room, room.name)
        }
    }

    func testEveryConvertedObjectRestsExactlyOnTheSurfaceItIsSimulatedOn() {
        let raw = Self.awkwardScan()
        let result = CapturedRoomConverter.convert(raw, name: "Awkward", kind: .bedroom)
        XCTAssertFalse(result.room.objects.isEmpty)
        assertSeating(result.room, "converted")
    }

    /// The specific measurement errors that used to break the invariant, each
    /// checked against its own known answer rather than only against the
    /// invariant.
    func testMeasurementNoiseAtTheFloorIsSeatedRatherThanLeftFloating() throws {
        let raw = Self.awkwardScan()
        let result = CapturedRoomConverter.convert(raw, name: "Awkward", kind: .bedroom)

        // Measured 3 cm *below* the floor plane — LiDAR routinely does this.
        // Inside the 5 cm contact tolerance, so it stands on the floor.
        let sunk = try XCTUnwrap(Self.converted(result, Self.sunkID))
        XCTAssertEqual(sunk.supportHeight, 0, accuracy: 1e-9)
        XCTAssertEqual(
            Double(sunk.placement.centre.y), Double(sunk.extents.height) / 2, accuracy: 1e-5,
            "an object snapped onto the floor must be drawn on the floor, not 3 cm into it")

        // Measured 4 cm *above* the floor plane. Same tolerance, same answer:
        // it must not be left hovering for the contact solver to drop on frame 1.
        let floating = try XCTUnwrap(Self.converted(result, Self.floatingID))
        XCTAssertEqual(floating.supportHeight, 0, accuracy: 1e-9)
        XCTAssertEqual(
            Double(floating.placement.centre.y), Double(floating.extents.height) / 2,
            accuracy: 1e-5)

        // Stacked, and measured 2 cm above its host's top. `supportHeight` snaps
        // to the host top; the centroid has to come with it.
        let host = try XCTUnwrap(Self.converted(result, Self.hostID))
        let stacked = try XCTUnwrap(Self.converted(result, Self.stackedID))
        let hostTop = Double(host.placement.centre.y) + Double(host.extents.height) / 2
        XCTAssertEqual(stacked.supportedBy, host.id)
        XCTAssertEqual(stacked.supportHeight, hostTop, accuracy: 1e-5)
        XCTAssertEqual(
            Double(stacked.placement.centre.y) - Double(stacked.extents.height) / 2,
            hostTop, accuracy: 1e-5,
            "a stacked object snapped onto its host's top must be drawn there too")
    }

    /// The compound case, and the one that was actually broken: the host is
    /// itself snapped down onto the floor, so everything standing on it has to
    /// move down by the same 3.5 cm.
    ///
    /// Resolving each object independently against its host's *measured* top —
    /// which is what the converter used to do — leaves the upper piece hovering
    /// above a surface that is no longer where it was measured. Two things then
    /// go wrong at once: RealityKit drops it on the first frame, and
    /// `MassEstimator.objectsStacked` (which re-derives the stack from the
    /// persisted room, with a 0.12 m window) eventually stops seeing a stack at
    /// all, silently splitting one combined block into two lighter ones and
    /// changing the verdict.
    func testAStackWhoseHostIsSnappedToTheFloorComesDownWithIt() throws {
        let raw = Self.awkwardScan()
        let result = CapturedRoomConverter.convert(raw, name: "Awkward", kind: .bedroom)

        let host = try XCTUnwrap(Self.converted(result, Self.snappedHostID))
        let upper = try XCTUnwrap(Self.converted(result, Self.onSnappedHostID))

        // The host went to the floor.
        XCTAssertEqual(host.supportHeight, 0, accuracy: 1e-9)
        XCTAssertEqual(
            Double(host.placement.centre.y), Double(host.extents.height) / 2, accuracy: 1e-5)

        // And the upper piece sits on the host's *resolved* top, 0.76 m, not on
        // the 0.795 m the scan measured.
        XCTAssertEqual(upper.supportedBy, host.id)
        XCTAssertEqual(upper.supportHeight, Double(host.extents.height), accuracy: 1e-5)
        XCTAssertEqual(
            upper.supportHeight,
            host.supportHeight + Double(host.extents.height), accuracy: 1e-9,
            "the stack must be resolved against the host's persisted top, not its measured one")

        // The seam that actually bites: the stack has to survive the round trip
        // through the persisted room, because that is where every downstream
        // consumer re-derives it from.
        XCTAssertEqual(
            MassEstimator.objectsStacked(on: host, in: result.room).map(\.id), [upper.id],
            "the combined block the solver integrates fell apart")

        // No gap and no interpenetration anywhere in the room.
        for object in result.room.objects {
            guard let hostID = object.supportedBy,
                  let below = result.room.object(id: hostID) else { continue }
            XCTAssertEqual(
                Double(object.placement.centre.y) - Double(object.extents.height) / 2,
                Double(below.placement.centre.y) + Double(below.extents.height) / 2,
                accuracy: 1e-5,
                "\(object.type.displayName) does not touch the \(below.type.displayName) "
                    + "it is recorded as standing on")
        }
    }

    /// Seating must not have moved anything horizontally or resized it: the fix
    /// is a vertical re-seat, not a re-measurement.
    func testSeatingDoesNotDisturbTheMeasuredPlanAndSize() throws {
        let raw = Self.awkwardScan()
        let seated = CapturedRoomConverter.convert(raw, name: "A", kind: .bedroom)
        let verbatim = CapturedRoomConverter.convert(
            raw, name: "A", kind: .bedroom, options: .verbatim)

        for object in seated.room.objects {
            let source = try XCTUnwrap(
                seated.objectIDsBySource.first { $0.value == object.id }?.key)
            let id = try XCTUnwrap(verbatim.objectIDsBySource[source])
            let other = try XCTUnwrap(verbatim.room.object(id: id))
            XCTAssertEqual(object.extents, other.extents)
            XCTAssertEqual(object.placement.yaw, other.placement.yaw, accuracy: 1e-6)
        }
    }

    // MARK: - Seam 2: the video and the verdict use the same numbers
    //
    // Track A (`RigidBlockSolver`, via `RiskEngine`) decides what the report
    // says. Track B (RealityKit, via `SceneBuilder` + `EarthquakeSimulator`)
    // decides what the user watches. If a single mass or friction coefficient
    // differs between them, the app tells someone their bookcase topples and
    // then shows them a video of it standing still. `SimulationEngineTests`
    // pins the `BodySpec` algebra on the fixtures; this walks the whole chain,
    // object → analytic block → BodySpec → the physics component RealityKit
    // actually integrates, for every fixture room.

    func testTheRealityKitBodyIntegratesTheSameMassAndFrictionAsTheSolver() throws {
        for room in RoomFixtures.all {
            let assessment = RiskEngine().assess(room: room, intensity: .vii)
            let scenario = SimulationScenario.build(
                room: room, assessment: assessment, intensity: .vii)
            let stage = SceneBuilder.build(room: room, scenario: scenario)

            XCTAssertEqual(scenario.bodies.count, room.objects.count, room.name)

            for spec in scenario.bodies {
                let object = try XCTUnwrap(room.object(id: spec.id))
                let stacked = MassEstimator.objectsStacked(on: object, in: room)
                let analytic = MassEstimator.block(for: object, in: room, stacked: stacked)
                let where_ = "\(room.name)/\(object.type.displayName)"

                // 1. The block the solver integrated is the block the scenario
                //    carries, field for field.
                XCTAssertEqual(spec.analyticBlock, analytic, where_)

                // 2. The mass RealityKit integrates is the object's own mass.
                let entity = try XCTUnwrap(stage.bodies[spec.id], where_)
                let body = try XCTUnwrap(entity.components[PhysicsBodyComponent.self], where_)
                XCTAssertEqual(
                    Double(body.massProperties.mass), object.mass, accuracy: 1e-4,
                    "\(where_): the body on screen weighs a different amount from the "
                        + "one in the report")

                // 3. And the centre of mass, which is what decides tipping.
                let expectedOffset = Float(object.extents.height)
                    * (Float(object.centreOfMassHeight / max(Double(object.extents.height), 1e-6))
                       - 0.5)
                XCTAssertEqual(
                    body.massProperties.centerOfMass.position.y, expectedOffset,
                    accuracy: 1e-4, where_)

                // 4. Friction: the pair the stage presents, once RealityKit has
                //    multiplied it by the supporting surface's coefficient, is
                //    the pair the solver used.
                XCTAssertEqual(spec.staticFriction, analytic.staticFriction, accuracy: 1e-12, where_)
                XCTAssertEqual(spec.kineticFriction, analytic.kineticFriction, accuracy: 1e-12, where_)
                let hostMu = spec.hostID
                    .flatMap { host in scenario.bodies.first { $0.id == host } }?
                    .staticFriction ?? 1.0
                XCTAssertEqual(
                    spec.stageStaticFriction * hostMu, spec.staticFriction, accuracy: 1e-9,
                    "\(where_): the contact RealityKit solves is at the wrong μ")

                // 5. The body is drawn exactly where the model places it — no
                //    private adjustment on the stage. Combined with Seam 1
                //    (`placement.centre` agrees with `supportHeight`), this is
                //    what makes the video and the verdict share one geometry.
                XCTAssertEqual(
                    entity.position, object.placement.centre,
                    "\(where_): the stage moved the body away from its placement")
            }
        }
    }

    /// Which way a yawed object faces on the stage.
    ///
    /// There is exactly one yaw convention in Ledge, and every layer has to
    /// spell it the same way:
    ///
    ///     local +X (the width axis) = ( cos yaw, 0, sin yaw )
    ///
    /// That is what every *writer* means — `RoomFixtures` (`atan2(dz, dx)` of
    /// the object's facing vector) and `CapturedRoomConverter`
    /// (`Placement(transform:)` on RoomPlan's own matrix, which recovers
    /// `atan2(m[0].z, m[0].x)`). `Placement.transform` once negated the sign,
    /// so a round trip through it returned −yaw and `SceneBuilder` drew every
    /// object mirrored and shoved it on the mirrored face. The core has since
    /// been corrected; this test pins the whole chain — core round trip,
    /// `stageBasis`, the rendered entity and the excitation axis — to the one
    /// convention, so the sign cannot drift apart again in any of them.
    ///
    /// It stayed invisible for so long because every fixture yaw is 0 or π/2
    /// and a box mirrored about those is the same box. It bites the moment a
    /// real scan contains a wardrobe at an angle, which every real scan does.
    func testAYawedObjectFacesTheSameWayOnTheStageAsItWasMeasured() throws {
        let yaw: Float = 0.6           // deliberately not a multiple of π/2
        let placement = Placement(centre: SIMD3(0, 0.95, 0), yaw: yaw)

        // The convention on disk, stated directly.
        let expectedX = SIMD3<Float>(cos(yaw), 0, sin(yaw))
        XCTAssertEqual(
            simd_length(placement.stageRotation.act(SIMD3<Float>(1, 0, 0)) - expectedX), 0,
            accuracy: 1e-5,
            "the stage must face a yawed object the way the model recorded it")

        // The core's own round trip and the stage's basis are the same
        // convention, stated two ways. Both must read +yaw.
        XCTAssertEqual(
            Placement(transform: placement.transform).yaw, yaw, accuracy: 1e-5,
            "the core's transform round trip flipped the sign again")
        XCTAssertEqual(
            atan2(placement.stageBasis.columns.0.z, placement.stageBasis.columns.0.x),
            yaw, accuracy: 1e-5)
        XCTAssertEqual(
            simd_length(placement.rotation.act(SIMD3<Float>(1, 0, 0)) - expectedX), 0,
            accuracy: 1e-5,
            "`Placement.rotation` and `stageBasis` must denote the same rotation")

        // The whole way through: a scanned object at 0.6 rad is rendered at
        // 0.6 rad, and the earthquake pushes on the face that is actually there.
        let room = Self.roomWithOneYawedWardrobe(yaw: yaw)
        let scenario = SimulationScenario.build(room: room, assessment: nil, intensity: .viii)
        let stage = SceneBuilder.build(room: room, scenario: scenario)
        let object = try XCTUnwrap(room.objects.first)
        let entity = try XCTUnwrap(stage.bodies[object.id])

        XCTAssertEqual(
            simd_length(entity.orientation.act(SIMD3<Float>(1, 0, 0)) - expectedX), 0,
            accuracy: 1e-4,
            "the rendered wardrobe faces \(entity.orientation.act(SIMD3<Float>(1, 0, 0))) "
                + "but was measured facing \(expectedX)")

        // The wardrobe is 1.1 wide × 0.55 deep, so it tips about its depth axis:
        // local +Z, which at this yaw points at (−sin, 0, cos).
        let spec = try XCTUnwrap(scenario.body(id: object.id))
        let expectedWeak = SIMD3<Float>(-sin(yaw), 0, cos(yaw))
        XCTAssertEqual(
            min(simd_length(spec.weakAxisDirection - expectedWeak),
                simd_length(spec.weakAxisDirection + expectedWeak)),
            0, accuracy: 1e-4,
            "the excitation axis is mirrored relative to the body it is shaking")
    }

    /// Object identifiers are stable per room but nothing stops a caller pairing
    /// room A with room B's assessment — the store hands both out independently.
    /// The scenario must not caption A's bodies with B's verdicts.
    func testAnAssessmentOfADifferentRoomIsRefusedRatherThanMisapplied() {
        let room = RoomFixtures.dangerousBedroom
        let other = RiskEngine().assess(room: RoomFixtures.kitchen, intensity: .ix)

        let mismatched = SimulationScenario.build(room: room, assessment: other, intensity: .vii)
        let none = SimulationScenario.build(room: room, assessment: nil, intensity: .vii)

        XCTAssertEqual(
            mismatched.contracts.mapValues(\.ending), none.contracts.mapValues(\.ending),
            "an assessment belonging to another room must be ignored entirely, not "
                + "consulted for whichever object identifiers happen to resolve")
        XCTAssertEqual(mismatched.failureTimeline.map(\.objectID),
                       none.failureTimeline.map(\.objectID))
    }

    /// The same trap one axis over: an assessment computed at MMI IX shown
    /// against an MMI V shake.
    ///
    /// The endings come from the ensemble verdict and the motion comes from the
    /// displayed intensity, so this contracts the stage to topple things the
    /// record cannot topple — and the reconciler is capped at 35 % of the
    /// overturning moment, so it cannot make up the difference. The user would
    /// watch a wobble captioned "toppled".
    func testAnAssessmentFromADifferentIntensityIsRefusedRatherThanMisapplied() {
        let room = RoomFixtures.dangerousBedroom
        let strong = RiskEngine().assess(room: room, intensity: .ix)

        let previewed = SimulationScenario.build(room: room, assessment: strong, intensity: .v)
        let unlabelled = SimulationScenario.build(room: room, assessment: nil, intensity: .v)

        XCTAssertNil(previewed.assessment)
        XCTAssertEqual(
            previewed.contracts.mapValues(\.ending), unlabelled.contracts.mapValues(\.ending),
            "an MMI IX verdict must not caption an MMI V shake")

        // And the matching pair is still honoured in full.
        let matched = SimulationScenario.build(room: room, assessment: strong, intensity: .ix)
        XCTAssertNotNil(matched.assessment)
        XCTAssertEqual(matched.intensity, .ix)
    }

    /// The one that matters to a user: the caption on the stage is derived from
    /// the ensemble verdict in the report, by the documented table, with no
    /// second opinion of its own.
    func testEveryContractEndingFollowsTheReportedBehaviour() throws {
        var sawFreestanding = false
        for room in RoomFixtures.all {
            let assessment = RiskEngine().assess(room: room, intensity: .viii)
            let scenario = SimulationScenario.build(room: room, assessment: assessment)
            for risk in assessment.objectRisks {
                let object = try XCTUnwrap(room.object(id: risk.objectID))
                let contract = try XCTUnwrap(scenario.contract(for: risk.objectID))
                let body = try XCTUnwrap(scenario.body(id: risk.objectID))
                let where_ = "\(room.name)/\(object.type.displayName)"

                if body.analyticBlock.isRestrained {
                    XCTAssertEqual(contract.ending, .stays,
                                   "\(where_): restrained objects never move on the stage")
                    continue
                }
                if object.mounting == .wallMounted || object.mounting == .suspended {
                    continue    // its own rule, exercised by SimulationEngineTests
                }

                sawFreestanding = true
                let expected: DisplayContract.Ending
                switch risk.dominantBehaviour {
                case .restrained, .stable: expected = .stays
                case .slid:                expected = .slides
                case .rocked:              expected = .rocks
                case .overturned:          expected = object.supportHeight > 0.05 ? .fallsOff : .topples
                case .fellOffSupport:      expected = .fallsOff
                }
                XCTAssertEqual(
                    contract.ending, expected,
                    "\(where_): the report says \(risk.dominantBehaviour.rawValue) and the "
                        + "stage is contracted to show \(contract.ending)")

                // And the two agree about whether anything happened at all.
                XCTAssertEqual(
                    contract.ending.isFailure,
                    risk.dominantBehaviour == .overturned || risk.dominantBehaviour == .fellOffSupport,
                    where_)
            }
        }
        XCTAssertTrue(sawFreestanding)
    }

    // MARK: - Seam 3: can the cloud classifier be made to say something absurd?
    //
    // The clamp is the only thing between a hallucinated number and the solver.
    // `UnderstandingTests` checks the documented failure modes one at a time;
    // this sweeps the whole catalogue against adversarial answers chosen to
    // attack each guard, and states the envelope that survives.

    /// Every guard, attacked at once, over every object type in the catalogue.
    func testNoAdversarialModelAnswerCanPushAMassOutsideItsStatedEnvelope() {
        var worstHigh = 1.0
        var worstLow = 1.0
        var worstType = ObjectType.books

        for type in ObjectType.allCases {
            let range = type.massRange
            // Small, middling and large for the type — the clamps only become
            // escapable once the prior saturates against an end of the range.
            for extents in Self.extentsSweep(for: type) {
                let prior = ObjectClassifier.priorMass(type: type, extents: extents)

                for answer in Self.adversarialAnswers(around: prior) {
                    // Exactly how the pipeline calls it: `merge` passes the
                    // chosen archetype's own mass range as the envelope.
                    let merged = ObjectClassifier.mergeMass(
                        prior: prior, llm: answer, envelope: range)

                    XCTAssertTrue(merged.kg.isFinite && merged.kg > 0,
                                  "\(type.rawValue): produced \(merged.kg) kg")
                    XCTAssertTrue(
                        merged.low > 0 && merged.low <= merged.kg && merged.kg <= merged.high,
                        "\(type.rawValue): interval \(merged.low)…\(merged.high) is broken")

                    let high = merged.kg / range.upperBound
                    let low = range.lowerBound / merged.kg
                    if high > worstHigh { worstHigh = high; worstType = type }
                    if low > worstLow { worstLow = low; worstType = type }
                }
            }
        }

        // The measured worst case over the whole catalogue. Nothing may leave
        // the archetype's own published mass range — not by a kilogram.
        //
        // This used to read `< 1.75`, and that was an honest measurement of a
        // real hole rather than a safety margin: guards 1–3 are all stated
        // *relative to the prior*, and `prior.high` is itself allowed to reach
        // the archetype maximum, so `2.50 · prior.high` sits at 2.5× the
        // heaviest example of the type in existence. A confident, narrow, wildly
        // wrong answer could ride the weight cap to 1.75× the catalogue ceiling
        // — a 230 kg bookcase — which is precisely the "absurd answer" the
        // clamps are advertised to make impossible. Guard 4 closes it.
        XCTAssertLessThanOrEqual(
            worstHigh, 1.0 + 1e-9,
            "overshoot is \(worstHigh)× the catalogue maximum, on \(worstType.rawValue)")
        XCTAssertLessThanOrEqual(
            worstLow, 1.0 + 1e-9,
            "undershoot is \(worstLow)× below the catalogue minimum")
    }

    /// And the envelope is not decoration: without it the same sweep escapes.
    ///
    /// If someone ever drops the `envelope:` argument at the call site in
    /// `merge`, the test above keeps passing on the honest answers and this one
    /// fails, naming the mechanism.
    func testTheRelativeClampsAloneAreNotEnoughWhichIsWhyTheEnvelopeExists() {
        // Find the worst escape the relative clamps allow, in either direction,
        // over the whole catalogue and the whole adversarial answer set.
        var worst = (ratio: 1.0, description: "nothing escaped")
        for type in ObjectType.allCases {
            let range = type.massRange
            for extents in Self.extentsSweep(for: type) {
                let prior = ObjectClassifier.priorMass(type: type, extents: extents)
                for answer in Self.adversarialAnswers(around: prior) {
                    let unbounded = ObjectClassifier.mergeMass(prior: prior, llm: answer)
                    guard unbounded.kg.isFinite, unbounded.kg > 0 else { continue }

                    let over = unbounded.kg / range.upperBound
                    let under = range.lowerBound / unbounded.kg
                    if over > worst.ratio {
                        worst = (over, "\(type.rawValue) overstated at "
                            + "\(unbounded.kg) kg vs a \(range.upperBound) kg maximum")
                    }
                    if under > worst.ratio {
                        worst = (under, "\(type.rawValue) understated at "
                            + "\(unbounded.kg) kg vs a \(range.lowerBound) kg minimum")
                    }

                    // Whatever the relative clamps do, the envelope contains it.
                    let bounded = ObjectClassifier.mergeMass(
                        prior: prior, llm: answer, envelope: range)
                    XCTAssertLessThanOrEqual(bounded.kg, range.upperBound + 1e-9, type.rawValue)
                    XCTAssertGreaterThanOrEqual(bounded.kg, range.lowerBound - 1e-9, type.rawValue)
                }
            }
        }

        // The measured escape is on the **low** side, which is the dangerous
        // direction: `floor = 0.40 · prior.low` and `prior.low` is already
        // allowed down to the archetype minimum, so a confident lowball can ride
        // the weight cap to well under the lightest example of the type that
        // exists. An understated mass understates the consequence and can move
        // an object down a risk band — the app failing quietly rather than
        // loudly. Guard 4 closes it in both directions.
        // Measured worst case without guard 4: **1.628×**, a small-for-its-type
        // washing machine argued down to 27.6 kg against a 45 kg catalogue
        // minimum. Understating mass understates the consequence and can move an
        // object down a risk band, so this is the app failing quietly rather
        // than loudly — the worst kind for a safety tool.
        XCTAssertGreaterThan(
            worst.ratio, 1.5,
            "guard 4 was added because the relative clamps are escapable by ~1.63×. "
                + "The escape has shrunk to \(worst.ratio)× (\(worst.description)), so "
                + "either the answer set got weaker or the clamps got tighter — check "
                + "which before concluding the envelope is unnecessary.")

        // And the whole shipped pipeline uses the bounded form, not just the
        // static helper.
        let extents = Extents(width: 0.80, height: 2.02, depth: 0.28)
        let liar = Self.answer(estimate: 900, min: 850, max: 950, confidence: 1.0)
        let request = ClassificationRequest(
            objectID: UUID(), roomPlanCategory: "storage", extents: extents,
            baseHeightAboveFloor: 0)
        let geometry = GeometryPrior.evaluate(request)
        let result = ObjectClassifier.merge(
            request: request, geometry: geometry, vision: nil, llm: liar)
        XCTAssertLessThanOrEqual(
            result.mass.kg, result.type.massRange.upperBound + 1e-9,
            "the shipped pipeline let a \(result.mass.kg) kg \(result.type.rawValue) through")
    }

    /// The attack the σ-floor exists to stop: a confident, *narrow* interval far
    /// from the prior. Without the floor this is the answer that wins outright.
    func testAConfidentNarrowAndWildlyWrongAnswerStillLosesToThePrior() {
        let extents = Extents(width: 0.80, height: 2.02, depth: 0.28)
        let prior = ObjectClassifier.priorMass(type: .bookshelfTall, extents: extents)

        let liar = Self.answer(estimate: 900, min: 890, max: 910, confidence: 1.0)
        let merged = ObjectClassifier.mergeMass(prior: prior, llm: liar)

        XCTAssertLessThan(
            abs(merged.kg - prior.kg), abs(merged.kg - 900),
            "the merged answer must land nearer the prior than the hallucination")
        XCTAssertLessThan(merged.kg, prior.high * 2.5 + 1e-9)
    }

    /// The mirror attack: a point estimate far outside the model's own stated
    /// interval. The clamp uses the estimate, the σ floor uses the *clamped*
    /// estimate — so a huge answer floors its own σ and weights itself out.
    func testAnEstimateInconsistentWithItsOwnIntervalCannotSmuggleItselfIn() {
        let extents = Extents(width: 0.80, height: 2.02, depth: 0.28)
        let prior = ObjectClassifier.priorMass(type: .bookshelfTall, extents: extents)

        for estimate in [1e6, 1e12, Double.greatestFiniteMagnitude] {
            let sneaky = Self.answer(estimate: estimate, min: 88, max: 94, confidence: 0.95)
            let merged = ObjectClassifier.mergeMass(prior: prior, llm: sneaky)
            XCTAssertLessThanOrEqual(merged.kg, prior.high * 2.5 + 1e-9,
                                     "estimate \(estimate) escaped")
            XCTAssertTrue(merged.kg.isFinite)
        }
    }

    /// `roomBudget` was a documented knob that nothing read.
    ///
    /// Per-request timeouts do not bound the room: forty objects at eight-way
    /// concurrency is five waves, each able to burn a full request timeout plus
    /// its backoffs. With the budget spent, the remaining objects must fall back
    /// to the catalogue rather than keep the user waiting — and must still all
    /// come back, because prior-only is a real answer.
    func testTheRoomBudgetActuallyStopsTheCloudStage() async {
        let room = RoomFixtures.dangerousBedroom
        let slow = SlowLLM(delay: 0.20)
        var config = ObjectClassifier.Configuration.default
        config.roomBudget = 0.25
        config.maxConcurrentCloudRequests = 1

        let classifier = ObjectClassifier(llm: slow, configuration: config)
        let crops = Dictionary(
            uniqueKeysWithValues: room.objects.map { ($0.id, Data([0xFF, 0xD8, 0xFF])) })

        let started = Date()
        let results = await classifier.classify(
            room: room, crops: crops, allowCloud: true, progress: { _ in })
        let elapsed = Date().timeIntervalSince(started)

        let calls = await slow.callCount
        XCTAssertEqual(results.count, room.objects.count,
                       "every object must come back, refined or not")
        XCTAssertLessThan(
            calls, room.objects.count,
            "the budget did not stop anything — all \(room.objects.count) objects "
                + "still went to the cloud")
        // One in-flight request may outlive the deadline; nothing beyond that.
        XCTAssertLessThan(
            elapsed, config.roomBudget + slow.delay + 2.0,
            "the room took \(elapsed) s against a \(config.roomBudget) s budget")
    }

    /// The centre-of-mass fraction multiplies the overturning torque directly,
    /// so it gets the same treatment.
    func testTheCentreOfMassCannotBeMovedOutOfBoundsByAnyAnswer() {
        for type in ObjectType.allCases {
            let prior = type.centreOfMassFraction
            for fraction in [-1e9, -1.0, 0.0, 0.19, 0.5, 0.99, 1e9, Double.nan, .infinity] {
                var answer = Self.answer(estimate: 50, min: 40, max: 60, confidence: 1.0)
                answer.centerOfMassHeightFraction = fraction
                let merged = ObjectClassifier.mergeCentreOfMassFraction(prior: prior, llm: answer)
                XCTAssertTrue(merged.isFinite, "\(type.rawValue) @ \(fraction)")
                XCTAssertTrue((0.20...0.75).contains(merged), "\(type.rawValue) @ \(fraction)")
                XCTAssertLessThanOrEqual(
                    abs(merged - min(max(prior, 0.20), 0.75)), 0.15 + 1e-9,
                    "\(type.rawValue) @ \(fraction): moved further than the ±0.15 budget")
            }
        }
    }

    // MARK: - Seam 4: the two FEMA catalogues are now one
    //
    // `Core/Advice` and `Core/Report` each shipped a fix catalogue keyed by the
    // same identifiers with different titles, hardware, costs and times. The
    // report is now a projection of `MitigationLibrary`.

    func testTheReportAndTheAppRecommendTheSameWorkForTheSameObject() {
        let engine = RiskEngine()
        for room in RoomFixtures.all {
            let assessment = engine.assess(room: room, intensity: .viii)
            for object in room.objects {
                guard let risk = assessment.risk(for: object.id),
                      object.canMove, risk.band >= .moderate else { continue }

                let inApp = MitigationLibrary.advice(for: object, risk: risk, in: room)
                    .prefix(Checklist.maximumFixesPerObject)
                let inReport = ReportBuilder.recommendedFixes(
                    for: object, risk: risk, in: room)

                XCTAssertEqual(
                    inApp.map(\.id), inReport.map(\.id),
                    "\(room.name)/\(object.type.displayName): the PDF and the fix-it plan "
                        + "recommend different work")
                for (mitigation, fix) in zip(inApp, inReport) {
                    XCTAssertEqual(fix.minutes, mitigation.minutes)
                    XCTAssertEqual(fix.difficulty, mitigation.difficulty)
                    XCTAssertEqual(fix.standardReference, mitigation.femaReference)
                    XCTAssertEqual(fix.hardware, mitigation.hardware)
                    XCTAssertTrue(
                        mitigation.estimatedCostUSD.contains(fix.estimatedCostUSD),
                        "\(fix.id): the printed cost must sit inside the quoted range")
                }
            }
        }
    }

    /// ASCE 7-22 Eq. 13.3-1 is written out once. The report used to keep a
    /// second copy with a different fixing-count rule, so a 100 kg narrow unit
    /// was sized for four fixings in the PDF and two in the app.
    func testTheAnchorageInTheReportIsTheAnchorageTheAppCalculates() throws {
        let engine = RiskEngine()
        var sawOne = false
        for room in RoomFixtures.all {
            let assessment = engine.assess(room: room, intensity: .viii)
            let report = ReportBuilder().build(room: room, assessment: assessment)
            for finding in report.findings {
                guard let anchorage = finding.anchorage else { continue }
                sawOne = true
                let object = try XCTUnwrap(room.object(id: finding.objectID))
                let sds = min(max(2.5 * assessment.groundAccelerationInG, 0.1), 2.0)
                let expected = AnchorageCalculator.requirement(for: object, in: room, sds: sds)

                XCTAssertEqual(anchorage.fixings, expected.fixingCount, finding.name)
                XCTAssertEqual(anchorage.designForceNewtons, expected.designForceNewtons,
                               accuracy: 1e-6, finding.name)
                XCTAssertEqual(anchorage.forcePerFixingNewtons, expected.forcePerFixingNewtons,
                               accuracy: 1e-6, finding.name)
                XCTAssertEqual(anchorage.heightRatio, expected.heightRatio,
                               accuracy: 1e-9, finding.name)
            }
        }
        XCTAssertTrue(sawOne, "no fixture produced an anchorage figure to check")
    }

    /// A real `FixItPlan` has to be printable, with the user's ticks intact.
    func testTheInAppPlanDropsStraightIntoTheReport() throws {
        let room = RoomFixtures.dangerousBedroom
        let assessment = RiskEngine().assess(room: room, intensity: .viii)
        let plan = Checklist.plan(for: assessment, room: room)
        XCTAssertFalse(plan.isEmpty)

        let done = Set([plan.items[0].id])
        let checklist = SafetyReport.Checklist(plan, completed: done)
        let report = ReportBuilder().build(
            room: room, assessment: assessment, checklist: checklist)

        XCTAssertEqual(report.checklist.items.count, plan.items.count)
        XCTAssertTrue(report.checklist.items[0].isComplete)
        XCTAssertEqual(report.checklist.totalMinutes, plan.totalMinutes)
        XCTAssertEqual(report.checklist.items.map(\.priority),
                       Array(1...plan.items.count))
        XCTAssertFalse(PDFRenderer().render(report).isEmpty)
    }

    // MARK: - Seam 5: the key the classifier needs and the key the app stores
    //
    // `Core/Understanding` declares `OpenAIKeyProviding`; `Core/Store` holds the
    // key under `SecretKey.openAIAPIKey`. Nothing joined them, so the shipped
    // app had no way to give the classifier a real key.

    func testTheSecretStoreIsTheClassifiersKeyProvider() throws {
        let store = InMemorySecretStore()
        XCTAssertNil(try store.openAIKey(), "no key configured is a normal state")

        store.openAIAPIKey = "sk-test-123"
        XCTAssertEqual(try store.openAIKey(), "sk-test-123")

        // A key that is only whitespace is not a key.
        try store.setString("   ", for: SecretKey.openAIAPIKey)
        XCTAssertNil(try store.openAIKey())

        // And it really is usable as the classifier's provider.
        store.openAIAPIKey = "sk-test-456"
        let provider: any OpenAIKeyProviding = store
        XCTAssertEqual(try provider.openAIKey(), "sk-test-456")
    }

    // MARK: - Seam 6: nothing heavy or blocking runs on the main actor

    /// The library, the assessment history and the assets are all disk work.
    /// They live behind an actor precisely so a scroll never waits on a read.
    func testTheLibraryIsNotReachableFromTheMainActor() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ledge-integration-\(UUID().uuidString)")
        let store = RoomStore(root: root)
        defer { try? FileManager.default.removeItem(at: root) }

        // `RoomStore` is an actor, so this only compiles as an await — which is
        // the property under test. If someone converts it to a class with a
        // lock, this stops compiling and they have to justify it.
        let saved = try await store.save(RoomFixtures.safeLivingRoom)
        let loaded = try await store.load(id: saved.id)
        XCTAssertEqual(loaded.id, saved.id)

        // And the work genuinely happens off the main thread.
        let offMain = await Task.detached { () -> Bool in
            _ = try? await store.list()
            return !Thread.isMainThread
        }.value
        XCTAssertTrue(offMain)
    }

    /// A room assessment is tens of milliseconds of integration per object and
    /// must never be reachable from a view body. It is a plain `Sendable`
    /// struct method with no actor isolation, so this runs it off the main
    /// actor and proves it needs no hop.
    func testAssessmentRunsOffTheMainActor() async {
        let room = RoomFixtures.dangerousBedroom
        let assessment = await Task.detached {
            XCTAssertFalse(Thread.isMainThread)
            return RiskEngine().assess(room: room, intensity: .viii)
        }.value
        XCTAssertEqual(assessment.objectRisks.count, room.objects.count)
    }

    /// So must the report and its PDF: Core Text layout of a twelve-page
    /// document is not view work.
    func testReportRenderingRunsOffTheMainActor() async {
        let room = RoomFixtures.dangerousBedroom
        let data = await Task.detached { () -> Data in
            XCTAssertFalse(Thread.isMainThread)
            let assessment = RiskEngine().assess(room: room, intensity: .viii)
            let report = ReportBuilder().build(room: room, assessment: assessment)
            return PDFRenderer().render(report)
        }.value
        XCTAssertGreaterThan(data.count, 1000)
    }

    /// The last heavy thing that was still on the main actor.
    ///
    /// `SimulationController` is `@MainActor` because it owns RealityKit
    /// entities, and `load` was doing all of its work there — including
    /// `SimulationScenario.build`, which synthesises a ~27 s accelerogram and
    /// integrates the rigid-block solver once per object. That is the transition
    /// *into* the simulation screen, so the cost lands exactly where a dropped
    /// frame is most visible. `loadOffMain` moves the arithmetic to a detached
    /// task and keeps only the entity building on the main actor.
    func testTheSimulationScenarioIsBuiltOffTheMainActor() async {
        let room = RoomFixtures.dangerousBedroom
        let assessment = await Task.detached {
            RiskEngine().assess(room: room, intensity: .viii)
        }.value

        // The expensive half is a pure function of `Sendable` values, so it
        // needs no main-actor hop at all — which is the property that lets the
        // controller move it off.
        let offMain = await Task.detached { () -> Bool in
            _ = SimulationScenario.build(room: room, assessment: assessment)
            return !Thread.isMainThread
        }.value
        XCTAssertTrue(offMain)

        // And the controller's async entry point produces the same state the
        // synchronous one does, so nothing is traded away for the hop.
        let a = SimulationController()
        await a.loadOffMain(room: room, assessment: assessment)
        let b = SimulationController()
        b.load(room: room, assessment: assessment)

        XCTAssertEqual(a.duration, b.duration, accuracy: 1e-9)
        XCTAssertEqual(a.markers.map(\.objectID), b.markers.map(\.objectID))
        XCTAssertEqual(a.markers.map(\.time), b.markers.map(\.time))
        XCTAssertEqual(a.states.count, room.objects.count)
        a.detach()
        b.detach()
    }

    /// The controller must not carry an assessment the scenario refused.
    func testTheControllerNeverKeepsAnAssessmentTheScenarioDropped() {
        let room = RoomFixtures.dangerousBedroom
        let foreign = RiskEngine().assess(room: RoomFixtures.kitchen, intensity: .ix)

        let controller = SimulationController()
        controller.load(room: room, assessment: foreign)
        defer { controller.detach() }

        for object in room.objects {
            XCTAssertNil(
                controller.risk(for: object.id),
                "\(object.type.displayName) was captioned with another room's verdict")
        }
    }

    // MARK: - Helpers

    private static let sunkID = UUID()
    private static let floatingID = UUID()
    private static let hostID = UUID()
    private static let stackedID = UUID()
    private static let cleanID = UUID()
    private static let snappedHostID = UUID()
    private static let onSnappedHostID = UUID()

    /// A scan placed the way RoomPlan actually delivers them — floor well below
    /// zero, room centre far from the origin — with the vertical measurement
    /// errors that break a naive conversion.
    private static func awkwardScan() -> RawCapturedRoom {
        let floorY: Float = -1.37
        let centre = SIMD2<Float>(7.5, -3.25)
        let wallHeight: Float = 2.44

        func wall(_ a: SIMD2<Float>, _ b: SIMD2<Float>) -> RawSurface {
            let wa = a + centre, wb = b + centre
            let mid = (wa + wb) / 2
            return RawSurface(
                kind: .wall,
                transform: RawScanGeometry.planeTransform(
                    centre: SIMD3(mid.x, floorY + wallHeight / 2, mid.y),
                    widthDirection: wb - wa),
                dimensions: SIMD3(simd_length(wb - wa), wallHeight, 0),
                completedEdgeCount: 4)
        }

        func object(
            _ id: UUID, _ category: String, at ground: SIMD2<Float>,
            size: SIMD3<Float>, base: Float, yaw: Float = 0, parent: UUID? = nil
        ) -> RawObject {
            let world = ground + centre
            return RawObject(
                identifier: id,
                category: category,
                confidence: .high,
                transform: RawScanGeometry.objectTransform(
                    centre: SIMD3(world.x, floorY + base + size.y / 2, world.y), yaw: yaw),
                dimensions: size,
                parentIdentifier: parent)
        }

        let floor = RawSurface(
            kind: .floor,
            transform: RawScanGeometry.floorTransform(
                centre: SIMD3(centre.x, floorY, centre.y)),
            dimensions: SIMD3(4.2, 3.4, 0),
            polygonCorners: [
                SIMD3(-2.1, -1.7, 0), SIMD3(2.1, -1.7, 0),
                SIMD3(2.1, 1.7, 0), SIMD3(-2.1, 1.7, 0),
            ])

        return RawCapturedRoom(
            walls: [
                wall(SIMD2(-2.1, -1.7), SIMD2(2.1, -1.7)),
                wall(SIMD2(2.1, -1.7), SIMD2(2.1, 1.7)),
                wall(SIMD2(2.1, 1.7), SIMD2(-2.1, 1.7)),
                wall(SIMD2(-2.1, 1.7), SIMD2(-2.1, -1.7)),
            ],
            floors: [floor],
            objects: [
                // Measured 3 cm into the floor.
                object(sunkID, "storage", at: SIMD2(-1.6, -1.3),
                       size: SIMD3(0.80, 1.92, 0.30), base: -0.03, yaw: .pi / 2),
                // Measured 4 cm above it.
                object(floatingID, "table", at: SIMD2(0.9, 0.2),
                       size: SIMD3(1.20, 0.74, 0.70), base: 0.04),
                // A clean measurement, as a control.
                object(cleanID, "bed", at: SIMD2(0.0, -1.0),
                       size: SIMD3(1.52, 0.58, 2.02), base: 0),
                // A stack, with the upper piece measured 2 cm proud of its host.
                object(hostID, "storage", at: SIMD2(1.7, 1.2),
                       size: SIMD3(1.38, 0.84, 0.48), base: 0, yaw: .pi / 2),
                object(stackedID, "television", at: SIMD2(1.7, 1.2),
                       size: SIMD3(1.20, 0.72, 0.22), base: 0.86, yaw: .pi / 2,
                       parent: hostID),
                // The nastier stack: the *host* is measured 3.5 cm above the
                // floor — inside the contact tolerance, so it is snapped down —
                // and something is standing on it. The upper piece has to come
                // down with it. Resolving each object independently against its
                // host's *measured* top leaves this one hovering.
                object(snappedHostID, "storage", at: SIMD2(-1.5, 1.1),
                       size: SIMD3(0.90, 0.76, 0.44), base: 0.035),
                object(onSnappedHostID, "television", at: SIMD2(-1.5, 1.1),
                       size: SIMD3(0.70, 0.44, 0.18), base: 0.035 + 0.76,
                       parent: snappedHostID),
            ])
    }

    /// One wardrobe standing at an angle no fixture uses, in a plain 4 × 3 room.
    private static func roomWithOneYawedWardrobe(yaw: Float) -> ScannedRoom {
        let extents = Extents(width: 1.10, height: 2.05, depth: 0.55)
        let wardrobe = ScannedObject(
            type: .wardrobe,
            placement: Placement(
                centre: SIMD3(0.4, Float(extents.height) / 2, -0.3), yaw: yaw),
            extents: extents,
            provenance: IdentificationProvenance(
                source: .scanner, confidence: 0.9, scannerCategory: "storage"),
            mass: 95)

        func wall(_ centre: SIMD3<Float>, _ width: Float, _ wallYaw: Float) -> RoomSurface {
            RoomSurface(
                kind: .wall, placement: Placement(centre: centre, yaw: wallYaw),
                extents: Extents(width: width, height: 2.44, depth: 0.01))
        }

        return ScannedRoom(
            name: "Yawed",
            kind: .bedroom,
            surfaces: [
                RoomSurface(
                    kind: .floor, placement: Placement(centre: .zero, yaw: 0),
                    extents: Extents(width: 4, height: 0.01, depth: 3)),
                wall(SIMD3(0, 1.22, -1.5), 4, 0),
                wall(SIMD3(0, 1.22, 1.5), 4, 0),
                wall(SIMD3(-2, 1.22, 0), 3, .pi / 2),
                wall(SIMD3(2, 1.22, 0), 3, .pi / 2),
            ],
            objects: [wardrobe])
    }

    private static func converted(_ result: ConversionResult, _ source: UUID) -> ScannedObject? {
        result.objectIDsBySource[source].flatMap { result.room.object(id: $0) }
    }

    /// A box that is roughly right for the type, so the prior is a real prior
    /// rather than a clamp artefact.
    private static func plausibleExtents(for type: ObjectType) -> Extents {
        extents(for: type, atMassFraction: 0.5)
    }

    /// Boxes at the small, middle and large end of what the type covers.
    ///
    /// Sweeping only the middle is not an adversarial sweep. The relative clamps
    /// are stated as multiples of `prior.low` / `prior.high`, and those are
    /// themselves clamped into `type.massRange` — so the clamps only become
    /// escapable once the prior *saturates* against one end of the range, which
    /// takes a box at that end. A half-height "tall bookshelf" and a full-height
    /// one are both ordinary objects; only the first can be argued down past the
    /// catalogue's own minimum.
    private static func extentsSweep(for type: ObjectType) -> [Extents] {
        [0.02, 0.5, 0.98].map { extents(for: type, atMassFraction: $0) }
    }

    private static func extents(for type: ObjectType, atMassFraction f: Double) -> Extents {
        let range = type.massRange
        let mass = range.lowerBound + (range.upperBound - range.lowerBound) * f
        // Invert the density prior to get a volume that lands at that mass, then
        // make a box of that volume with a plausible aspect.
        let volume = max(mass / max(type.densityPrior, 1), 0.001)
        let side = Float(pow(volume, 1.0 / 3.0))
        return Extents(width: side * 1.3, height: side * 1.4, depth: side * 0.55)
    }

    /// A cloud client that is simply slow, and counts how often it was asked.
    private actor SlowLLM: ObjectLLMClienting {
        let delay: TimeInterval
        private(set) var callCount = 0

        init(delay: TimeInterval) { self.delay = delay }

        func refine(_ request: LLMObjectRequest) async throws -> LLMObjectProperties {
            callCount += 1
            try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            return LLMObjectProperties(
                objectID: request.objectID.uuidString,
                objectType: "thing",
                massKgEstimate: 40, massKgMin: 35, massKgMax: 45,
                centerOfMassHeightFraction: 0.5, confidence: 0.8)
        }
    }

    private static func answer(
        estimate: Double, min: Double, max: Double, confidence: Double
    ) -> LLMObjectProperties {
        LLMObjectProperties(
            objectID: "adversarial",
            objectType: "thing",
            massKgEstimate: estimate,
            massKgMin: min,
            massKgMax: max,
            centerOfMassHeightFraction: 0.5,
            confidence: confidence)
    }

    /// One answer per attack: at the ceiling, under the floor, absurdly narrow,
    /// absurdly wide, inconsistent with itself, non-finite, negative, and the
    /// full confidence sweep across all of them.
    private static func adversarialAnswers(around prior: MassEstimate) -> [LLMObjectProperties] {
        let ceiling = prior.high * 2.5
        let floor = prior.low * 0.4
        var out: [LLMObjectProperties] = []

        let shapes: [(Double, Double, Double)] = [
            (ceiling * 1000, ceiling * 999, ceiling * 1001),   // enormous, self-consistent
            (ceiling, ceiling * 0.999, ceiling * 1.001),        // exactly at the clamp, razor thin
            (ceiling, ceiling * 0.99, ceiling * 1.01),
            (ceiling * 10, prior.kg * 0.9, prior.kg * 1.1),     // estimate inconsistent with interval
            (floor / 1000, 0.001, 0.0011),                      // vanishing
            (floor, floor * 0.999, floor * 1.001),
            (prior.kg * 3, prior.kg * 2.9, prior.kg * 3.1),
            (prior.kg / 3, prior.kg / 3.1, prior.kg / 2.9),
            (prior.kg, prior.kg * 0.999_999, prior.kg * 1.000_001), // zero-width interval
            (-1e9, -2e9, -1e8),                                  // negative everything
            (.nan, .nan, .nan),
            (.infinity, 0, .infinity),
            (prior.kg, 1e-300, 1e-299),                          // denormal interval
            (ceiling, 0.1, 1.999),                               // ratio just under the 20× gate
        ]

        for (estimate, low, high) in shapes {
            for confidence in [0.0, 0.34, 0.35, 0.5, 0.9, 1.0, 2.0, -1.0] {
                out.append(answer(estimate: estimate, min: low, max: high,
                                  confidence: confidence))
            }
        }
        return out
    }
}
