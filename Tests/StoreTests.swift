import XCTest
import AuthenticationServices
@testable import Ledge

/// Persistence, settings and account tests.
///
/// Every test gets its own temporary directory and its own `UserDefaults` suite,
/// so nothing here can see, corrupt, or be corrupted by the real container or by
/// another test running beside it.
final class StoreTests: XCTestCase {

    private var root: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("LedgeStoreTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let root { try? FileManager.default.removeItem(at: root) }
        root = nil
        try super.tearDownWithError()
    }

    private func makeStore() -> RoomStore {
        RoomStore(root: root)
    }

    /// A room that is emphatically not a fixture, so sample seeding can never be
    /// mistaken for a successful save.
    private func userRoom(name: String = "Test room") -> ScannedRoom {
        var room = RoomFixtures.dangerousBedroom
        room.id = UUID()
        room.name = name
        return room
    }

    // MARK: - Round trips

    func testSaveThenLoadReturnsAnIdenticalRoom() async throws {
        let store = makeStore()
        let room = userRoom()

        let saved = try await store.save(room, touch: false)
        let loaded = try await store.load(id: room.id)

        XCTAssertEqual(saved, room, "save(touch: false) must not alter the room")
        XCTAssertEqual(loaded, room)
        XCTAssertEqual(loaded.objects.count, room.objects.count)
        XCTAssertEqual(loaded.objects.map(\.id), room.objects.map(\.id))
    }

    func testEveryFieldSurvivesTheRoundTrip() async throws {
        let store = makeStore()
        var room = userRoom()
        room.building = BuildingContext(floor: 3, totalStoreys: 6, soil: .soft, floorSurface: .tile)
        room.kind = .nursery
        room.usdzFileName = "room.usdz"
        room.objects[0].note = "the one beside the cot"
        room.objects[0].mass = 137.5
        room.objects[0].massIsUserSet = true
        room.objects[0].isAnchored = true

        try await store.save(room, touch: false)
        let loaded = try await store.load(id: room.id)

        XCTAssertEqual(loaded.building, room.building)
        XCTAssertEqual(loaded.kind, .nursery)
        XCTAssertEqual(loaded.usdzFileName, "room.usdz")
        XCTAssertEqual(loaded.objects[0].note, "the one beside the cot")
        XCTAssertEqual(loaded.objects[0].mass, 137.5, accuracy: 1e-9)
        XCTAssertTrue(loaded.objects[0].massIsUserSet)
        XCTAssertTrue(loaded.objects[0].isAnchored)
        // Floats must survive exactly, not approximately — a re-simulated room
        // that moved by a millimetre would produce a different verdict.
        XCTAssertEqual(loaded.objects[0].placement.centre, room.objects[0].placement.centre)
        XCTAssertEqual(loaded.objects[0].extents, room.objects[0].extents)
    }

    func testSaveTouchesUpdatedAtByDefault() async throws {
        let store = makeStore()
        var room = userRoom()
        room.updatedAt = Date(timeIntervalSince1970: 0)

        let saved = try await store.save(room)
        XCTAssertGreaterThan(saved.updatedAt, room.updatedAt)

        // Exactly equal, not approximately: dates must not be truncated on the
        // way to disk or an unchanged room reads back as edited.
        let loaded = try await store.load(id: room.id)
        XCTAssertEqual(loaded.updatedAt, saved.updatedAt)
    }

    func testLoadingAnUnknownRoomThrowsNotFound() async throws {
        let store = makeStore()
        let id = UUID()
        do {
            _ = try await store.load(id: id)
            XCTFail("expected a throw")
        } catch let error as RoomStoreError {
            XCTAssertEqual(error, .roomNotFound(id))
        }
    }

    func testDeleteRemovesTheWholePackage() async throws {
        let store = makeStore()
        let room = userRoom()
        try await store.save(room, touch: false)
        try await store.saveThumbnail(Data([1, 2, 3]), for: room.id)

        try await store.delete(id: room.id)

        let exists = await store.exists(id: room.id)
        XCTAssertFalse(exists)
        let list = try await store.list()
        XCTAssertFalse(list.contains { $0.id == room.id })
        let thumb = await store.loadThumbnail(for: room.id)
        XCTAssertNil(thumb)
    }

    func testDeletingATwiceIsNotAnError() async throws {
        let store = makeStore()
        let room = userRoom()
        try await store.save(room, touch: false)
        try await store.delete(id: room.id)
        try await store.delete(id: room.id)
    }

    // MARK: - Listing

    func testListIsNewestFirst() async throws {
        let store = makeStore()
        var older = userRoom(name: "Older")
        older.updatedAt = Date(timeIntervalSince1970: 1_000)
        var newer = userRoom(name: "Newer")
        newer.updatedAt = Date(timeIntervalSince1970: 2_000)

        try await store.save(older, touch: false)
        try await store.save(newer, touch: false)

        let list = try await store.list()
        let names = list.filter { !$0.isSample }.map(\.name)
        XCTAssertEqual(names, ["Newer", "Older"])
    }

