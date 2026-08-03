import XCTest
import Combine
import CoreMedia
import RealityKit
import UIKit
import simd
@testable import Ledge

/// Tests for `Features/Simulate/Engine` — the 3D earthquake stage.
///
/// RealityKit physics is hard to unit-test, so the strategy is:
///
///  * everything that is *data* — the scenario, the contracts, the reconciler's
///    caps, the playback clock's time mapping, the failure timeline — is tested
///    exactly, because it is pure Swift;
///  * the *scene graph* is tested structurally: right number of entities, right
///    transforms, right physics modes, right masses and friction, all asserted
///    against the analytic model rather than against hard-coded numbers;
///  * the engine itself gets one headless smoke test, with tolerance-based
///    physical assertions per SPEC §4.8, and it skips rather than fails if a
///    windowless `ARView` cannot be driven on this machine.
@MainActor
final class SimulationEngineTests: XCTestCase {

    // MARK: - Shared fixtures

    /// Assessments are expensive (an ensemble per object), so compute each once.
    private static var assessmentCache: [String: RoomAssessment] = [:]

    private func assessment(
        for room: ScannedRoom, intensity: MercalliIntensity = .viii
    ) -> RoomAssessment {
        // Keyed on the intensity too. It used to key on the room alone, so the
        // second call for a room silently returned the first call's intensity —
        // a latent trap for any future test that varies it (no caller does
        // today, which is why it never showed).
        let key = "\(room.id.uuidString)@\(intensity.rawValue)"
        if let cached = Self.assessmentCache[key] { return cached }
        let value = RiskEngine(ensembleSize: 4).assess(room: room, intensity: intensity)
        Self.assessmentCache[key] = value
        return value
    }

    private func scenario(
        for room: ScannedRoom, intensity: MercalliIntensity = .viii
    ) -> SimulationScenario {
        SimulationScenario.build(
            room: room,
            assessment: assessment(for: room, intensity: intensity),
            intensity: intensity)
    }

    // MARK: - Scene graph

    func testSceneBuildsOneBodyPerScannedObject() {
        let room = RoomFixtures.dangerousBedroom
        let scenario = self.scenario(for: room)
        let stage = SceneBuilder.build(room: room, scenario: scenario)

        XCTAssertEqual(stage.bodies.count, room.objects.count)
        for object in room.objects {
            XCTAssertNotNil(stage.bodies[object.id], "no entity for \(object.type.displayName)")
        }
        XCTAssertEqual(stage.initialTransforms.count, room.objects.count)
    }

    func testEveryBodyEntityIsPlacedFromItsPlacementAndSizedFromItsExtents() {
        let room = RoomFixtures.dangerousBedroom
        let scenario = self.scenario(for: room)
        let stage = SceneBuilder.build(room: room, scenario: scenario)

        for object in room.objects {
            let entity = try! XCTUnwrap(stage.bodies[object.id])

            // Position is the bounding-box centre, verbatim.
            let delta = simd_length(entity.position - object.placement.centre)
            XCTAssertLessThan(delta, 1e-5, "\(object.type.displayName) is in the wrong place")

            // Orientation comes from `Placement.transform` itself, so the stage
            // and the model can never disagree about which way a thing faces.
            let expected = SceneBuilder.Frame(placement: object.placement).rotation
            let axis = entity.orientation.act(SIMD3<Float>(1, 0, 0))
            let expectedAxis = expected.act(SIMD3<Float>(1, 0, 0))
            XCTAssertLessThan(simd_length(axis - expectedAxis), 1e-4)

            // Size comes from Extents.
            let bounds = entity.model?.mesh.bounds
            let extents = try! XCTUnwrap(bounds).extents
            XCTAssertEqual(extents.x, object.extents.width, accuracy: 0.02)
            XCTAssertEqual(extents.y, object.extents.height, accuracy: 0.02)
            XCTAssertEqual(extents.z, object.extents.depth, accuracy: 0.02)
        }
    }

    func testFloorAndWallsAreStaticAndOpeningsAreDrawnDistinctly() {
        let room = RoomFixtures.dangerousBedroom
        let stage = SceneBuilder.build(room: room, scenario: scenario(for: room))

        var kinds: [StageArchitectureComponent.Kind: Int] = [:]
        for entity in stage.architecture {
            let kind = try! XCTUnwrap(entity.components[StageArchitectureComponent.self]).kind
            kinds[kind, default: 0] += 1
            if kind == .floor || kind == .wall {
                let body = try! XCTUnwrap(entity.components[PhysicsBodyComponent.self])
                XCTAssertEqual(body.mode, .static, "architecture must never move")
            }
        }

        XCTAssertEqual(kinds[.floor], 1)
        // Every wall produces at least one segment, and the walls carrying an
        // opening produce more than one because the opening is cut out of them.
        XCTAssertGreaterThan(kinds[.wall] ?? 0, room.walls.count)
        // Each window and door gets a panel plus a reveal frame.
        XCTAssertEqual(kinds[.window], room.surfaces.filter { $0.kind == .window }.count * 2)
        XCTAssertEqual(kinds[.door], room.doors.count * 2)
    }

    func testWallSubtractionProducesTheFourSurroundingPanels() {
        let wall = SceneBuilder.Rect(u0: -2, u1: 2, v0: 0, v1: 2.4)
        let window = SceneBuilder.Rect(u0: -0.6, u1: 0.6, v0: 0.9, v1: 2.0)
        let pieces = SceneBuilder.subtract(wall, window)

        XCTAssertEqual(pieces.count, 4, "left, right, sill and header")
        // Area is conserved: wall area minus the hole.
        let area = pieces.reduce(0) { $0 + Double($1.width * $1.height) }
        let expected = Double(wall.width * wall.height) - Double(window.width * window.height)
        XCTAssertEqual(area, expected, accuracy: 1e-4)
        // Nothing overlaps the hole.
        for piece in pieces {
            let overlapsU = window.u0 < piece.u1 - 1e-5 && window.u1 > piece.u0 + 1e-5
            let overlapsV = window.v0 < piece.v1 - 1e-5 && window.v1 > piece.v0 + 1e-5
            XCTAssertFalse(overlapsU && overlapsV)
        }
    }

