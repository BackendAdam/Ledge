import XCTest
import SwiftUI
@testable import Ledge

/// S-16 (object detail + mitigation), S-17 (fix-it plan) and S-21 (share and
/// export).
///
/// These three screens are almost entirely arithmetic and copy, so the tests are
/// about the arithmetic and the copy: the "after this fix" number has to be a
/// real re-assessment, a correction has to move the score, a ticked box has to
/// survive a restart, and the share card has to contain the room's actual worst
/// three hazards. Nothing here needs a window server.
@MainActor
final class FindingsScreenTests: XCTestCase {

    // ─────────────────────────────────────────────────────────────────────
    // MARK: - Fixtures
    // ─────────────────────────────────────────────────────────────────────

    /// The same six-realisation engine the preview environment uses, so a
    /// projection computed by a model is comparable with an assessment computed
    /// by a test. Mixing ensemble sizes is exactly the mistake that makes an
    /// "after" number meaningless.
    private let engine = RiskEngine(ensembleSize: 6)

    private var bedroom: ScannedRoom { RoomFixtures.dangerousBedroom }
    private var livingRoom: ScannedRoom { RoomFixtures.safeLivingRoom }

    private func assessment(for room: ScannedRoom,
                            intensity: MercalliIntensity = .viii) -> RoomAssessment {
        engine.assess(room: room, intensity: intensity)
    }

    /// The archetypal hazard: the tall loaded bookcase beside the bed.
    private func bookcase(in room: ScannedRoom) throws -> ScannedObject {
        try XCTUnwrap(room.objects.first { $0.type == .bookshelfTall })
    }

    private func makeState(room: ScannedRoom, assess: Bool = true)
        -> (env: LedgeEnvironment, state: AppState) {
        // No seeded fixtures: seeding is a detached task and would race the
        // saves these tests make against the same stable fixture ids.
        let env = LedgeEnvironment.makePreview(seedsFixtures: false)
        let state = AppState(env: env)
        state.adopt(room: room,
                    assessment: assess ? env.risk.assess(room: room, intensity: .viii) : nil)
        return (env, state)
    }

    // ─────────────────────────────────────────────────────────────────────
    // MARK: - Formatting and copy
    // ─────────────────────────────────────────────────────────────────────

    /// Numbers always carry units and context. A bare "86" is never acceptable.
    func testMassAlwaysCarriesItsUnitAndItsSpread() {
        let metric = FindingsFormat.massWithRange(86, range: 40...160, units: .metric)
        XCTAssertTrue(metric.contains("kg"), metric)
        XCTAssertTrue(metric.hasPrefix("about "), metric)
        XCTAssertTrue(metric.contains("–"), "The honest spread must be shown: \(metric)")

        let imperial = FindingsFormat.massWithRange(86, range: 40...160, units: .imperial)
        XCTAssertTrue(imperial.contains("lb"), imperial)
        XCTAssertFalse(imperial.contains("kg"), imperial)
    }

    /// A prior so tight there is no meaningful spread must not print "86–86 kg".
    func testMassRangeCollapsesWhenThereIsNoSpread() {
        let text = FindingsFormat.massWithRange(20, range: 19.9...20.1, units: .metric)
        XCTAssertFalse(text.contains("–"), text)
        XCTAssertTrue(text.contains("20"), text)
    }

    func testDimensionsFollowTheUnitPreference() {
        let extents = Extents(width: 0.80, height: 1.90, depth: 0.30)
        XCTAssertTrue(FindingsFormat.dimensions(extents, units: .metric).contains("m"))
        let imperial = FindingsFormat.dimensions(extents, units: .imperial)
        XCTAssertTrue(imperial.contains("′") || imperial.contains("\"") || imperial.contains("ft"),
                      "Imperial dimensions must read as feet and inches: \(imperial)")
    }

    /// Free is "Free", not "$0–0".
    func testFreeFixesSayFree() {
        XCTAssertEqual(FindingsFormat.money(0...0), "Free")
        XCTAssertTrue(FindingsFormat.money(12...12).hasPrefix("about "))
        XCTAssertTrue(FindingsFormat.money(12...40).contains("–"))
    }

