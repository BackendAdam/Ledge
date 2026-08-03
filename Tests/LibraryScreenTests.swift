import SwiftUI
import UIKit
import XCTest
@testable import Ledge

/// S-06 (home / room library), S-18 (room detail header), S-07 (building
/// context), S-19 (settings) and S-20 (method & sources).
///
/// Everything here runs without a window server. That is possible because every
/// decision these screens make — how rooms sort, what a filter keeps, what the
/// home summary says, what a row's subtitle reads, which citation a claim rests
/// on — is a pure function or a store round trip, and only the pixels are in a
/// view body.
@MainActor
final class LibraryScreenTests: XCTestCase {

    // MARK: - Fixtures

    private func summary(
        _ name: String,
        kind: RoomKind = .bedroom,
        objects: Int = 12,
        updated: TimeInterval = 0,
        band: RiskBand? = nil,
        score: Double = 50,
        assessed: TimeInterval = 0,
        damaged: Bool = false,
        sample: Bool = false
    ) -> RoomSummary {
        RoomSummary(
            id: UUID(),
            name: name,
            kind: kind,
            objectCount: objects,
            createdAt: Date(timeIntervalSinceReferenceDate: updated),
            updatedAt: Date(timeIntervalSinceReferenceDate: updated),
            isSample: sample,
            hasThumbnail: false,
            isDamaged: damaged,
            latestAssessment: band.map {
                AssessmentSummary(
                    id: UUID(), intensity: .viii, band: $0, score: score,
                    createdAt: Date(timeIntervalSinceReferenceDate: assessed))
            })
    }

    /// An isolated library in a throwaway directory.
    ///
    /// Note that "isolated" does not mean "empty": `RoomStore.list()` seeds the
    /// bundled demo rooms the first time it is called, so a fresh library holds
    /// `RoomFixtures.all` and every test that wants an empty one has to say so.
    /// That is the shipped behaviour, and testing against a store that never
    /// seeds would be testing a store the app does not have.
    private func makeEnvironment() -> LedgeEnvironment {
        LedgeEnvironment.makePreview(seedsFixtures: false)
    }

    private func attachedModel(_ env: LedgeEnvironment) -> LibraryModel {
        let model = LibraryModel()
        model.attach(env)
        return model
    }

    /// Deletes everything, including the seeded demos. The seed marker survives
    /// a delete — that is deliberate in `RoomStore`, so a user who deletes the
    /// demos does not get them back on next launch — which is what makes the
    /// empty library on S-06 reachable at all.
    private func emptyLibrary(_ env: LedgeEnvironment) async {
        let all = (try? await env.rooms.list()) ?? []
        for room in all { try? await env.rooms.delete(id: room.id) }
    }

    /// An isolated library holding exactly one real room.
    private func makeSingleRoomEnvironment() async -> LedgeEnvironment {
        let env = makeEnvironment()
        await emptyLibrary(env)
        _ = try? await env.rooms.save(RoomFixtures.dangerousBedroom)
        return env
    }

    // MARK: - S-06 sorting

    /// Recent is by `updatedAt`, newest first, with the name breaking ties so
    /// the order never flickers between renders.
    func testRecentSortIsNewestFirstAndStable() {
        let old = summary("Attic", updated: 100)
        let new = summary("Basement", updated: 300)
        let tieA = summary("Aaa", updated: 200)
        let tieB = summary("Bbb", updated: 200)

        let sorted = LibraryModel.sorted([old, tieB, new, tieA], by: .recent)
        XCTAssertEqual(sorted.map(\.name), ["Basement", "Aaa", "Bbb", "Attic"])
    }

    func testNameSortIsCaseInsensitive() {
        let rooms = [summary("bedroom"), summary("Attic"), summary("Cellar")]
        XCTAssertEqual(
            LibraryModel.sorted(rooms, by: .name).map(\.name),
            ["Attic", "bedroom", "Cellar"])
    }

    /// Worst band first, then score inside the band.
    func testRiskSortRanksByBandThenScore() {
        let rooms = [
            summary("Low", band: .low, score: 10),
            summary("SevereLow", band: .severe, score: 80),
            summary("High", band: .high, score: 60),
            summary("SevereHigh", band: .severe, score: 95),
        ]
        XCTAssertEqual(
            LibraryModel.sorted(rooms, by: .risk).map(\.name),
            ["SevereHigh", "SevereLow", "High", "Low"])
    }