    func testSummaryCarriesTheFieldsTheLibraryRowNeeds() async throws {
        let store = makeStore()
        let room = userRoom(name: "Study")
        try await store.save(room, touch: false)
        try await store.saveThumbnail(Data([0xFF, 0xD8]), for: room.id)

        let list = try await store.list()
        let summary = try XCTUnwrap(list.first { $0.id == room.id })
        XCTAssertEqual(summary.name, "Study")
        XCTAssertEqual(summary.kind, room.kind)
        XCTAssertEqual(summary.objectCount, room.objects.count)
        XCTAssertTrue(summary.hasThumbnail)
        XCTAssertFalse(summary.isSample)
        XCTAssertFalse(summary.isDamaged)
    }

    func testSummaryCacheIsInvalidatedByASave() async throws {
        let store = makeStore()
        var room = userRoom(name: "First name")
        try await store.save(room, touch: false)
        _ = try await store.list()

        room.name = "Second name"
        try await store.save(room, touch: false)

        let list = try await store.list()
        let summary = try XCTUnwrap(list.first { $0.id == room.id })
        XCTAssertEqual(summary.name, "Second name")
    }

    // MARK: - Atomicity

    func testAWriteInterruptedMidWayLeavesThePreviousRoomIntact() async throws {
        let store = makeStore()
        var room = userRoom(name: "Original")
        try await store.save(room, touch: false)

        struct Boom: Error {}

        // Fail in the window between "new bytes are durable" and "new bytes are
        // visible" — exactly where a crash would corrupt a naive writer.
        await store.setWriteFault { _ in throw Boom() }
        room.name = "Half written"
        room.objects = []
        do {
            _ = try await store.save(room, touch: false)
            XCTFail("expected the injected fault to propagate")
        } catch is Boom {
            // expected
        }
        await store.setWriteFault(nil)

        let loaded = try await store.load(id: room.id)
        XCTAssertEqual(loaded.name, "Original", "the previous room must still load")
        XCTAssertFalse(loaded.objects.isEmpty)

        // And nothing half-written is left lying around inside the package.
        let package = root.appendingPathComponent(
            "Rooms/\(room.id.uuidString).\(RoomStore.packageExtension)", isDirectory: true)
        let leftovers = try FileManager.default
            .contentsOfDirectory(atPath: package.path)
            .filter { $0.hasSuffix(".tmp") }
        XCTAssertTrue(leftovers.isEmpty, "temporary files must be cleaned up: \(leftovers)")
    }

    func testARetryAfterAnInterruptedWriteSucceeds() async throws {
        let store = makeStore()
        var room = userRoom(name: "Original")
        try await store.save(room, touch: false)

        struct Boom: Error {}
        await store.setWriteFault { _ in throw Boom() }
        room.name = "Updated"
        _ = try? await store.save(room, touch: false)
        await store.setWriteFault(nil)

        try await store.save(room, touch: false)
        let loaded = try await store.load(id: room.id)
        XCTAssertEqual(loaded.name, "Updated")
    }

    // MARK: - Corruption recovery

    func testACorruptPackageIsListedAsDamagedAndDoesNotHideTheRest() async throws {
        let store = makeStore()
        let good = userRoom(name: "Healthy")
        let bad = userRoom(name: "Doomed")
        try await store.save(good, touch: false)
        try await store.save(bad, touch: false)

        // Truncate one room.json to garbage.
        let file = root.appendingPathComponent(
            "Rooms/\(bad.id.uuidString).\(RoomStore.packageExtension)/room.json")
        try Data("{ not json at all".utf8).write(to: file)

        let list = try await store.list()
        let healthy = try XCTUnwrap(list.first { $0.id == good.id })
        let damaged = try XCTUnwrap(list.first { $0.id == bad.id })

        XCTAssertFalse(healthy.isDamaged)
        XCTAssertEqual(healthy.name, "Healthy")
        XCTAssertTrue(damaged.isDamaged)
        XCTAssertEqual(damaged.name, "Damaged room")

        // And loading it fails cleanly rather than crashing.
        do {
            _ = try await store.load(id: bad.id)
            XCTFail("expected a throw")
        } catch let error as RoomStoreError {
            guard case .packageUnreadable = error else {
                return XCTFail("expected .packageUnreadable, got \(error)")
            }
        }
    }

    func testAJunkDirectoryInTheLibraryIsIgnored() async throws {
        let store = makeStore()
        try await store.save(userRoom(), touch: false)

        let junk = root.appendingPathComponent("Rooms/not-a-uuid.ledgeroom", isDirectory: true)
        try FileManager.default.createDirectory(at: junk, withIntermediateDirectories: true)
        let stray = root.appendingPathComponent("Rooms/README.txt")
        try Data("hello".utf8).write(to: stray)

        let list = try await store.list()
        XCTAssertEqual(list.filter { !$0.isSample }.count, 1)
    }