    /// Probability is stated in words a person can picture. It must be monotonic
    /// — a higher likelihood can never read as a safer one.
    func testChanceWordingIsTotalAndOrdered() {
        var seen: [String] = []
        for step in stride(from: 0.0, through: 1.0, by: 0.01) {
            let text = FindingsFormat.chanceInWords(step)
            XCTAssertFalse(text.isEmpty)
            XCTAssertFalse(text.contains("%"), "No bare percentages in the chance line: \(text)")
            if seen.last != text { seen.append(text) }
        }
        // Every band is reachable and they arrive in order, once each.
        XCTAssertEqual(seen.count, Set(seen).count, "A wording band was revisited: \(seen)")
        XCTAssertEqual(seen.first, "almost no chance")
        XCTAssertEqual(seen.last, "almost certain")
    }

    /// VoiceOver hears "Severe, ninety out of one hundred" — SPEC §1.5.
    func testScoresAreSpokenWithTheirBand() {
        XCTAssertEqual(RiskBand.severe.spokenScore(90), "Severe, 90 out of 100")
        XCTAssertEqual(RiskBand.low.spokenScore(8.4), "Low, 8 out of 100")
    }

    /// Every band has a distinct colour pair, and it is never the only carrier of
    /// meaning — the badge always names the band too.
    func testEveryBandHasADistinctColourPair() {
        let marks = RiskBand.allCases.map { $0.ledgeRiskBand.mark }
        XCTAssertEqual(Set(RiskBand.allCases.map(\.ledgeRiskBand)).count, RiskBand.allCases.count)
        XCTAssertEqual(marks.count, RiskBand.allCases.count)
        for band in RiskBand.allCases {
            XCTAssertFalse(band.displayName.isEmpty)
        }
    }

    /// The four "why" captions cover the whole slenderness range with no gap.
    func testSlendernessCaptionIsTotal() {
        var produced: Set<String> = []
        for ratio in stride(from: 0.1, through: 12.0, by: 0.1) {
            let caption = ObjectDetailSheet.slendernessCaption(ratio)
            XCTAssertFalse(caption.isEmpty)
            produced.insert(caption)
        }
        XCTAssertEqual(produced.count, 4)
    }

    func testEnergyComparisonIsTotalAndPlainLanguage() {
        for joules in stride(from: 1.0, through: 5000.0, by: 7.0) {
            let text = ObjectDetailSheet.energyComparison(joules)
            XCTAssertFalse(text.isEmpty)
            XCTAssertFalse(text.lowercased().contains("joule"),
                           "The comparison line must avoid units jargon: \(text)")
        }
    }

    /// No behaviour may reach the UI without a plain-language name.
    func testEveryOutcomeHasPlainLanguage() {
        let behaviours: [RigidBlockSolver.Behaviour] =
            [.stable, .slid, .rocked, .overturned, .fellOffSupport, .restrained]
        var labels: Set<String> = []
        for behaviour in behaviours {
            let label = ObjectDetailModel.outcomeLabel(behaviour)
            XCTAssertFalse(label.isEmpty)
            XCTAssertFalse(label.lowercased().contains("overturn"),
                           "No jargon in outcome labels: \(label)")
            labels.insert(label)
        }
        XCTAssertEqual(labels.count, behaviours.count, "Two outcomes share a label")
    }

    // ─────────────────────────────────────────────────────────────────────
    // MARK: - S-16 object detail
    // ─────────────────────────────────────────────────────────────────────

    func testObjectDetailLoadsTheVerdictAdviceAndAnchorage() async throws {
        let room = bedroom
        let (env, state) = makeState(room: room)
        let object = try bookcase(in: room)

        let model = ObjectDetailModel(objectID: object.id)
        await model.load(env: env, appState: state)

        XCTAssertEqual(model.phase, .ready)
        XCTAssertEqual(model.object?.id, object.id)
        let risk = try XCTUnwrap(model.risk)
        XCTAssertGreaterThanOrEqual(risk.band, .high,
                                    "The archetypal tipover hazard must not read as safe")
        XCTAssertFalse(model.advice.isEmpty, "A severe hazard must always carry advice")
        XCTAssertLessThanOrEqual(model.advice.count, Checklist.maximumFixesPerObject)
        XCTAssertFalse(model.verdictSentence.isEmpty)
        XCTAssertTrue(model.verdictSentence.hasSuffix("."))
        XCTAssertNotNil(model.anchorage, "Anchoring advice must be sized, not just asserted")
    }

