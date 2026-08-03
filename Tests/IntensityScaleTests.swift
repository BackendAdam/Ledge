import XCTest
@testable import Ledge

/// Pins the intensity conversions to the published sanity values so a future
/// refactor cannot silently move every number the app shows the user.
final class IntensityScaleTests: XCTestCase {

    // MARK: - Worden et al. (2012) GMICE

    func testWordenPGASanityValues() {
        // Published check values: MMI 5.0 → PGA 60.8 cm/s² = 0.062 g;
        //                         MMI 8.0 → PGA 396 cm/s²  = 0.40 g.
        XCTAssertEqual(IntensityScale.pgaInG(forMMI: 5.0), 0.062, accuracy: 0.002)
        XCTAssertEqual(IntensityScale.pgaInG(forMMI: 8.0), 0.404, accuracy: 0.01)
    }

    func testWordenPGVSanityValues() {
        // MMI 5.0 → PGV 4.6 cm/s; MMI 8.0 → PGV 41 cm/s.
        XCTAssertEqual(IntensityScale.pgvInMetresPerSecond(forMMI: 5.0) * 100, 4.6, accuracy: 0.2)
        XCTAssertEqual(IntensityScale.pgvInMetresPerSecond(forMMI: 8.0) * 100, 41.0, accuracy: 1.5)
    }

    func testPGAConversionRoundTrips() {
        for m in stride(from: 3.0, through: 9.5, by: 0.25) {
            let pga = IntensityScale.pgaInG(forMMI: m) * Physics.g
            XCTAssertEqual(IntensityScale.mmi(fromPGA: pga), m, accuracy: 1e-6,
                           "round trip failed at MMI \(m)")
        }
    }

    func testPGVConversionRoundTrips() {
        for m in stride(from: 3.0, through: 9.5, by: 0.25) {
            let pgv = IntensityScale.pgvInMetresPerSecond(forMMI: m)
            XCTAssertEqual(IntensityScale.mmi(fromPGV: pgv), m, accuracy: 1e-6,
                           "round trip failed at MMI \(m)")
        }
    }

    func testIntensityIsMonotonicInAmplitude() {
        var previous = 0.0
        for pct in stride(from: 0.1, through: 200.0, by: 0.5) {
            let m = IntensityScale.mmi(fromPGA: pct / 100.0 * Physics.g)
            XCTAssertGreaterThanOrEqual(m, previous - 1e-9)
            previous = m
        }
    }

    // MARK: - ShakeMap bins

    func testBinEdgesMatchShakeMap() {
        // USGS prints these edges in %g on every ShakeMap: 0.17 / 1.4 / 3.9 /
        // 9.2 / 18 / 34 / 65 / 124. Users will compare, so they must match.
        XCTAssertEqual(MercalliIntensity.iv.pgaRangeInG.lowerBound, 0.014, accuracy: 1e-9)
        XCTAssertEqual(MercalliIntensity.vi.pgaRangeInG.lowerBound, 0.092, accuracy: 1e-9)
        XCTAssertEqual(MercalliIntensity.vii.pgaRangeInG, 0.18...0.34)
        XCTAssertEqual(MercalliIntensity.ix.pgaRangeInG.lowerBound, 0.65, accuracy: 1e-9)
    }

    func testBinsAreContiguousAndOrdered() {
        let levels = MercalliIntensity.allCases
        for (a, b) in zip(levels, levels.dropFirst()) {
            XCTAssertEqual(a.pgaRangeInG.upperBound, b.pgaRangeInG.lowerBound, accuracy: 1e-12,
                           "gap between \(a.roman) and \(b.roman)")
            XCTAssertLessThan(a.representativePGAInG, b.representativePGAInG)
        }
    }

