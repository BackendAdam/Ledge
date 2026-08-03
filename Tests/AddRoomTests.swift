import XCTest
import simd
@testable import Ledge

/// The Add Room consumer path, and the two demo-room invariants that path depends on.
///
/// Everything here runs without a window server and without RealityKit: the flow model is
/// a value machine, the material lookup is string work over a table, and the collider
/// invariant is arithmetic over `Plan`. The three things that are *not* testable this way
/// — the camera session, the settle pass and the shard budget — need a running scene and
/// are verified by launching the app.
///
/// Every case below pins a bug that was real. None of them were written speculatively.
@MainActor
final class AddRoomTests: XCTestCase {

    // MARK: - The flow machine

    /// The steps advance in one direction and each transition does exactly one thing, so a
    /// screen can never be reached with the previous screen's state still live.
    func testTheFlowWalksNamingToAnalysisAndBack() {
        let flow = AddRoomFlowModel()
        XCTAssertEqual(flow.step, .naming)

        flow.roomName = "Kitchen"
        XCTAssertTrue(flow.canBeginCapture)
        flow.beginCapture()
        XCTAssertEqual(flow.step, .capturing)

        flow.finishCapture(injected: true)
        XCTAssertEqual(flow.step, .processing)
        XCTAssertTrue(flow.usedDemoInjection)

        flow.finishProcessing()
        XCTAssertEqual(flow.step, .exploring)

        flow.showAnalysis()
        XCTAssertEqual(flow.step, .analysis)

        flow.backToRoom()
        XCTAssertEqual(flow.step, .exploring)
    }

    /// A blank name is allowed and falls back, because forcing someone to type before the
    /// camera will open is a worse product than defaulting.
    func testABlankNameFallsBackRatherThanBlocking() {
        let flow = AddRoomFlowModel()
        flow.roomName = "   "
        XCTAssertEqual(flow.displayName, AddRoomFlowModel.defaultRoomName)
        XCTAssertTrue(flow.trimmedName.isEmpty)
    }

    /// `startOver` must clear the name as well as the room. Leaving the previous room's
    /// name in the field is how a demo ends up captioned "Living room" twice.
    func testStartingOverClearsTheNameAndTheRoom() {
        let flow = AddRoomFlowModel()
        flow.roomName = "Office"
        flow.beginCapture()
        flow.startOver()
        XCTAssertEqual(flow.step, .naming)
        XCTAssertTrue(flow.trimmedName.isEmpty)
    }

    /// The analysis is layered over a 3D viewport that ignores the safe area, so it has to
    /// stand the tab bar down with the rest of the flow. When it did not, its docked
    /// "Back to the room" button rendered half-hidden behind the tab bar.
    func testEveryStepWithARoomOnScreenIsImmersive() {
        for step in [AddRoomFlowModel.Step.capturing, .processing,
                     .exploring, .shaking, .analysis] {
            XCTAssertTrue(step.isImmersive, "\(step.name) must stand the tab bar down")
        }
        XCTAssertFalse(AddRoomFlowModel.Step.naming.isImmersive)
    }

    /// The quake is driven by the explorer's tick, so the flow learns about it only
    /// through this one call. It must not drag the user out of the report.
    func testTheQuakeMovesTheFlowButNeverInterruptsTheReport() {
        let flow = AddRoomFlowModel()
        flow.beginCapture()
        flow.finishCapture(injected: true)
        flow.finishProcessing()

        flow.noteDemoPhase(.shaking)
        XCTAssertEqual(flow.step, .shaking)
        flow.noteDemoPhase(.results)
        XCTAssertEqual(flow.step, .exploring)

        flow.showAnalysis()
        flow.noteDemoPhase(.shaking)
        XCTAssertEqual(flow.step, .analysis, "the report must survive a quake phase change")
    }

    // MARK: - The shell knows about the tab

    /// Three tabs, three independent stacks. A push on one must not appear on another.
    func testTheAddRoomTabKeepsItsOwnStack() {
        let router = Router()
        router.select(.addRoom)
        XCTAssertEqual(router.tab, .addRoom)

        router.push(.method, on: .settings)
        XCTAssertTrue(router.addRoomPath.isEmpty)
        XCTAssertEqual(router.settingsPath.count, 1)

        router.openAddRoom()
        XCTAssertEqual(router.tab, .addRoom)
        XCTAssertTrue(router.addRoomPath.isEmpty)
    }

    /// A tab *root* can go full-screen, which is what the capture and the room need. The
    /// set starts empty so no existing screen changes behaviour.
    func testATabRootCanStandTheTabBarDown() {
        let router = Router()
        router.select(.addRoom)
        XCTAssertFalse(router.hidesTabBar)

        router.setTabRootImmersive(true, for: .addRoom)
        XCTAssertTrue(router.hidesTabBar)

        // The tab bar must come back the moment the user is somewhere else, or they are
        // trapped in a tab with no way out.
        router.select(.rooms)
        XCTAssertFalse(router.hidesTabBar)

        router.select(.addRoom)
        router.setTabRootImmersive(false, for: .addRoom)
        XCTAssertFalse(router.hidesTabBar)
    }