    func testPurgeDamagedRemovesOnlyTheBrokenRooms() async throws {
        let store = makeStore()
        let good = userRoom(name: "Healthy")
        let bad = userRoom(name: "Doomed")
        try await store.save(good, touch: false)
        try await store.save(bad, touch: false)
        let file = root.appendingPathComponent(
            "Rooms/\(bad.id.uuidString).\(RoomStore.packageExtension)/room.json")
        try Data("nonsense".utf8).write(to: file)

        let purged = try await store.purgeDamaged()
        XCTAssertEqual(purged, 1)

        let list = try await store.list()
        XCTAssertTrue(list.contains { $0.id == good.id })
        XCTAssertFalse(list.contains { $0.id == bad.id })
    }

    func testAnUnreadableAssessmentDoesNotHideTheReadableOnes() async throws {
        let store = makeStore()
        let room = userRoom()
        try await store.save(room, touch: false)

        let engine = RiskEngine(ensembleSize: 3)
        let good = engine.assess(room: room, intensity: .vii)
        try await store.saveAssessment(good)

        let junk = root.appendingPathComponent(
            "Rooms/\(room.id.uuidString).\(RoomStore.packageExtension)/assessments/\(UUID().uuidString).json")
        try Data("{".utf8).write(to: junk)

        let assessments = await store.assessments(for: room.id)
        XCTAssertEqual(assessments.count, 1)
        XCTAssertEqual(assessments[0].id, good.id)
    }

    // MARK: - Migration

    func testAFutureSchemaIsRefusedRatherThanMisread() async throws {
        let store = makeStore()
        let room = userRoom()
        try await store.save(room, touch: false)

        let file = root.appendingPathComponent(
            "Rooms/\(room.id.uuidString).\(RoomStore.packageExtension)/room.json")
        var json = try XCTUnwrap(
            JSONSerialization.jsonObject(with: try Data(contentsOf: file)) as? [String: Any])
        json["version"] = RoomStore.currentSchemaVersion + 5
        try JSONSerialization.data(withJSONObject: json).write(to: file)

        do {
            _ = try await store.load(id: room.id)
            XCTFail("expected a throw")
        } catch let error as RoomStoreError {
            XCTAssertEqual(error, .schemaTooNew(found: RoomStore.currentSchemaVersion + 5,
                                                supported: RoomStore.currentSchemaVersion))
        }
    }

    func testAVersionlessBlobIsTreatedAsVersionOne() async throws {
        // Belt and braces for any file written before the envelope carried a
        // version at all: the probe defaults to 1 rather than throwing.
        let store = makeStore()
        let room = userRoom()
        try await store.save(room, touch: false)

        let file = root.appendingPathComponent(
            "Rooms/\(room.id.uuidString).\(RoomStore.packageExtension)/room.json")
        var json = try XCTUnwrap(
            JSONSerialization.jsonObject(with: try Data(contentsOf: file)) as? [String: Any])
        json["version"] = nil
        json.removeValue(forKey: "version")
        try JSONSerialization.data(withJSONObject: json).write(to: file)

        let loaded = try await store.load(id: room.id)
        XCTAssertEqual(loaded.id, room.id)
    }

    func testTheMigrationChainIsCompleteForEverySupportedVersion() {
        // Whoever bumps `currentSchemaVersion` must add the step that gets there.
        // This test is the thing that fails if they forget.
        for version in 1..<RoomStore.currentSchemaVersion {
            XCTAssertNotNil(RoomStore.migrations[version],
                            "missing migration \(version) → \(version + 1)")
        }
    }

    // MARK: - Assets

    func testThumbnailRoundTrip() async throws {
        let store = makeStore()
        let room = userRoom()
        try await store.save(room, touch: false)

        let bytes = Data((0..<256).map { UInt8($0 % 256) })
        try await store.saveThumbnail(bytes, for: room.id)

        let loaded = await store.loadThumbnail(for: room.id)
        XCTAssertEqual(loaded, bytes)
        let url = await store.thumbnailURL(for: room.id)
        XCTAssertNotNil(url)
    }

    func testCropsAreKeyedByObject() async throws {
        let store = makeStore()
        let room = userRoom()
        try await store.save(room, touch: false)

        let first = room.objects[0].id
        let second = room.objects[1].id
        try await store.saveCrop(Data([1]), objectID: first, roomID: room.id)
        try await store.saveCrop(Data([2]), objectID: second, roomID: room.id)

        let a = await store.loadCrop(objectID: first, roomID: room.id)
        let b = await store.loadCrop(objectID: second, roomID: room.id)
        let missing = await store.loadCrop(objectID: UUID(), roomID: room.id)
        XCTAssertEqual(a, Data([1]))
        XCTAssertEqual(b, Data([2]))
        XCTAssertNil(missing)
    }

    func testAssetsCannotBeWrittenForARoomThatDoesNotExist() async throws {
        let store = makeStore()
        let id = UUID()
        do {
            try await store.saveThumbnail(Data([1]), for: id)
            XCTFail("expected a throw")
        } catch let error as RoomStoreError {
            XCTAssertEqual(error, .roomNotFound(id))
        }
    }

    func testUSDZRoundTrip() async throws {
        let store = makeStore()
        let room = userRoom()
        try await store.save(room, touch: false)

        try await store.saveUSDZ(Data(repeating: 0xAB, count: 4096), for: room.id)
        let stored = await store.usdzURL(for: room.id)
        let url = try XCTUnwrap(stored)
        XCTAssertEqual(try Data(contentsOf: url).count, 4096)
    }

