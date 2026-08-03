import CoreGraphics
import CoreVideo
import XCTest
import simd
@testable import Ledge

/// Tests for the scanning path.
///
/// The centrepiece is the converter. `RoomPlan.CapturedRoom` has no public
/// initialiser and can only be produced by `RoomBuilder`, which requires LiDAR —
/// so the conversion is defined over `RawCapturedRoom`, a faithful constructible
/// mirror of it, and these tests build one by hand with geometry whose answers
/// are known to the millimetre. Everything that could be wrong about the
/// conversion lives on that path; the bridge from the real SDK type is field
/// copying with no arithmetic in it.
@MainActor
final class ScanTests: XCTestCase {

    // MARK: - A synthetic scan with known geometry
    //
    // A 4.0 × 3.0 m room, 2.5 m walls, placed deliberately awkwardly in the
    // world: the floor sits at y = −1.4 (RoomPlan's origin is the device's pose
    // at session start, so the floor is always *below* zero) and the room's
    // centre is at (10, 5) rather than the origin. If the converter's rebasing
    // is wrong in any axis, nothing below matches.

    private static let floorY: Float = -1.4
    private static let wallHeight: Float = 2.5
    private static let roomCentre = SIMD2<Float>(10, 5)

    private struct Fixture {
        var raw: RawCapturedRoom
        var northWall: UUID
        var eastWall: UUID
        var floor: UUID
        var dresser: UUID
        var television: UUID
        var table: UUID
        var chair: UUID
        var bookshelf: UUID
        var lowConfidence: UUID
        var speck: UUID
    }

    /// A wall running from `a` to `b` in room-local ground coordinates.
    private static func wall(_ a: SIMD2<Float>, _ b: SIMD2<Float>, edges: Int = 4) -> RawSurface {
        let worldA = a + roomCentre, worldB = b + roomCentre
        let mid = (worldA + worldB) / 2
        return RawSurface(
            kind: .wall,
            transform: RawScanGeometry.planeTransform(
                centre: SIMD3(mid.x, floorY + wallHeight / 2, mid.y),
                widthDirection: worldB - worldA),
            dimensions: SIMD3(simd_length(worldB - worldA), wallHeight, 0),
            completedEdgeCount: edges)
    }

    /// An object standing with its base `base` metres above the floor.
    private static func object(
        _ category: String,
        at ground: SIMD2<Float>,
        size: SIMD3<Float>,
        base: Float = 0,
        yaw: Float = 0,
        confidence: RawConfidence = .high,
        parent: UUID? = nil
    ) -> RawObject {
        let world = ground + roomCentre
        return RawObject(
            category: category,
            confidence: confidence,
            transform: RawScanGeometry.objectTransform(
                centre: SIMD3(world.x, floorY + base + size.y / 2, world.y), yaw: yaw),
            dimensions: size,
            parentIdentifier: parent)
    }

    private static func makeFixture() -> Fixture {
        let north = wall(SIMD2(-2, -1.5), SIMD2(2, -1.5))
        let east = wall(SIMD2(2, -1.5), SIMD2(2, 1.5))
        let south = wall(SIMD2(2, 1.5), SIMD2(-2, 1.5))
        // One wall left deliberately incomplete, so the quality gate has
        // something real to measure.
        let west = wall(SIMD2(-2, 1.5), SIMD2(-2, -1.5), edges: 2)

        let floor = RawSurface(
            kind: .floor,
            transform: RawScanGeometry.floorTransform(
                centre: SIMD3(roomCentre.x, floorY, roomCentre.y)),
            dimensions: SIMD3(4, 3, 0),
            polygonCorners: [
                SIMD3(-2, -1.5, 0), SIMD3(2, -1.5, 0), SIMD3(2, 1.5, 0), SIMD3(-2, 1.5, 0),
            ])

        let door = RawSurface(
            kind: .door,
            isOpen: true,
            transform: RawScanGeometry.planeTransform(
                centre: SIMD3(roomCentre.x - 1, floorY + 1.02, roomCentre.y + 1.5),
                widthDirection: SIMD2(1, 0)),
            dimensions: SIMD3(0.86, 2.04, 0))

        // A dresser turned side-on to the room, with a television on top of it.
        let dresser = object("storage", at: SIMD2(1.5, 1.0),
                             size: SIMD3(1.40, 0.85, 0.50), yaw: .pi / 2)
        let television = object("television", at: SIMD2(1.5, 1.0),
                                size: SIMD3(1.23, 0.78, 0.25), base: 0.85,
                                yaw: .pi / 2, parent: dresser.identifier)

        // A dining table with a chair *beside* it — RoomPlan links the chair to
        // the table as its parent, which does not mean the chair is on it.
        let table = object("table", at: SIMD2(-1.0, 0.0), size: SIMD3(1.60, 0.75, 0.90))
        let chair = object("chair", at: SIMD2(-1.0, 0.8), size: SIMD3(0.45, 0.90, 0.50),
                           parent: table.identifier)

        let bookshelf = object("storage", at: SIMD2(-1.55, -1.2),
                               size: SIMD3(0.80, 1.90, 0.30), yaw: .pi / 2)

        let lowConfidence = object("storage", at: SIMD2(0, 0.5),
                                   size: SIMD3(0.6, 1.2, 0.4), confidence: .low)
        let speck = object("table", at: SIMD2(0.2, 0.2), size: SIMD3(0.01, 0.01, 0.01))

        return Fixture(
            raw: RawCapturedRoom(
                walls: [north, east, south, west],
                doors: [door],
                floors: [floor],
                objects: [dresser, television, table, chair, bookshelf, lowConfidence, speck]),
            northWall: north.identifier,
            eastWall: east.identifier,
            floor: floor.identifier,
            dresser: dresser.identifier,
            television: television.identifier,
            table: table.identifier,
            chair: chair.identifier,
            bookshelf: bookshelf.identifier,
            lowConfidence: lowConfidence.identifier,
            speck: speck.identifier)
    }

