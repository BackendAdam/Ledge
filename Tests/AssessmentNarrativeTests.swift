import XCTest
@testable import Ledge

/// Renders a complete assessment as the plain text a user would read, and checks
/// it end to end.
///
/// The numeric tests elsewhere prove the physics is right. This one protects
/// something equally important and much easier to break by accident: that what
/// the app actually *says* is accurate, specific, and in plain English. A
/// verdict a user cannot understand is not a verdict.
final class AssessmentNarrativeTests: XCTestCase {

    private func narrative(for room: ScannedRoom, at intensity: MercalliIntensity) -> String {
        let assessment = RiskEngine().assess(room: room, intensity: intensity)
        var lines: [String] = []
        lines.append("\(room.name) — \(room.kind.displayName)")
        lines.append(room.building.summary)
        lines.append(String(
            format: "Intensity %@ (%@): ground %.3f g, floor %.3f g after %.2f× amplification",
            intensity.roman, intensity.shakingLabel,
            assessment.groundAccelerationInG, assessment.floorAccelerationInG,
            room.building.floorAmplification))
        lines.append(String(format: "Room score %.0f — %@",
                            assessment.overallScore, assessment.overallBand.displayName))
        lines.append("")

        for risk in assessment.objectRisks.sorted(by: { $0.score > $1.score }) {
            guard let object = room.object(id: risk.objectID) else { continue }
            lines.append(String(
                format: "%@ · %.0f kg · %@ %.0f — %@",
                object.type.displayName, object.mass,
                risk.band.displayName, risk.score, risk.band.action))
            lines.append(String(
                format: "    %@, %.0f%% likely, ~%.0f J on impact",
                risk.dominantBehaviour.rawValue, risk.likelihood * 100, risk.impactEnergy))
            for reason in risk.reasons { lines.append("    · \(reason)") }
            if let override = risk.overrideReason { lines.append("    ! \(override)") }
            lines.append("")
        }
        return lines.joined(separator: "\n")
    }

    func testBedroomNarrativeIsAccurateAndReadable() {
        let room = RoomFixtures.dangerousBedroom
        let text = narrative(for: room, at: .vii)
        print("\n\(text)")

        // The headline facts a user must be able to read off the screen.
        XCTAssertTrue(text.contains("Bedroom"))
        XCTAssertTrue(text.contains("Intensity VII (Very strong)"))
        XCTAssertTrue(text.contains("Severe"), "the bedroom must report a severe hazard")
        XCTAssertTrue(text.contains("Tall bookshelf"))
        XCTAssertTrue(text.contains("reaches the bed"),
                      "the bookcase must say what it lands on")

        // Nothing may leak developer language or unformatted values into copy.
        for forbidden in ["Optional(", "nan", "inf", "nonstructural", "overturning moment",
                          "coefficient", "Error", "TODO", "nil"] {
            XCTAssertFalse(text.contains(forbidden),
                           "user-facing text leaked \"\(forbidden)\"")
        }
    }

    func testEveryFixtureProducesCleanCopyAtEveryIntensity() {
        for room in RoomFixtures.all {
            for intensity in MercalliIntensity.allCases {
                let text = narrative(for: room, at: intensity)
                XCTAssertFalse(text.contains("nan"), "\(room.name) at \(intensity.roman) printed NaN")
                XCTAssertFalse(text.contains("-0 "), "\(room.name) printed a negative zero")
                XCTAssertFalse(text.contains("  ·  "), "\(room.name) has an empty reason line")
                // Every sentence in every reason must be a real sentence.
                let assessment = RiskEngine().assess(room: room, intensity: intensity)
                for risk in assessment.objectRisks {
                    for reason in risk.reasons {
                        XCTAssertGreaterThan(reason.count, 12, "reason too short: \"\(reason)\"")
                        XCTAssertTrue(reason.hasSuffix(".") || reason.hasSuffix("!"),
                                      "reason is not a sentence: \"\(reason)\"")
                        XCTAssertTrue(reason.first?.isUppercase ?? false,
                                      "reason does not start with a capital: \"\(reason)\"")
                    }
                }
            }
        }
    }

    func testTheSafeRoomReadsAsReassuringRatherThanAlarming() {
        // A tool that flags everything is a tool people stop believing. The
        // living room at moderate shaking must say so plainly.
        let assessment = RiskEngine().assess(room: RoomFixtures.safeLivingRoom, intensity: .v)
        XCTAssertEqual(assessment.overallBand, .low)
        XCTAssertTrue(assessment.risksNeedingAction.isEmpty,
                      "the safe living room should need no action at MMI V")
    }

    func testNumbersShownToUsersAreInSensibleRanges() {
        for room in RoomFixtures.all {
            let assessment = RiskEngine().assess(room: room, intensity: .viii)
            XCTAssertGreaterThan(assessment.floorAccelerationInG, 0)
            XCTAssertLessThan(assessment.floorAccelerationInG, 5.0,
                              "floor acceleration above 5 g is not physical")
            for risk in assessment.objectRisks {
                let object = room.object(id: risk.objectID)!
                XCTAssertLessThan(risk.impactEnergy, 100_000,
                                  "\(object.type.displayName) reports an absurd impact energy")
                XCTAssertGreaterThan(risk.movementThresholdInG, 0)
                XCTAssertLessThan(risk.movementThresholdInG, 10,
                                  "\(object.type.displayName) needs an impossible \(risk.movementThresholdInG) g to move")
            }
        }
    }
}