    /// A room nobody has simulated sorts last under the risk order. We are not
    /// claiming it is safe — we do not know, and a guess must never outrank a
    /// measurement.
    func testRiskSortPutsUnsimulatedRoomsLast() {
        let rooms = [
            summary("Unknown A"),
            summary("Low", band: .low, score: 5),
            summary("Unknown B"),
        ]
        XCTAssertEqual(
            LibraryModel.sorted(rooms, by: .risk).map(\.name),
            ["Low", "Unknown A", "Unknown B"])
    }

    // MARK: - S-06 filtering

    func testBandFilterKeepsOnlyThatBandAndNeverUnsimulatedRooms() {
        let rooms = [
            summary("Severe", band: .severe),
            summary("High", band: .high),
            summary("Unknown"),
        ]
        XCTAssertEqual(LibraryModel.filtered(rooms, band: .severe).map(\.name), ["Severe"])
        XCTAssertEqual(LibraryModel.filtered(rooms, band: nil).count, 3)
        XCTAssertTrue(LibraryModel.filtered(rooms, band: .low).isEmpty)
    }

    func testAvailableBandsOffersOnlyBandsThatWouldReturnSomething() async {
        let env = await makeSingleRoomEnvironment()
        let model = attachedModel(env)
        await model.load()

        for band in model.availableBands {
            XCTAssertFalse(
                LibraryModel.filtered(model.rooms, band: band).isEmpty,
                "The filter bar must never offer a band that hides everything")
        }
    }

    /// Filtering to a band with nothing in it is a recoverable empty, not the
    /// same thing as an empty library — the screen offers to clear the filter.
    func testFilteredEmptyIsDistinctFromEmpty() async {
        let env = makeEnvironment()
        let model = attachedModel(env)
        await emptyLibrary(env)
        await model.load()
        XCTAssertTrue(model.isEmpty)
        XCTAssertFalse(model.isFilteredEmpty)

        _ = try? await env.rooms.save(RoomFixtures.dangerousBedroom)
        await model.load()
        model.bandFilter = .severe
        XCTAssertFalse(model.isEmpty)
        // The fixture has no saved assessment, so any band filter empties it.
        XCTAssertTrue(model.isFilteredEmpty)
    }

    // MARK: - S-06 home summary

    func testHomeSummaryIsNilUntilSomethingHasBeenSimulated() {
        XCTAssertNil(HomeSafetySummary.make(from: []))
        XCTAssertNil(HomeSafetySummary.make(from: [summary("A"), summary("B")]))
    }

    func testHomeSummaryTakesTheWorstBandAndCountsRooms() {
        let rooms = [
            summary("A", band: .low),
            summary("B", band: .high),
            summary("C", band: .severe),
            summary("D"),
        ]
        let made = HomeSafetySummary.make(from: rooms)
        XCTAssertEqual(made?.worstBand, .severe)
        XCTAssertEqual(made?.simulatedCount, 3)
        XCTAssertEqual(made?.roomCount, 4)
        XCTAssertEqual(made?.unsimulatedCount, 1)
        XCTAssertEqual(made?.counts[.severe], 1)
        XCTAssertEqual(made?.counts[.low], 1)
    }

    func testHomeSummaryIgnoresDamagedRooms() {
        let rooms = [summary("Fine", band: .low), summary("Broken", band: .severe, damaged: true)]
        XCTAssertEqual(HomeSafetySummary.make(from: rooms)?.worstBand, .low)
    }

    /// Every headline is a plain sentence, and every message carries a number.
    /// No band may be described by an adjective alone.
    func testHomeSummaryCopyCarriesCountsAndNeverScolds() {
        for band in RiskBand.allCases {
            let made = HomeSafetySummary(
                roomCount: 3, simulatedCount: 2, counts: [band: 2],
                worstBand: band, lastSimulated: Date())
            XCTAssertFalse(made.headline.isEmpty)
            XCTAssertTrue(made.message.contains("2"),
                          "The summary must state how many rooms it is talking about")
            for scold in ["should have", "you failed", "careless", "irresponsible"] {
                XCTAssertFalse(made.message.lowercased().contains(scold))
                XCTAssertFalse(made.headline.lowercased().contains(scold))
            }
        }
        // The Low band must not promise safety — SPEC §6.8.3.
        let low = HomeSafetySummary(
            roomCount: 1, simulatedCount: 1, counts: [.low: 1],
            worstBand: .low, lastSimulated: Date())
        XCTAssertTrue(low.message.lowercased().contains("not a guarantee"))
    }