    func testRepresentativePGAFallsInsideItsOwnBin() {
        for level in MercalliIntensity.allCases {
            XCTAssertTrue(level.pgaRangeInG.contains(level.representativePGAInG),
                          "\(level.roman) midpoint \(level.representativePGAInG) outside \(level.pgaRangeInG)")
            XCTAssertEqual(IntensityScale.bin(forPGAInG: level.representativePGAInG), level)
        }
    }

    func testEveryLevelHasCompleteUserFacingCopy() {
        for level in MercalliIntensity.allCases {
            XCTAssertFalse(level.roman.isEmpty)
            XCTAssertFalse(level.shakingLabel.isEmpty)
            XCTAssertFalse(level.damageLabel.isEmpty)
            XCTAssertFalse(level.contentsDescription.isEmpty)
            XCTAssertFalse(level.reference.isEmpty)
        }
    }

    // MARK: - Ground motion prediction

    func testGMPEProducesPlausibleValues() {
        // A M6.7 at 10 km on firm soil is roughly the Northridge 1994 near-field
        // case, which recorded PGA in the 0.3–0.9 g band depending on station.
        let pga = IntensityScale.pgaInG(magnitude: 6.7, distanceKm: 10, soil: .firm)
        XCTAssertGreaterThan(pga, 0.20)
        XCTAssertLessThan(pga, 0.90)
    }

    func testGMPEDecaysWithDistance() {
        var previous = Double.greatestFiniteMagnitude
        for km in stride(from: 1.0, through: 200.0, by: 5.0) {
            let pga = IntensityScale.pgaInG(magnitude: 7.0, distanceKm: km, soil: .firm)
            XCTAssertLessThan(pga, previous)
            previous = pga
        }
    }

    func testGMPEGrowsWithMagnitude() {
        var previous = 0.0
        for m in stride(from: 4.0, through: 8.0, by: 0.25) {
            let pga = IntensityScale.pgaInG(magnitude: m, distanceKm: 20, soil: .firm)
            XCTAssertGreaterThan(pga, previous)
            previous = pga
        }
    }

    func testSoftSoilAmplifiesRelativeToRock() {
        let onRock = IntensityScale.pgaInG(magnitude: 6.5, distanceKm: 20, soil: .rock)
        let onSoft = IntensityScale.pgaInG(magnitude: 6.5, distanceKm: 20, soil: .soft)
        XCTAssertGreaterThan(onSoft, onRock)
    }

    func testGMPEIsCappedBelowTwoG() {
        XCTAssertLessThanOrEqual(IntensityScale.pgaInG(magnitude: 9.0, distanceKm: 0, soil: .soft), 2.0)
    }

    // MARK: - Floor amplification

    func testGroundFloorIsNotAmplified() {
        XCTAssertEqual(IntensityScale.floorAmplification(floor: 0, totalStoreys: 20), 1.0)
        XCTAssertEqual(IntensityScale.floorAmplification(floor: 0, totalStoreys: 1), 1.0)
    }

    func testLegacyLinearFormStillGivesThreeTimesAtTheRoof() {
        // ASCE 7-16 §13.3.1: a_p ∝ (1 + 2z/h), so z = h gives exactly 3×.
        XCTAssertEqual(IntensityScale.floorAmplificationASCE716(floor: 20, totalStoreys: 20), 3.0, accuracy: 1e-12)
        XCTAssertEqual(IntensityScale.floorAmplificationASCE716(floor: 10, totalStoreys: 20), 2.0, accuracy: 1e-12)
    }

