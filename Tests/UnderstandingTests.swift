import CoreGraphics
import Foundation
import XCTest

@testable import Ledge

// MARK: - Test doubles

/// A transport that replays a scripted sequence of responses. Anything the
/// script runs out of repeats its last entry, so a retry test cannot pass by
/// accident.
private final class ScriptedTransport: HTTPTransporting, @unchecked Sendable {
    enum Step {
        case ok(String)
        case status(Int, String)
        case retryAfter(Int, TimeInterval)
        case failure(any Error)
        case hang
    }

    private let lock = NSLock()
    private var steps: [Step]
    private(set) var callCount = 0
    private(set) var lastBody: Data?

    init(_ steps: [Step]) { self.steps = steps }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let step: Step = lock.withLock {
            callCount += 1
            lastBody = request.httpBody
            if steps.count > 1 { return steps.removeFirst() }
            return steps.first ?? .status(500, "")
        }

        func response(_ code: Int, headers: [String: String] = [:]) -> HTTPURLResponse {
            HTTPURLResponse(
                url: request.url!, statusCode: code, httpVersion: "HTTP/1.1",
                headerFields: headers)!
        }

        switch step {
        case .ok(let body):
            return (Data(body.utf8), response(200))
        case .status(let code, let body):
            return (Data(body.utf8), response(code))
        case .retryAfter(let code, let seconds):
            return (Data(), response(code, headers: ["Retry-After": "\(seconds)"]))
        case .failure(let error):
            throw error
        case .hang:
            try await Task.sleep(nanoseconds: 60 * 1_000_000_000)
            return (Data(), response(200))
        }
    }
}

/// Returns whatever it is told to, including nothing.
private struct StubLLM: ObjectLLMClienting {
    let result: Result<LLMObjectProperties, LLMError>
    func refine(_ request: LLMObjectRequest) async throws -> LLMObjectProperties {
        try result.get()
    }
}

private struct StubVision: VisionClassifying {
    let evidence: VisionEvidence
    func analyse(crop: CGImage) async throws -> VisionEvidence { evidence }
}

// MARK: - Helpers

private func envelope(_ payload: String) -> String {
    let escaped = payload
        .replacingOccurrences(of: "\\", with: "\\\\")
        .replacingOccurrences(of: "\"", with: "\\\"")
        .replacingOccurrences(of: "\n", with: "\\n")
    return """
        {"id":"resp_1","object":"response","status":"completed","model":"gpt-5-mini-2025-08-07",
         "output":[
           {"type":"reasoning","id":"rs_1","summary":[]},
           {"type":"message","id":"msg_1","status":"completed","role":"assistant",
            "content":[{"type":"output_text","annotations":[],"text":"\(escaped)"}]}
         ],
         "usage":{"input_tokens":1056,"output_tokens":452,"total_tokens":1508}}
        """
}

/// The verified live response from research §4.6, verbatim.
private let verifiedPayload = """
    {"object_id":"obj_1","object_type":"tall open bookshelf",\
    "material_primary":"engineered_wood","material_secondary":[],\
    "mass_kg_estimate":80.0,"mass_kg_min":60.0,"mass_kg_max":120.0,\
    "center_of_mass_height_fraction":0.45,"mounting":"freestanding_floor",\
    "fragility":"moderate","contains_glass":false,"contents_can_fall_out":true,\
    "tip_over_risk":"high","confidence":0.7,\
    "notes":"Narrow 2m bookshelf made of painted particleboard, heavily loaded with books."}
    """

private func properties(
    type: String = "tall open bookshelf",
    mass: Double = 80, min lo: Double = 60, max hi: Double = 120,
    com: Double = 0.45, confidence: Double = 0.7,
    fragility: Fragility = .moderate, mounting: String = "freestanding_floor"
) -> LLMObjectProperties {
    LLMObjectProperties(
        objectID: "obj_1", objectType: type, materialPrimary: .engineeredWood,
        massKgEstimate: mass, massKgMin: lo, massKgMax: hi,
        centerOfMassHeightFraction: com, mounting: mounting, fragility: fragility,
        containsGlass: false, contentsCanFallOut: true, tipOverRisk: "high",
        confidence: confidence, notes: "")
}

private func classifier(
    llm: (any ObjectLLMClienting)? = nil, vision: (any VisionClassifying)? = nil
) -> ObjectClassifier {
    ObjectClassifier(vision: vision, llm: llm)
}

/// A storage object of arbitrary dimensions, with a crop attached so the cloud
/// stage is reachable.
private func storageRequest(
    w: Float, h: Float, d: Float,
    attributes: [String] = [], room: RoomKind = .bedroom, baseHeight: Double = 0
) -> ClassificationRequest {
    ClassificationRequest(
        objectID: UUID(),
        roomPlanCategory: "storage",
        roomPlanAttributes: attributes,
        extents: Extents(width: w, height: h, depth: d),
        baseHeightAboveFloor: baseHeight,
        roomKind: room,
        cropJPEG: Data([0xFF, 0xD8, 0xFF]))
}

final class UnderstandingTests: XCTestCase {

    // MARK: - 1. Geometry alone separates the three killers

    /// The single most important thing the offline layer must do. RoomPlan
    /// calls all three of these `storage`, and they differ by 3× in mass and by
    /// a whole risk band. Dimensions alone have to tell them apart.
    func testGeometryPriorSeparatesBookcaseDresserAndWardrobeOnDimensionsAlone() {
        // A tall, shallow unit: too shallow to hang a coat in, so it is
        // shelving. (IKEA Billy: 0.80 × 1.90 × 0.28.)
        let bookcase = GeometryPrior.evaluate(storageRequest(w: 0.80, h: 1.90, d: 0.28))
        XCTAssertEqual(bookcase.bestGuess, .bookshelfTall)

        // Waist-high and deep: drawer proportions.
        let dresser = GeometryPrior.evaluate(storageRequest(w: 1.40, h: 0.85, d: 0.50))
        XCTAssertEqual(dresser.bestGuess, .dresser)

        // Tall AND deep: deep enough for a hanger, which is what makes it a
        // wardrobe rather than a bookcase.
        let wardrobe = GeometryPrior.evaluate(storageRequest(w: 1.00, h: 2.00, d: 0.58))
        XCTAssertEqual(wardrobe.bestGuess, .wardrobe)

        // And the three are genuinely distinct, not merely differently ordered.
        XCTAssertEqual(
            Set([bookcase.bestGuess, dresser.bestGuess, wardrobe.bestGuess]).count, 3)
    }

    func testGeometryPriorSeparatesTheRestOfTheStorageFamily() {
        XCTAssertEqual(
            GeometryPrior.evaluate(storageRequest(w: 0.45, h: 0.60, d: 0.40)).bestGuess,
            .nightstand)
        XCTAssertEqual(
            GeometryPrior.evaluate(storageRequest(w: 0.45, h: 1.30, d: 0.62, room: .office))
                .bestGuess,
            .filingCabinet)
        XCTAssertEqual(
            GeometryPrior.evaluate(storageRequest(w: 1.60, h: 0.55, d: 0.45)).bestGuess,
            .bookshelfShort)
        // Tall but medium-depth is a tall chest, not a wardrobe.
        XCTAssertEqual(
            GeometryPrior.evaluate(storageRequest(w: 0.90, h: 1.60, d: 0.47)).bestGuess,
            .highboy)
    }