    private func convert(
        _ fixture: Fixture, options: CapturedRoomConverter.Options = .default
    ) -> ConversionResult {
        CapturedRoomConverter.convert(
            fixture.raw, name: "Test room", kind: .bedroom, options: options)
    }

    private func object(_ result: ConversionResult, _ source: UUID) -> ScannedObject? {
        guard let id = result.objectIDsBySource[source] else { return nil }
        return result.room.object(id: id)
    }

    // MARK: - Geometry

    func testWallGeometryIsReproducedExactly() throws {
        let fixture = Self.makeFixture()
        let result = convert(fixture)
        let room = result.room

        XCTAssertEqual(room.walls.count, 4)

        // The north wall runs east–west along the room's −Z edge. After rebasing
        // it must land at x = 0, half its height above the floor, 1.5 m from the
        // room's centre in −Z, with zero yaw.
        let north = try XCTUnwrap(
            room.walls.first { abs($0.placement.centre.z + 1.5) < 0.001 })
        XCTAssertEqual(north.placement.centre.x, 0, accuracy: 1e-4)
        XCTAssertEqual(north.placement.centre.y, 1.25, accuracy: 1e-4)
        XCTAssertEqual(north.placement.centre.z, -1.5, accuracy: 1e-4)
        XCTAssertEqual(north.placement.yaw, 0, accuracy: 1e-4)
        XCTAssertEqual(north.extents.width, 4.0, accuracy: 1e-4)
        XCTAssertEqual(north.extents.height, 2.5, accuracy: 1e-4)

        // The east wall runs north–south: same length as the room is deep, and a
        // quarter turn of yaw in the convention `Placement` stores.
        let east = try XCTUnwrap(
            room.walls.first { abs($0.placement.centre.x - 2.0) < 0.001 })
        XCTAssertEqual(east.placement.centre.z, 0, accuracy: 1e-4)
        XCTAssertEqual(east.extents.width, 3.0, accuracy: 1e-4)
        XCTAssertEqual(east.placement.yaw, .pi / 2, accuracy: 1e-4)

        // RoomPlan never measures wall thickness — dimensions.z is exactly zero —
        // so the model must carry a nominal value, not a zero.
        XCTAssertEqual(north.extents.depth, 0.01, accuracy: 1e-6)
    }

    func testFloorUsesItsRotatedLocalFrameNotItsHeight() throws {
        // A floor's local +Z is the vertical normal, so `dimensions.y` is a
        // *horizontal* extent. Reading it as a height gives a 3 m thick floor.
        let fixture = Self.makeFixture()
        let room = convert(fixture).room
        let floor = try XCTUnwrap(room.surfaces.first { $0.kind == .floor })

        XCTAssertEqual(floor.extents.width, 4.0, accuracy: 1e-4)
        XCTAssertEqual(floor.extents.depth, 3.0, accuracy: 1e-4)
        XCTAssertEqual(floor.extents.height, 0.01, accuracy: 1e-6)
        XCTAssertEqual(floor.placement.centre.y, 0, accuracy: 1e-6,
                       "the floor plane defines y = 0")
    }

    func testTheRoomIsRebasedOntoItsFloorAndItsOwnCentre() {
        // RoomPlan's origin is the device's pose at session start, so the raw
        // floor is at y = −1.4 and the room's centre is 11 m from the origin.
        // Neither may leak into the model.
        let fixture = Self.makeFixture()
        let room = convert(fixture).room

        let xs = room.surfaces.map { $0.placement.centre.x }
        let zs = room.surfaces.map { $0.placement.centre.z }
        XCTAssertEqual((xs.min()! + xs.max()!) / 2, 0, accuracy: 1e-4)
        XCTAssertEqual((zs.min()! + zs.max()!) / 2, 0, accuracy: 1e-4)
        XCTAssertGreaterThanOrEqual(room.objects.map { $0.placement.centre.y }.min()!, 0)
    }

    func testVerbatimOptionKeepsRoomPlanWorldCoordinates() throws {
        let fixture = Self.makeFixture()
        let result = convert(fixture, options: .verbatim)
        let dresser = try XCTUnwrap(object(result, fixture.dresser))
        XCTAssertEqual(dresser.placement.centre.x, 11.5, accuracy: 1e-4)
        XCTAssertEqual(dresser.placement.centre.z, 6.0, accuracy: 1e-4)
        XCTAssertEqual(dresser.placement.centre.y, Self.floorY + 0.425, accuracy: 1e-4)
    }

    func testObjectStandingOnTheFloorHasNoSupportHeight() throws {
        let fixture = Self.makeFixture()
        let result = convert(fixture)
        let dresser = try XCTUnwrap(object(result, fixture.dresser))

        // The transform is centred, so a 0.85 m object on the floor has its
        // centroid at 0.425 m. Off-by-half-height here would double every
        // centre-of-mass height in the app.
        XCTAssertEqual(dresser.placement.centre.y, 0.425, accuracy: 1e-4)
        XCTAssertEqual(dresser.supportHeight, 0, accuracy: 1e-6)
        XCTAssertNil(dresser.supportedBy)
        XCTAssertEqual(dresser.placement.yaw, .pi / 2, accuracy: 1e-4)
        XCTAssertEqual(dresser.extents.width, 1.40, accuracy: 1e-4)
        XCTAssertEqual(dresser.extents.height, 0.85, accuracy: 1e-4)
        XCTAssertEqual(dresser.extents.depth, 0.50, accuracy: 1e-4)
    }