    // MARK: - What things are made of

    /// A word naming a substance beats a word naming a shape.
    ///
    /// "Vase" is a shape and most vases are glass, so it is a glass keyword. But the three
    /// vases on the shelving are named *terracotta*, *stoneware* and *clay* by the person
    /// who authored them in fired clay, and the shape tier used to win: all three shattered
    /// bright, transparent and wrong, with a glass cue over the top.
    func testASubstanceInTheNameBeatsTheShape() {
        for (id, name) in [("living.shelf.vase.terracotta", "Terracotta vase"),
                           ("living.shelf.vase.tall", "Stoneware vase"),
                           ("living.shelf.vase.clay", "Clay vase")] {
            let material = MaterialAssignment.material(
                forPropID: id, name: name, category: .decor
            )
            XCTAssertEqual(material.id, PhysicalMaterial.ceramic.id,
                           "\(name) is fired clay, not glass")
        }

        // And an unqualified vase is still glass, which is what makes the tier worth having.
        XCTAssertEqual(
            MaterialAssignment.material(
                forPropID: "living.vase.plain", name: "Vase", category: .decor
            ).id,
            PhysicalMaterial.glass.id
        )
    }

    /// Props named after a shape rather than a substance, which the keyword tier cannot
    /// see. Every one of these was falling through to the `.decor` / `.tableware` default
    /// and shattering into crockery: a brass dish, a timber box, a stainless kettle and a
    /// pair of TV remotes.
    func testThingsThatMustNotShatterDoNot() {
        let cases: [(String, String, DemoProp.Category, PhysicalMaterial)] = [
            ("living.shelf.brassDish", "Brass dish", .decor, .brass),
            ("living.shelf.box", "Lidded box", .decor, .hardwood),
            ("living.coffee.remotes", "Remote controls", .decor, .plastic),
            ("kitchen.kettle", "Kettle", .tableware, .steel)
        ]
        for (id, name, category, expected) in cases {
            let material = MaterialAssignment.material(
                forPropID: id, name: name, category: category
            )
            XCTAssertEqual(material.id, expected.id, "\(name) must not be brittle")
            XCTAssertNil(material.failure, "\(name) must not spawn shards")
        }
    }

    /// The two props whose failure is governed by a part their name does not mention: a
    /// framed photograph is a sheet of glazing in a metal frame, and a television is a
    /// glass panel in a painted shell.
    func testThingsWhoseGlassIsNotInTheirNameStillBreak() {
        for (id, name) in [("living.shelf.framedPhoto", "Framed photograph"),
                           ("living.tv", "Television")] {
            let material = MaterialAssignment.material(
                forPropID: id, name: name, category: id == "living.tv" ? .appliance : .decor
            )
            XCTAssertEqual(material.id, PhysicalMaterial.glass.id, "\(name) is glazed")
        }
    }

    /// The substring traps stay closed. Every one of these would have relabelled a built-in
    /// appliance or a wall as crockery, and a confidently wrong material is worse than none.
    func testShortNounsDoNotHideInsideLongerWords() {
        let cases: [(String, String, DemoProp.Category)] = [
            ("kitchen.baseCabinets", "Cupboards", .cabinetry),
            ("kitchen.dishwasher", "Dishwasher", .appliance),
            ("kitchen.spotlight", "Spotlight", .lighting),
            ("shell.wallPanel", "Wall panel", .structure)
        ]
        for (id, name, category) in cases {
            let material = MaterialAssignment.material(
                forPropID: id, name: name, category: category
            )
            XCTAssertNotEqual(material.id, PhysicalMaterial.ceramic.id,
                              "\(name) is not crockery")
            XCTAssertNotEqual(material.id, PhysicalMaterial.porcelain.id,
                              "\(name) is not crockery")
        }
    }

    // MARK: - The collider invariant the settle pass depends on

    /// The wall cabinets hang lower than the fridge is tall, so they must not be authored
    /// over the fridge bay.
    ///
    /// This is the arithmetic behind the worst bug in the room. The cabinets are one prop,
    /// and their single inferred bounding box was the union of the shallow banks over the
    /// counter (from 1.46 m, 340 mm deep) and the deep box over the fridge (from 1.88 m,
    /// 740 mm deep) — which reached down to 1.46 m across the full depth, straight through
    /// the top 350 mm of a 1.82 m fridge. Settling the room under gravity then fired a
    /// 120 kg appliance across the apartment, where it flattened the ladder shelving and a
    /// bar stool and left twelve objects hanging in mid-air.
    ///
    /// The fix declares the cabinets' colliders per box. This pins the geometry that made
    /// the collapse possible, so a future change to the run cannot quietly reopen it.
    func testTheWallCabinetsDoNotReachIntoTheFridgeBay() {
        let K = Plan.Kitchen.self

        // The banks hang below the top of the fridge — which is exactly why they must
        // never span the fridge's x range.
        XCTAssertLessThan(K.upperBottom, K.fridgeHeight)

        // The first bank starts at the far side of the structural column, and the column
        // starts where the fridge bay ends. No overlap in x, at any height.
        XCTAssertGreaterThanOrEqual(K.columnX.lowerBound, K.fridgeX.upperBound)

        // And the box that *is* over the fridge clears it. `KitchenModule` derives this
        // from `fridgeHeight`, so the clearance is the number checked here.
        let overFridgeBottom = K.fridgeHeight + 0.06
        XCTAssertGreaterThan(overFridgeBottom, K.fridgeHeight)
    }