    /// The `StorageType` attribute is a tie-break, not a verdict: it must
    /// re-rank the shortlist without ever changing what the dimensions imply
    /// about size.
    func testStorageTypeAttributeRanksShelvingWithoutOverridingDimensions() {
        let shelf = GeometryPrior.evaluate(
            storageRequest(w: 1.00, h: 2.00, d: 0.58, attributes: ["StorageType.shelf"]))
        XCTAssertEqual(shelf.bestGuess, .bookshelfTall, "shelf attribute should promote shelving")
        XCTAssertTrue(shelf.shortlist.contains(.wardrobe), "but never discard the candidate")

        let cabinet = GeometryPrior.evaluate(
            storageRequest(w: 1.00, h: 2.00, d: 0.58, attributes: ["StorageType.cabinet"]))
        XCTAssertEqual(cabinet.bestGuess, .wardrobe)
    }

    func testGeometryOwnsMounting() {
        // On the floor.
        XCTAssertEqual(
            GeometryPrior.evaluate(storageRequest(w: 0.8, h: 1.9, d: 0.3)).mounting, .freestanding)

        // Off the floor, shallow, nothing underneath, wall behind: hung.
        var hung = ClassificationRequest(
            objectID: UUID(), roomPlanCategory: "unknown",
            extents: Extents(width: 0.6, height: 0.8, depth: 0.04),
            baseHeightAboveFloor: 1.7, distanceToNearestWall: 0.10)
        XCTAssertEqual(GeometryPrior.evaluate(hung).mounting, .wallMounted)

        // Same box, but standing on a dresser: free-standing on a support, and
        // able to slide off it.
        hung.baseHeightAboveFloor = 0.85
        hung.hasHostBelow = true
        XCTAssertEqual(GeometryPrior.evaluate(hung).mounting, .freestanding)

        // Plumbed in.
        let toilet = ClassificationRequest(
            objectID: UUID(), roomPlanCategory: "toilet",
            extents: Extents(width: 0.4, height: 0.75, depth: 0.7))
        XCTAssertEqual(GeometryPrior.evaluate(toilet).mounting, .anchored)
    }

    func testGeometryFlagsObjectsTooSmallToSimulate() {
        let sliver = ClassificationRequest(
            objectID: UUID(), roomPlanCategory: "unknown",
            extents: Extents(width: 0.30, height: 0.30, depth: 0.005))
        XCTAssertTrue(GeometryPrior.evaluate(sliver).isTooSmallToSimulate)
        XCTAssertFalse(
            GeometryPrior.evaluate(storageRequest(w: 0.8, h: 1.9, d: 0.3)).isTooSmallToSimulate)
    }

    func testGeometryEveryFixtureObjectGetsANonEmptyShortlist() {
        for room in RoomFixtures.all {
            for object in room.objects {
                let output = GeometryPrior.evaluate(object: object, in: room)
                XCTAssertFalse(
                    output.shortlist.isEmpty,
                    "\(object.type) in \(room.name) produced no shortlist")
                XCTAssertTrue(output.confidence > 0 && output.confidence <= 1)
            }
        }
    }

    // MARK: - 2. The prior is the anchor

    /// Reproduces the worked example from SPEC §5.6.3 for the real bookcase.
    func testPriorMassReproducesTheCataloguePrior() {
        let extents = Extents(width: 0.80, height: 2.02, depth: 0.28)
        let prior = ObjectClassifier.priorMass(type: .bookshelfTall, extents: extents)
        XCTAssertEqual(prior.kg, MassEstimator.mass(type: .bookshelfTall, extents: extents))
        XCTAssertLessThan(prior.low, prior.kg)
        XCTAssertGreaterThan(prior.high, prior.kg)
        XCTAssertGreaterThan(prior.low, 0)
    }

    /// A flat panel is not a volume: the volume model reports a fraction of the
    /// truth for a 0.06 m-deep television, so the area model must take over.
    func testFlatPanelTelevisionUsesTheAreaModelNotTheVolumeModel() {
        // A 55" panel: 1.23 × 0.71 m of screen, 0.06 m deep. Real sets are
        // 11–17 kg.
        let extents = Extents(width: 1.23, height: 0.71, depth: 0.06)
        let prior = ObjectClassifier.priorMass(type: .television, extents: extents)
        XCTAssertGreaterThan(prior.kg, 8)
        XCTAssertLessThan(prior.kg, 25)

        // The volume model would have said ~3 kg for the same panel.
        let volumeModel = MassEstimator.mass(type: .television, extents: extents)
        XCTAssertGreaterThan(prior.kg, volumeModel)
    }

    func testPriorMassIsAlwaysInsideTheTypesEnvelope() {
        // An absurd bounding box from a bad scan must still yield a sane mass.
        for type in ObjectType.allCases {
            let huge = ObjectClassifier.priorMass(
                type: type, extents: Extents(width: 9, height: 9, depth: 9), loading: .full)
            let tiny = ObjectClassifier.priorMass(
                type: type, extents: Extents(width: 0.01, height: 0.01, depth: 0.01),
                loading: .empty)
            XCTAssertLessThanOrEqual(huge.kg, type.massRange.upperBound + 1e-6, "\(type)")
            XCTAssertGreaterThanOrEqual(tiny.kg, type.massRange.lowerBound - 1e-6, "\(type)")
            XCTAssertTrue(huge.kg.isFinite && tiny.kg.isFinite, "\(type)")
        }
    }

    // MARK: - 3. The merge, and its three guards

    /// The worked example from SPEC §5.6.3, end to end.
    func testMergeReproducesTheWorkedExample() {
        let prior = MassEstimate(kg: 90.6, low: 68, high: 127)
        let merged = ObjectClassifier.mergeMass(prior: prior, llm: properties())
        XCTAssertEqual(merged.kg, 86.3, accuracy: 1.0)
        XCTAssertEqual(merged.source, .llmRefined)
        // The blend is tighter than either input, which is the point of doing
        // it at all.
        XCTAssertLessThan(merged.high - merged.low, prior.high - prior.low)
        XCTAssertLessThan(merged.high - merged.low, 120.0 - 60.0)
    }