    func testStackedObjectIsLinkedToItsParentAndSitsOnItsTop() throws {
        let fixture = Self.makeFixture()
        let result = convert(fixture)
        let dresser = try XCTUnwrap(object(result, fixture.dresser))
        let television = try XCTUnwrap(object(result, fixture.television))

        XCTAssertEqual(television.supportedBy, dresser.id)
        XCTAssertEqual(television.supportHeight, 0.85, accuracy: 1e-4)
        XCTAssertEqual(television.placement.centre.y, 0.85 + 0.39, accuracy: 1e-4)
        // A block on a moving base — the pairing the risk engine treats as one
        // combined block — must be resolvable both ways.
        XCTAssertEqual(
            MassEstimator.objectsStacked(on: dresser, in: result.room).map(\.id),
            [television.id])
    }

    func testParentIdentifierAloneDoesNotMakeSomethingASupport() throws {
        // RoomPlan links a chair to the table it belongs with. The chair is on
        // the floor. Treating the hint as "on top of" would hand the solver a
        // 0.75 m fall height that does not exist.
        let fixture = Self.makeFixture()
        let result = convert(fixture)
        let chair = try XCTUnwrap(object(result, fixture.chair))

        XCTAssertNil(chair.supportedBy)
        XCTAssertEqual(chair.supportHeight, 0, accuracy: 1e-6)
        XCTAssertEqual(chair.type, .diningChair)
    }

    // MARK: - Filtering

    func testLowConfidenceAndDegenerateObjectsAreDropped() {
        let fixture = Self.makeFixture()
        let result = convert(fixture)

        XCTAssertNil(object(result, fixture.lowConfidence),
                     "a low-confidence detection gets a mass and a risk band — it must not survive")
        XCTAssertNil(object(result, fixture.speck))
        XCTAssertEqual(result.room.objects.count, 5)
        XCTAssertEqual(result.quality.droppedObjectCount, 2)
    }

    func testSurfacesSurviveLowConfidenceBecauseAMissingWallIsWorse() {
        var fixture = Self.makeFixture()
        fixture.raw.walls[0].confidence = .low
        let result = convert(fixture)
        XCTAssertEqual(result.room.walls.count, 4)
        XCTAssertEqual(
            result.room.walls.map(\.confidence).min()!, 0.3, accuracy: 1e-9,
            "the confidence is recorded even though the wall is kept")
    }

    func testConfidenceIsRecordedInProvenance() throws {
        var fixture = Self.makeFixture()
        fixture.raw.objects[0].confidence = .medium
        let result = convert(fixture)
        let dresser = try XCTUnwrap(object(result, fixture.dresser))
        XCTAssertEqual(dresser.provenance.source, .scanner)
        XCTAssertEqual(dresser.provenance.confidence, 0.7, accuracy: 1e-9)
        XCTAssertEqual(dresser.provenance.scannerCategory, "storage")
    }

    // MARK: - Category refinement

    func testStorageIsRefinedByItsDimensions() {
        func type(h: Float, w: Float, d: Float, base: Double = 0) -> ObjectType {
            CapturedRoomConverter.classify(
                category: "storage",
                extents: Extents(width: w, height: h, depth: d),
                baseHeight: base)
        }
        XCTAssertEqual(type(h: 1.90, w: 0.80, d: 0.30), .bookshelfTall)
        XCTAssertEqual(type(h: 2.00, w: 1.00, d: 0.60), .wardrobe)
        XCTAssertEqual(type(h: 0.85, w: 1.40, d: 0.50), .dresser)
        XCTAssertEqual(type(h: 0.90, w: 0.80, d: 0.30), .bookshelfShort)
        XCTAssertEqual(type(h: 0.60, w: 0.45, d: 0.40), .nightstand)
        XCTAssertEqual(type(h: 0.35, w: 0.60, d: 0.40), .storageBin)
        XCTAssertEqual(type(h: 1.40, w: 0.90, d: 0.45), .highboy)
        XCTAssertEqual(type(h: 0.75, w: 0.90, d: 0.35, base: 1.45), .kitchenCabinetUpper)
    }

    func testRefinementNeverLeavesTheSanctionedCandidateList() {
        // The clamp that makes a language model safe to put in front of this:
        // whatever the geometry says, the answer is always one of RoomPlan's own
        // plausible refinements.
        for category in ["storage", "table", "chair", "sofa", "bed", "television",
                         "oven", "stove", "washerDryer", "nonsense"] {
            let candidates = ObjectType.candidates(forRoomPlanCategory: category)
            for h in stride(from: 0.05, through: 2.4, by: 0.35) {
                for w in stride(from: 0.05, through: 2.4, by: 0.35) {
                    let type = CapturedRoomConverter.classify(
                        category: category,
                        extents: Extents(width: Float(w), height: Float(h), depth: Float(w)),
                        baseHeight: 0)
                    XCTAssertTrue(candidates.contains(type),
                                  "\(category) \(w)×\(h) produced \(type.rawValue)")
                }
            }
        }
    }

    func testTablesChairsBedsAndTelevisionsAreRefined() {
        func type(_ category: String, _ w: Float, _ h: Float, _ d: Float,
                  base: Double = 0) -> ObjectType {
            CapturedRoomConverter.classify(
                category: category,
                extents: Extents(width: w, height: h, depth: d),
                baseHeight: base)
        }
        XCTAssertEqual(type("table", 1.60, 0.75, 0.90), .diningTable)
        XCTAssertEqual(type("table", 1.10, 0.45, 0.60), .coffeeTable)
        XCTAssertEqual(type("table", 0.45, 0.60, 0.40), .nightstand)
        XCTAssertEqual(type("table", 1.40, 0.74, 0.70), .desk)
        XCTAssertEqual(type("chair", 0.95, 0.95, 0.90), .armchair)
        XCTAssertEqual(type("chair", 0.45, 0.90, 0.50), .diningChair)
        XCTAssertEqual(type("sofa", 2.10, 0.85, 0.90), .sofa)
        XCTAssertEqual(type("sofa", 0.95, 0.85, 0.90), .armchair)
        XCTAssertEqual(type("bed", 1.55, 0.60, 2.05), .bed)
        XCTAssertEqual(type("bed", 0.75, 0.95, 1.35), .crib)
        XCTAssertEqual(type("television", 1.23, 0.72, 0.07, base: 1.35), .televisionWallMounted)
        XCTAssertEqual(type("television", 1.23, 0.78, 0.25, base: 0.85), .television)
        XCTAssertEqual(type("television", 0.60, 0.40, 0.20), .computerMonitor)
    }