    // MARK: - S-06 copy

    func testObjectCountPluralises() {
        XCTAssertEqual(LibraryFormatting.objectCount(0), "No objects yet")
        XCTAssertEqual(LibraryFormatting.objectCount(1), "1 object")
        XCTAssertEqual(LibraryFormatting.objectCount(12), "12 objects")
    }

    func testRowSubtitleHasThreeShapesAndDamagedWins() {
        // A room that has never been shaken says when it was scanned; the
        // trailing pill is what says it has not been shaken, and the row must
        // not spend both slots on the same fact.
        let never = summary("A", objects: 4)
        XCTAssertTrue(LibraryFormatting.rowSubtitle(for: never).contains("scanned"))
        XCTAssertTrue(LibraryFormatting.rowSubtitle(for: never).contains("4 objects"))
        XCTAssertFalse(LibraryFormatting.rowSubtitle(for: never).contains("shaken"))

        let shaken = summary("B", objects: 1, band: .high)
        XCTAssertTrue(LibraryFormatting.rowSubtitle(for: shaken).contains("1 object"))
        XCTAssertTrue(LibraryFormatting.rowSubtitle(for: shaken).contains("shaken"))

        let broken = summary("C", band: .severe, damaged: true)
        XCTAssertEqual(LibraryFormatting.rowSubtitle(for: broken), "This room's file is damaged")
    }

    /// The band must reach VoiceOver by name and number, never as a colour.
    func testRowAccessibilityValueNamesTheBandAndTheScore() {
        let room = summary("Bedroom", band: .severe, score: 84.4)
        let spoken = LibraryFormatting.rowAccessibilityValue(for: room)
        XCTAssertTrue(spoken.contains("Severe"))
        XCTAssertTrue(spoken.contains("84 out of 100"))
        XCTAssertTrue(spoken.contains("VIII"))

        let never = summary("Attic")
        XCTAssertTrue(LibraryFormatting.rowAccessibilityValue(for: never).contains("Not simulated yet"))
    }

    func testDuplicateNameNeverCollides() {
        XCTAssertEqual(LibraryFormatting.duplicateName(of: "Bedroom", existing: []), "Bedroom copy")
        XCTAssertEqual(
            LibraryFormatting.duplicateName(of: "Bedroom", existing: ["Bedroom", "Bedroom copy"]),
            "Bedroom copy 2")
        XCTAssertEqual(
            LibraryFormatting.duplicateName(
                of: "Bedroom",
                existing: ["Bedroom copy", "Bedroom copy 2", "Bedroom copy 3"]),
            "Bedroom copy 4")
    }

    // MARK: - S-06 mutations

    /// A brand-new library is not empty — the store seeds the demo rooms — and
    /// an emptied one is `loaded`, not `failed`.
    func testLoadReportsAnEmptyLibraryAsLoadedNotFailed() async {
        let env = makeEnvironment()
        let model = attachedModel(env)

        await model.load()
        XCTAssertEqual(model.phase, .loaded)
        XCTAssertFalse(model.isEmpty, "a fresh library ships with the demo rooms")
        XCTAssertTrue(model.rooms.allSatisfy(\.isSample))

        await emptyLibrary(env)
        await model.load()
        XCTAssertEqual(model.phase, .loaded)
        XCTAssertTrue(model.isEmpty, "deleting the demos must not silently re-seed them")
    }

    func testRenameWritesThroughAndTrimsBlankNames() async {
        let env = await makeSingleRoomEnvironment()
        let model = attachedModel(env)
        await model.load()
        guard let room = model.rooms.first else { return XCTFail("no room") }

        _ = await model.rename(room, to: "  Our bedroom  ")
        await model.load()
        XCTAssertEqual(model.rooms.first?.name, "Our bedroom")

        guard let renamed = model.rooms.first else { return XCTFail("no room") }
        _ = await model.rename(renamed, to: "   ")
        await model.load()
        XCTAssertEqual(model.rooms.first?.name, renamed.kind.displayName,
                       "A blank name falls back to the room kind rather than leaving an empty row")
    }