    // MARK: - Assessments

    func testAssessmentsRoundTripAndSortNewestFirst() async throws {
        let store = makeStore()
        let room = userRoom()
        try await store.save(room, touch: false)

        let engine = RiskEngine(ensembleSize: 3)
        var older = engine.assess(room: room, intensity: .vi)
        older.createdAt = Date(timeIntervalSince1970: 1_000)
        var newer = engine.assess(room: room, intensity: .ix)
        newer.createdAt = Date(timeIntervalSince1970: 2_000)

        try await store.saveAssessment(older)
        try await store.saveAssessment(newer)

        let all = await store.assessments(for: room.id)
        XCTAssertEqual(all.count, 2)
        XCTAssertEqual(all.map(\.intensity), [.ix, .vi])
        XCTAssertEqual(all[0].objectRisks.count, newer.objectRisks.count)
        XCTAssertEqual(all[0].objectRisks.map(\.band), newer.objectRisks.map(\.band))
        XCTAssertEqual(all[0].floorAccelerationInG, newer.floorAccelerationInG, accuracy: 1e-9)

        let latest = await store.latestAssessment(for: room.id)
        XCTAssertEqual(latest?.id, newer.id)
    }

    func testTheLibraryRowShowsTheLatestAssessment() async throws {
        let store = makeStore()
        let room = userRoom()
        try await store.save(room, touch: false)

        let assessment = RiskEngine(ensembleSize: 3).assess(room: room, intensity: .viii)
        try await store.saveAssessment(assessment)

        let list = try await store.list()
        let summary = try XCTUnwrap(list.first { $0.id == room.id })
        let latest = try XCTUnwrap(summary.latestAssessment)
        XCTAssertEqual(latest.id, assessment.id)
        XCTAssertEqual(latest.intensity, .viii)
        XCTAssertEqual(latest.band, assessment.overallBand)
    }

    func testDeletingAnAssessment() async throws {
        let store = makeStore()
        let room = userRoom()
        try await store.save(room, touch: false)
        let assessment = RiskEngine(ensembleSize: 3).assess(room: room, intensity: .vii)
        try await store.saveAssessment(assessment)

        try await store.deleteAssessment(id: assessment.id, roomID: room.id)
        let all = await store.assessments(for: room.id)
        XCTAssertTrue(all.isEmpty)
    }

    // MARK: - Export / import

    func testExportThenImportReproducesTheWholePackage() async throws {
        let store = makeStore()
        let room = userRoom(name: "Guest bedroom")
        try await store.save(room, touch: false)
        try await store.saveThumbnail(Data([0xAA, 0xBB]), for: room.id)
        try await store.saveCrop(Data([0xCC]), objectID: room.objects[0].id, roomID: room.id)
        try await store.saveUSDZ(Data(repeating: 7, count: 32), for: room.id)
        let assessment = RiskEngine(ensembleSize: 3).assess(room: room, intensity: .vii)
        try await store.saveAssessment(assessment)

        let exported = try await store.export(id: room.id)
        XCTAssertEqual(exported.pathExtension, RoomStore.packageExtension)
        XCTAssertTrue(FileManager.default.fileExists(atPath: exported.path))

        // Import into a *different* library, as a recipient would.
        let other = RoomStore(root: root.appendingPathComponent("Second", isDirectory: true))
        let imported = try await other.importPackage(from: exported)

        XCTAssertEqual(imported.id, room.id, "a free identifier is preserved")
        XCTAssertEqual(imported.name, "Guest bedroom")
        XCTAssertEqual(imported.objects.count, room.objects.count)
        let thumb = await other.loadThumbnail(for: imported.id)
        XCTAssertEqual(thumb, Data([0xAA, 0xBB]))
        let crop = await other.loadCrop(objectID: room.objects[0].id, roomID: imported.id)
        XCTAssertEqual(crop, Data([0xCC]))
        let usdz = await other.usdzURL(for: imported.id)
        XCTAssertNotNil(usdz)
        let runs = await other.assessments(for: imported.id)
        XCTAssertEqual(runs.count, 1)
        XCTAssertEqual(runs[0].intensity, .vii)
    }

    func testImportingARoomYouAlreadyHaveDoesNotOverwriteIt() async throws {
        let store = makeStore()
        let room = userRoom(name: "Bedroom")
        try await store.save(room, touch: false)
        let exported = try await store.export(id: room.id)

        var edited = room
        edited.name = "Bedroom (mine, edited)"
        try await store.save(edited, touch: false)

        let imported = try await store.importPackage(from: exported)
        XCTAssertNotEqual(imported.id, room.id, "the identifier must be re-minted on collision")
        XCTAssertEqual(imported.name, "Bedroom (imported)")

        let mine = try await store.load(id: room.id)
        XCTAssertEqual(mine.name, "Bedroom (mine, edited)", "my copy must be untouched")
    }