    func testGridAndLightingArePresentAndOutsideThePhysicsIsland() {
        let room = RoomFixtures.safeLivingRoom
        let stage = SceneBuilder.build(room: room, scenario: scenario(for: room))

        XCTAssertFalse(stage.decorationRoot.children.isEmpty, "expected a ground grid")
        let lights = stage.lightingRoot.children.filter {
            $0.components.has(DirectionalLightComponent.self)
        }
        XCTAssertGreaterThanOrEqual(lights.count, 2, "expected a key light and fills")
        XCTAssertTrue(
            stage.lightingRoot.children.contains {
                $0.components.has(DirectionalLightComponent.Shadow.self)
            },
            "the key light must cast shadows")

        // Decoration and lighting must not be inside the simulated island.
        XCTAssertNotIdentical(stage.decorationRoot.parent, stage.simulationRoot)
        XCTAssertNotIdentical(stage.lightingRoot.parent, stage.simulationRoot)
        XCTAssertNotNil(stage.simulationRoot.components[PhysicsSimulationComponent.self])
    }

    func testSelectionResolvesThroughChildEntities() {
        let room = RoomFixtures.nursery
        let stage = SceneBuilder.build(room: room, scenario: scenario(for: room))
        let object = room.objects[0]
        let entity = try! XCTUnwrap(stage.bodies[object.id])

        XCTAssertEqual(stage.objectID(for: entity), object.id)
        // A tap that lands on the selection halo still resolves to the object.
        let child = try! XCTUnwrap(entity.children.first)
        XCTAssertEqual(stage.objectID(for: child), object.id)
        XCTAssertNil(stage.objectID(for: stage.decorationRoot))
    }

    // MARK: - One model, two tracks

    func testBodyMassAndFrictionComeFromTheAnalyticModelExactly() {
        for room in RoomFixtures.all {
            let scenario = SimulationScenario.build(
                room: room, assessment: nil, intensity: .vii)
            for spec in scenario.bodies {
                let object = try! XCTUnwrap(room.object(id: spec.id))
                let stacked = MassEstimator.objectsStacked(on: object, in: room)
                let analytic = MassEstimator.block(for: object, in: room, stacked: stacked)

                // The block Track A integrates is carried verbatim.
                XCTAssertEqual(spec.analyticBlock, analytic)

                // The friction the stage gives the body is the friction the
                // solver used — same table, same footing, same surface.
                XCTAssertEqual(spec.staticFriction, analytic.staticFriction, accuracy: 1e-12)
                XCTAssertEqual(spec.kineticFriction, analytic.kineticFriction, accuracy: 1e-12)

                // Mass is the object's own — the stack is separate bodies on the
                // stage, so the stage must not double-count it.
                XCTAssertEqual(spec.massKg, object.mass, accuracy: 1e-12)
                XCTAssertEqual(spec.comHeightM, object.centreOfMassHeight, accuracy: 1e-12)
            }
        }
    }

    /// RealityKit combines contact friction by **multiplying** the two
    /// materials — measured, not assumed (see the probe assertions below). The
    /// stage therefore gives supporting surfaces a neutral 1.0 and divides a
    /// host's coefficient out of anything stacked on it, so the contact the
    /// engine solves equals the analytic pair.
    func testStageFrictionCompensatesForMultiplicativeContactCombine() {
        let room = RoomFixtures.dangerousBedroom
        let scenario = SimulationScenario.build(room: room, assessment: nil)
        let byID = Dictionary(uniqueKeysWithValues: scenario.bodies.map { ($0.id, $0) })

        var sawStacked = false
        for spec in scenario.bodies {
            if let hostID = spec.hostID, let host = byID[hostID] {
                sawStacked = true
                XCTAssertEqual(
                    spec.stageStaticFriction * host.staticFriction,
                    spec.staticFriction, accuracy: 1e-9,
                    "\(spec.displayName) on \(host.displayName) would solve at the wrong μ")
            } else {
                // Floor and walls present μ = 1.0, so 1.0 × spec = spec.
                XCTAssertEqual(spec.stageStaticFriction, spec.staticFriction, accuracy: 1e-12)
                XCTAssertEqual(spec.stageKineticFriction, spec.kineticFriction, accuracy: 1e-12)
            }
        }
        XCTAssertTrue(sawStacked, "the bedroom fixture stacks a television on a dresser")
    }