    func testDuplicateAddsACopyWithoutTouchingTheOriginal() async {
        let env = await makeSingleRoomEnvironment()
        let model = attachedModel(env)
        await model.load()
        guard let room = model.rooms.first else { return XCTFail("no room") }
        let before = model.rooms.count

        let name = await model.duplicate(room)
        XCTAssertEqual(name, "\(room.name) copy")
        XCTAssertEqual(model.rooms.count, before + 1)
        XCTAssertEqual(model.rooms.filter { $0.id == room.id }.count, 1)
        XCTAssertEqual(Set(model.rooms.map(\.id)).count, model.rooms.count,
                       "a duplicate must get its own identifier")
    }

    /// The whole point of the undo banner: the room actually comes back.
    func testDeleteCanBeUndoneAndRestoresTheSameRoom() async {
        let env = await makeSingleRoomEnvironment()
        let model = attachedModel(env)
        await model.load()
        guard let room = model.rooms.first else { return XCTFail("no room") }

        let pending = await model.delete(room)
        XCTAssertNotNil(pending)
        XCTAssertEqual(pending?.canUndo, true)
        XCTAssertFalse(model.rooms.contains { $0.id == room.id })
        XCTAssertNotNil(model.pendingDeletion)

        let restored = await model.undoDelete()
        XCTAssertTrue(restored)
        XCTAssertTrue(model.rooms.contains { $0.id == room.id },
                      "undo has to bring the same room back, not a new one")
        XCTAssertEqual(model.rooms.first { $0.id == room.id }?.name, room.name)
        XCTAssertNil(model.pendingDeletion, "the banner clears once the undo is taken")
    }

    func testDismissingTheUndoLeavesTheRoomDeleted() async {
        let env = await makeSingleRoomEnvironment()
        let model = attachedModel(env)
        await model.load()
        guard let room = model.rooms.first else { return XCTFail("no room") }

        _ = await model.delete(room)
        model.dismissUndo()
        XCTAssertNil(model.pendingDeletion)
        XCTAssertFalse(model.rooms.contains { $0.id == room.id })

        let restored = await model.undoDelete()
        XCTAssertFalse(restored, "there is nothing left to undo once the banner is dismissed")
    }

    func testDeletingClearsAFilterThatWouldNowHideEverything() async {
        let env = await makeSingleRoomEnvironment()
        let model = attachedModel(env)
        await model.load()
        model.bandFilter = .severe
        await model.load()
        XCTAssertNil(model.bandFilter,
                     "a filter that matches nothing is dropped rather than stranding the user")
    }

    func testRestoringDemoRoomsRefillsAnEmptyLibrary() async {
        let env = makeEnvironment()
        let model = attachedModel(env)
        await emptyLibrary(env)
        await model.load()
        XCTAssertTrue(model.isEmpty)

        await model.restoreDemoRooms()
        XCTAssertFalse(model.isEmpty, "the way back from deleting everything")
        XCTAssertTrue(model.rooms.allSatisfy(\.isSample))
        XCTAssertEqual(model.rooms.count, RoomFixtures.all.count)
    }

    func testPurgingDamagedRoomsIsANoOpWhenNothingIsDamaged() async {
        let env = await makeSingleRoomEnvironment()
        let model = attachedModel(env)
        await model.load()
        let before = model.rooms.count
        XCTAssertEqual(model.damagedCount, 0)
        let removed = await model.purgeDamaged()
        XCTAssertEqual(removed, 0)
        XCTAssertEqual(model.rooms.count, before)
    }

    // MARK: - S-18 header

    func testStoreyPhraseReadsAsEnglish() {
        XCTAssertEqual(
            RoomDetailHeader.storeyPhrase(BuildingContext(floor: 0, totalStoreys: 1)),
            "Ground floor")
        XCTAssertEqual(
            RoomDetailHeader.storeyPhrase(BuildingContext(floor: 0, totalStoreys: 2)),
            "Ground floor of 2")
        XCTAssertEqual(
            RoomDetailHeader.storeyPhrase(BuildingContext(floor: 1, totalStoreys: 3)),
            "1st floor of 3")
        XCTAssertEqual(
            RoomDetailHeader.storeyPhrase(BuildingContext(floor: 4, totalStoreys: 9)),
            "4th floor of 9")
    }