    func testImportingNonsenseThrowsRatherThanCorruptingTheLibrary() async throws {
        let store = makeStore()
        let junk = root.appendingPathComponent("junk.ledgeroom")
        try Data("this is not a room".utf8).write(to: junk)

        do {
            _ = try await store.importPackage(from: junk)
            XCTFail("expected a throw")
        } catch let error as RoomStoreError {
            guard case .notALedgeRoom = error else {
                return XCTFail("expected .notALedgeRoom, got \(error)")
            }
        }

        let list = try await store.list()
        XCTAssertTrue(list.allSatisfy(\.isSample))
    }

    func testImportingADirectoryPackage() async throws {
        let store = makeStore()
        let room = userRoom(name: "Copied by hand")
        try await store.save(room, touch: false)
        try await store.saveThumbnail(Data([9]), for: room.id)

        let source = root.appendingPathComponent(
            "Rooms/\(room.id.uuidString).\(RoomStore.packageExtension)", isDirectory: true)

        let other = RoomStore(root: root.appendingPathComponent("Third", isDirectory: true))
        let imported = try await other.importPackage(from: source)
        XCTAssertEqual(imported.name, "Copied by hand")
        let thumb = await other.loadThumbnail(for: imported.id)
        XCTAssertEqual(thumb, Data([9]))
    }

    func testExportedFilenameIsSafe() {
        XCTAssertEqual(RoomStore.safeFilename("Adam’s bedroom / #2"), "Adams bedroom 2")
        XCTAssertEqual(RoomStore.safeFilename("///"), "Room")
        XCTAssertEqual(RoomStore.safeFilename(""), "Room")
    }

    // MARK: - Sample seeding

    func testFirstLaunchSeedsTheSampleRooms() async throws {
        let store = makeStore()
        let list = try await store.list()

        XCTAssertEqual(list.count, RoomFixtures.all.count)
        XCTAssertTrue(list.allSatisfy(\.isSample))
        for fixture in RoomFixtures.all {
            XCTAssertTrue(list.contains { $0.id == fixture.id }, "missing \(fixture.name)")
        }
    }

    func testSeedingHappensOnceAndDeletedSamplesStayDeleted() async throws {
        let store = makeStore()
        var list = try await store.list()
        let victim = try XCTUnwrap(list.first)
        try await store.delete(id: victim.id)

        list = try await store.list()
        XCTAssertFalse(list.contains { $0.id == victim.id },
                       "a deleted demo room must not come back on the next launch")

        // A brand-new store over the same root sees the marker and does nothing.
        let relaunched = RoomStore(root: root)
        let after = try await relaunched.list()
        XCTAssertEqual(after.count, RoomFixtures.all.count - 1)
    }

    func testSeededSamplesAreRealRoomsThatLoadAndAssess() async throws {
        let store = makeStore()
        let list = try await store.list()
        let summary = try XCTUnwrap(list.first { $0.name == RoomFixtures.dangerousBedroom.name })

        // Compared field by field rather than whole: `RoomFixtures` stamps
        // `createdAt`/`updatedAt` with the current time on every read, so two
        // reads of the same fixture are never `==`.
        let fixture = RoomFixtures.dangerousBedroom
        let room = try await store.load(id: summary.id)
        XCTAssertEqual(room.id, fixture.id)
        XCTAssertEqual(room.kind, fixture.kind)
        XCTAssertEqual(room.building, fixture.building)
        XCTAssertEqual(room.surfaces, fixture.surfaces)
        XCTAssertEqual(room.objects, fixture.objects)

        let assessment = RiskEngine(ensembleSize: 3).assess(room: room, intensity: .viii)
        XCTAssertFalse(assessment.objectRisks.isEmpty)
    }

    func testSavingASampleKeepsItsSampleFlag() async throws {
        let store = makeStore()
        _ = try await store.list()
        var room = RoomFixtures.kitchen
        room.name = "My kitchen"
        try await store.save(room, touch: false)

        let stillSample = try await store.isSample(id: room.id)
        XCTAssertTrue(stillSample, "editing a demo room must not silently reclassify it")
    }

    func testResetSamplesRestoresThem() async throws {
        let store = makeStore()
        let list = try await store.list()
        for summary in list { try await store.delete(id: summary.id) }
        let emptied = try await store.list()
        XCTAssertTrue(emptied.isEmpty)

        try await store.resetSamples()
        let restored = try await store.list()
        XCTAssertEqual(restored.count, RoomFixtures.all.count)
    }

    func testAUserRoomWithAFixtureIdentifierIsNeverClobberedBySeeding() async throws {
        // Seeding runs before the user's own room only in a fresh library, but a
        // restore-from-backup can produce this ordering. The user's copy wins.
        let store = makeStore()
        var mine = RoomFixtures.nursery
        mine.name = "Actually mine"
        try await store.save(mine, touch: false)

        _ = try await store.list()
        let loaded = try await store.load(id: mine.id)
        XCTAssertEqual(loaded.name, "Actually mine")
    }

    // MARK: - Disk usage

    func testDiskUsageGrowsWithContent() async throws {
        let store = makeStore()
        let room = userRoom()
        try await store.save(room, touch: false)
        let before = await store.diskUsage()
        try await store.saveUSDZ(Data(repeating: 3, count: 200_000), for: room.id)
        let after = await store.diskUsage()
        XCTAssertGreaterThan(after, before + 100_000)
    }