    func testWallMountedObjectsRecordTheirCentreHeightLikeTheFixturesDo() throws {
        var fixture = Self.makeFixture()
        fixture.raw.objects.append(
            Self.object("television", at: SIMD2(0, -1.45),
                        size: SIMD3(1.23, 0.72, 0.07), base: 1.35))
        let result = convert(fixture)
        let mounted = try XCTUnwrap(result.room.objects.first {
            $0.type == .televisionWallMounted
        })
        XCTAssertEqual(mounted.mounting, .wallMounted)
        // Nothing holds a wall-mounted object up from below, so `supportHeight`
        // is its centre height — the convention `RoomFixtures` uses.
        XCTAssertEqual(mounted.supportHeight, Double(mounted.placement.centre.y), accuracy: 1e-6)
        XCTAssertNil(mounted.supportedBy)
    }

    // MARK: - Mass

    func testMassComesFromTheCatalogueAndTheMeasuredBox() throws {
        let fixture = Self.makeFixture()
        let result = convert(fixture)
        let dresser = try XCTUnwrap(object(result, fixture.dresser))
        XCTAssertEqual(
            dresser.mass,
            MassEstimator.mass(type: .dresser, extents: dresser.extents),
            accuracy: 1e-9)
        XCTAssertTrue(ObjectType.dresser.massRange.contains(dresser.mass))

        for object in result.room.objects {
            XCTAssertTrue(object.type.massRange.contains(object.mass),
                          "\(object.type.rawValue) mass \(object.mass) is outside its envelope")
        }
    }

    // MARK: - Determinism

    func testConversionIsDeterministic() {
        let fixture = Self.makeFixture()
        let a = convert(fixture)
        let b = convert(fixture)
        XCTAssertEqual(a.room.id, b.room.id)
        XCTAssertEqual(a.room.objects.map(\.id), b.room.objects.map(\.id))
        XCTAssertEqual(a.room.surfaces.map(\.id), b.room.surfaces.map(\.id))
        // …and our identifiers are not RoomPlan's, which are regenerated by
        // RoomBuilder and must never become persistent keys.
        XCTAssertNotEqual(a.room.objects.first?.id, fixture.raw.objects.first?.identifier)
    }

    func testConvertedRoomRoundTripsThroughCodable() throws {
        // A fixed timestamp, so this tests the geometry's round trip and not
        // JSON's floating-point rendering of "now".
        let room = CapturedRoomConverter.convert(
            Self.makeFixture().raw,
            name: "Test room",
            kind: .bedroom,
            createdAt: Date(timeIntervalSinceReferenceDate: 700_000_000)).room
        let data = try JSONEncoder().encode(room)
        let decoded = try JSONDecoder().decode(ScannedRoom.self, from: data)
        XCTAssertEqual(decoded, room)
    }

    // MARK: - Quality gate

    func testQualityReportMeasuresTheScan() {
        let fixture = Self.makeFixture()
        let quality = convert(fixture).quality

        XCTAssertEqual(quality.wallCount, 4)
        XCTAssertEqual(quality.floorCount, 1)
        XCTAssertEqual(quality.openingCount, 1)
        XCTAssertEqual(quality.objectCount, 5)
        XCTAssertEqual(quality.floorArea, 12.0, accuracy: 0.01,
                       "area comes from the floor polygon, not the bounding box")
        XCTAssertEqual(quality.completeWallFraction, 0.75, accuracy: 1e-9)
        XCTAssertTrue(quality.issues.contains(.wallCompleteness))
        XCTAssertFalse(quality.issues.contains(.roomShape))
        XCTAssertFalse(quality.issues.contains(.noObjects))
        XCTAssertTrue(quality.isUsable)
    }

    func testAScanWithTwoWallsFailsTheShapeCheck() {
        var fixture = Self.makeFixture()
        fixture.raw.walls.removeLast(2)
        fixture.raw.floors = []
        let quality = convert(fixture).quality
        XCTAssertTrue(quality.issues.contains(.roomShape))
        XCTAssertFalse(quality.passes)
    }

    func testAnEmptyScanIsNotUsable() {
        let result = CapturedRoomConverter.convert(RawCapturedRoom(), name: "Nothing")
        XCTAssertTrue(result.room.surfaces.isEmpty)
        XCTAssertTrue(result.room.objects.isEmpty)
        XCTAssertFalse(result.quality.isUsable)
    }

    func testLowConfidenceScanIsFlagged() {
        var fixture = Self.makeFixture()
        for index in fixture.raw.walls.indices { fixture.raw.walls[index].confidence = .low }
        let quality = convert(fixture).quality
        XCTAssertTrue(quality.issues.contains(.confidence))
        XCTAssertGreaterThan(quality.lowConfidenceFraction, 0.3)
    }

    // MARK: - Replay scanner