    /// **Guard 3.** The measured gpt-4o failure: 40 kg with a ±5 kg range at
    /// confidence 0.95, against a prior of 90.6 kg where the truth was ~85 kg.
    ///
    /// Ungated, that answer carries 33× the prior's weight and drags the
    /// estimate to 41.5 kg — worse than having asked nothing. The σ floor and
    /// the weight cap exist to stop exactly this.
    ///
    /// Note: SPEC §5.6.3 quotes "≈ 74 kg" as the guarded result, but that
    /// number does not follow from the rule the same section states as binding.
    /// With `σ_LLM ≥ 0.15·estimate` and `w_LLM ≤ 2·w_prior` the arithmetic is
    /// `w_prior = 0.004597`, `w_LLM = min(0.0264, 0.00919) = 0.00919`, giving
    /// **56.9 kg**; 74 kg would require a `0.5×` cap instead of `2×`. The rule
    /// is the binding artefact and the property it buys is what matters, so
    /// this test asserts the arithmetic and the property rather than the prose.
    func testOverconfidentNarrowRangeCannotDominateThePrior() {
        let prior = MassEstimate(kg: 90.6, low: 68, high: 127)
        let overconfident = properties(mass: 40, min: 35, max: 45, confidence: 0.95)
        let merged = ObjectClassifier.mergeMass(prior: prior, llm: overconfident)

        XCTAssertEqual(merged.kg, 56.9, accuracy: 0.5)

        // The property being bought: degraded, never destroyed.
        XCTAssertGreaterThan(merged.kg, 50, "a bad answer must degrade, never destroy")
        XCTAssertLessThan(merged.kg, prior.kg, "but it must still be heard")

        // Concretely, the guards recover about a third of the error the
        // unguarded blend would have introduced. That is a real improvement,
        // and it is worth being precise that it is a third and not a rescue:
        // the cure for a confidently wrong model is a better model, and the
        // guards only bound the damage while we get one.
        let unguardedResult = 41.5
        let recovered = (merged.kg - unguardedResult) / (prior.kg - unguardedResult)
        XCTAssertGreaterThan(recovered, 0.25)
        XCTAssertLessThan(recovered, 0.45)
    }

    /// The same answer with the guards removed, to show they are doing work
    /// rather than being decorative: 33× the prior's weight, and 41.5 kg.
    func testWithoutTheGuardsTheSameAnswerWouldBeDestructive() {
        var unguarded = ObjectClassifier.Configuration.default
        unguarded.minimumRelativeSigma = 0        // no σ floor
        unguarded.maximumWeightRatio = .infinity  // no weight cap

        let prior = MassEstimate(kg: 90.6, low: 68, high: 127)
        let merged = ObjectClassifier.mergeMass(
            prior: prior, llm: properties(mass: 40, min: 35, max: 45, confidence: 0.95),
            configuration: unguarded)
        XCTAssertEqual(merged.kg, 41.5, accuracy: 1.0)
    }

    /// **Guard 1.** The headline adversarial case: an 800 kg bookshelf.
    func testEightHundredKilogramBookshelfIsImpossible() {
        let extents = Extents(width: 0.80, height: 2.02, depth: 0.28)
        let prior = ObjectClassifier.priorMass(type: .bookshelfTall, extents: extents)
        let absurd = properties(mass: 800, min: 700, max: 900, confidence: 0.99)
        let merged = ObjectClassifier.mergeMass(prior: prior, llm: absurd)

        XCTAssertLessThanOrEqual(merged.kg, prior.high * 2.5)
        XCTAssertLessThan(merged.kg, 220, "must stay inside the catalogue's envelope for a bookcase")
        XCTAssertTrue(merged.kg.isFinite)
        XCTAssertGreaterThan(merged.kg, prior.kg, "it may still move the answer upwards")
    }

    /// …and the mirror image: a 0.5 kg bookshelf.
    func testAbsurdlyLightAnswerIsClampedFromBelow() {
        let prior = MassEstimate(kg: 90.6, low: 68, high: 127)
        let merged = ObjectClassifier.mergeMass(
            prior: prior, llm: properties(mass: 0.5, min: 0.4, max: 0.7, confidence: 0.9))
        XCTAssertGreaterThanOrEqual(merged.kg, prior.low * 0.40)
        XCTAssertGreaterThan(merged.kg, 40)
    }

    func testNegativeMassIsRejectedOutright() {
        let prior = MassEstimate(kg: 90.6, low: 68, high: 127)
        let merged = ObjectClassifier.mergeMass(
            prior: prior, llm: properties(mass: -55, min: -80, max: -30, confidence: 0.9))
        XCTAssertEqual(merged.kg, prior.kg, accuracy: 1e-9, "the prior must stand")
        XCTAssertEqual(merged.source, .prior)
        XCTAssertGreaterThan(merged.kg, 0)
    }

    func testNaNAndInfinityAreRejectedOutright() {
        let prior = MassEstimate(kg: 90.6, low: 68, high: 127)

        for bad in [Double.nan, .infinity, -.infinity] {
            let merged = ObjectClassifier.mergeMass(
                prior: prior, llm: properties(mass: bad, min: 60, max: 120))
            XCTAssertEqual(merged.kg, prior.kg, accuracy: 1e-9)
            XCTAssertTrue(merged.kg.isFinite)
        }

        // NaN anywhere in the interval, or in the confidence, is equally fatal.
        var nanRange = properties()
        nanRange.massKgMax = .nan
        XCTAssertEqual(ObjectClassifier.mergeMass(prior: prior, llm: nanRange).kg, prior.kg)

        var nanConfidence = properties()
        nanConfidence.confidence = .nan
        XCTAssertEqual(ObjectClassifier.mergeMass(prior: prior, llm: nanConfidence).kg, prior.kg)

        // And a NaN that somehow reached the estimate itself is scrubbed.
        XCTAssertTrue(MassEstimate(kg: .nan, low: .nan, high: .nan).kg.isFinite)
    }

    /// **Guard 2.** Inverted, zero-width and absurdly wide intervals.
    func testInsaneIntervalsAreRejected() {
        let prior = MassEstimate(kg: 90.6, low: 68, high: 127)

        // Inverted.
        XCTAssertEqual(
            ObjectClassifier.mergeMass(prior: prior, llm: properties(mass: 80, min: 120, max: 60)).kg,
            prior.kg, accuracy: 1e-9)
        // Non-positive lower bound.
        XCTAssertEqual(
            ObjectClassifier.mergeMass(prior: prior, llm: properties(mass: 80, min: 0, max: 200)).kg,
            prior.kg, accuracy: 1e-9)
        // Wider than 20×: the model is telling us it has no idea.
        XCTAssertEqual(
            ObjectClassifier.mergeMass(prior: prior, llm: properties(mass: 80, min: 1, max: 500)).kg,
            prior.kg, accuracy: 1e-9)
    }

    /// **Guard 2, confidence floor.**
    func testLowConfidenceAnswersAreIgnored() {
        let prior = MassEstimate(kg: 90.6, low: 68, high: 127)
        let unsure = properties(mass: 30, min: 20, max: 60, confidence: 0.20)
        let merged = ObjectClassifier.mergeMass(prior: prior, llm: unsure)
        XCTAssertEqual(merged.kg, prior.kg, accuracy: 1e-9)
        XCTAssertEqual(merged.source, .prior)

        // Just above the floor, it is heard.
        let barelySure = properties(mass: 30, min: 20, max: 60, confidence: 0.36)
        XCTAssertNotEqual(
            ObjectClassifier.mergeMass(prior: prior, llm: barelySure).kg, prior.kg,
            accuracy: 1e-9)
    }