    func testASCE722HeightFactorMatchesThePublishedTable() {
        // ASCE 7-22 §13.3.1 worked values at the roof (z/h = 1), driven by the
        // published fundamental periods for each structural system:
        //   1-storey wood house (T_a = 0.11 s) → H_f = 3.5
        //   3-storey wood       (T_a = 0.26 s) → H_f = 3.5
        //   6-storey concrete   (T_a = 0.55 s) → H_f = 3.29
        //   20-storey steel     (T_a = 1.60 s) → H_f = 2.57
        func hf(_ period: Double) -> Double {
            IntensityScale.floorAmplification(heightRatio: 1.0, fundamentalPeriod: period)
        }
        XCTAssertEqual(hf(0.11), 3.5, accuracy: 0.01)
        XCTAssertEqual(hf(0.26), 3.5, accuracy: 0.01)
        XCTAssertEqual(hf(0.55), 3.29, accuracy: 0.02)
        XCTAssertEqual(hf(1.60), 2.57, accuracy: 0.02)
    }

    func testAssumedPeriodErrsTowardsReportingMoreShaking() {
        // The app cannot see a building's structural system, so it assumes the
        // stiffest ("all other systems") coefficients. That must never produce
        // LESS amplification than a real, more flexible building would.
        for storeys in 1...30 {
            let assumed = IntensityScale.fundamentalPeriod(storeys: storeys)
            let flexible = 0.0724 * pow(Double(storeys) * 3.0, 0.8)   // steel moment frame
            XCTAssertLessThanOrEqual(assumed, flexible,
                                     "assumed period exceeds a steel frame's at \(storeys) storeys")
            XCTAssertGreaterThanOrEqual(
                IntensityScale.floorAmplification(heightRatio: 1, fundamentalPeriod: assumed),
                IntensityScale.floorAmplification(heightRatio: 1, fundamentalPeriod: flexible))
        }
    }

    func testStiffLowRiseWhipsHarderThanATallTower() {
        // The physically correct trend, and the reason for preferring 7-22:
        // the legacy linear form says every building amplifies identically.
        let house = IntensityScale.floorAmplification(floor: 2, totalStoreys: 2)
        let tower = IntensityScale.floorAmplification(floor: 20, totalStoreys: 20)
        XCTAssertGreaterThan(house, tower)
    }

    func testAmplificationIsMonotonicUpTheBuilding() {
        var previous = 0.0
        for floor in 0...30 {
            let a = IntensityScale.floorAmplification(floor: floor, totalStoreys: 30)
            XCTAssertGreaterThanOrEqual(a, previous)
            previous = a
        }
    }

    func testFundamentalPeriodMatchesASCE() {
        // ASCE 7-16 Eq. 12.8-7, SI form T = 0.0488·h^0.75.
        // A 2-storey house (6 m) → ~0.19 s; a 20-storey tower (60 m) → ~1.05 s.
        XCTAssertEqual(IntensityScale.fundamentalPeriod(storeys: 2), 0.187, accuracy: 0.01)
        XCTAssertEqual(IntensityScale.fundamentalPeriod(storeys: 20), 1.052, accuracy: 0.02)
    }

    // MARK: - Synthesised ground motion

    func testSynthesisedMotionHitsItsTargetPGA() {
        let synth = AccelerogramSynthesizer()
        for level in MercalliIntensity.allCases {
            let motion = synth.generate(intensity: level, soil: .firm, seed: 1)
            XCTAssertEqual(motion.pgaInG, level.representativePGAInG,
                           accuracy: level.representativePGAInG * 0.001,
                           "\(level.roman) missed its target PGA")
        }
    }

    func testSynthesisedMotionIsReproducible() {
        let synth = AccelerogramSynthesizer()
        let a = synth.generate(intensity: .vii, soil: .medium, seed: 99)
        let b = synth.generate(intensity: .vii, soil: .medium, seed: 99)
        XCTAssertEqual(a.ax, b.ax)
        XCTAssertEqual(a.az, b.az)
        XCTAssertEqual(a.ay, b.ay)
    }

    func testDifferentSeedsGiveDifferentRecords() {
        let synth = AccelerogramSynthesizer()
        let a = synth.generate(intensity: .vii, soil: .firm, seed: 1)
        let b = synth.generate(intensity: .vii, soil: .firm, seed: 2)
        XCTAssertNotEqual(a.ax, b.ax)
        // But both must still hit the same target amplitude.
        XCTAssertEqual(a.pgaInG, b.pgaInG, accuracy: 1e-6)
    }