    func testReplayScannerEmitsAWellFormedSequence() async {
        let scanner = ReplayScanner(room: RoomFixtures.dangerousBedroom, duration: 0.2)
        XCTAssertTrue(scanner.isAvailable)

        var events: [ScanEvent] = []
        for await event in scanner.start() { events.append(event) }

        guard case .started = events.first else {
            return XCTFail("the stream must open with .started")
        }
        XCTAssertEqual(events.filter(\.isTerminal).count, 1,
                       "exactly one terminal event, and it ends the stream")
        XCTAssertTrue(events.last?.isTerminal == true)

        var coaching = 0, geometry = 0, progress = 0, frames = 0
        var lastElementCount = -1
        var lastProgress = ScanProgress()
        var result: ScanResult?

        for event in events {
            switch event {
            case .started:
                break
            case .coaching(let c):
                coaching += 1
                XCTAssertFalse(c.headline.isEmpty)
            case .geometry(let room):
                geometry += 1
                let count = room.surfaces.count + room.objects.count
                XCTAssertGreaterThan(count, lastElementCount,
                                     "the live room only ever grows")
                lastElementCount = count
            case .progress(let p):
                progress += 1
                lastProgress = p
                XCTAssertTrue((0...1).contains(p.overall))
            case .capturedFrame(_, let jpeg):
                frames += 1
                XCTAssertFalse(jpeg.isEmpty)
            case .finished(let r):
                result = r
            case .failed(let error):
                XCTFail("replay must not fail: \(error)")
            }
        }

        XCTAssertGreaterThan(coaching, 1)
        XCTAssertGreaterThan(geometry, 4)
        XCTAssertGreaterThan(progress, 4)
        XCTAssertEqual(frames, RoomFixtures.dangerousBedroom.objects.count)
        XCTAssertTrue(lastProgress.isReadyToFinish)
        XCTAssertEqual(lastProgress.overall, 1.0, accuracy: 1e-9)

        let finished = try? XCTUnwrap(result)
        guard let finished else { return }
        assertIsASaneRoom(finished.room)
        XCTAssertTrue(finished.quality.passes, "\(finished.quality.issues)")
        XCTAssertEqual(finished.crops.count, finished.room.objects.count)
        for (id, jpeg) in finished.crops {
            XCTAssertNotNil(finished.room.object(id: id))
            XCTAssertFalse(jpeg.isEmpty)
        }
        XCTAssertFalse(scanner.isScanning)
    }

    func testReplayScannerReproducesTheFixtureExactly() async {
        let fixture = RoomFixtures.kitchen
        let scanner = ReplayScanner(room: fixture, duration: 0.05, emitsCrops: false)
        var final: ScannedRoom?
        for await event in scanner.start() {
            if case .finished(let result) = event { final = result.room }
        }
        XCTAssertEqual(final, fixture)
    }

    func testEveryFixtureReplaysIntoASaneRoom() async {
        for fixture in RoomFixtures.all {
            let scanner = ReplayScanner(room: fixture, duration: 0.02, emitsCrops: false)
            var final: ScannedRoom?
            for await event in scanner.start() {
                if case .finished(let result) = event { final = result.room }
            }
            guard let final else { return XCTFail("\(fixture.name) never finished") }
            assertIsASaneRoom(final)
        }
    }

    func testCancellingAReplayFailsWithCancelled() async {
        let scanner = ReplayScanner(room: RoomFixtures.nursery, duration: 5)
        let stream = scanner.start()
        scanner.cancel()

        var events: [ScanEvent] = []
        for await event in stream { events.append(event) }
        guard case .failed(.cancelled) = events.last else {
            return XCTFail("expected .failed(.cancelled), got \(String(describing: events.last))")
        }
        XCTAssertFalse(scanner.isScanning)
    }

    /// The same checks the fixtures themselves have to satisfy.
    private func assertIsASaneRoom(
        _ room: ScannedRoom, file: StaticString = #filePath, line: UInt = #line
    ) {
        XCTAssertGreaterThanOrEqual(room.walls.count, 3, file: file, line: line)
        XCTAssertFalse(room.objects.isEmpty, file: file, line: line)
        XCTAssertGreaterThan(room.ceilingHeight, 2.0, file: file, line: line)
        for object in room.objects {
            XCTAssertGreaterThan(object.mass, 0, "\(object.type.rawValue)", file: file, line: line)
            XCTAssertTrue(object.type.massRange.contains(object.mass),
                          "\(object.type.rawValue)", file: file, line: line)
            XCTAssertGreaterThan(object.extents.width, 0, file: file, line: line)
            XCTAssertGreaterThan(object.extents.height, 0, file: file, line: line)
            XCTAssertGreaterThan(object.extents.depth, 0, file: file, line: line)
            XCTAssertGreaterThan(object.centreOfMassHeight, 0, file: file, line: line)
            XCTAssertGreaterThanOrEqual(object.supportHeight, 0, file: file, line: line)
            if let support = object.supportedBy {
                XCTAssertNotNil(room.object(id: support),
                                "dangling supportedBy", file: file, line: line)
            }
        }
    }

    // MARK: - Scanner selection

    func testTheSimulatorGetsTheReplayScanner() {
        let scanner = makeRoomScanner()
        #if targetEnvironment(simulator)
        XCTAssertTrue(scanner is ReplayScanner,
                      "RoomPlan cannot run here; the app must still work")
        #endif
        XCTAssertTrue(scanner.isAvailable)
        XCTAssertFalse(scanner.isScanning)
    }

    // MARK: - Coaching

    func testEveryCueHasCopyAndNoneOfItIsJargon() {
        let jargon = ["world tracking", "texture", "mesh", "ARKit", "LiDAR", "SLAM", "error"]
        for cue in ScanCoach.Cue.allCases {
            let coaching = ScanCoach.coaching(for: cue)
            XCTAssertFalse(coaching.headline.isEmpty)
            XCTAssertFalse(coaching.symbolName.isEmpty)
            let text = (coaching.headline + " " + (coaching.detail ?? "")).lowercased()
            for word in jargon {
                XCTAssertFalse(text.contains(word.lowercased()),
                               "\(cue.rawValue) says “\(word)” at the user")
            }
        }
    }