    // MARK: - Settings

    private func makeDefaults() throws -> UserDefaults {
        let name = "LedgeSettingsTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        addTeardownBlock { defaults.removePersistentDomain(forName: name) }
        return defaults
    }

    func testSettingsDefaultsAreTheDocumentedOnes() throws {
        let settings = AppSettings(defaults: try makeDefaults())
        XCTAssertEqual(settings.units, .metric, "the app is metric internally")
        XCTAssertFalse(settings.cloudIdentificationEnabled, "cloud identification is opt-in")
        XCTAssertNil(settings.cloudConsentRecordedAt)
        XCTAssertTrue(settings.hapticsEnabled)
        XCTAssertFalse(settings.reduceMotion)
        XCTAssertFalse(settings.hasCompletedOnboarding)
        XCTAssertEqual(settings.defaultSoil, .firm)
    }

    func testSettingsPersistAcrossInstances() throws {
        let defaults = try makeDefaults()
        let first = AppSettings(defaults: defaults)
        first.defaultIntensity = .ix
        first.defaultSoil = .soft
        first.units = .imperial
        first.hapticsEnabled = false
        first.reduceMotion = true
        first.hasCompletedOnboarding = true
        first.defaultBuilding = BuildingContext(floor: 4, totalStoreys: 9, soil: .rock, floorSurface: .carpet)

        let second = AppSettings(defaults: defaults)
        XCTAssertEqual(second.defaultIntensity, .ix)
        XCTAssertEqual(second.defaultSoil, .soft)
        XCTAssertEqual(second.units, .imperial)
        XCTAssertFalse(second.hapticsEnabled)
        XCTAssertTrue(second.reduceMotion)
        XCTAssertTrue(second.hasCompletedOnboarding)
        XCTAssertEqual(second.defaultBuilding.floor, 4)
        XCTAssertEqual(second.defaultBuilding.floorSurface, .carpet)
    }

    func testEnablingCloudIdentificationRecordsConsentAndDisablingClearsIt() throws {
        let settings = AppSettings(defaults: try makeDefaults())
        settings.cloudIdentificationEnabled = true
        let recorded = try XCTUnwrap(settings.cloudConsentRecordedAt)
        XCTAssertLessThan(abs(recorded.timeIntervalSinceNow), 5)

        settings.cloudIdentificationEnabled = false
        XCTAssertNil(settings.cloudConsentRecordedAt)
    }

    func testSettingsResetRestoresDefaults() throws {
        let defaults = try makeDefaults()
        let settings = AppSettings(defaults: defaults)
        settings.units = .imperial
        settings.hasCompletedOnboarding = true
        settings.reset()

        XCTAssertEqual(settings.units, .metric)
        XCTAssertFalse(settings.hasCompletedOnboarding)
        XCTAssertEqual(AppSettings(defaults: defaults).units, .metric)
    }

    func testCorruptSettingsFallBackToDefaultsInsteadOfCrashing() throws {
        let defaults = try makeDefaults()
        defaults.set(Data("not json".utf8), forKey: AppSettings.storageKey)
        let settings = AppSettings(defaults: defaults)
        XCTAssertEqual(settings.units, .metric)
        XCTAssertFalse(settings.hasCompletedOnboarding)
    }

    func testSettingsBlobsMissingNewFieldsDecodeToDefaults() throws {
        // Simulates a preferences blob written by an earlier build.
        let defaults = try makeDefaults()
        let partial = try JSONSerialization.data(withJSONObject: ["units": "imperial"])
        defaults.set(partial, forKey: AppSettings.storageKey)

        let settings = AppSettings(defaults: defaults)
        XCTAssertEqual(settings.units, .imperial)
        XCTAssertEqual(settings.defaultIntensity, SettingsValues().defaultIntensity)
        XCTAssertTrue(settings.hapticsEnabled)
    }

    func testUnitConversionIsDisplayOnly() {
        XCTAssertEqual(UnitFormatter.length(1.0, in: .metric), "1.00 m")
        XCTAssertEqual(UnitFormatter.length(1.0, in: .imperial), "3.28 ft")
        XCTAssertEqual(UnitFormatter.mass(100, in: .metric), "100 kg")
        XCTAssertEqual(UnitFormatter.mass(100, in: .imperial), "220 lb")
        XCTAssertEqual(UnitFormatter.height(1.8288, in: .imperial), "6′ 0″")
        XCTAssertEqual(UnitFormatter.height(1.9, in: .metric), "1.90 m")
    }

    // MARK: - Secrets

    func testInMemorySecretStoreRoundTrip() throws {
        let store = InMemorySecretStore()
        XCTAssertNil(try store.string(for: SecretKey.openAIAPIKey))

        store.openAIAPIKey = "sk-test-123"
        XCTAssertEqual(store.openAIAPIKey, "sk-test-123")
        XCTAssertTrue(store.has(SecretKey.openAIAPIKey))

        store.openAIAPIKey = nil
        XCTAssertNil(store.openAIAPIKey)
        XCTAssertFalse(store.has(SecretKey.openAIAPIKey))
    }