    func testGroundComesToRest() {
        // Baseline correction must leave a bounded, near-zero residual velocity;
        // otherwise the simulated room drifts away across the screen.
        let motion = AccelerogramSynthesizer().generate(intensity: .ix, soil: .soft, seed: 5)
        var vx = 0.0, vz = 0.0
        for i in 1..<motion.sampleCount {
            vx += 0.5 * (motion.ax[i] + motion.ax[i - 1]) * motion.dt
            vz += 0.5 * (motion.az[i] + motion.az[i - 1]) * motion.dt
        }
        let residual = (vx * vx + vz * vz).squareRoot()
        XCTAssertLessThan(residual, 0.05 * motion.pgv,
                          "residual ground velocity \(residual) m/s is too large")
    }

    func testMotionIsNonstationary() {
        // The Jennings envelope must actually shape the record: the first
        // half-second has to be far quieter than the strong-motion plateau.
        let motion = AccelerogramSynthesizer().generate(intensity: .viii, soil: .firm, seed: 3)
        let early = (0..<Int(0.5 / motion.dt)).map { abs(motion.ax[$0]) }.max() ?? 0
        XCTAssertLessThan(early, motion.pga * 0.25)
    }

    func testStrongerIntensityShakesForLonger() {
        let synth = AccelerogramSynthesizer()
        let weak = synth.generate(intensity: .iv, soil: .firm, seed: 1)
        let strong = synth.generate(intensity: .ix, soil: .firm, seed: 1)
        XCTAssertGreaterThan(strong.significantDuration, weak.significantDuration)
        XCTAssertGreaterThan(strong.ariasIntensity, weak.ariasIntensity)
    }

    func testSoftSoilShiftsEnergyToLongerPeriods() {
        // Soft soil has a lower dominant frequency, so for the same PGA the
        // record carries more velocity — which is what actually topples
        // furniture. This is the single most important site effect for the app.
        let synth = AccelerogramSynthesizer()
        let onRock = synth.generate(intensity: .vii, soil: .rock, seed: 11)
        let onSoft = synth.generate(intensity: .vii, soil: .soft, seed: 11)
        XCTAssertEqual(onRock.pgaInG, onSoft.pgaInG, accuracy: 1e-6)
        XCTAssertGreaterThan(onSoft.pgv, onRock.pgv * 1.5)
    }

    func testSyntheticIntensityAgreesWithItsTargetLevel() {
        // Round trip through the physics: generate a record for level N, then
        // ask the GMICE what intensity that record represents. It must come
        // back within one bin, or the app is showing a number it does not honour.
        let synth = AccelerogramSynthesizer()
        for level in MercalliIntensity.allCases {
            let motion = synth.generate(intensity: level, soil: .firm, seed: 21)
            let measured = IntensityScale.intensity(for: motion)
            XCTAssertLessThanOrEqual(abs(measured.rawValue - level.rawValue), 1,
                                     "\(level.roman) synthesised as \(measured.roman)")
        }
    }

    func testVerticalComponentIsTwoThirdsOfHorizontal() {
        // The classic Newmark vertical-to-horizontal ratio.
        let motion = AccelerogramSynthesizer().generate(intensity: .viii, soil: .firm, seed: 4)
        let peakVertical = motion.ay.map(abs).max() ?? 0
        XCTAssertEqual(peakVertical / motion.pga, 2.0 / 3.0, accuracy: 0.25)
    }

    func testQuietMotionIsTrulyQuiet() {
        let quiet = GroundMotion.quiet(duration: 5)
        XCTAssertEqual(quiet.pga, 0)
        XCTAssertEqual(quiet.pgv, 0)
        XCTAssertEqual(quiet.ariasIntensity, 0)
    }
}