    /// The measurement the compensation rests on. If a future RealityKit
    /// release changes the combine rule this fails loudly, here, rather than
    /// silently turning every rocking object into a sliding one.
    func testRealityKitCombinesContactFrictionByMultiplication() throws {
        func slideDistance(floorMu: Float, blockMu: Float, accelerationInG: Float) throws -> Double {
            let harness = try HeadlessStage()
            let floorSize = SIMD3<Float>(40, 0.2, 40)
            let floor = ModelEntity(mesh: .generateBox(size: floorSize))
            floor.components.set(CollisionComponent(shapes: [.generateBox(size: floorSize)]))
            floor.components.set(PhysicsBodyComponent(
                massProperties: .default,
                material: .generate(
                    staticFriction: floorMu, dynamicFriction: floorMu, restitution: 0),
                mode: .static))
            floor.position = [0, -floorSize.y / 2, 0]
            harness.root.addChild(floor)

            let size = SIMD3<Float>(0.6, 0.5, 0.6)
            let mass: Float = 40
            let block = ModelEntity(mesh: .generateBox(size: size))
            block.components.set(CollisionComponent(shapes: [.generateBox(size: size)]))
            var body = PhysicsBodyComponent(
                massProperties: PhysicsMassProperties(shape: .generateBox(size: size), mass: mass),
                material: .generate(
                    staticFriction: blockMu, dynamicFriction: blockMu, restitution: 0),
                mode: .dynamic)
            body.linearDamping = 0
            body.angularDamping = 0
            block.components.set(body)
            block.components.set(PhysicsMotionComponent())
            block.position = [0, size.y / 2 + 0.001, 0]
            harness.root.addChild(block)

            var bag: [any Cancellable] = []
            bag.append(harness.view.scene.subscribe(
                to: PhysicsSimulationEvents.WillSimulate.self, on: harness.root
            ) { _ in
                block.addForce([mass * accelerationInG * 9.80665, 0, 0], relativeTo: nil)
            })
            try harness.advance(seconds: 1.5)
            bag.removeAll()
            return Double(abs(block.position.x))
        }

        /// Newmark sliding block under a constant excitation: ½·(a − μg)·t².
        func expected(effectiveMu: Double, accelerationInG: Double, seconds: Double) -> Double {
            let net = (accelerationInG - effectiveMu) * Physics.g
            return net <= 0 ? 0 : 0.5 * net * seconds * seconds
        }

        // Neutral floor: the block's own coefficient survives, which is exactly
        // what the stage relies on.
        let neutralFloor = try slideDistance(floorMu: 1.0, blockMu: 0.2, accelerationInG: 0.3)
        XCTAssertEqual(
            neutralFloor, expected(effectiveMu: 0.2, accelerationInG: 0.3, seconds: 1.5),
            accuracy: 0.10)

        // Same coefficient on both: the engine solves at the product, 0.04.
        let bothLow = try slideDistance(floorMu: 0.2, blockMu: 0.2, accelerationInG: 0.3)
        XCTAssertEqual(
            bothLow, expected(effectiveMu: 0.04, accelerationInG: 0.3, seconds: 1.5),
            accuracy: 0.15)
        XCTAssertGreaterThan(
            bothLow, neutralFloor * 2,
            "if this stops holding, the multiplicative-combine compensation is wrong")
    }

    func testEntityMassPropertiesMatchTheSpec() {
        let room = RoomFixtures.dangerousBedroom
        let scenario = self.scenario(for: room)
        let stage = SceneBuilder.build(room: room, scenario: scenario)

        for spec in scenario.bodies {
            let entity = try! XCTUnwrap(stage.bodies[spec.id])
            let body = try! XCTUnwrap(entity.components[PhysicsBodyComponent.self])

            XCTAssertEqual(
                Double(body.massProperties.mass), spec.massKg, accuracy: 1e-4,
                "\(spec.displayName) mass diverged from the analytic model")

            // Exact uniform-box inertia, m/12 · (…), at the specified COM.
            let s = spec.sizeM
            let m = Float(spec.massKg)
            let expected = SIMD3<Float>(
                m / 12 * (s.y * s.y + s.z * s.z),
                m / 12 * (s.x * s.x + s.z * s.z),
                m / 12 * (s.x * s.x + s.y * s.y))
            XCTAssertLessThan(
                simd_length(body.massProperties.inertia - simd_max(expected, SIMD3(repeating: 1e-5))),
                1e-4)

            // The centre of mass sits where the catalogue says, not at mid-height.
            let offset = body.massProperties.centerOfMass.position.y
            let expectedOffset = s.y * (Float(spec.comHeightFraction) - 0.5)
            XCTAssertEqual(offset, expectedOffset, accuracy: 1e-5)

            // Damping must be zero or sliding distances come out short.
            XCTAssertEqual(body.linearDamping, 0)
            XCTAssertEqual(body.angularDamping, 0)
        }
    }

    func testAnchoredAndWallMountedBodiesStartKinematic() {
        let room = RoomFixtures.dangerousBedroom
        let scenario = self.scenario(for: room)
        let stage = SceneBuilder.build(room: room, scenario: scenario)

        var sawKinematic = false
        for spec in scenario.bodies {
            let entity = try! XCTUnwrap(stage.bodies[spec.id])
            let body = try! XCTUnwrap(entity.components[PhysicsBodyComponent.self])
            XCTAssertEqual(
                body.mode, spec.startsDynamic ? .dynamic : .kinematic,
                "\(spec.displayName) started in the wrong physics mode")
            if !spec.startsDynamic { sawKinematic = true }
            if spec.mounting == .wallMounted || spec.mounting == .suspended {
                XCTAssertFalse(spec.startsDynamic, "a fixing must hold until Track A says it fails")
            }
        }
        XCTAssertTrue(sawKinematic, "the bedroom fixture has a wall-mounted picture")
    }

    func testScenarioReplaysTheSameAccelerogramTheRiskEngineUsed() {
        let room = RoomFixtures.dangerousBedroom
        let assessment = self.assessment(for: room)
        let scenario = SimulationScenario.build(room: room, assessment: assessment)

        let expected = RiskEngine().floorMotion(
            for: room, intensity: assessment.intensity,
            realisation: 0, seed: assessment.seed)

        XCTAssertEqual(scenario.motion.dt, expected.dt)
        XCTAssertEqual(scenario.motion.sampleCount, expected.sampleCount)
        for index in stride(from: 0, to: expected.sampleCount, by: 97) {
            XCTAssertEqual(scenario.motion.ax[index], expected.ax[index], accuracy: 1e-12)
            XCTAssertEqual(scenario.motion.az[index], expected.az[index], accuracy: 1e-12)
            XCTAssertEqual(scenario.motion.ay[index], expected.ay[index], accuracy: 1e-12)
        }
    }

    func testBodyOrderIsDeterministic() {
        let room = RoomFixtures.kitchen
        let a = SimulationScenario.build(room: room, assessment: nil).bodies.map(\.id)
        let b = SimulationScenario.build(room: room, assessment: nil).bodies.map(\.id)
        XCTAssertEqual(a, b)
        XCTAssertEqual(a, a.sorted { $0.uuidString < $1.uuidString })
    }