    func testCoachingToneMatchesTheSituation() {
        XCTAssertEqual(ScanCoach.coaching(for: .normal).tone, .steady)
        XCTAssertEqual(ScanCoach.coaching(for: .slowDown).tone, .nudge)
        XCTAssertEqual(ScanCoach.coaching(for: .turnOnLight).tone, .attention)
        XCTAssertEqual(ScanCoach.coaching(for: .lowTexture).tone, .attention)
    }

    func testProgressTracksCoverageAndGatesTheDoneButton() {
        let nothing = ScanCoach.progress(
            walls: 0, completeWalls: 0, floors: 0, openings: 0, objects: 0, elapsed: 0)
        XCTAssertEqual(nothing.overall, 0, accuracy: 1e-9)
        XCTAssertFalse(nothing.isReadyToFinish)

        let partial = ScanCoach.progress(
            walls: 2, completeWalls: 1, floors: 1, openings: 0, objects: 1, elapsed: 30)
        XCTAssertFalse(partial.isReadyToFinish, "two walls is not a room")
        XCTAssertGreaterThan(partial.overall, 0)
        XCTAssertLessThan(partial.overall, 1)

        let enough = ScanCoach.progress(
            walls: 3, completeWalls: 3, floors: 1, openings: 1, objects: 2, elapsed: 60)
        XCTAssertTrue(enough.isReadyToFinish)

        let complete = ScanCoach.progress(
            walls: 4, completeWalls: 4, floors: 1, openings: 2, objects: 6, elapsed: 90)
        XCTAssertEqual(complete.overall, 1.0, accuracy: 1e-9)
        XCTAssertFalse(complete.isOverlong)
    }

    func testTheOverlongScanWarningOnlyFiresLate() {
        XCTAssertNil(ScanCoach.elapsedWarning(for: 120))
        XCTAssertNotNil(ScanCoach.elapsedWarning(for: 280))
        XCTAssertTrue(ScanCoach.progress(
            walls: 4, completeWalls: 4, floors: 1, openings: 1, objects: 5,
            elapsed: 300).isOverlong)
    }

    func testObjectSummaryReadsLikeEnglish() {
        XCTAssertEqual(ScanCoach.objectSummary(count: 0), "Looking for furniture")
        XCTAssertEqual(ScanCoach.objectSummary(count: 1), "1 object found")
        XCTAssertEqual(ScanCoach.objectSummary(count: 7), "7 objects found")
    }

    func testEveryScanErrorHasActionableCopy() {
        let errors: [ScanError] = [
            .deviceNotSupported, .sceneTooLarge, .trackingLost, .deviceTooHot,
            .invalidConfiguration, .buildFailed(""), .nothingCaptured, .cancelled,
            .unknown(""),
        ]
        for error in errors {
            XCTAssertFalse(error.title.isEmpty)
            XCTAssertFalse(error.message.isEmpty)
        }
        XCTAssertTrue(ScanError.deviceNotSupported.suggestsDemoRoom)
        XCTAssertFalse(ScanError.trackingLost.suggestsDemoRoom)
    }

    // MARK: - Frame capture

    private let intrinsics = simd_float3x3(
        SIMD3<Float>(1000, 0, 0),
        SIMD3<Float>(0, 1000, 0),
        SIMD3<Float>(640, 360, 1))
    private let imageSize = CGSize(width: 1280, height: 720)

    func testProjectingABoxInFrontOfTheCamera() throws {
        // Camera at the origin looking down −Z; a 1 m cube 5 m away.
        let box = try XCTUnwrap(CropGeometry.project(
            centre: SIMD3(0, 0, -5),
            extents: SIMD3(1, 1, 1),
            yaw: 0,
            cameraTransform: matrix_identity_float4x4,
            intrinsics: intrinsics,
            imageSize: imageSize))

        // Nearest face is 4.5 m away: 1000 × 0.5 / 4.5 = 111.1 px each way.
        XCTAssertEqual(box.rect.midX, 640, accuracy: 0.01)
        XCTAssertEqual(box.rect.midY, 360, accuracy: 0.01)
        XCTAssertEqual(box.rect.width, 222.22, accuracy: 0.05)
        XCTAssertEqual(box.rect.height, 222.22, accuracy: 0.05)
        XCTAssertTrue(box.isFullyInFront)
        XCTAssertTrue(box.isFullyOnScreen)
    }

    func testABoxBehindTheCameraIsNotUsable() throws {
        // Entirely behind: there is nothing to project.
        XCTAssertNil(CropGeometry.project(
            centre: SIMD3(0, 0, 5), extents: SIMD3(1, 1, 1), yaw: 0,
            cameraTransform: matrix_identity_float4x4,
            intrinsics: intrinsics, imageSize: imageSize))

        // Straddling the camera plane: a rect exists but the projection is a lie,
        // and scoring must refuse it rather than keep a garbage crop.
        let straddling = try XCTUnwrap(CropGeometry.project(
            centre: SIMD3(0, 0, 0), extents: SIMD3(1, 1, 4), yaw: 0,
            cameraTransform: matrix_identity_float4x4,
            intrinsics: intrinsics, imageSize: imageSize))
        XCTAssertFalse(straddling.isFullyInFront)
        XCTAssertEqual(CropScoring.score(FrameCandidate(
            objectID: UUID(), box: straddling, imageSize: imageSize)), 0)
    }