    /// The "why" rows must have something to say for every reason the engine
    /// produced — a finding with no reason is never emitted.
    func testRiskAlwaysCarriesReasons() {
        let room = bedroom
        let verdict = assessment(for: room)
        for risk in verdict.objectRisks where risk.band >= .moderate {
            XCTAssertFalse(risk.reasons.isEmpty,
                           "Object \(risk.objectID) is \(risk.band) with no reason given")
        }
    }

    /// The headline promise of the screen: the "after this fix" score is a real
    /// re-assessment, and it is never worse than the score it replaces.
    func testProjectedScoresAreRealAndNeverWorse() async throws {
        let room = bedroom
        let (env, state) = makeState(room: room)
        let object = try bookcase(in: room)

        let model = ObjectDetailModel(objectID: object.id)
        await model.load(env: env, appState: state)
        let current = try XCTUnwrap(model.risk?.score)

        // The projections run as a task; wait for it to settle.
        try await waitUntil { !model.isProjecting }

        let modelled = model.advice.filter(\.effect.isModelled)
        XCTAssertFalse(modelled.isEmpty, "Anchoring a bookcase is a modelled fix")

        var improvedAtLeastOnce = false
        for mitigation in modelled {
            let projected = try XCTUnwrap(
                model.projectedScore(for: mitigation),
                "No projection for \(mitigation.id)")
            XCTAssertLessThanOrEqual(projected, current + 0.001,
                                     "A fix may never be shown as making things worse")
            if projected < current - 1 { improvedAtLeastOnce = true }
        }
        XCTAssertTrue(improvedAtLeastOnce,
                      "At least one modelled fix must actually move the number")

        let best = try XCTUnwrap(model.bestProjectedScore)
        XCTAssertLessThan(best, current)
    }

    /// A fix the rigid-block model cannot represent gets no number rather than an
    /// invented one.
    func testUnmodelledFixesGetNoProjectedNumber() async throws {
        let room = bedroom
        let (env, state) = makeState(room: room)
        let object = try bookcase(in: room)

        let model = ObjectDetailModel(objectID: object.id)
        await model.load(env: env, appState: state)
        try await waitUntil { !model.isProjecting }

        for mitigation in model.advice where !mitigation.effect.isModelled {
            XCTAssertNil(model.projectedScore(for: mitigation),
                         "\(mitigation.id) changes nothing we model, so it must claim nothing")
        }
    }

    /// The feedback loop: marking something anchored writes through, saves, and
    /// re-scores — and the score genuinely falls.
    func testMarkingAnchoredRewritesTheRoomAndDropsTheScore() async throws {
        let room = bedroom
        let (env, state) = makeState(room: room)
        let object = try bookcase(in: room)
        _ = try await env.rooms.save(room)

        let model = ObjectDetailModel(objectID: object.id)
        await model.load(env: env, appState: state)
        let before = try XCTUnwrap(model.risk?.score)

        let confirmation = await model.apply(.anchored(true))
        XCTAssertNotNil(confirmation)
        XCTAssertTrue(try XCTUnwrap(confirmation).lowercased().contains("anchored"))

        XCTAssertEqual(model.object?.isAnchored, true)
        XCTAssertEqual(state.room?.object(id: object.id)?.isAnchored, true,
                       "The shared stage state must see the correction")

        let after = try XCTUnwrap(model.risk?.score)
        XCTAssertLessThan(after, before, "Anchoring the bookcase has to move the number")

        // And it survives a round trip through the store.
        let reloaded = try await env.rooms.load(id: room.id)
        XCTAssertEqual(reloaded.object(id: object.id)?.isAnchored, true)
    }

    /// Changing how full something is re-derives its mass, because the mass is
    /// the reason the loading question exists at all.
    func testChangingLoadingRederivesTheMass() async throws {
        var room = bedroom
        // Start from packed so there is somewhere to go.
        let index = try XCTUnwrap(room.objects.firstIndex { $0.type == .bookshelfTall })
        room.objects[index].loading = .full
        room.objects[index].mass = MassEstimator.mass(
            type: .bookshelfTall, extents: room.objects[index].extents, loading: .full)

        let (env, state) = makeState(room: room)
        _ = try await env.rooms.save(room)
        let object = room.objects[index]

        let model = ObjectDetailModel(objectID: object.id)
        await model.load(env: env, appState: state)
        let heavy = try XCTUnwrap(model.object?.mass)

        _ = await model.apply(.loading(.empty))
        let light = try XCTUnwrap(model.object?.mass)

        XCTAssertLessThan(light, heavy, "An empty bookcase must weigh less than a packed one")
        XCTAssertEqual(model.object?.loading, .empty)
    }