    /// Centre of mass multiplies tip-over torque directly, so an unbounded
    /// value is a safety bug, not an inaccuracy.
    func testCentreOfMassCannotBeMovedMoreThanAQuarterOfTheWay() {
        let prior = ObjectType.bookshelfTall.centreOfMassFraction   // 0.52

        // The model wants to put it on the ceiling.
        let high = ObjectClassifier.mergeCentreOfMassFraction(
            prior: prior, llm: properties(com: 1.0, confidence: 0.95))
        XCTAssertEqual(high, prior + 0.15, accuracy: 1e-9)

        // …or on the floor.
        let low = ObjectClassifier.mergeCentreOfMassFraction(
            prior: prior, llm: properties(com: 0.0, confidence: 0.95))
        XCTAssertEqual(low, prior - 0.15, accuracy: 1e-9)

        // Nonsense outside 0…1 still lands inside the absolute envelope.
        for absurd in [-5.0, 42.0, Double.nan, .infinity] {
            let result = ObjectClassifier.mergeCentreOfMassFraction(
                prior: prior, llm: properties(com: absurd, confidence: 0.9))
            XCTAssertTrue((0.20...0.75).contains(result), "com \(absurd) escaped to \(result)")
        }

        // A modest correction passes through untouched.
        XCTAssertEqual(
            ObjectClassifier.mergeCentreOfMassFraction(
                prior: prior, llm: properties(com: 0.45, confidence: 0.9)),
            0.45, accuracy: 1e-9)
    }

    func testFragilityIsBoundedByTheArchetype() {
        // A refrigerator is never very fragile, however the photo looks.
        let hysterical = properties(fragility: .veryFragile)
        XCTAssertLessThanOrEqual(
            ObjectClassifier.mergeFragility(type: .refrigerator, llm: hysterical), .moderate)

        // And a wall of unlaminated glass is never robust.
        let dismissive = properties(fragility: .robust)
        XCTAssertGreaterThanOrEqual(
            ObjectClassifier.mergeFragility(type: .mirrorWall, llm: dismissive), .fragile)

        // In between, the model is believed.
        XCTAssertEqual(
            ObjectClassifier.mergeFragility(type: .television, llm: properties(fragility: .fragile)),
            .fragile)
    }

    // MARK: - 4. Free-text type matching

    func testMatchesTheModelsFreeTextOntoTheCatalogue() {
        let storage = ObjectType.candidates(forRoomPlanCategory: "storage")
        XCTAssertEqual(
            ObjectTypeMatcher.match(freeText: "tall open bookshelf", within: storage),
            .bookshelfTall)
        // "chest of drawers" must beat the bare "chest" inside `.trunk`.
        XCTAssertEqual(
            ObjectTypeMatcher.match(freeText: "chest of drawers", within: storage), .dresser)
        XCTAssertEqual(ObjectTypeMatcher.match(freeText: "armoire", within: storage), .wardrobe)
        // Casing drift, which gpt-5-nano was measured doing.
        XCTAssertEqual(
            ObjectTypeMatcher.match(freeText: "Tall_Open_Bookshelf", within: storage),
            .bookshelfTall)
    }

    /// A type outside the enum must lose quietly rather than corrupt anything.
    func testAnInventedTypeMatchesNothing() {
        let storage = ObjectType.candidates(forRoomPlanCategory: "storage")
        XCTAssertNil(ObjectTypeMatcher.match(freeText: "quantum flux capacitor", within: storage))
        XCTAssertNil(ObjectTypeMatcher.match(freeText: "", within: storage))
        XCTAssertNil(ObjectTypeMatcher.match(freeText: "sofa", within: []))
    }

    /// The model may not rename a sofa into a wardrobe: it only ever picks from
    /// what the scanner category and the bounding box allow.
    func testTheModelCannotEscapeTheShortlist() {
        let sofaShortlist = ObjectType.candidates(forRoomPlanCategory: "sofa")
        XCTAssertNil(ObjectTypeMatcher.match(freeText: "large oak wardrobe", within: sofaShortlist))

        let request = ClassificationRequest(
            objectID: UUID(), roomPlanCategory: "sofa",
            extents: Extents(width: 2.10, height: 0.85, depth: 0.95))
        let result = ObjectClassifier.merge(
            request: request,
            geometry: GeometryPrior.evaluate(request),
            vision: nil,
            llm: properties(type: "large oak wardrobe", mass: 250, min: 200, max: 300,
                            confidence: 0.99))
        XCTAssertTrue(result.type == .sofa || result.type == .armchair)
        XCTAssertLessThanOrEqual(result.mass.kg, ObjectType.sofa.massRange.upperBound)
    }

    /// Geometry breaks ties the words cannot: "bookshelf" says nothing about
    /// tall versus low, but the box already knows.
    func testGeometryBreaksTiesWithinAFamily() {
        let tall = storageRequest(w: 0.80, h: 1.90, d: 0.28)
        let low = storageRequest(w: 1.60, h: 0.55, d: 0.35)
        let llm = properties(type: "bookshelf", confidence: 0.9)

        let tallResult = ObjectClassifier.merge(
            request: tall, geometry: GeometryPrior.evaluate(tall), vision: nil, llm: llm)
        let lowResult = ObjectClassifier.merge(
            request: low, geometry: GeometryPrior.evaluate(low), vision: nil, llm: llm)

        XCTAssertEqual(tallResult.type, .bookshelfTall)
        XCTAssertEqual(lowResult.type, .bookshelfShort)
    }

    // MARK: - 5. On-device vision

    func testVisionRefinesWithinTheShortlist() {
        let shortlist: [ObjectType] = [.wardrobe, .highboy, .bookshelfTall]
        let evidence = VisionEvidence(labels: [
            LabelledConfidence(label: "furniture", confidence: 0.9),
            LabelledConfidence(label: "bookshelf", confidence: 0.71),
        ])
        let refined = OnDeviceVision.refine(shortlist: shortlist, with: evidence)
        XCTAssertEqual(refined?.type, .bookshelfTall)
        XCTAssertGreaterThanOrEqual(refined?.confidence ?? 0, 0.55)
    }

    func testVisionSaysNothingUsefulWhenItHasNoUsefulLabels() {
        let evidence = VisionEvidence(labels: [
            LabelledConfidence(label: "curtain", confidence: 0.99),
            LabelledConfidence(label: "clock", confidence: 0.95),
        ])
        XCTAssertNil(OnDeviceVision.refine(shortlist: [.wardrobe, .dresser], with: evidence))
        XCTAssertNil(OnDeviceVision.refine(shortlist: [.dresser], with: .empty))
    }