    func testTheImageYAxisPointsDown() throws {
        // A box *above* the camera must project into the *upper* half of the
        // image. Getting this backwards mirrors every crop.
        let box = try XCTUnwrap(CropGeometry.project(
            centre: SIMD3(0, 1, -5), extents: SIMD3(0.2, 0.2, 0.2), yaw: 0,
            cameraTransform: matrix_identity_float4x4,
            intrinsics: intrinsics, imageSize: imageSize))
        XCTAssertLessThan(box.rect.midY, 360)
    }

    func testScoringPrefersLargeCentredSharpFrames() throws {
        func candidate(distance: Float, offsetX: Float = 0,
                       sharpness: Double = 1, tracking: Double = 1) throws -> FrameCandidate {
            let box = try XCTUnwrap(CropGeometry.project(
                centre: SIMD3(offsetX, 0, -distance), extents: SIMD3(0.8, 1.2, 0.5), yaw: 0,
                cameraTransform: matrix_identity_float4x4,
                intrinsics: intrinsics, imageSize: imageSize))
            return FrameCandidate(objectID: UUID(), box: box, imageSize: imageSize,
                                  trackingQuality: tracking, sharpness: sharpness)
        }

        let near = CropScoring.score(try candidate(distance: 2.0))
        let far = CropScoring.score(try candidate(distance: 4.0))
        XCTAssertGreaterThan(near, far, "closer is a better portrait")

        let centred = CropScoring.score(try candidate(distance: 2.5))
        let offCentre = CropScoring.score(try candidate(distance: 2.5, offsetX: 1.2))
        XCTAssertGreaterThan(centred, offCentre)

        let sharp = CropScoring.score(try candidate(distance: 2.5))
        let blurred = CropScoring.score(try candidate(distance: 2.5, sharpness: 0.3))
        XCTAssertGreaterThan(sharp, blurred)

        let tracked = CropScoring.score(try candidate(distance: 2.5))
        let untracked = CropScoring.score(try candidate(distance: 2.5, tracking: 0.4))
        XCTAssertGreaterThan(tracked, untracked)
    }

    func testAClippedBoxIsPenalisedButNotDiscarded() throws {
        // A wide object right in front of the camera runs off both edges. It is
        // still the only picture we will get of it.
        let clipped = try XCTUnwrap(CropGeometry.project(
            centre: SIMD3(0, 0, -0.8), extents: SIMD3(2.2, 0.9, 0.6), yaw: 0,
            cameraTransform: matrix_identity_float4x4,
            intrinsics: intrinsics, imageSize: imageSize))
        XCTAssertFalse(clipped.isFullyOnScreen)
        let score = CropScoring.score(FrameCandidate(
            objectID: UUID(), box: clipped, imageSize: imageSize))
        XCTAssertGreaterThan(score, 0)

        let framed = try XCTUnwrap(CropGeometry.project(
            centre: SIMD3(0, 0, -2.4), extents: SIMD3(2.2, 0.9, 0.6), yaw: 0,
            cameraTransform: matrix_identity_float4x4,
            intrinsics: intrinsics, imageSize: imageSize))
        XCTAssertTrue(framed.isFullyOnScreen)
        XCTAssertGreaterThan(
            CropScoring.score(FrameCandidate(
                objectID: UUID(), box: framed, imageSize: imageSize)),
            score)
    }

    func testInflateGrowsTheCropAndStaysInsideTheImage() {
        let rect = CGRect(x: 100, y: 100, width: 200, height: 100)
        let grown = CropGeometry.inflate(rect, by: 0.12, clampedTo: imageSize)
        XCTAssertEqual(grown.width, 200 * 1.24, accuracy: 0.001)
        XCTAssertEqual(grown.height, 100 * 1.24, accuracy: 0.001)

        let edge = CropGeometry.inflate(
            CGRect(x: 0, y: 0, width: 100, height: 100), by: 0.5, clampedTo: imageSize)
        XCTAssertEqual(edge.minX, 0)
        XCTAssertEqual(edge.minY, 0)
        XCTAssertLessThanOrEqual(edge.maxX, imageSize.width)
    }

    func testCropEncoderProducesJPEGBytes() throws {
        let buffer = try makePixelBuffer(width: 320, height: 240)
        let data = try XCTUnwrap(CropEncoder.jpeg(
            from: buffer, cropping: CGRect(x: 40, y: 20, width: 160, height: 120)))
        XCTAssertGreaterThan(data.count, 100)
        XCTAssertEqual(Array(data.prefix(2)), [0xFF, 0xD8], "JPEG SOI marker")
    }

    func testCropEncoderRejectsADegenerateRect() throws {
        let buffer = try makePixelBuffer(width: 64, height: 64)
        XCTAssertNil(CropEncoder.jpeg(
            from: buffer, cropping: CGRect(x: 500, y: 500, width: 10, height: 10)))
    }