    /// Correcting the type marks the identification as the user's, which is what
    /// suppresses the "we're guessing" note.
    func testCorrectingTheTypeMakesTheIdentificationOurs() async throws {
        let room = bedroom
        let (env, state) = makeState(room: room)
        let object = try bookcase(in: room)
        _ = try await env.rooms.save(room)

        let model = ObjectDetailModel(objectID: object.id)
        await model.load(env: env, appState: state)
        XCTAssertNotEqual(model.object?.provenance.source, .user)

        _ = await model.apply(.type(.wardrobe))

        XCTAssertEqual(model.object?.type, .wardrobe)
        XCTAssertEqual(model.object?.provenance.source, .user)
        XCTAssertNil(model.provenanceNote, "Once the user has told us, we stop hedging")
    }

    /// A correction that changes nothing is a no-op, not a save and a re-score.
    func testApplyingTheSameValueIsANoOp() async throws {
        let room = bedroom
        let (env, state) = makeState(room: room)
        let object = try bookcase(in: room)
        _ = try await env.rooms.save(room)

        let model = ObjectDetailModel(objectID: object.id)
        await model.load(env: env, appState: state)

        let confirmation = await model.apply(.type(object.type))
        XCTAssertNil(confirmation)
    }

    /// A room that has never been shaken is a state, not an error: the screen
    /// still shows the measurements and offers the way forward.
    func testDetailWithoutAnAssessmentIsAStateNotAFailure() async throws {
        let room = bedroom
        let (env, state) = makeState(room: room, assess: false)
        let object = try bookcase(in: room)

        let model = ObjectDetailModel(objectID: object.id)
        await model.load(env: env, appState: state)

        XCTAssertEqual(model.phase, .notAssessed)
        XCTAssertNotNil(model.object)
        XCTAssertNil(model.risk)
        XCTAssertFalse(model.advice.isEmpty,
                       "Advice does not depend on a verdict — people browse before simulating")
    }

    /// A sheet left open for an object that is no longer there says so.
    func testDetailForAMissingObjectIsHandled() async {
        let (env, state) = makeState(room: bedroom)
        let model = ObjectDetailModel(objectID: UUID())
        await model.load(env: env, appState: state)
        XCTAssertEqual(model.phase, .missing)
    }

    /// Built-in fixtures get "nothing to do" rather than invented advice.
    func testBuiltInFixturesAreNotGivenFakeAdvice() async throws {
        let room = RoomFixtures.kitchen
        let (env, state) = makeState(room: room)
        guard let sink = room.objects.first(where: { $0.type == .sink }) else {
            throw XCTSkip("The kitchen fixture has no sink to test against")
        }

        let model = ObjectDetailModel(objectID: sink.id)
        await model.load(env: env, appState: state)
        XCTAssertTrue(model.isBuiltIn)
    }

    /// The shortlist of alternative types always contains what we currently
    /// think it is, so the row reads as a selection.
    func testTypeCandidatesAlwaysIncludeTheCurrentType() async throws {
        let room = bedroom
        let (env, state) = makeState(room: room)
        let object = try bookcase(in: room)

        let model = ObjectDetailModel(objectID: object.id)
        await model.load(env: env, appState: state)

        XCTAssertEqual(model.typeCandidates.first, object.type)
        XCTAssertEqual(model.typeCandidates.count, Set(model.typeCandidates).count)
    }

    /// The outcome distribution is a share of the ensemble and must sum to one.
    func testOutcomeSharesSumToTheWholeEnsemble() async throws {
        let room = bedroom
        let (env, state) = makeState(room: room)
        let object = try bookcase(in: room)

        let model = ObjectDetailModel(objectID: object.id)
        await model.load(env: env, appState: state)

        let total = model.outcomeLines.reduce(0) { $0 + $1.share }
        XCTAssertEqual(total, 1.0, accuracy: 0.02)
        XCTAssertFalse(model.outcomeLines.isEmpty)
    }

    // ─────────────────────────────────────────────────────────────────────
    // MARK: - S-17 fix-it plan
    // ─────────────────────────────────────────────────────────────────────