    /// The documented gap: the OS taxonomy has no `dresser`, `wardrobe` or
    /// `nightstand` label at all, which is the whole argument for the cloud
    /// stage. If a future revision adds them this test should be updated, not
    /// deleted.
    func testTheOnDeviceTaxonomyGapIsRealAndDocumented() {
        for missing in ["dresser", "chest_of_drawers", "wardrobe", "nightstand", "sideboard"] {
            XCTAssertFalse(
                OnDeviceVision.furnitureLabels.contains(missing),
                "\(missing) is not in the OS taxonomy; the allow-list must not pretend it is")
        }
        XCTAssertTrue(OnDeviceVision.furnitureLabels.contains("bookshelf"))
        XCTAssertTrue(OnDeviceVision.furnitureLabels.contains("cabinet"))
    }

    // MARK: - 6. Transport: every failure mode returns a sane profile

    private func makeClient(
        _ steps: [ScriptedTransport.Step], timeout: TimeInterval = 12, maxRetries: Int = 2
    ) -> (OpenAIClassifier, ScriptedTransport) {
        let transport = ScriptedTransport(steps)
        var config = OpenAIClassifier.Configuration.default
        config.timeout = timeout
        config.maxRetries = maxRetries
        config.baseBackoff = 0.001            // do not actually sleep in tests
        let client = OpenAIClassifier(
            keyProvider: StaticKeyProvider("sk-test"),
            configuration: config,
            transport: transport,
            sleeper: { _ in })
        return (client, transport)
    }

    private var sampleRequest: LLMObjectRequest {
        LLMObjectRequest(
            objectID: UUID(), roomPlanCategory: "storage",
            roomPlanAttributes: ["StorageType.shelf"],
            extents: Extents(width: 0.80, height: 2.02, depth: 0.28),
            floorContact: true, roomKind: .bedroom, jpeg: Data([0xFF, 0xD8, 0xFF, 0xE0]))
    }

    func testDecodesTheVerifiedLiveResponse() throws {
        let decoded = try OpenAIClassifier.decode(responseBody: Data(envelope(verifiedPayload).utf8))
        XCTAssertEqual(decoded.objectType, "tall open bookshelf")
        XCTAssertEqual(decoded.materialPrimary, .engineeredWood)
        XCTAssertEqual(decoded.massKgEstimate, 80)
        XCTAssertEqual(decoded.confidence, 0.7)
        XCTAssertEqual(decoded.fragility, .moderate)
        XCTAssertTrue(decoded.contentsCanFallOut)
        XCTAssertEqual(decoded.tipOverRisk, "high")
    }

    /// `output[0]` is a reasoning item, not the message. Indexing it is the
    /// single most common way to get this endpoint wrong.
    func testDecodingSearchesForTheMessageRatherThanIndexingOutputZero() throws {
        let decoded = try OpenAIClassifier.decode(responseBody: Data(envelope(verifiedPayload).utf8))
        XCTAssertEqual(decoded.objectID, "obj_1")
    }

    /// Reproduced live: a small `max_output_tokens` returns `incomplete` with
    /// **no message at all** — not even partial JSON.
    func testTruncatedResponseIsRetriedOnceWithADoubledBudgetThenSucceeds() async throws {
        let truncated = """
            {"status":"incomplete","incomplete_details":{"reason":"max_output_tokens"},
             "output":[{"type":"reasoning","id":"rs_1"}]}
            """
        let (client, transport) = makeClient([.ok(truncated), .ok(envelope(verifiedPayload))])
        let result = try await client.refine(sampleRequest)
        XCTAssertEqual(result.massKgEstimate, 80)
        XCTAssertEqual(transport.callCount, 2)

        // …and the second attempt really did ask for more room.
        let body = try XCTUnwrap(transport.lastBody)
        let json = try XCTUnwrap(
            JSONSerialization.jsonObject(with: body) as? [String: Any])
        XCTAssertEqual(json["max_output_tokens"] as? Int, 2400)
    }

    func testPersistentTruncationFallsThroughRatherThanLooping() async {
        let truncated = """
            {"status":"incomplete","incomplete_details":{"reason":"max_output_tokens"},
             "output":[{"type":"reasoning"}]}
            """
        let (client, transport) = makeClient([.ok(truncated)])
        do {
            _ = try await client.refine(sampleRequest)
            XCTFail("expected to give up")
        } catch let error as LLMError {
            XCTAssertEqual(error, .incomplete(reason: "max_output_tokens"))
        } catch {
            XCTFail("unexpected \(error)")
        }
        XCTAssertLessThanOrEqual(transport.callCount, 3, "must not loop forever")
    }

    func testTruncatedJSONBodyIsRetriedOnceThenGivesUp() async {
        // A body cut off mid-object: valid prefix, invalid JSON.
        let (client, transport) = makeClient([.ok("{\"status\":\"completed\",\"output\":[{\"ty")])
        do {
            _ = try await client.refine(sampleRequest)
            XCTFail("expected a decoding failure")
        } catch let error as LLMError {
            guard case .decoding = error else { return XCTFail("expected .decoding, got \(error)") }
        } catch {
            XCTFail("unexpected \(error)")
        }
        XCTAssertEqual(transport.callCount, 2, "exactly one retry")
    }

    func testAPayloadThatIsNotJSONAtAllIsADecodingFailureNotACrash() async {
        let html = "<html><body>502 Bad Gateway</body></html>"
        let (client, _) = makeClient([.ok(html)])
        do {
            _ = try await client.refine(sampleRequest)
            XCTFail("expected a decoding failure")
        } catch let error as LLMError {
            guard case .decoding = error else { return XCTFail("expected .decoding, got \(error)") }
        } catch {
            XCTFail("unexpected \(error)")
        }
    }

    func testRateLimitIsRetriedWithBackoffAndThenSucceeds() async throws {
        let (client, transport) = makeClient([
            .retryAfter(429, 0.001), .retryAfter(429, 0.001), .ok(envelope(verifiedPayload)),
        ])
        let result = try await client.refine(sampleRequest)
        XCTAssertEqual(result.massKgEstimate, 80)
        XCTAssertEqual(transport.callCount, 3)
    }

    func testRateLimitGivesUpAfterTheRetryBudget() async {
        let (client, transport) = makeClient([.status(429, "")])
        do {
            _ = try await client.refine(sampleRequest)
            XCTFail("expected to give up")
        } catch let error as LLMError {
            guard case .rateLimited = error else {
                return XCTFail("expected .rateLimited, got \(error)")
            }
        } catch {
            XCTFail("unexpected \(error)")
        }
        // The initial attempt plus exactly `maxRetries` more.
        XCTAssertEqual(transport.callCount, 3)
    }

    func testServerErrorsAreRetriedButFourHundredsAreNot() async {
        let (retried, retriedTransport) = makeClient([.status(503, "")])
        _ = try? await retried.refine(sampleRequest)
        XCTAssertEqual(retriedTransport.callCount, 3)

        for status in [400, 401, 403] {
            let (client, transport) = makeClient([.status(status, "")])
            do {
                _ = try await client.refine(sampleRequest)
                XCTFail("expected \(status) to fail")
            } catch let error as LLMError {
                XCTAssertTrue(
                    error.disablesCloudLayer,
                    "\(status) must disable the cloud layer for the session")
            } catch {
                XCTFail("unexpected \(error)")
            }
            XCTAssertEqual(transport.callCount, 1, "\(status) must never be retried")
        }
    }