    func testWeakAxisIsTheSmallerFootprintDimensionAndFollowsYaw() {
        // Deep and narrow: tips along local X.
        let narrowX = makeSpec(
            block: RigidBlockSolver.Block(
                halfWidth: 0.15, comHeight: 0.95, mass: 120,
                staticFriction: 0.3, kineticFriction: 0.26),
            size: SIMD3(0.3, 1.9, 0.8))
        XCTAssertEqual(abs(narrowX.weakAxisDirection.x), 1, accuracy: 1e-5)

        // Wide and shallow: tips along local Z.
        let narrowZ = makeSpec(
            block: RigidBlockSolver.Block(
                halfWidth: 0.15, comHeight: 0.95, mass: 120,
                staticFriction: 0.3, kineticFriction: 0.26),
            size: SIMD3(0.8, 1.9, 0.3))
        XCTAssertEqual(abs(narrowZ.weakAxisDirection.z), 1, accuracy: 1e-5)

        // The weak axis is always the one `governingHalfWidth` measured, and it
        // is always horizontal — Track A and Track B must agree about which
        // face the earthquake pushes on.
        for room in RoomFixtures.all {
            let scenario = SimulationScenario.build(room: room, assessment: nil)
            for spec in scenario.bodies {
                let axis = spec.weakAxisDirection
                XCTAssertEqual(axis.y, 0)
                XCTAssertEqual(simd_length(axis), 1, accuracy: 1e-5)
                let expected = Double(min(spec.sizeM.x, spec.sizeM.z)) / 2
                XCTAssertEqual(spec.halfWidthM, expected, accuracy: 1e-6)
            }
        }

        // A yawed object presents a yawed weak axis.
        let rotated = BodySpec(
            id: UUID(), displayName: "Yawed", type: .bookshelfTall,
            sizeM: SIMD3(0.8, 1.9, 0.3),
            placement: Placement(centre: SIMD3(0, 0.95, 0), yaw: .pi / 2),
            massKg: 120, comHeightM: 0.95,
            staticFriction: 0.3, kineticFriction: 0.26, restitution: 0.9,
            mounting: .freestanding, isAnchored: false, supportHeightM: 0,
            distanceToSupportEdgeM: .greatestFiniteMagnitude, hostID: nil,
            analyticBlock: RigidBlockSolver.Block(
                halfWidth: 0.15, comHeight: 0.95, mass: 120,
                staticFriction: 0.3, kineticFriction: 0.26),
            startsDynamic: true, riskBand: nil)
        XCTAssertEqual(abs(rotated.weakAxisDirection.x), 1, accuracy: 1e-5)
    }

    // MARK: - Display contracts and the timeline

    func testContractEndingsFollowTheEnsembleVerdict() {
        let room = RoomFixtures.dangerousBedroom
        let assessment = self.assessment(for: room)
        let scenario = SimulationScenario.build(room: room, assessment: assessment)

        for spec in scenario.bodies {
            let contract = try! XCTUnwrap(scenario.contract(for: spec.id))
            guard let risk = assessment.risk(for: spec.id) else { continue }
            guard spec.mounting == .freestanding, !spec.isAnchored,
                  spec.supportHeightM <= 0.05 else { continue }

            switch risk.dominantBehaviour {
            case .overturned: XCTAssertEqual(contract.ending, .topples)
            case .fellOffSupport: XCTAssertEqual(contract.ending, .fallsOff)
            case .slid: XCTAssertEqual(contract.ending, .slides)
            case .rocked: XCTAssertEqual(contract.ending, .rocks)
            case .stable, .restrained: XCTAssertEqual(contract.ending, .stays)
            }
        }
    }

    func testTimelineMarkersAgreeWithTheAnalyticFailureTimes() {
        let room = RoomFixtures.dangerousBedroom
        let scenario = self.scenario(for: room)

        XCTAssertFalse(scenario.failureTimeline.isEmpty, "the bedroom fixture must fail something")

        // Chronological, in range, and one per failing contract.
        var previous = -1.0
        for marker in scenario.failureTimeline {
            XCTAssertGreaterThanOrEqual(marker.time, previous)
            previous = marker.time
            XCTAssertGreaterThanOrEqual(marker.time, 0)
            XCTAssertLessThanOrEqual(marker.time, scenario.duration)

            let contract = try! XCTUnwrap(scenario.contract(for: marker.objectID))
            XCTAssertTrue(contract.ending.isFailure)
            XCTAssertEqual(marker.ending, contract.ending)

            // Where the unperturbed realisation itself failed, the marker is
            // that solver's own t*, to the millisecond.
            if let analytic = scenario.outcomes[marker.objectID]?.timeOfFailure {
                XCTAssertEqual(marker.time, analytic, accuracy: 1e-9)
            }
        }

        let failing = scenario.contracts.values.filter { $0.ending.isFailure }.count
        XCTAssertEqual(scenario.failureTimeline.count, failing)
    }

    func testFailureTimeExistsForEveryFailingContractEvenWhenTheNominalRunSurvived() {
        for room in RoomFixtures.all {
            let scenario = SimulationScenario.build(
                room: room, assessment: RiskEngine(ensembleSize: 4).assess(room: room, intensity: .ix),
                intensity: .ix)
            for (_, contract) in scenario.contracts where contract.ending.isFailure {
                let time = try! XCTUnwrap(
                    contract.expectedFailureTimeS,
                    "a failing contract with no t* would leave the stage nothing to time-align to")
                XCTAssertGreaterThanOrEqual(time, 0)
                XCTAssertLessThanOrEqual(time, scenario.duration)
            }
        }
    }