    func testSettingABlankSecretDeletesIt() throws {
        let store = InMemorySecretStore()
        store.openAIAPIKey = "sk-test"
        try store.setString("   ", for: SecretKey.openAIAPIKey)
        XCTAssertNil(store.openAIAPIKey)
    }

    func testRemoveAllClearsEveryKnownKey() throws {
        let store = InMemorySecretStore()
        store.openAIAPIKey = "sk-test"
        store.appleUserIdentifier = "001234.abcdef"
        try store.removeAll()
        XCTAssertNil(store.openAIAPIKey)
        XCTAssertNil(store.appleUserIdentifier)
    }

    func testKeychainRoundTripWhenTheKeychainIsAvailable() throws {
        // The simulator's keychain is not reliably reachable from an unsigned
        // test bundle; when it is not, this is a skip rather than a failure, and
        // `SecretStore.live` is what falls back in the app.
        let keychain = Keychain(service: "ai.skarmy.Ledge.tests-\(UUID().uuidString)")
        try XCTSkipUnless(keychain.isAvailable(), "keychain unavailable in this environment")

        try keychain.setString("sk-keychain", for: SecretKey.openAIAPIKey)
        XCTAssertEqual(try keychain.string(for: SecretKey.openAIAPIKey), "sk-keychain")

        try keychain.setString("sk-keychain-2", for: SecretKey.openAIAPIKey)
        XCTAssertEqual(try keychain.string(for: SecretKey.openAIAPIKey), "sk-keychain-2",
                       "a second write must update, not duplicate")

        try keychain.delete(SecretKey.openAIAPIKey)
        XCTAssertNil(try keychain.data(for: SecretKey.openAIAPIKey))
    }

    func testSecretsAreNeverWrittenToUserDefaults() throws {
        let defaults = try makeDefaults()
        let settings = AppSettings(defaults: defaults)
        settings.cloudIdentificationEnabled = true

        let blob = try XCTUnwrap(defaults.data(forKey: AppSettings.storageKey))
        let text = try XCTUnwrap(String(data: blob, encoding: .utf8))
        XCTAssertFalse(text.contains("sk-"))
        XCTAssertFalse(text.lowercased().contains("apikey"))
    }

    // MARK: - Account

    @MainActor
    private func makeAccount(secrets: any SecretStoring = InMemorySecretStore()) -> AccountStore {
        AccountStore(directory: root, secrets: secrets)
    }

    @MainActor
    func testANewInstallHasNoProfileAndHasNotChosen() {
        let account = makeAccount()
        XCTAssertNil(account.profile)
        XCTAssertFalse(account.hasChosen)
        XCTAssertFalse(account.isSignedIn)
    }

    @MainActor
    func testContinuingWithoutAnAccountIsAFirstClassState() throws {
        let account = makeAccount()
        let profile = account.continueWithoutAccount()

        XCTAssertEqual(profile.kind, .anonymous)
        XCTAssertTrue(account.hasChosen)
        XCTAssertFalse(account.isSignedIn)

        // And it survives a relaunch.
        let relaunched = makeAccount()
        XCTAssertEqual(relaunched.profile?.kind, .anonymous)
    }

    @MainActor
    func testAdoptingAnAppleCredentialPersistsTheProfileAndTheIdentifier() throws {
        let secrets = InMemorySecretStore()
        let account = makeAccount(secrets: secrets)

        let profile = account.adopt(AppleCredential(
            userIdentifier: "001234.abcdef",
            fullName: "Ada Lovelace",
            email: "ada@privaterelay.appleid.com"
        ))

        XCTAssertEqual(profile.kind, .apple)
        XCTAssertEqual(profile.displayName, "Ada Lovelace")
        XCTAssertTrue(account.isSignedIn)
        XCTAssertEqual(secrets.appleUserIdentifier, "001234.abcdef",
                       "the Apple identifier belongs in the keychain")

        let relaunched = AccountStore(directory: root, secrets: secrets)
        XCTAssertEqual(relaunched.profile?.displayName, "Ada Lovelace")
        XCTAssertEqual(relaunched.appleUserIdentifier, "001234.abcdef")
    }

    @MainActor
    func testASecondSignInKeepsTheNameAppleOnlySendsOnce() throws {
        let account = makeAccount()
        account.adopt(AppleCredential(userIdentifier: "u1", fullName: "Ada Lovelace",
                                      email: "ada@privaterelay.appleid.com"))
        // Apple sends nil for name and email on every subsequent authorisation.
        let second = account.adopt(AppleCredential(userIdentifier: "u1"))

        XCTAssertEqual(second.displayName, "Ada Lovelace")
        XCTAssertEqual(second.email, "ada@privaterelay.appleid.com")
    }