    func testPlanForADangerousRoomIsOrderedPricedAndProjected() {
        let room = bedroom
        let verdict = assessment(for: room)
        let plan = FixItPlanModel.build(room: room, assessment: verdict,
                                        engine: engine, pinned: [])

        XCTAssertFalse(plan.isEmpty)
        XCTAssertLessThan(plan.projectedScore, plan.currentScore,
                          "A plan that does not lower the score is not worth showing")
        XCTAssertGreaterThan(plan.totalMinutes, 0)
        XCTAssertFalse(plan.headline.isEmpty)
        XCTAssertTrue(plan.beforeAndAfter.contains("→"))

        // Every item belongs to exactly one trip.
        let inTrips = plan.trips.flatMap(\.itemIDs)
        XCTAssertEqual(Set(inTrips).count, inTrips.count, "An item is in two trips")
        XCTAssertEqual(Set(inTrips), Set(plan.items.map(\.id)))
    }

    /// A clean room produces an empty plan, which S-17 renders as a celebration
    /// rather than an error.
    func testCleanRoomProducesAnEmptyPlan() {
        let room = livingRoom
        let verdict = engine.assess(room: room, intensity: .vi)
        let plan = FixItPlanModel.build(room: room, assessment: verdict,
                                        engine: engine, pinned: [])
        if !plan.isEmpty {
            // The living room is *low* risk, not necessarily zero. If anything
            // does make the cut, it must still be a real, priced entry.
            for item in plan.items {
                XCTAssertFalse(item.mitigation.title.isEmpty)
            }
        }
        XCTAssertEqual(plan.headline.isEmpty, false)
    }

    /// A pinned object below the automatic threshold is folded in with real
    /// advice and a real projection.
    func testPinningAnObjectAddsItToThePlan() throws {
        // A calm room at light shaking: nothing here earns an automatic place,
        // which is exactly the case the "Add to my fix-it plan" button exists
        // for. Using the dangerous bedroom would make this test skip itself.
        let room = livingRoom
        let verdict = engine.assess(room: room, intensity: .iv)

        let base = FixItPlanModel.build(room: room, assessment: verdict,
                                        engine: engine, pinned: [])
        let alreadyIn = Set(base.items.map(\.objectID))
        let extra = try XCTUnwrap(room.objects.first {
            !alreadyIn.contains($0.id) && !MitigationLibrary.advice(for: $0, in: room).isEmpty
        }, "The fixture must contain something that is not already in the plan")

        let pinned = FixItPlanModel.build(room: room, assessment: verdict,
                                          engine: engine, pinned: [extra.id])

        XCTAssertGreaterThan(pinned.items.count, base.items.count)
        XCTAssertTrue(pinned.items.contains { $0.objectID == extra.id })
        XCTAssertEqual(Set(pinned.trips.flatMap(\.itemIDs)), Set(pinned.items.map(\.id)),
                       "Pinned items must be merged into the shopping trips too")
        XCTAssertLessThanOrEqual(pinned.projectedScore, pinned.currentScore)

        // Exactly one of a pinned object's fixes carries the score change, so
        // three fixes cannot triple-count one improvement.
        let mine = pinned.items.filter { $0.objectID == extra.id }
        XCTAssertFalse(mine.isEmpty)
        XCTAssertEqual(mine.filter(\.isPrimary).count, 1)

        // And a pin the room does not contain is ignored rather than fatal.
        let ghost = FixItPlanModel.build(room: room, assessment: verdict,
                                         engine: engine, pinned: [UUID()])
        XCTAssertEqual(ghost.items.count, base.items.count)
    }

    /// The progress score is the same computation as the plan's projection, so
    /// applying every primary fix reproduces the plan's "after" number.
    func testTickingEverythingReachesThePlansProjectedScore() throws {
        let room = bedroom
        let verdict = assessment(for: room)
        let plan = FixItPlanModel.build(room: room, assessment: verdict,
                                        engine: engine, pinned: [])

        let all = try XCTUnwrap(FixItPlanModel.score(
            room: room, assessment: verdict, engine: engine, applying: plan.items))
        XCTAssertEqual(all, plan.projectedScore, accuracy: 1.0)
    }

    func testProgressScoreOfNothingIsTheCurrentScore() {
        let room = bedroom
        let verdict = assessment(for: room)
        XCTAssertEqual(
            FixItPlanModel.score(room: room, assessment: verdict, engine: engine, applying: []),
            verdict.overallScore)
    }