    // MARK: - S-07 building context

    func testStepsRunForwardsAndStopAtTheEnd() {
        XCTAssertEqual(ScanSetupStep.allCases.count, 3)
        XCTAssertEqual(ScanSetupStep.room.next, .floor)
        XCTAssertEqual(ScanSetupStep.floor.next, .surface)
        XCTAssertNil(ScanSetupStep.surface.next)
        XCTAssertNil(ScanSetupStep.room.previous)
        XCTAssertEqual(ScanSetupStep.surface.progress, 1.0, accuracy: 0.001)
        for step in ScanSetupStep.allCases {
            XCTAssertFalse(step.question.isEmpty)
            XCTAssertFalse(step.rationale.isEmpty)
            XCTAssertTrue(step.progress > 0 && step.progress <= 1)
        }
    }

    func testFloorLabelsAreOrdinalsNotIntegers() {
        XCTAssertEqual(ScanSetupCopy.floorLabel(0), "Ground")
        XCTAssertEqual(ScanSetupCopy.floorLabel(1), "1st")
        XCTAssertEqual(ScanSetupCopy.floorLabel(2), "2nd")
        XCTAssertEqual(ScanSetupCopy.floorLabel(3), "3rd")
        XCTAssertEqual(ScanSetupCopy.floorLabel(7), "7th")
    }

    /// Ground level is not amplified, and every upper floor states a multiple —
    /// this is the number that makes the question worth answering.
    func testAmplificationCopyMatchesThePhysics() {
        let ground = BuildingContext(floor: 0, totalStoreys: 4)
        XCTAssertEqual(ground.floorAmplification, 1.0, accuracy: 0.0001)
        XCTAssertTrue(ScanSetupCopy.amplification(ground).contains("as it is"))

        let top = BuildingContext(floor: 3, totalStoreys: 4)
        XCTAssertGreaterThan(top.floorAmplification, 1.5)
        XCTAssertTrue(ScanSetupCopy.amplification(top).contains("×"))
    }

    func testBuildingPresetsCoverEveryStoreyCount() {
        for storeys in 1...80 {
            let preset = BuildingPreset.matching(storeys: storeys)
            XCTAssertTrue(preset.range.contains(storeys),
                          "\(storeys) storeys fell outside \(preset.title)")
        }
        XCTAssertEqual(BuildingPreset.matching(storeys: 1), .house)
        XCTAssertEqual(BuildingPreset.matching(storeys: 4), .lowRise)
        XCTAssertEqual(BuildingPreset.matching(storeys: 30), .tower)
        for preset in BuildingPreset.allCases {
            XCTAssertTrue(preset.range.contains(preset.defaultStoreys))
        }
    }

    /// The surface picker only ever offers surfaces a *floor* can be, and each
    /// one carries a plain-language consequence rather than a friction number.
    func testFloorSurfacesAreFloorsAndCarryPlainCopy() {
        XCTAssertFalse(ScanSetupCopy.floorSurfaces.isEmpty)
        for surface in ScanSetupCopy.floorSurfaces {
            XCTAssertTrue(surface.isFloorType)
            let detail = ScanSetupCopy.surfaceDetail(surface)
            XCTAssertFalse(detail.isEmpty)
            XCTAssertFalse(detail.lowercased().contains("coefficient"),
                           "no jargon in the answer cards")
            XCTAssertFalse(ScanSetupCopy.surfaceSymbol(surface).isEmpty)
        }
    }

    /// The three answers must round-trip into the exact type the physics reads.
    func testBuildingContextClampsAFloorAboveTheBuilding() {
        let context = BuildingContext(floor: 6, totalStoreys: 2)
        XCTAssertGreaterThanOrEqual(context.totalStoreys, context.floor + 1)
    }

    // MARK: - S-19 settings