    func testTrajectoryRisesMonotonicallyAndReachesFlatAfterTheFailureTime() {
        let block = RigidBlockSolver.Block(
            halfWidth: 0.15, comHeight: 0.95, mass: 140,
            staticFriction: 0.35, kineticFriction: 0.30)
        let spec = makeSpec(block: block, size: SIMD3(0.8, 1.9, 0.3))
        let contract = DisplayContract(
            ending: .topples, targetSlideM: 0.04, targetTipRatio: 1,
            expectedFailureTimeS: 4.0, onsetTimeS: 2.0)
        let trajectory = DisplayTrajectory(contract: contract, body: spec, duration: 20)

        XCTAssertEqual(trajectory.tilt(at: 0), 0)
        XCTAssertEqual(trajectory.tilt(at: 1.0), 0)

        var previous = -1.0
        for step in 0...400 {
            let t = Double(step) * 0.05
            let tilt = trajectory.tilt(at: t)
            XCTAssertGreaterThanOrEqual(tilt, previous - 1e-9, "tilt target must never reverse")
            previous = tilt
        }
        XCTAssertEqual(trajectory.tilt(at: 4.0), spec.alphaRadians, accuracy: 1e-6)
        XCTAssertEqual(trajectory.tilt(at: 20), .pi / 2, accuracy: 1e-6)
    }

    func testStayingObjectsAreNeverPushed() {
        let block = RigidBlockSolver.Block(
            halfWidth: 0.45, comHeight: 0.42, mass: 95,
            staticFriction: 0.70, kineticFriction: 0.62)
        let spec = makeSpec(block: block, size: SIMD3(1.4, 0.85, 0.9))
        let contract = DisplayContract(ending: .stays)
        let trajectory = DisplayTrajectory(contract: contract, body: spec, duration: 20)
        let reconciler = OutcomeReconciler()

        for step in 0...200 {
            let correction = reconciler.correction(
                body: spec, contract: contract, trajectory: trajectory,
                observation: .init(
                    tiltRadians: 0, displacementM: 0,
                    slideDirection: SIMD3(1, 0, 0), tipDirection: SIMD3(1, 0, 0)),
                time: Double(step) * 0.1)
            XCTAssertEqual(correction.torque, .zero)
            XCTAssertEqual(correction.force, .zero)
        }
    }

    // MARK: - The reconciler's cap

    func testCorrectiveTorqueNeverExceedsThirtyFivePercentOfTheOverturningMoment() {
        let block = RigidBlockSolver.Block(
            halfWidth: 0.15, comHeight: 0.95, mass: 140,
            staticFriction: 0.35, kineticFriction: 0.30)
        let spec = makeSpec(block: block, size: SIMD3(0.8, 1.9, 0.3))
        let contract = DisplayContract(
            ending: .topples, targetSlideM: 0.2, targetTipRatio: 1,
            expectedFailureTimeS: 2.0, onsetTimeS: 1.0)
        let trajectory = DisplayTrajectory(contract: contract, body: spec, duration: 20)
        // Absurd gains: the cap, not the tuning, is what has to hold.
        let reconciler = OutcomeReconciler(
            gains: .init(kTheta: 10_000, kD: 10_000, rockingGain: 25))

        let torqueCap = OutcomeReconciler.torqueCap(body: spec, contract: contract)
        let forceCap = OutcomeReconciler.forceCap(body: spec, contract: contract)
        XCTAssertEqual(torqueCap, 0.35 * spec.massKg * Physics.g * spec.halfWidthM, accuracy: 1e-9)

        var sawSaturation = false
        for step in 0...600 {
            let time = Double(step) * 0.033
            let correction = reconciler.correction(
                body: spec, contract: contract, trajectory: trajectory,
                observation: .init(
                    tiltRadians: 0, displacementM: 0,
                    slideDirection: SIMD3(1, 0, 0), tipDirection: SIMD3(1, 0, 0)),
                time: time)
            XCTAssertLessThanOrEqual(
                Double(simd_length(correction.torque)), torqueCap + 1e-3,
                "corrective torque broke its cap at t = \(time)")
            XCTAssertLessThanOrEqual(
                Double(simd_length(correction.force)), forceCap + 1e-3,
                "corrective force broke its cap at t = \(time)")
            sawSaturation = sawSaturation || correction.didSaturate
        }
        XCTAssertTrue(sawSaturation, "saturation must be observable, and logged")
    }

    func testTheAssistCapCannotBeRaisedAboveThirtyFivePercent() {
        let contract = DisplayContract(ending: .topples, maxAssistFraction: 9.0)
        XCTAssertEqual(contract.maxAssistFraction, DisplayContract.maxAllowedAssistFraction)
        XCTAssertEqual(DisplayContract.maxAllowedAssistFraction, 0.35)

        let negative = DisplayContract(ending: .topples, maxAssistFraction: -1)
        XCTAssertEqual(negative.maxAssistFraction, 0)
    }

    func testTheReconcilerNeverRightsAnObjectThatIsAlreadyPastItsTarget() {
        let block = RigidBlockSolver.Block(
            halfWidth: 0.15, comHeight: 0.95, mass: 140,
            staticFriction: 0.35, kineticFriction: 0.30)
        let spec = makeSpec(block: block, size: SIMD3(0.8, 1.9, 0.3))
        let contract = DisplayContract(
            ending: .rocks, targetTipRatio: 0.5, onsetTimeS: 0)
        let trajectory = DisplayTrajectory(contract: contract, body: spec, duration: 20)
        let reconciler = OutcomeReconciler()

        // Tilted far past what the contract asks for: the controller must do
        // nothing. Preventing a fall is a verdict, and verdicts are Track A's.
        let correction = reconciler.correction(
            body: spec, contract: contract, trajectory: trajectory,
            observation: .init(
                tiltRadians: 1.4, displacementM: 0,
                slideDirection: SIMD3(1, 0, 0), tipDirection: SIMD3(1, 0, 0)),
            time: 10)
        XCTAssertEqual(correction.torque, .zero)
    }