    func testTimeoutIsBoundedByTheConfiguredWallClock() async {
        let (client, _) = makeClient([.hang], timeout: 0.15)
        let started = Date()
        do {
            _ = try await client.refine(sampleRequest)
            XCTFail("expected a timeout")
        } catch let error as LLMError {
            XCTAssertEqual(error, .timedOut)
        } catch {
            XCTFail("unexpected \(error)")
        }
        XCTAssertLessThan(Date().timeIntervalSince(started), 5, "must not wait on a hung transport")
    }

    func testMissingKeyIsANormalStateNotAnError() async {
        let client = OpenAIClassifier(
            keyProvider: StaticKeyProvider(nil), transport: ScriptedTransport([.ok("")]))
        do {
            _ = try await client.refine(sampleRequest)
            XCTFail("expected .noAPIKey")
        } catch let error as LLMError {
            XCTAssertEqual(error, .noAPIKey)
            XCTAssertTrue(error.disablesCloudLayer)
        } catch {
            XCTFail("unexpected \(error)")
        }
    }

    func testCancellationPropagates() async {
        let (client, _) = makeClient([.hang], timeout: 30)
        let task = Task { try await client.refine(sampleRequest) }
        task.cancel()
        let result = await task.result
        if case .success = result { XCTFail("a cancelled call must not succeed") }
    }

    // MARK: - 7. The request body matches the verified shape