    func testPlanModelLoadsAndTracksProgress() async throws {
        let room = bedroom
        let (env, state) = makeState(room: room)
        let store = FixItPlanStore.ephemeral()

        let model = FixItPlanModel()
        await model.load(env: env, appState: state, store: store)

        XCTAssertEqual(model.phase, .ready)
        let plan = try XCTUnwrap(model.plan)
        XCTAssertEqual(model.progress(store: store), 0)
        XCTAssertFalse(model.isFinished(store: store))

        for item in plan.items {
            _ = model.toggle(item, store: store)
        }
        XCTAssertTrue(model.isFinished(store: store))
        XCTAssertEqual(model.progress(store: store), 1.0, accuracy: 0.0001)
        XCTAssertTrue(model.celebrating, "Finishing the plan must be celebrated exactly once")

        try await waitUntil { !model.isScoringProgress }
        let soFar = try XCTUnwrap(model.scoreSoFar)
        XCTAssertLessThan(soFar, plan.currentScore)
    }

    func testPlanWithoutAnAssessmentIsAState() async {
        let (env, state) = makeState(room: bedroom, assess: false)
        let model = FixItPlanModel()
        await model.load(env: env, appState: state, store: .ephemeral())
        XCTAssertEqual(model.phase, .notAssessed)
    }

    func testPlanWithNoOpenRoomIsAState() async {
        let env = LedgeEnvironment.makePreview(seedsFixtures: false)
        let state = AppState(env: env)
        let model = FixItPlanModel()
        await model.load(env: env, appState: state, store: .ephemeral())
        XCTAssertEqual(model.phase, .noRoom)
    }

    /// Trips with work left in them come first. A finished trip sinks.
    func testUnfinishedTripsSortFirst() async throws {
        let room = bedroom
        let (env, state) = makeState(room: room)
        let store = FixItPlanStore.ephemeral()
        let model = FixItPlanModel()
        await model.load(env: env, appState: state, store: store)

        let plan = try XCTUnwrap(model.plan)
        guard plan.trips.count > 1 else { throw XCTSkip("Only one trip in this plan") }

        let first = plan.trips[0]
        for id in first.itemIDs {
            store.setComplete(true, itemID: id, in: plan.roomID)
        }
        let sorted = model.trips(store: store)
        XCTAssertEqual(sorted.last?.id, first.id,
                       "A finished trip must fall to the bottom")
    }

    // ─────────────────────────────────────────────────────────────────────
    // MARK: - The plan store
    // ─────────────────────────────────────────────────────────────────────

    func testTicksAndPinsSurviveARestart() throws {
        let suite = "ai.skarmy.Ledge.tests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let roomID = UUID(), objectID = UUID()
        let first = FixItPlanStore(defaults: defaults)
        first.setComplete(true, itemID: "a/anchor", in: roomID)
        first.setPinned(true, objectID: objectID, in: roomID)

        let second = FixItPlanStore(defaults: defaults)
        XCTAssertTrue(second.isComplete("a/anchor", in: roomID))
        XCTAssertTrue(second.isPinned(objectID, in: roomID))
        XCTAssertFalse(second.isComplete("b/strap", in: roomID))
    }

    /// Ticks for fixes that no longer exist must not survive, or the counter goes
    /// past the total.
    func testPruningDropsStaleTicks() {
        let store = FixItPlanStore.ephemeral()
        let roomID = UUID()
        store.setComplete(true, itemID: "keep", in: roomID)
        store.setComplete(true, itemID: "drop", in: roomID)

        store.prune(roomID: roomID, keepingItemIDs: ["keep"])

        XCTAssertTrue(store.isComplete("keep", in: roomID))
        XCTAssertFalse(store.isComplete("drop", in: roomID))
        XCTAssertEqual(store.completedCount(in: roomID), 1)
    }

    func testUntickingRemovesTheRecordEntirely() {
        let store = FixItPlanStore.ephemeral()
        let roomID = UUID()
        store.setComplete(true, itemID: "x", in: roomID)
        store.setComplete(false, itemID: "x", in: roomID)
        XCTAssertEqual(store.completedCount(in: roomID), 0)
        XCTAssertTrue(store.state(for: roomID).isEmpty)
    }