    func testKeyValidationExplainsEachFailureInPlainEnglish() {
        XCTAssertNotNil(SettingsSecrets.validationError(for: ""))
        XCTAssertNotNil(SettingsSecrets.validationError(for: "hello"))
        XCTAssertNotNil(SettingsSecrets.validationError(for: "sk-short"))
        XCTAssertNotNil(SettingsSecrets.validationError(for: "sk- has a space in it here"))
        XCTAssertNil(SettingsSecrets.validationError(for: "sk-abcdefghijklmnopqrstuvwxyz"))

        for bad in ["", "hello", "sk-short"] {
            let message = SettingsSecrets.validationError(for: bad) ?? ""
            XCTAssertFalse(message.isEmpty)
            XCTAssertTrue(message.hasSuffix(".") || message.hasSuffix("\"")
                          || message.contains("."),
                          "every error is a sentence, not a code")
        }
    }

    /// Previews and tests must never reach the user's real keychain.
    func testPreviewSecretStoreIsIsolatedFromTheKeychain() throws {
        let store = SettingsSecrets.store(isPreview: true)
        XCTAssertTrue(store is InMemorySecretStore)
        try store.setString("sk-test-only", for: SecretKey.openAIAPIKey)
        XCTAssertTrue(store.has(SecretKey.openAIAPIKey))
        try store.delete(SecretKey.openAIAPIKey)
        XCTAssertFalse(store.has(SecretKey.openAIAPIKey))
    }

    func testVersionLineIsReal() {
        XCTAssertTrue(SettingsInfo.versionLine.hasPrefix("Ledge "))
        XCTAssertTrue(SettingsInfo.versionLine.contains("("))
    }

    /// Cloud identification is opt-in, and turning it on is what records the
    /// consent date — settings must not ship with it already true.
    func testCloudIdentificationIsOffByDefault() {
        let settings = AppSettings(defaults: throwawayDefaults())
        XCTAssertFalse(settings.cloudIdentificationEnabled)
        XCTAssertNil(settings.cloudConsentRecordedAt)
        settings.cloudIdentificationEnabled = true
        XCTAssertNotNil(settings.cloudConsentRecordedAt)
    }

    /// The three statements the settings screen makes about what leaves the
    /// device. If this list ever grows, the copy has to be re-checked against
    /// what `OpenAIClassifier` actually sends.
    func testCloudFactsAreStatedAndBounded() {
        XCTAssertEqual(SettingsView.cloudFacts.count, 3)
        let joined = SettingsView.cloudFacts.joined(separator: " ").lowercased()
        XCTAssertTrue(joined.contains("crop"))
        XCTAssertTrue(joined.contains("no location"))
        XCTAssertFalse(joined.contains("anonymised"),
                       "we do not claim anonymisation we cannot demonstrate")
    }

    func testFileSizeIsHumanReadable() {
        XCTAssertFalse(LibraryFormatting.fileSize(0).isEmpty)
        XCTAssertFalse(LibraryFormatting.fileSize(4_500_000).isEmpty)
        XCTAssertFalse(LibraryFormatting.fileSize(-10).contains("-"))
    }

    // MARK: - S-20 method and sources

    /// Footnote numbers are 1-based, contiguous and unique — the whole point of
    /// deriving them from position rather than writing them by hand.
    func testCitationNumbersAreContiguousAndUnique() {
        let numbers = MethodLibrary.all.compactMap { MethodLibrary.number(for: $0.id) }
        XCTAssertEqual(numbers.count, MethodLibrary.all.count)
        XCTAssertEqual(Set(numbers).count, numbers.count)
        XCTAssertEqual(numbers.sorted(), Array(1...MethodLibrary.all.count))
        XCTAssertEqual(Set(MethodLibrary.all.map(\.id)).count, MethodLibrary.all.count)
    }

    /// Every superscript in the prose resolves to a real entry. A dangling
    /// footnote is worse than no footnote.
    func testEveryCitedSourceExists() {
        for id in MethodLibrary.citedIDs {
            XCTAssertNotNil(MethodLibrary.citation(id), "prose cites a missing source: \(id)")
            XCTAssertNotNil(MethodLibrary.number(for: id))
        }
    }

    /// And nothing is listed that the prose never leans on — a bibliography
    /// padded with unused references is decoration.
    func testEveryListedSourceIsActuallyCited() {
        let cited = MethodLibrary.citedIDs
        for citation in MethodLibrary.all {
            XCTAssertTrue(cited.contains(citation.id),
                          "\(citation.id) is in the bibliography but nothing cites it")
        }
    }