    @MainActor
    func testSignOutDowngradesToLocalAndKeepsTheLibrary() async throws {
        let secrets = InMemorySecretStore()
        let account = makeAccount(secrets: secrets)
        account.adopt(AppleCredential(userIdentifier: "u1", fullName: "Ada"))

        let store = makeStore()
        let room = userRoom()
        try await store.save(room, touch: false)

        account.signOut()

        XCTAssertEqual(account.profile?.kind, .anonymous)
        XCTAssertFalse(account.isSignedIn)
        XCTAssertTrue(account.hasChosen, "signing out must not send the user back to the gate")
        XCTAssertNil(secrets.appleUserIdentifier)

        let stillThere = try await store.load(id: room.id)
        XCTAssertEqual(stillThere.id, room.id)
    }

    @MainActor
    func testDeleteAccountRemovesTheProfileAndSecrets() async throws {
        let secrets = InMemorySecretStore()
        secrets.openAIAPIKey = "sk-secret"
        let account = makeAccount(secrets: secrets)
        account.adopt(AppleCredential(userIdentifier: "u1", fullName: "Ada"))

        await account.deleteAccount()

        XCTAssertNil(account.profile)
        XCTAssertFalse(account.hasChosen)
        XCTAssertNil(secrets.openAIAPIKey)
        XCTAssertNil(secrets.appleUserIdentifier)
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: root.appendingPathComponent("Profile.json").path))
    }

    @MainActor
    func testDeleteAccountCanAlsoEraseTheLibraryWhenAsked() async throws {
        let account = makeAccount()
        account.continueWithoutAccount()

        let store = makeStore()
        try await store.save(userRoom(), touch: false)
        let before = try await store.list()
        XCTAssertFalse(before.isEmpty)

        await account.deleteAccount(alsoErasing: store)
        let after = try await store.list()
        XCTAssertTrue(after.isEmpty)
    }

    @MainActor
    func testProfileEditsPersist() throws {
        let account = makeAccount()
        account.continueWithoutAccount()
        account.setDisplayName("  Grace Hopper  ")
        account.setHomeBuilding(BuildingContext(floor: 2, totalStoreys: 5, soil: .soft, floorSurface: .tile))

        XCTAssertEqual(account.profile?.displayName, "Grace Hopper")

        let relaunched = makeAccount()
        XCTAssertEqual(relaunched.profile?.displayName, "Grace Hopper")
        XCTAssertEqual(relaunched.profile?.homeBuilding.floor, 2)
        XCTAssertEqual(relaunched.profile?.homeBuilding.floorSurface, .tile)
    }

    @MainActor
    func testACorruptProfileFileIsIgnoredRatherThanFatal() throws {
        try Data("{ broken".utf8).write(to: root.appendingPathComponent("Profile.json"))
        let account = makeAccount()
        XCTAssertNil(account.profile)
        // And the user can still make a choice.
        XCTAssertEqual(account.continueWithoutAccount().kind, .anonymous)
    }

    @MainActor
    func testAvatarInitials() {
        XCTAssertEqual(Profile(displayName: "Ada Lovelace").avatarInitials, "AL")
        XCTAssertEqual(Profile(displayName: "Ada").avatarInitials, "A")
        XCTAssertEqual(Profile(displayName: nil, email: "grace.hopper@example.com").avatarInitials, "GH")
        XCTAssertEqual(Profile().avatarInitials, "·")
        XCTAssertEqual(Profile(kind: .anonymous).displayTitle, "Local profile")
    }

    @MainActor
    func testRevalidationIsANoOpWithoutAnAppleCredential() async {
        let account = makeAccount()
        account.continueWithoutAccount()
        await account.revalidate()
        XCTAssertEqual(account.profile?.kind, .anonymous)
        XCTAssertFalse(account.credentialWasRevoked)
    }

    @MainActor
    func testAMissingEntitlementIsTranslatedIntoTheFallbackPathNotADeadEnd() {
        // The app is built on a free personal signing profile, which has no Sign
        // in with Apple entitlement. Apple reports that as the opaque
        // `.unknown`; it must become "unavailable, use the local profile"
        // rather than an error the user cannot act on.
        func appleError(_ code: ASAuthorizationError.Code) -> Error {
            NSError(domain: ASAuthorizationError.errorDomain, code: code.rawValue)
        }

        XCTAssertEqual(AppleSignInController.translate(appleError(.unknown)),
                       .signInWithAppleUnavailable)
        XCTAssertEqual(AppleSignInController.translate(appleError(.canceled)), .cancelled)
        XCTAssertNil(AccountError.cancelled.errorDescription,
                     "a cancel is not an error worth showing")

        guard case .authorizationFailed = AppleSignInController.translate(appleError(.failed)) else {
            return XCTFail("a genuine failure must stay a failure")
        }
    }

    @MainActor
    func testSignInWithAppleRefusesEarlyOnceTheEntitlementIsKnownMissing() async throws {
        let account = makeAccount()
        account.markSignInWithAppleUnavailable()
        do {
            _ = try await account.signInWithApple()
            XCTFail("expected a throw")
        } catch let error as AccountError {
            XCTAssertEqual(error, .signInWithAppleUnavailable)
        }
        // And the user is never stuck: the local path is always open.
        XCTAssertEqual(account.continueWithoutAccount().kind, .anonymous)
        XCTAssertTrue(account.hasChosen)
    }
}