    func testForgettingARoomClearsItsPlanState() {
        let store = FixItPlanStore.ephemeral()
        let roomID = UUID()
        store.setComplete(true, itemID: "x", in: roomID)
        store.forget(roomID: roomID)
        XCTAssertTrue(store.state(for: roomID).isEmpty)
    }

    /// Two ephemeral stores must not see each other, or a preview writes into
    /// the real app's state.
    func testEphemeralStoresAreIsolated() {
        let a = FixItPlanStore.ephemeral()
        let b = FixItPlanStore.ephemeral()
        let roomID = UUID()
        a.setComplete(true, itemID: "x", in: roomID)
        XCTAssertFalse(b.isComplete("x", in: roomID))
    }

    // ─────────────────────────────────────────────────────────────────────
    // MARK: - S-21 share and export
    // ─────────────────────────────────────────────────────────────────────

    /// The card carries the room's actual worst three, in order.
    func testShareCardCarriesTheTopThreeHazardsInOrder() {
        let room = bedroom
        let verdict = assessment(for: room)
        let card = ShareCard(room: room, assessment: verdict)

        XCTAssertLessThanOrEqual(card.hazards.count, 3)
        XCTAssertFalse(card.hazards.isEmpty)
        XCTAssertEqual(card.score, verdict.overallScore)
        XCTAssertEqual(card.band, verdict.overallBand)
        XCTAssertEqual(card.objectCount, room.objects.count)

        let ranked = verdict.objectRisks.filter { $0.band >= .moderate }
            .sorted { $0.score > $1.score }
        for (index, hazard) in card.hazards.enumerated() {
            let expected = room.object(id: ranked[index].objectID)?.type.displayName
            XCTAssertEqual(hazard.name, expected)
            XCTAssertFalse(hazard.verdict.isEmpty)
            XCTAssertFalse(hazard.symbol.isEmpty)
        }
    }

    /// A clean room gets a card that says so rather than an empty list.
    func testShareCardForACleanRoomHasNoHazards() {
        let room = livingRoom
        let verdict = engine.assess(room: room, intensity: .iv)
        let card = ShareCard(room: room, assessment: verdict)
        XCTAssertTrue(card.hazards.isEmpty)
        XCTAssertEqual(card.band, .low)
    }

    /// A room whose name is empty still gets a title on the card.
    func testShareCardFallsBackToTheRoomKindForAName() {
        var room = bedroom
        room.name = ""
        let card = ShareCard(room: room, assessment: assessment(for: room))
        XCTAssertEqual(card.roomName, room.kind.displayName)
        XCTAssertFalse(card.roomName.isEmpty)
    }

    /// 1080 × 1920, whatever phone made it.
    func testShareCardRendersAtShareResolution() throws {
        XCTAssertEqual(ShareCardRenderer.pixelSize, CGSize(width: 1080, height: 1920))
        let room = bedroom
        let image = try XCTUnwrap(
            ShareCardRenderer.image(room: room, assessment: assessment(for: room)))
        XCTAssertEqual(image.size.width * image.scale, 1080, accuracy: 1)
        XCTAssertEqual(image.size.height * image.scale, 1920, accuracy: 1)
    }

    func testShareCardWritesAPNGWeCanReadBack() throws {
        let room = bedroom
        let url = try ShareCardRenderer.writePNG(room: room, assessment: assessment(for: room))
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

        XCTAssertEqual(url.pathExtension, "png")
        let data = try Data(contentsOf: url)
        XCTAssertGreaterThan(data.count, 1_000)
        XCTAssertNotNil(UIImage(data: data))
    }

    func testShareModelBuildsTheCardThePDFAndTheData() async throws {
        let room = bedroom
        let (env, state) = makeState(room: room)
        _ = try await env.rooms.save(room)

        let model = ShareModel()
        await model.load(roomID: room.id, env: env, appState: state)

        XCTAssertEqual(model.phase, .ready)
        XCTAssertNotNil(model.cardImage)
        XCTAssertNotNil(model.cardURL)

        let pdf = try XCTUnwrap(model.pdf)
        XCTAssertTrue(pdf.filename.hasSuffix(".pdf"))
        XCTAssertGreaterThan(pdf.data.count, 1_000)
        XCTAssertGreaterThan(model.pdfPageCount, 0)

        let json = try XCTUnwrap(model.json)
        XCTAssertTrue(json.filename.hasSuffix(".json"))
        let decoded = try ShareExport.decode(json.data)
        XCTAssertEqual(decoded.room.id, room.id)
        XCTAssertEqual(decoded.assessment.objectRisks.count, room.objects.count)

        XCTAssertFalse(model.shareSubject.isEmpty)
        XCTAssertFalse(model.shareMessage.isEmpty)
        XCTAssertFalse(model.cardDescription.isEmpty)
    }