    private func makePixelBuffer(width: Int, height: Int) throws -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        let attrs: [CFString: Any] = [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary]
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA,
            attrs as CFDictionary, &buffer)
        XCTAssertEqual(status, kCVReturnSuccess)
        let created = try XCTUnwrap(buffer)
        CVPixelBufferLockBaseAddress(created, [])
        if let base = CVPixelBufferGetBaseAddress(created) {
            memset(base, 0x80, CVPixelBufferGetBytesPerRow(created) * height)
        }
        CVPixelBufferUnlockBaseAddress(created, [])
        return created
    }

    // MARK: - Crop index

    private func crop(_ id: UUID, score: Double,
                      centre: SIMD3<Float> = .zero,
                      extents: SIMD3<Float> = SIMD3(1, 1, 1),
                      bytes: Int = 1024) -> ScanCrop {
        ScanCrop(sourceIdentifier: id, centre: centre, extents: extents,
                 jpeg: Data(repeating: 0xFF, count: bytes), score: score)
    }

    func testTheCropIndexKeepsOnlyTheBestFrameForEachObject() {
        let index = ScanCropIndex()
        let id = UUID()
        XCTAssertTrue(index.offer(crop(id, score: 0.2)))
        XCTAssertFalse(index.offer(crop(id, score: 0.1)))
        XCTAssertTrue(index.offer(crop(id, score: 0.5)))
        XCTAssertEqual(index.count, 1)
        XCTAssertEqual(index.crop(for: id)?.score, 0.5)
    }

    func testTheCropIndexIsBounded() {
        // The memory bound is the point: a pathological scan must not be able to
        // grow this without limit.
        let index = ScanCropIndex(maximumCrops: 4, maximumBytes: 1_000_000)
        for i in 0..<40 {
            index.offer(crop(UUID(), score: Double(i) / 40))
        }
        XCTAssertEqual(index.count, 4)

        let byBytes = ScanCropIndex(maximumCrops: 100, maximumBytes: 5_000)
        for i in 0..<20 {
            byBytes.offer(crop(UUID(), score: Double(i) / 20, bytes: 1_000))
        }
        XCTAssertLessThanOrEqual(byBytes.totalBytes, 5_000)
    }

    func testCropsAreRekeyedOntoTheFinalRoom() {
        // RoomBuilder regenerates every identifier, so the UUIDs the crops were
        // captured against no longer exist. Identity has to be re-established
        // geometrically.
        let room = RoomFixtures.dangerousBedroom
        let bed = room.objects.first { $0.type == .bed }!
        let bookshelf = room.objects.first { $0.type == .bookshelfTall }!

        let crops = [
            crop(UUID(), score: 0.8, centre: bed.placement.centre, extents: bed.extents.simd),
            crop(UUID(), score: 0.6, centre: bookshelf.placement.centre,
                 extents: bookshelf.extents.simd),
        ]
        let matched = ScanCropIndex.rekey(crops: crops, to: room)
        XCTAssertEqual(matched.count, 2)
        XCTAssertNotNil(matched[bed.id])
        XCTAssertNotNil(matched[bookshelf.id])
    }

    func testRekeyingPrefersTheExactIdentifierWhenItSurvived() {
        let room = RoomFixtures.safeLivingRoom
        let sofa = room.objects.first { $0.type == .sofa }!
        let source = UUID()
        // Deliberately wrong geometry: the identifier map must win.
        let crops = [crop(source, score: 0.9, centre: SIMD3(50, 50, 50))]
        let matched = ScanCropIndex.rekey(
            crops: crops, to: room, objectIDsBySource: [source: sofa.id])
        XCTAssertEqual(matched.count, 1)
        XCTAssertNotNil(matched[sofa.id])
    }

    func testRekeyingSeparatesAStackedPairBySize() {
        // A television on a dresser shares its footprint centre; only the box
        // size tells them apart.
        let room = RoomFixtures.dangerousBedroom
        let dresser = room.objects.first { $0.type == .dresser }!
        let television = room.objects.first { $0.type == .television }!

        let crops = [
            crop(UUID(), score: 0.9, centre: television.placement.centre,
                 extents: television.extents.simd),
            crop(UUID(), score: 0.8, centre: dresser.placement.centre,
                 extents: dresser.extents.simd),
        ]
        let matched = ScanCropIndex.rekey(crops: crops, to: room)
        XCTAssertNotNil(matched[television.id])
        XCTAssertNotNil(matched[dresser.id])
    }

    func testAnUnmatchableCropIsDroppedRatherThanMisattributed() {
        let room = RoomFixtures.garage
        let crops = [crop(UUID(), score: 0.9, centre: SIMD3(200, 200, 200))]
        XCTAssertTrue(ScanCropIndex.rekey(crops: crops, to: room).isEmpty)
    }

    // MARK: - Raw geometry helpers

    func testYawRoundTripsThroughARoomPlanShapedTransform() {
        for yaw in stride(from: -Float.pi + 0.01, through: Float.pi - 0.01, by: 0.4) {
            let m = RawScanGeometry.planeTransform(centre: SIMD3(1, 2, 3), yaw: yaw)
            XCTAssertEqual(RawScanGeometry.yaw(of: m), yaw, accuracy: 1e-4)
            XCTAssertEqual(Placement(transform: m).yaw, yaw, accuracy: 1e-4)
            XCTAssertEqual(RawScanGeometry.centre(of: m), SIMD3(1, 2, 3))
        }
    }

    func testPlaneTransformIsOrthonormalAndRightHanded() {
        let m = RawScanGeometry.planeTransform(centre: .zero, yaw: 0.7)
        let c0 = SIMD3(m.columns.0.x, m.columns.0.y, m.columns.0.z)
        let c1 = SIMD3(m.columns.1.x, m.columns.1.y, m.columns.1.z)
        let c2 = SIMD3(m.columns.2.x, m.columns.2.y, m.columns.2.z)
        XCTAssertEqual(simd_length(c0), 1, accuracy: 1e-5)
        XCTAssertEqual(simd_length(c1), 1, accuracy: 1e-5)
        XCTAssertEqual(simd_length(c2), 1, accuracy: 1e-5)
        XCTAssertEqual(simd_dot(c0, c1), 0, accuracy: 1e-5)
        XCTAssertEqual(simd_dot(c0, c2), 0, accuracy: 1e-5)
        XCTAssertEqual(simd_length(simd_cross(c0, c1) - c2), 0, accuracy: 1e-5)
    }

    func testFloorTransformPutsItsNormalUp() {
        let m = RawScanGeometry.floorTransform(centre: SIMD3(0, -1.4, 0))
        XCTAssertEqual(SIMD3(m.columns.2.x, m.columns.2.y, m.columns.2.z), SIMD3(0, 1, 0))
    }
}