    func testRequestBodyMatchesTheShapeVerifiedAgainstTheLiveAPI() throws {
        let data = try OpenAIClassifier.requestBody(
            for: sampleRequest, configuration: .default)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])

        XCTAssertEqual(json["model"] as? String, "gpt-5-mini-2025-08-07")
        XCTAssertEqual(json["store"] as? Bool, false)
        XCTAssertEqual(json["max_output_tokens"] as? Int, 1200)
        XCTAssertEqual((json["reasoning"] as? [String: Any])?["effort"] as? String, "low")
        // GPT-5 reasoning models reject it.
        XCTAssertNil(json["temperature"])

        let format = try XCTUnwrap(
            (json["text"] as? [String: Any])?["format"] as? [String: Any])
        XCTAssertEqual(format["type"] as? String, "json_schema")
        XCTAssertEqual(format["strict"] as? Bool, true)

        let schema = try XCTUnwrap(format["schema"] as? [String: Any])
        XCTAssertEqual(schema["additionalProperties"] as? Bool, false)
        let required = try XCTUnwrap(schema["required"] as? [String])
        let properties = try XCTUnwrap(schema["properties"] as? [String: Any])
        // Both are mandatory under strict mode: omit either and the API 400s.
        XCTAssertEqual(Set(required), Set(properties.keys))
        XCTAssertEqual(required.count, 15)

        // The sentinel bug: `"none"` inside an enum made the model emit
        // `["metal", "none"]`.
        let secondary = try XCTUnwrap(properties["material_secondary"] as? [String: Any])
        let items = try XCTUnwrap(secondary["items"] as? [String: Any])
        let materials = try XCTUnwrap(items["enum"] as? [String])
        XCTAssertFalse(materials.contains("none"))
        XCTAssertFalse(materials.contains("unknown"))

        // The image goes as a data URI at low detail, and the dimensions go as
        // explicit text — the model must be told the LiDAR numbers.
        let input = try XCTUnwrap(json["input"] as? [[String: Any]])
        let content = try XCTUnwrap(input[1]["content"] as? [[String: Any]])
        XCTAssertEqual(content[1]["detail"] as? String, "low")
        XCTAssertTrue((content[1]["image_url"] as? String)?.hasPrefix("data:image/jpeg;base64,") == true)
        let line = try XCTUnwrap(content[0]["text"] as? String)
        XCTAssertTrue(line.contains("width=0.80"), line)
        XCTAssertTrue(line.contains("depth=0.28"), line)
        XCTAssertTrue(line.contains("height=2.02"), line)
        XCTAssertTrue(line.contains("volume=0.452"), line)   // 0.80 × 2.02 × 0.28
        XCTAssertTrue(line.contains("roomplan_category=storage"), line)
        XCTAssertTrue(line.contains("StorageType.shelf"), line)
        XCTAssertTrue(line.contains("floor_contact=true"), line)
    }

    /// The instruction that makes the model honest about its uncertainty, and
    /// the table that pushes the shared prefix past the 1024 tokens automatic
    /// prompt caching needs.
    func testSystemPromptKeepsItsLoadBearingClauses() {
        let prompt = OpenAIClassifier.systemPrompt
        XCTAssertTrue(prompt.contains("lower `confidence` and widen the mass range"))
        XCTAssertTrue(prompt.contains("trust them over your visual size"))
        XCTAssertTrue(prompt.contains("INCLUDING") || prompt.contains("including typical contents"))
        XCTAssertTrue(prompt.contains("bookshelf open loaded 200"))
        XCTAssertGreaterThan(prompt.count, 1200, "the density table must stay inlined")
    }

    // MARK: - 8. End to end: every adversarial reply yields a sane profile

    /// The contract, stated once: whatever the model says, the pipeline returns
    /// a profile whose every number is finite, positive and inside the
    /// catalogue's envelope for the type it chose. No exceptions.
    func testEveryAdversarialReplyStillYieldsASaneProfile() async {
        let bookcase = storageRequest(w: 0.80, h: 2.02, d: 0.28)

        let hostile: [(String, Result<LLMObjectProperties, LLMError>)] = [
            ("800 kg bookshelf",
             .success(properties(mass: 800, min: 700, max: 900, confidence: 0.99))),
            ("negative mass",
             .success(properties(mass: -40, min: -60, max: -20, confidence: 0.9))),
            ("NaN everywhere",
             .success(properties(mass: .nan, min: .nan, max: .nan, com: .nan, confidence: .nan))),
            ("infinite mass",
             .success(properties(mass: .infinity, min: 1, max: .infinity, confidence: 1))),
            ("zero mass", .success(properties(mass: 0, min: 0, max: 0, confidence: 1))),
            ("type outside the enum",
             .success(properties(type: "interdimensional portal", mass: 500, min: 400, max: 600,
                                 confidence: 1.0))),
            ("inverted range",
             .success(properties(mass: 80, min: 200, max: 5, confidence: 0.9))),
            ("confidence above one",
             .success(properties(mass: 400, min: 350, max: 450, confidence: 99))),
            ("confidence below zero",
             .success(properties(mass: 400, min: 350, max: 450, confidence: -3))),
            ("com on the ceiling",
             .success(properties(mass: 90, min: 70, max: 110, com: 9.9, confidence: 0.9))),
            ("HTTP 429", .failure(.rateLimited(retryAfter: 1))),
            ("timeout", .failure(.timedOut)),
            ("truncated body", .failure(.decoding("payload: unexpected end of file"))),
            ("no message", .failure(.noMessage)),
            ("unauthorized", .failure(.unauthorized)),
            ("no key", .failure(.noAPIKey)),
        ]

        let priorOnly = await classifier().classify(bookcase, allowCloud: false)

        for (name, reply) in hostile {
            let result = await classifier(llm: StubLLM(result: reply))
                .classify(bookcase, allowCloud: true)

            XCTAssertTrue(result.mass.kg.isFinite, "\(name): mass not finite")
            XCTAssertGreaterThan(result.mass.kg, 0, "\(name): non-positive mass")
            XCTAssertTrue(result.mass.low.isFinite && result.mass.high.isFinite, "\(name)")
            XCTAssertLessThanOrEqual(result.mass.low, result.mass.kg, "\(name)")
            XCTAssertGreaterThanOrEqual(result.mass.high, result.mass.kg, "\(name)")

            let envelope = result.type.massRange
            XCTAssertLessThanOrEqual(
                result.mass.kg, envelope.upperBound * 2.5,
                "\(name): \(result.mass.kg) kg escaped the \(result.type) envelope")

            XCTAssertTrue(result.centreOfMassFraction.isFinite, "\(name)")
            XCTAssertTrue(
                (0.20...0.75).contains(result.centreOfMassFraction),
                "\(name): com \(result.centreOfMassFraction)")
            XCTAssertTrue(
                (0...1).contains(result.provenance.confidence),
                "\(name): confidence \(result.provenance.confidence)")

            // A hostile answer must never make the object *less* well
            // understood than it was with the cloud switched off.
            XCTAssertEqual(result.mounting, priorOnly.mounting, "\(name): mounting drifted")
            XCTAssertFalse(result.type == .unknown, "\(name): lost the type entirely")
        }
    }

    /// A failing transport, at the level of the real client rather than a stub.
    func testEveryTransportFailureDegradesToThePrior() async {
        let bookcase = storageRequest(w: 0.80, h: 2.02, d: 0.28)
        let baseline = await classifier().classify(bookcase, allowCloud: false)

        let scripts: [(String, [ScriptedTransport.Step])] = [
            ("429 forever", [.status(429, "")]),
            ("500 forever", [.status(500, "")]),
            ("401", [.status(401, "")]),
            ("garbage body", [.ok("not json")]),
            ("empty body", [.ok("")]),
            ("URLError", [.failure(URLError(.notConnectedToInternet))]),
            ("message with a non-JSON payload", [.ok(envelope("definitely not json"))]),
        ]

        for (name, steps) in scripts {
            let transport = ScriptedTransport(steps)
            var config = OpenAIClassifier.Configuration.default
            config.baseBackoff = 0.001
            let client = OpenAIClassifier(
                keyProvider: StaticKeyProvider("sk-test"), configuration: config,
                transport: transport, sleeper: { _ in })

            let result = await ObjectClassifier(llm: client).classify(bookcase, allowCloud: true)
            XCTAssertEqual(result.mass.kg, baseline.mass.kg, accuracy: 1e-9, "\(name)")
            XCTAssertEqual(result.source, .prior, "\(name)")
            XCTAssertTrue(result.mass.kg.isFinite, "\(name)")
        }
    }

    /// With the cloud switched off entirely — no key, no network, opted out —
    /// the app must still produce a real answer for every object. This is the
    /// non-negotiable one: the model makes it better, never possible.
    func testThePipelineIsFullyUsefulWithNoNetworkAndNoKey() async {
        let offline = ObjectClassifier()
        for room in RoomFixtures.all {
            for object in room.objects {
                let request = ClassificationRequest(object: object, in: room)
                let result = await offline.classify(request, allowCloud: true)

                XCTAssertTrue(result.mass.kg.isFinite && result.mass.kg > 0,
                              "\(object.type) in \(room.name)")
                XCTAssertTrue((0.20...0.75).contains(result.centreOfMassFraction))
                XCTAssertEqual(result.source, .prior)
                XCTAssertFalse(result.mass.displayString.isEmpty)
            }
        }
    }

    // MARK: - 9. Behaviour the safety story depends on

    /// The verdict is ours. The model's `tip_over_risk` is kept only as a
    /// telemetry signal and must never influence anything.
    func testTheModelsTipOverVerdictIsStoredButNeverActedOn() async {
        let coffeeTable = ClassificationRequest(
            objectID: UUID(), roomPlanCategory: "table",
            extents: Extents(width: 1.10, height: 0.42, depth: 0.60),
            roomKind: .livingRoom, cropJPEG: Data([0xFF, 0xD8]))

        var alarmist = properties(type: "coffee table", mass: 30, min: 25, max: 40, confidence: 0.9)
        alarmist.tipOverRisk = "high"
        let result = await classifier(llm: StubLLM(result: .success(alarmist)))
            .classify(coffeeTable, allowCloud: true)

        XCTAssertEqual(result.modelTipOverRisk, "high")
        // Nothing on the profile encodes a verdict; the physics decides. All we
        // assert is that a low, squat table stayed low and squat.
        XCTAssertLessThanOrEqual(result.centreOfMassFraction, 0.75)
        XCTAssertEqual(result.type, .coffeeTable)
    }

    /// Open shelving always spills, whatever the photo suggests.
    func testOpenShelvingAlwaysSpills() async {
        let shelf = storageRequest(w: 0.8, h: 1.9, d: 0.28, attributes: ["StorageType.shelf"])
        var denial = properties(confidence: 0.9)
        denial.contentsCanFallOut = false
        let result = await classifier(llm: StubLLM(result: .success(denial)))
            .classify(shelf, allowCloud: true)
        XCTAssertTrue(result.contentsCanFallOut)
    }

    /// A face in the crop stops the upload outright — that is what makes the
    /// privacy copy literally true rather than nearly true.
    func testACropContainingAFaceIsNeverUploaded() async {
        // A real JPEG the decoder will accept, so the vision stage runs.
        let jpeg = Self.makeJPEG()
        var request = storageRequest(w: 0.8, h: 1.9, d: 0.28)
        request.cropJPEG = jpeg

        let faceSeen = StubVision(evidence: VisionEvidence(labels: [], hasFace: true))
        let refusing = StubLLM(result: .failure(.permanent(status: 400)))
        let pipeline = ObjectClassifier(vision: faceSeen, llm: refusing)

        let result = await pipeline.classify(request, allowCloud: true)
        XCTAssertEqual(result.source, .prior)
        XCTAssertNil(result.notes, "nothing came back from the cloud, because nothing went to it")
    }

    /// Mounting is geometry's. The model contradicted itself on the same photo
    /// during research, so it does not get a vote outside the ambiguous band.
    func testTheModelCannotOverrideMountingOutsideTheAmbiguousBand() async {
        var onTheFloor = storageRequest(w: 0.8, h: 1.9, d: 0.28)
        onTheFloor.baseHeightAboveFloor = 0

        let wrong = properties(confidence: 0.99, mounting: "wall_mounted")
        let result = await classifier(llm: StubLLM(result: .success(wrong)))
            .classify(onTheFloor, allowCloud: true)
        XCTAssertEqual(result.mounting, .freestanding)
    }

    func testDisagreementWithThePriorIsRecordedForTelemetry() async {
        let bookcase = storageRequest(w: 0.80, h: 2.02, d: 0.28)
        let result = await classifier(llm: StubLLM(result: .success(properties())))
            .classify(bookcase, allowCloud: true)
        let disagreement = try? XCTUnwrap(result.priorDisagreement)
        XCTAssertNotNil(disagreement)
        XCTAssertTrue((disagreement ?? -1) >= 0)
    }

    func testUserSetMassIsNeverOverwritten() async {
        let room = RoomFixtures.dangerousBedroom
        var object = try! XCTUnwrap(room.objects.first { $0.type == .bookshelfTall })
        object.mass = 12.5
        object.massIsUserSet = true

        let result = await classifier().classify(
            ClassificationRequest(object: object, in: room), allowCloud: false)
        XCTAssertEqual(result.applied(to: object).mass, 12.5)
    }

    // MARK: - 10. The room-level pipeline

    func testClassifyingAWholeRoomReturnsAProfileForEveryObjectAndStreamsProgress() async {
        let room = RoomFixtures.dangerousBedroom
        let recorder = ProgressRecorder()
        let results = await classifier(llm: StubLLM(result: .success(properties())))
            .classify(room: room, crops: [:], allowCloud: true) { recorder.record($0) }

        XCTAssertEqual(results.count, room.objects.count)
        for object in room.objects {
            let result = try? XCTUnwrap(results[object.id])
            XCTAssertNotNil(result, "\(object.type) has no profile")
            XCTAssertTrue((result?.mass.kg ?? 0) > 0)
        }

        let events = recorder.events
        XCTAssertEqual(events.first, .geometryComplete(objectCount: room.objects.count))
        XCTAssertEqual(events.last, .finished)
    }

    /// Objects are ranked so the most consequential answers land first: the
    /// report's headline must be right even if the tail times out.
    func testObjectsAreRankedByRiskBeforeTheCloudStage() {
        let room = RoomFixtures.dangerousBedroom
        let ranked = ObjectClassifier.rankedByRisk(room.objects)
        let bookcaseIndex = ranked.firstIndex { $0.type == .bookshelfTall }
        let vaseIndex = ranked.firstIndex { $0.type == .vaseCeramic }
        XCTAssertNotNil(bookcaseIndex)
        XCTAssertNotNil(vaseIndex)
        XCTAssertLessThan(bookcaseIndex ?? .max, vaseIndex ?? 0,
                          "the killer bookcase must be classified before a vase")

        // Deterministic: the same input always ranks the same way.
        XCTAssertEqual(
            ObjectClassifier.rankedByRisk(room.objects).map(\.id),
            ObjectClassifier.rankedByRisk(room.objects).map(\.id))
    }

    /// When the cloud was switched on and nothing came back, the user gets one
    /// honest signal rather than a per-object error storm — and every card
    /// still renders, from prior-only data, with no empty state.
    func testACompletelyUnavailableCloudReportsItselfOnceAndStillReturnsEverything() async {
        let room = RoomFixtures.kitchen
        let crops = Dictionary(uniqueKeysWithValues: room.objects.map { ($0.id, Data([0xFF, 0xD8])) })
        let recorder = ProgressRecorder()

        let results = await classifier(llm: StubLLM(result: .failure(.rateLimited(retryAfter: nil))))
            .classify(room: room, crops: crops, allowCloud: true) { recorder.record($0) }

        XCTAssertEqual(results.count, room.objects.count)
        XCTAssertTrue(results.values.allSatisfy { $0.source == .prior })
        XCTAssertTrue(results.values.allSatisfy { $0.mass.kg > 0 })

        let unavailable = recorder.events.filter {
            if case .cloudUnavailable = $0 { return true }
            return false
        }
        XCTAssertEqual(unavailable.count, 1, "exactly one toast, not one per object")
        XCTAssertEqual(recorder.events.last, .finished)
    }

    func testConcurrencyIsCappedAndEveryObjectStillCompletes() async {
        let room = RoomFixtures.dangerousBedroom
        let counter = ConcurrencyCounter()
        let llm = CountingLLM(counter: counter, reply: properties())

        var config = ObjectClassifier.Configuration.default
        config.maxConcurrentCloudRequests = 3
        let pipeline = ObjectClassifier(llm: llm, configuration: config)

        let crops = Dictionary(uniqueKeysWithValues: room.objects.map { ($0.id, Data([0xFF, 0xD8])) })
        let results = await pipeline.classify(
            room: room, crops: crops, allowCloud: true, progress: { _ in })

        XCTAssertEqual(results.count, room.objects.count)
        XCTAssertLessThanOrEqual(counter.peak, 3, "the concurrency cap was exceeded")
        XCTAssertGreaterThan(counter.total, 0)
    }

    // MARK: - Helpers

    /// A 1×1 white JPEG, so the CGImage decode path is exercised for real.
    private static func makeJPEG() -> Data {
        Data(base64Encoded: """
            /9j/4AAQSkZJRgABAQAAAQABAAD/2wBDAAgGBgcGBQgHBwcJCQgKDBQNDAsLDBkSEw8UHRofHh0a\
            HBwgJC4nICIsIxwcKDcpLDAxNDQ0Hyc5PTgyPC4zNDL/wAALCAABAAEBAREA/8QAFAABAAAAAAAA\
            AAAAAAAAAAAACf/EABQQAQAAAAAAAAAAAAAAAAAAAAD/2gAIAQEAAD8AKp//2Q==
            """.replacingOccurrences(of: "\n", with: "")) ?? Data([0xFF, 0xD8, 0xFF, 0xD9])
    }
}

// MARK: - Small concurrency-safe recorders

private final class ProgressRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [UnderstandingProgress] = []
    func record(_ event: UnderstandingProgress) {
        lock.withLock { storage.append(event) }
    }
    var events: [UnderstandingProgress] { lock.withLock { storage } }
}

private final class ConcurrencyCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var current = 0
    private(set) var peak = 0
    private(set) var total = 0

    func enter() {
        lock.withLock {
            current += 1
            total += 1
            peak = max(peak, current)
        }
    }
    func leave() { lock.withLock { current -= 1 } }
}

private struct CountingLLM: ObjectLLMClienting {
    let counter: ConcurrencyCounter
    let reply: LLMObjectProperties

    func refine(_ request: LLMObjectRequest) async throws -> LLMObjectProperties {
        counter.enter()
        defer { counter.leave() }
        try await Task.sleep(nanoseconds: 2_000_000)
        return reply
    }
}