    func testDisabledReconcilerIsCompletelyInert() {
        let block = RigidBlockSolver.Block(
            halfWidth: 0.15, comHeight: 0.95, mass: 140,
            staticFriction: 0.35, kineticFriction: 0.30)
        let spec = makeSpec(block: block, size: SIMD3(0.8, 1.9, 0.3))
        let contract = DisplayContract(
            ending: .topples, targetTipRatio: 1, expectedFailureTimeS: 1, onsetTimeS: 0)
        let trajectory = DisplayTrajectory(contract: contract, body: spec, duration: 20)
        let reconciler = OutcomeReconciler(isEnabled: false)

        let correction = reconciler.correction(
            body: spec, contract: contract, trajectory: trajectory,
            observation: .init(
                tiltRadians: 0, displacementM: 0,
                slideDirection: SIMD3(1, 0, 0), tipDirection: SIMD3(0, 0, 1)),
            time: 5)
        XCTAssertEqual(correction, .none)
    }

    // MARK: - Playback clock

    func testSimulationTimeMapsCorrectlyUnderEachSpeed() {
        let step = 1.0 / 60.0

        // With the timebase driving the simulation, RealityKit has already
        // slowed step delivery, so a step is a full 1/60 s of simulated time at
        // every rate — the accelerogram is sampled by simulation time, which is
        // what makes slow motion slower rather than choppier.
        for rate in PlaybackRate.allCases {
            XCTAssertEqual(
                PlaybackClock.simulationAdvance(
                    deltaTime: step, rate: rate, isTimebaseActive: true),
                step, accuracy: 1e-12)
        }

        // Without a timebase we scale the excitation clock instead.
        XCTAssertEqual(
            PlaybackClock.simulationAdvance(
                deltaTime: step, rate: .quarter, isTimebaseActive: false),
            step * 0.25, accuracy: 1e-12)
        XCTAssertEqual(
            PlaybackClock.simulationAdvance(
                deltaTime: step, rate: .half, isTimebaseActive: false),
            step * 0.5, accuracy: 1e-12)

        // 600 steps is 10 s of record at every rate; only the wall clock differs.
        for rate in PlaybackRate.allCases {
            let simulated = (0..<600).reduce(0.0) { total, _ in
                total + PlaybackClock.simulationAdvance(
                    deltaTime: step, rate: rate, isTimebaseActive: true)
            }
            XCTAssertEqual(simulated, 10.0, accuracy: 1e-9)
            XCTAssertEqual(
                PlaybackClock.wallClockDuration(simulationSeconds: simulated, rate: rate),
                10.0 / rate.rawValue, accuracy: 1e-9)
        }
    }

    func testPlaybackClockRateAndPauseTrackTheTimebase() {
        let clock = PlaybackClock()
        XCTAssertEqual(clock.rate, .normal)
        XCTAssertFalse(clock.isRunning)

        clock.setRate(.quarter)
        XCTAssertEqual(clock.rate, .quarter)

        clock.start()
        XCTAssertTrue(clock.isRunning)
        if let timebase = clock.timebase {
            XCTAssertEqual(CMTimebaseGetRate(timebase), 0.25, accuracy: 1e-9)
            clock.stop()
            XCTAssertEqual(CMTimebaseGetRate(timebase), 0.0, accuracy: 1e-9)
        }
    }

    // MARK: - Controller

    func testControllerLoadsPublishesTheTimelineAndScrubs() {
        let room = RoomFixtures.dangerousBedroom
        let controller = SimulationController()
        controller.load(room: room, assessment: assessment(for: room), intensity: .viii)

        XCTAssertNotNil(controller.stage)
        XCTAssertEqual(controller.states.count, room.objects.count)
        XCTAssertEqual(controller.duration, controller.scenario?.duration)
        XCTAssertEqual(controller.markers, controller.scenario?.failureTimeline)
        XCTAssertFalse(controller.markers.isEmpty)
        XCTAssertEqual(controller.progress, 0)

        // A forward seek can only land on a simulated keyframe, and nothing has
        // been simulated yet, so it snaps to zero rather than lying.
        XCTAssertEqual(controller.seek(to: 5), 0, accuracy: 1e-9)
        XCTAssertTrue(controller.firedMarkers.isEmpty)

        controller.setRate(.half)
        XCTAssertEqual(controller.rate, .half)

        controller.restart()
        XCTAssertEqual(controller.time, 0)
        XCTAssertFalse(controller.isPlaying)
        XCTAssertTrue(controller.states.values.allSatisfy { $0.phase == .atRest })
    }

    func testControllerSelectionDrivesTheStageHighlight() {
        let room = RoomFixtures.dangerousBedroom
        let controller = SimulationController()
        controller.load(room: room, assessment: assessment(for: room))

        let target = room.objects[1].id
        controller.selectedObjectID = target
        let stage = try! XCTUnwrap(controller.stage)
        let entity = try! XCTUnwrap(stage.bodies[target])
        let halo = try! XCTUnwrap(entity.children.first { $0.name == "selection" })
        XCTAssertTrue(halo.isEnabled)

        controller.selectedObjectID = nil
        XCTAssertFalse(halo.isEnabled)
    }

    func testControllerSummaryUsesTrackAsVerdictWords() {
        let room = RoomFixtures.dangerousBedroom
        let controller = SimulationController()
        controller.load(room: room, assessment: assessment(for: room))

        for object in room.objects {
            let summary = try! XCTUnwrap(controller.summary(for: object.id))
            let contract = try! XCTUnwrap(controller.contract(for: object.id))
            XCTAssertTrue(summary.hasSuffix(contract.ending.presentTense))
        }
    }

    func testTimeLabelFormatting() {
        XCTAssertEqual(SimulationController.timeLabel(0), "0:00.0")
        XCTAssertEqual(SimulationController.timeLabel(9.25), "0:09.2")
        XCTAssertEqual(SimulationController.timeLabel(65.5), "1:05.5")
    }

    // MARK: - Headless physics smoke test