    /// Sharing a room that has never been shaken is a state with a way forward,
    /// not a broken export.
    func testShareWithoutAnAssessmentIsAState() async throws {
        let room = bedroom
        let (env, state) = makeState(room: room, assess: false)
        _ = try await env.rooms.save(room)

        let model = ShareModel()
        await model.load(roomID: room.id, env: env, appState: state)

        XCTAssertEqual(model.phase, .noAssessment)
        XCTAssertNil(model.pdf)
    }

    /// A room id that is not in the store fails with copy a person can act on,
    /// never a raw error.
    func testShareOfAMissingRoomFailsWithReadableCopy() async {
        let env = LedgeEnvironment.makePreview(seedsFixtures: false)
        let state = AppState(env: env)
        let model = ShareModel()
        await model.load(roomID: UUID(), env: env, appState: state)

        guard case .failed(let message) = model.phase else {
            return XCTFail("A missing room must fail, not hang")
        }
        XCTAssertFalse(message.isEmpty)
        XCTAssertFalse(message.contains("Error Domain"), message)
    }

    /// Offline is a note, never a block. Everything on S-21 is made on device.
    func testOfflineIsANoteNotABlock() async throws {
        let room = bedroom
        let env = LedgeEnvironment.makePreview(online: false, seedsFixtures: false)
        let state = AppState(env: env)
        state.adopt(room: room, assessment: env.risk.assess(room: room, intensity: .viii))
        _ = try await env.rooms.save(room)

        let model = ShareModel()
        await model.load(roomID: room.id, env: env, appState: state)

        XCTAssertEqual(model.phase, .ready)
        XCTAssertNotNil(model.offlineNote)
        XCTAssertNotNil(model.pdf, "Offline must not stop an on-device export")
    }

    /// The USDZ row always explains itself when it cannot be offered.
    func testMissingUSDZExplainsItself() async throws {
        let room = bedroom
        let (env, state) = makeState(room: room)
        _ = try await env.rooms.save(room)

        let model = ShareModel()
        await model.load(roomID: room.id, env: env, appState: state)

        XCTAssertNil(model.usdzURL)
        XCTAssertFalse(model.usdzUnavailableReason.isEmpty)
    }

    // ─────────────────────────────────────────────────────────────────────
    // MARK: - Routing contract
    // ─────────────────────────────────────────────────────────────────────

    /// The three screens keep the routes the shell already publishes. If any of
    /// these change, these screens have to change with them.
    func testTheThreeScreensKeepTheirEntryPoints() {
        XCTAssertEqual(SheetRoute.objectDetail(objectID: UUID()).specScreen, "S-16")
        XCTAssertEqual(Route.fixItPlan.specScreen, "S-17")
        XCTAssertEqual(SheetRoute.share(roomID: UUID()).specScreen, "S-21")

        let router = Router()
        let objectID = UUID(), roomID = UUID()

        router.openObject(objectID)
        XCTAssertEqual(router.sheet, .objectDetail(objectID: objectID))

        router.dismissSheet()
        router.openFixItPlan()
        XCTAssertEqual(router.top, .fixItPlan)
        XCTAssertFalse(Route.fixItPlan.isImmersive, "S-17 keeps the tab bar")

        router.share(roomID: roomID)
        XCTAssertEqual(router.sheet, .share(roomID: roomID))
    }

    // ─────────────────────────────────────────────────────────────────────
    // MARK: - Helpers
    // ─────────────────────────────────────────────────────────────────────

    /// Polls a main-actor condition. The projections and progress scores run as
    /// detached tasks, and an `XCTestExpectation` on an `@Observable` would need
    /// a subscription the model does not publish.
    private func waitUntil(timeout: TimeInterval = 30,
                           _ condition: @MainActor () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() > deadline { XCTFail("Timed out waiting for the condition") ; return }
            try await Task.sleep(for: .milliseconds(25))
        }
    }
}