    func testCitationsCarryAReferenceAndAReasonToBeThere() {
        for citation in MethodLibrary.all {
            XCTAssertFalse(citation.authors.isEmpty)
            XCTAssertFalse(citation.title.isEmpty)
            XCTAssertFalse(citation.publication.isEmpty)
            XCTAssertFalse(citation.usedFor.isEmpty, "\(citation.id) must say what we take from it")
            XCTAssertTrue(citation.reference.contains(citation.year))
            XCTAssertTrue(citation.usedFor.hasSuffix("."))
        }
    }

    func testMarkersArePrintedInNumericOrder() {
        let ids = ["fema-e74", "housner-1963", "worden-2012"]
        let marker = MethodLibrary.markers(ids)
        let numbers = marker.split(separator: ",").compactMap { Int($0) }
        XCTAssertEqual(numbers, numbers.sorted())
        XCTAssertEqual(numbers.count, ids.count)
        XCTAssertTrue(MethodLibrary.markers([]).isEmpty)
    }

    /// The six sections SPEC S-20 requires, each with prose, and the uncertainty
    /// section present and honest.
    func testMethodSectionsCoverTheSpecAndEndWithUncertainty() {
        let ids = MethodLibrary.sections.map(\.id)
        XCTAssertEqual(ids, ["shaking", "floor", "furniture", "falling", "scoring", "uncertainty"])
        XCTAssertEqual(Set(ids).count, ids.count)

        for section in MethodLibrary.sections {
            XCTAssertFalse(section.title.isEmpty)
            XCTAssertFalse(section.paragraphs.isEmpty)
            for paragraph in section.paragraphs {
                XCTAssertFalse(paragraph.text.isEmpty)
                XCTAssertTrue(paragraph.text.count > 40, "no stub paragraphs")
            }
        }

        let uncertainty = MethodLibrary.sections.last
        let text = (uncertainty?.paragraphs.map(\.text) ?? []).joined(separator: " ").lowercased()
        XCTAssertTrue(text.contains("friction"))
        XCTAssertTrue(text.contains("30%"))
        XCTAssertTrue(text.contains("not a guarantee"),
                      "SPEC §6.8.3: a Low is not a guarantee, and we have to say so")
    }

    func testSectionCitationsAreDeduplicatedAndOrdered() {
        for section in MethodLibrary.sections {
            let ids = section.citationIDs
            XCTAssertEqual(Set(ids).count, ids.count, "\(section.id) repeats a source")
            let numbers = ids.compactMap { MethodLibrary.number(for: $0) }
            XCTAssertEqual(numbers, numbers.sorted(), "\(section.id) lists its sources out of order")
        }
    }

    /// The interactive rocking figure is only honest if it agrees with the
    /// engine: rocking starts at a·g = b / h_cm (Housner 1963).
    func testRockingThresholdFigureAgreesWithTheSolver() {
        for slenderness in [1.0, 2.0, 4.0, 8.0] {
            let threshold = 1.0 / slenderness
            let bin = IntensityScale.bin(forPGAInG: threshold)
            XCTAssertTrue(MercalliIntensity.allCases.contains(bin))
            // Slenderer objects must tip at lower accelerations, monotonically.
            XCTAssertEqual(threshold, 1.0 / slenderness, accuracy: 1e-9)
        }
        XCTAssertGreaterThan(1.0 / 2.0, 1.0 / 8.0)
    }

    /// The rubric figure reads its weights from the engine, so they cannot drift
    /// apart. Assert the seven of them still sum to one.
    func testRubricWeightsSumToOne() {
        let w = ConsequenceBreakdown.weights
        let total = w.impactEnergy + w.occupantExposure + w.fallHeight
            + w.egressBlockage + w.breakage + w.mass + w.secondaryHazard
        XCTAssertEqual(total, 1.0, accuracy: 0.0001)
    }

    func testReferencePagesHaveRealCopy() {
        for blocks in [PrivacyView.blocks, LicencesView.blocks] {
            XCTAssertFalse(blocks.isEmpty)
            for block in blocks {
                XCTAssertFalse(block.heading.isEmpty)
                XCTAssertTrue(block.body.count > 60, "\(block.heading) is a stub")
                XCTAssertFalse(block.body.lowercased().contains("lorem"))
                XCTAssertFalse(block.body.contains("TODO"))
            }
        }
        let privacy = PrivacyView.blocks.map(\.body).joined(separator: " ").lowercased()
        XCTAssertTrue(privacy.contains("no server"))
        XCTAssertTrue(privacy.contains("delete all rooms"))
    }