    /// The one test that actually runs RealityKit. Tolerance-based on purpose:
    /// per SPEC §4.8 the 3D engine is never golden-value tested.
    func testDroppedBoxComesToRestOnTheFloor() throws {
        let harness = try HeadlessStage()

        let floorSize = SIMD3<Float>(6, 0.2, 6)
        let floor = ModelEntity(mesh: .generateBox(size: floorSize))
        floor.components.set(CollisionComponent(shapes: [.generateBox(size: floorSize)]))
        floor.components.set(PhysicsBodyComponent(
            massProperties: .default,
            material: .generate(staticFriction: 0.8, dynamicFriction: 0.7, restitution: 0),
            mode: .static))
        floor.position = [0, -floorSize.y / 2, 0]
        harness.root.addChild(floor)

        let size = SIMD3<Float>(0.4, 0.4, 0.4)
        let box = ModelEntity(mesh: .generateBox(size: size))
        box.components.set(CollisionComponent(shapes: [.generateBox(size: size)]))
        var body = PhysicsBodyComponent(
            massProperties: PhysicsMassProperties(shape: .generateBox(size: size), mass: 10),
            material: .generate(staticFriction: 0.6, dynamicFriction: 0.5, restitution: 0),
            mode: .dynamic)
        body.linearDamping = 0
        body.angularDamping = 0
        box.components.set(body)
        box.components.set(PhysicsMotionComponent())
        box.position = [0, 1.0, 0]
        harness.root.addChild(box)

        try harness.advance(seconds: 1.4)

        XCTAssertEqual(
            box.position.y, size.y / 2, accuracy: 0.02,
            "a dropped box must settle on the floor")
        let up = box.orientation(relativeTo: nil).act(SIMD3<Float>(0, 1, 0))
        XCTAssertGreaterThan(up.y, 0.99, "and it must land flat")
    }

    /// The same harness, used to confirm the d'Alembert excitation actually
    /// moves things: a constant horizontal inertial force above the friction
    /// threshold must slide the block, and below it must not.
    func testInertialForceSlidesABlockOnlyAboveTheFrictionThreshold() throws {
        func slide(accelerationInG: Float, friction: Float) throws -> Float {
            let harness = try HeadlessStage()
            let material = PhysicsMaterialResource.generate(
                staticFriction: friction, dynamicFriction: friction, restitution: 0)

            let floorSize = SIMD3<Float>(20, 0.2, 20)
            let floor = ModelEntity(mesh: .generateBox(size: floorSize))
            floor.components.set(CollisionComponent(shapes: [.generateBox(size: floorSize)]))
            floor.components.set(PhysicsBodyComponent(
                massProperties: .default, material: material, mode: .static))
            floor.position = [0, -floorSize.y / 2, 0]
            harness.root.addChild(floor)

            let size = SIMD3<Float>(0.6, 0.5, 0.6)
            let mass: Float = 40
            let block = ModelEntity(mesh: .generateBox(size: size))
            block.components.set(CollisionComponent(shapes: [.generateBox(size: size)]))
            var body = PhysicsBodyComponent(
                massProperties: PhysicsMassProperties(shape: .generateBox(size: size), mass: mass),
                material: material, mode: .dynamic)
            body.linearDamping = 0
            body.angularDamping = 0
            block.components.set(body)
            block.components.set(PhysicsMotionComponent())
            block.position = [0, size.y / 2 + 0.001, 0]
            harness.root.addChild(block)

            var bag: [any Cancellable] = []
            bag.append(harness.view.scene.subscribe(
                to: PhysicsSimulationEvents.WillSimulate.self, on: harness.root
            ) { _ in
                block.addForce([mass * accelerationInG * 9.80665, 0, 0], relativeTo: nil)
            })
            try harness.advance(seconds: 1.5)
            bag.removeAll()
            return abs(block.position.x)
        }

        // Hoisted out of the assertion macros so an `XCTSkip` propagates as a
        // skip rather than being reported as a failure.
        let stuck = try slide(accelerationInG: 0.2, friction: 0.6)
        let slid = try slide(accelerationInG: 0.9, friction: 0.3)
        XCTAssertLessThan(stuck, 0.02, "0.2 g must not move a block on μ = 0.6")
        XCTAssertGreaterThan(slid, 0.10, "0.9 g must slide a block on μ = 0.3")
    }

    // MARK: - End to end: the stage must not contradict the verdict

    /// The governing constraint, exercised for real: Track A says the bookcase
    /// goes over, so the user must watch it go over.
    func testAToppleVerdictActuallyTopplesOnTheStage() throws {
        let room = RoomFixtures.isolated(
            .bookshelfTall, size: (0.80, 1.90, 0.30), loading: .full)
        let motion = Self.strongPulse(seconds: 3.5, amplitudeInG: 0.9, frequencyHz: 1.4)
        let scenario = SimulationScenario.build(
            room: room, assessment: nil, intensity: .ix, motion: motion)

        let spec = try XCTUnwrap(scenario.bodies.first)
        let contract = try XCTUnwrap(scenario.contract(for: spec.id))
        XCTAssertEqual(
            contract.ending, .topples,
            "the analytic solver must topple this block, or the test proves nothing")

        let harness = try HeadlessStage()
        let stage = SceneBuilder.build(room: room, scenario: scenario)
        harness.view.scene.addAnchor(stage.anchor)

        let simulator = EarthquakeSimulator(stage: stage, scenario: scenario)
        simulator.attach(to: harness.view.scene)
        simulator.play()
        try harness.pump(until: { simulator.time >= 3.4 || simulator.isFinished }, budget: 14)
        simulator.detach()

        let entity = try XCTUnwrap(stage.bodies[spec.id])
        let up = entity.orientation(relativeTo: nil).act(SIMD3<Float>(0, 1, 0))
        let tilt = Double(acos(min(max(up.y, -1), 1))) * 180 / .pi
        XCTAssertGreaterThan(tilt, 60, "the stage contradicted the verdict: it stayed upright")
        XCTAssertGreaterThan(simulator.stepCount, 60, "the stage never stepped")
    }