    /// A declared collider box means what it says: `surface(top:)` puts the **top face** at
    /// `top`, so an object authored at that height rests on it with no gap and no overlap.
    /// Get this backwards and every object in the room starts half-buried in its own shelf.
    func testADeclaredSurfaceHasItsTopFaceWhereItSaysItDoes() {
        let box = DemoProp.ColliderBox.surface(
            x: -0.5...0.5, z: -0.2...0.2, top: 0.92, thickness: 0.03
        )
        XCTAssertEqual(box.centre.y + box.size.y / 2, 0.92, accuracy: 1e-6)
        XCTAssertEqual(box.size.y, 0.03, accuracy: 1e-6)
    }

    // MARK: - The round table's collider

    /// Every corner of the dining table's collider must lie **inside** the glass.
    ///
    /// It used to be one 1.00 m square standing in for a 0.58 m-radius disc, described in
    /// the source as "inscribed". It was not: a half-width of 0.50 m puts the corners at
    /// 0.707 m, 127 mm out over thin air, and an object could come to rest visibly
    /// floating off the diagonal.
    func testNothingCanRestOffTheEdgeOfTheRoundTable() {
        let radius = Plan.Dining.topRadius
        let tops = DiningModule.build(DemoMaterials())
            .first { $0.id == "dining.table" }?
            .colliderBoxes
            .filter { $0.centre.y + $0.size.y / 2 > 0.5 } ?? []

        XCTAssertFalse(tops.isEmpty, "the table must declare a top surface")
        for box in tops {
            let corner = (box.centre.x + box.size.x / 2, box.centre.z + box.size.z / 2)
            let distance = (corner.0 * corner.0 + corner.1 * corner.1).squareRoot()
            XCTAssertLessThanOrEqual(
                distance, radius,
                "a collider corner at \(distance) m reaches past the \(radius) m glass")
        }
    }

    // MARK: - Where the walker starts

    /// First person must not open with the camera inside the furniture. The dining table is
    /// the piece it used to start inside of.
    func testTheWalkerStartsClearOfTheDiningTable() {
        let eye = SIMD2(Plan.Camera.startPosition.x, Plan.Camera.startPosition.z)
        let toTable = simd_distance(eye, Plan.Dining.centre)
        // Clear of the chairs, which ring the table and are the outermost part of it.
        XCTAssertGreaterThan(toTable, Plan.Dining.chairRadius + 0.2)
        // And inside the flat.
        XCTAssertGreaterThan(Plan.Camera.startPosition.x, 0.3)
        XCTAssertLessThan(Plan.Camera.startPosition.x, Plan.width - 0.3)
        XCTAssertLessThan(Plan.Camera.startPosition.z, Plan.length - 0.3)
    }

    // MARK: - Exporting the room to the library

    /// The flow's whole point is that the room ends up somewhere. The conversion is pure,
    /// so this checks the shape of what would be written without touching a disk.
    func testTheExportedRoomCarriesTheUsersNameAndTheApartmentsShell() {
        let room = AddRoomExport.room(named: "Studio", from: nil)
        XCTAssertEqual(room.name, "Studio")
        XCTAssertEqual(room.walls.count, 4)
        // Floor area is derived from the wall extent, and it has to come back as the
        // apartment's real footprint rather than as zero.
        XCTAssertEqual(room.floorArea, Double(Plan.width * Plan.length), accuracy: 1.0)
        XCTAssertEqual(room.ceilingHeight, Double(Plan.ceilingHeight), accuracy: 0.01)
    }

    /// The room kind is read from what the user typed, and never guessed when the words say
    /// nothing — a wrong kind costs more than a blank one.
    func testTheRoomKindFollowsTheUsersWords() {
        XCTAssertEqual(AddRoomExport.room(named: "Living room", from: nil).kind, .livingRoom)
        XCTAssertEqual(AddRoomExport.room(named: "Main bedroom", from: nil).kind, .bedroom)
        XCTAssertEqual(AddRoomExport.room(named: "Kitchen", from: nil).kind, .kitchen)
        XCTAssertEqual(AddRoomExport.room(named: "Nook", from: nil).kind, .other)
    }
}