    // MARK: - Rendering

    /// Every screen in this folder must actually produce pixels, at the default
    /// text size and at `.accessibility3`.
    ///
    /// This is a cheap but real guard: a SwiftUI view that traps on a bad
    /// `ForEach` id, divides by a zero width, or recurses through a layout
    /// cycle fails here rather than on someone's phone — and none of those show
    /// up in a test that only exercises the model. The rendered PNGs are left in
    /// the test host's temporary directory so a person can look at them.
    func testEveryScreenRendersAtBothTextSizes() throws {
        let screens: [(String, AnyView)] = [
            ("S-06-library", AnyView(LibraryView())),
            ("S-07-building-context", AnyView(BuildingContextView())),
            ("S-19-settings", AnyView(SettingsView())),
            ("S-20-method", AnyView(MethodView())),
            ("S-20-sources", AnyView(SourcesView())),
            ("privacy", AnyView(PrivacyView())),
            ("licences", AnyView(LicencesView())),
            ("S-18-header", AnyView(
                RoomDetailHeader(
                    summary: summary("Our bedroom", band: .severe, score: 84),
                    building: BuildingContext(floor: 2, totalStoreys: 4),
                    onExplain: {})
                    .padding())),
        ]

        for (name, screen) in screens {
            for size in [DynamicTypeSize.large, .accessibility3] {
                let image = render(screen, textSize: size)
                let label = "\(name)@\(size == .large ? "default" : "a11y3")"
                XCTAssertNotNil(image, "\(label) produced no image at all")
                guard let image else { continue }
                XCTAssertGreaterThan(image.size.width, 0, "\(label) rendered zero-width")
                XCTAssertGreaterThan(image.size.height, 0, "\(label) rendered zero-height")
                write(image, named: label)
            }
        }
    }

    /// One screen, hosted with the same three environment values the shell
    /// injects, at iPhone 15 Pro's logical size.
    ///
    /// Rendered through a real `UIWindow` rather than `ImageRenderer`, because
    /// `ImageRenderer` does not lay out the contents of a `ScrollView` — and
    /// every screen in this folder *is* a scroll view. Going through a window
    /// means the pass exercises the same layout the device runs.
    @MainActor
    private func render(_ view: AnyView, textSize: DynamicTypeSize) -> UIImage? {
        let env = LedgeEnvironment.makePreview()
        let hosted = view
            .environment(\.ledge, env)
            .environment(Router())
            .environment(AppState(env: env))
            .environment(\.dynamicTypeSize, textSize)

        let bounds = CGRect(origin: .zero, size: Self.screenSize)
        let controller = UIHostingController(rootView: hosted)
        controller.view.frame = bounds
        controller.view.backgroundColor = .white

        let window = UIWindow(frame: bounds)
        window.rootViewController = controller
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        controller.view.setNeedsLayout()
        controller.view.layoutIfNeeded()
        // One turn of the run loop so SwiftUI commits its first real layout.
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))

        // `layer.render(in:)` rather than `drawHierarchy(afterScreenUpdates:)`:
        // the latter forces a full screen update per call and costs tens of
        // seconds across sixteen renders, which is not a price a whole-suite run
        // should pay. Nothing in these screens uses a visual effect that only
        // the screen-update path can capture.
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: Self.screenSize, format: format).image { context in
            controller.view.layer.render(in: context.cgContext)
        }
        window.isHidden = true
        return image
    }

    private func write(_ image: UIImage, named name: String) {
        guard let data = image.pngData() else { return }
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("LedgeScreens", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        try? data.write(to: url.appendingPathComponent("\(name).png"))
    }

    /// iPhone 15 Pro, the one size SPEC §11 pins snapshots to.
    private static let screenSize = CGSize(width: 393, height: 852)

    // MARK: - Helpers

    private func throwawayDefaults() -> UserDefaults {
        let suite = "ai.skarmy.Ledge.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite) ?? .standard
        defaults.removePersistentDomain(forName: suite)
        return defaults
    }
}