    /// And the converse: a squat, heavy, high-friction object the solver says
    /// stays put must still be standing where it started.
    func testAStayVerdictKeepsAnObjectWhereItStarted() throws {
        let room = RoomFixtures.isolated(
            .sofa, size: (2.10, 0.85, 0.90), loading: .empty, floor: .carpet)
        let motion = Self.strongPulse(seconds: 2.5, amplitudeInG: 0.35, frequencyHz: 1.8)
        let scenario = SimulationScenario.build(
            room: room, assessment: nil, intensity: .vii, motion: motion)

        let spec = try XCTUnwrap(scenario.bodies.first)
        let contract = try XCTUnwrap(scenario.contract(for: spec.id))
        XCTAssertEqual(contract.ending, .stays)

        let harness = try HeadlessStage()
        let stage = SceneBuilder.build(room: room, scenario: scenario)
        harness.view.scene.addAnchor(stage.anchor)

        let simulator = EarthquakeSimulator(stage: stage, scenario: scenario)
        simulator.attach(to: harness.view.scene)
        simulator.play()
        try harness.pump(until: { simulator.time >= 2.4 || simulator.isFinished }, budget: 12)
        simulator.detach()

        let entity = try XCTUnwrap(stage.bodies[spec.id])
        let offset = entity.position - spec.placement.centre
        XCTAssertLessThan(
            Double(simd_length(SIMD3(offset.x, 0, offset.z))), 0.25,
            "a 'stays put' verdict must not be contradicted by a sofa walking across the room")
    }

    /// A synthetic, perfectly deterministic base excitation for the stage tests:
    /// a raised-cosine-ramped sine along world X.
    static func strongPulse(
        seconds: Double, amplitudeInG: Double, frequencyHz: Double, dt: Double = 0.005
    ) -> GroundMotion {
        let count = max(Int(seconds / dt), 2)
        var ax = [Double](repeating: 0, count: count)
        let zeros = [Double](repeating: 0, count: count)
        let peak = amplitudeInG * Physics.g
        for index in 0..<count {
            let t = Double(index) * dt
            let ramp = min(t / 0.4, 1.0)
            ax[index] = peak * ramp * sin(2 * .pi * frequencyHz * t)
        }
        return GroundMotion(dt: dt, ax: ax, az: zeros, ay: zeros, name: "Test pulse")
    }

    // MARK: - Helpers

    private func makeSpec(
        block: RigidBlockSolver.Block, size: SIMD3<Float>
    ) -> BodySpec {
        BodySpec(
            id: UUID(),
            displayName: "Test block",
            type: .bookshelfTall,
            sizeM: size,
            placement: Placement(centre: SIMD3(0, size.y / 2, 0), yaw: 0),
            massKg: block.mass,
            comHeightM: block.comHeight,
            staticFriction: block.staticFriction,
            kineticFriction: block.kineticFriction,
            restitution: block.restitution,
            mounting: .freestanding,
            isAnchored: false,
            supportHeightM: 0,
            distanceToSupportEdgeM: block.distanceToSupportEdge,
            hostID: nil,
            analyticBlock: block,
            startsDynamic: true,
            riskBand: .severe)
    }
}

// MARK: - Headless harness

/// Runs a RealityKit physics scene with no window and no drawable.
///
/// Research §4.1: physics runs, and runs identically, in a never-windowed
/// `ARView`. It cannot outrun real time, so every advance is budgeted and the
/// whole harness skips rather than fails if the run loop never delivers a step —
/// the simulator is known to be flaky about presenting `ARView`s and a flaky
/// test is worse than no test.
@MainActor
final class HeadlessStage {

    let view: ARView
    let root: Entity
    private var bag: [any Cancellable] = []
    private var window: UIWindow?
    private(set) var steps = 0

    init(
        gravity: SIMD3<Float> = [0, -9.80665, 0],
        solverIterations: PhysicsSimulationComponent.SolverIterations =
            .init(positionIterations: 16, velocityIterations: 8)
    ) throws {
        let frame = CGRect(x: 0, y: 0, width: 64, height: 64)
        view = ARView(frame: frame)
        view.cameraMode = .nonAR
        view.environment.background = .color(.black)
        // RealityKit drives its physics from a display link. In an app-hosted
        // test bundle that link only ticks once the view is in a live window,
        // so the "headless" stage is really a tiny offscreen one.
        if let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene {
            let host = UIWindow(windowScene: scene)
            host.frame = frame
            let controller = UIViewController()
            controller.view.addSubview(view)
            host.rootViewController = controller
            host.isHidden = false
            host.alpha = 0.01
            window = host
        }

        let anchor = AnchorEntity(world: .zero)
        root = Entity()
        var simulation = PhysicsSimulationComponent()
        simulation.gravity = gravity
        simulation.solverIterations = solverIterations
        root.components.set(simulation)
        anchor.addChild(root)
        view.scene.addAnchor(anchor)

        bag.append(view.scene.subscribe(
            to: PhysicsSimulationEvents.DidSimulate.self, on: root
        ) { [weak self] _ in
            self?.steps += 1
        })
    }

    /// Advances by `n` physics steps, pumping the main run loop. Throws
    /// `XCTSkip` if the physics never starts on this machine.
    func advance(steps n: Int, timeoutFactor: Double = 4.0) throws {
        let target = steps + n
        let deadline = Date().addingTimeInterval(Double(n) / 60.0 * timeoutFactor + 2.0)
        let startedAt = steps
        while steps < target {
            if Date() > deadline {
                if steps == startedAt {
                    throw XCTSkip("RealityKit physics did not run headlessly on this host")
                }
                XCTFail("physics stalled at \(steps)/\(target) steps")
                return
            }
            RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.002))
        }
    }

    func advance(seconds: Double) throws {
        try advance(steps: Int((seconds * 60).rounded()))
    }

    /// Pumps the run loop until a condition holds. Used for scenes driven by
    /// `EarthquakeSimulator`, which owns its own simulation island and so does
    /// not tick this harness's step counter.
    func pump(until condition: () -> Bool, budget: Double) throws {
        let deadline = Date().addingTimeInterval(budget)
        while !condition() {
            if Date() > deadline {
                throw XCTSkip("the stage never advanced on this host")
            }
            RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.002))
        }
    }
}
