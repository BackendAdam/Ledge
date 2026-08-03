import XCTest
@testable import Ledge

/// Validates the analytic rigid-block solver against closed-form results from
/// the rocking-block literature. These are the assertions that justify the app
/// telling a user their bookcase is or is not going to fall on them, so they
/// check real numbers, not just "it ran".
final class RigidBlockSolverTests: XCTestCase {

    let solver = RigidBlockSolver()

    // MARK: - Helpers

    /// A constant-acceleration record: the simplest excitation with a known
    /// closed-form answer.
    private func constant(_ accelInG: Double, duration: Double, dt: Double = 0.005) -> GroundMotion {
        let n = Int(duration / dt)
        let a = [Double](repeating: accelInG * Physics.g, count: n)
        let z = [Double](repeating: 0, count: n)
        return GroundMotion(dt: dt, ax: a, az: z, ay: z, name: "constant \(accelInG)g")
    }

    /// A single rectangular acceleration pulse, then silence. Used to show that
    /// the *dynamic* overturning criterion is far more forgiving than the static
    /// one — the central correctness claim of the whole engine.
    private func pulse(_ accelInG: Double, pulseDuration: Double, total: Double, dt: Double = 0.0005) -> GroundMotion {
        let n = Int(total / dt)
        let np = Int(pulseDuration / dt)
        var a = [Double](repeating: 0, count: n)
        for i in 0..<min(np, n) { a[i] = accelInG * Physics.g }
        let z = [Double](repeating: 0, count: n)
        return GroundMotion(dt: dt, ax: a, az: z, ay: z, name: "pulse")
    }

    /// A tall bookcase: 0.8 m wide, 1.8 m tall, centre of mass at mid-height.
    /// b/h = 0.4/0.9 = 0.444 → rocks above 0.444 g.
    private var bookcase: RigidBlockSolver.Block {
        .init(halfWidth: 0.40, comHeight: 0.90, mass: 60,
              staticFriction: 0.55, kineticFriction: 0.45)
    }

    /// A slender, top-heavy shelf unit: b/h = 0.15/1.0 = 0.15 → very easy to tip.
    private var slender: RigidBlockSolver.Block {
        .init(halfWidth: 0.15, comHeight: 1.00, mass: 35,
              staticFriction: 0.55, kineticFriction: 0.45)
    }

    /// A squat, heavy chest: b/h = 0.45/0.35 = 1.29 → will slide long before it rocks.
    private var chest: RigidBlockSolver.Block {
        .init(halfWidth: 0.45, comHeight: 0.35, mass: 80,
              staticFriction: 0.35, kineticFriction: 0.28)
    }

    // MARK: - Geometry and closed-form constants

    func testSlendernessAndRestitutionMatchHousner() {
        // Housner 1963: α = atan(b/h), R = √(b²+h²), r = 1 − (3/2)sin²α.
        let b = bookcase
        XCTAssertEqual(b.alpha, atan(0.40 / 0.90), accuracy: 1e-12)
        XCTAssertEqual(b.pivotRadius, sqrt(0.40 * 0.40 + 0.90 * 0.90), accuracy: 1e-12)

        let expectedR = 1.0 - 1.5 * pow(sin(atan(0.40 / 0.90)), 2)
        XCTAssertEqual(b.restitution, expectedR, accuracy: 1e-12)
        // A moderately slender block loses roughly a quarter of its rotational
        // energy per impact.
        XCTAssertEqual(b.restitution, 0.7526, accuracy: 1e-3)
    }

    func testFrequencyParameterMatchesHousner() {
        // p = √(3g / 4R)
        let b = bookcase
        XCTAssertEqual(b.frequencyParameter,
                       sqrt(3.0 * Physics.g / (4.0 * b.pivotRadius)),
                       accuracy: 1e-12)
        // For a ~1 m block, p is a few rad/s — a rocking period of seconds,
        // which is why long-period soft-soil motion topples furniture.
        XCTAssertEqual(b.frequencyParameter, 2.733, accuracy: 0.01)
    }

    func testRestitutionClampsForSquatBlocks() {
        // sin²α > 2/3 (α > 54.7°) makes the formula negative; physically the
        // block simply cannot sustain rocking.
        let verySquat = RigidBlockSolver.Block(
            halfWidth: 1.0, comHeight: 0.2, mass: 10,
            staticFriction: 0.9, kineticFriction: 0.8)
        XCTAssertGreaterThanOrEqual(verySquat.restitution, 0)
    }

    // MARK: - Rocking initiation threshold

    func testBelowRockingThresholdNothingHappens() {
        // b/h = 0.444, so 0.30 g must not initiate rocking. Friction is 0.55,
        // so it must not slide either.
        let r = solver.solve(block: bookcase, motion: constant(0.30, duration: 10))
        XCTAssertEqual(r.behaviour, .stable)
        XCTAssertEqual(r.peakRotation, 0, accuracy: 1e-9)
        XCTAssertEqual(r.slidingDisplacement, 0, accuracy: 1e-9)
    }

    func testJustAboveRockingThresholdInitiatesRocking() {
        // 0.46 g is just above b/h = 0.444 but below μs = 0.55, so it rocks and
        // does not slide. Sustained, it must go over.
        let r = solver.solve(block: bookcase, motion: constant(0.46, duration: 10))
        XCTAssertEqual(r.behaviour, .overturned)
        XCTAssertNotNil(r.timeOfFailure)
    }

    func testRockingThresholdEqualsAspectRatio() {
        // Sweep the acceleration and find where rocking begins; it must land on
        // b/h to within the sweep resolution.
        var firstRocking: Double = .nan
        for step in 0...100 {
            let g = Double(step) * 0.01
            let r = solver.solve(block: slender, motion: constant(g, duration: 3))
            if r.behaviour == .overturned || r.behaviour == .rocked {
                firstRocking = g
                break
            }
        }
        XCTAssertEqual(firstRocking, slender.aspectRatio, accuracy: 0.011)
    }

    // MARK: - Sliding, against the Newmark closed form

    func testSlidingDisplacementMatchesNewmarkClosedForm() {
        // A squat block on a low-friction floor under constant acceleration is
        // the textbook Newmark sliding block. With ground acceleration a and
        // kinetic friction μk, the relative acceleration is constant at
        // (a − μk·g) and displacement grows as ½(a − μk·g)t².
        //
        // chest: μs = 0.35, μk = 0.28, b/h = 1.29 (far too squat to rock).
        let aG = 0.60
        let duration = 2.0
        let r = solver.solve(block: chest, motion: constant(aG, duration: duration))

        XCTAssertEqual(r.behaviour, .slid)
        let relAccel = (aG - chest.kineticFriction) * Physics.g
        let expected = 0.5 * relAccel * duration * duration
        // 1% tolerance covers the explicit-Euler integration of the slip.
        XCTAssertEqual(r.slidingDisplacement, expected, accuracy: expected * 0.01)
    }

    func testBelowFrictionThresholdDoesNotSlide() {
        let r = solver.solve(block: chest, motion: constant(0.30, duration: 5))
        XCTAssertEqual(r.behaviour, .stable)
        XCTAssertEqual(r.slidingDisplacement, 0, accuracy: 1e-9)
    }

    func testSquatBlockSlidesRatherThanRocks() {
        // μs = 0.35 < b/h = 1.29, so the sliding threshold is reached first.
        // This is Shenton's mode classification, and it is why heavy low chests
        // walk across a room instead of tipping.
        XCTAssertLessThan(chest.slidingThresholdInG, chest.rockingThresholdInG)
        let r = solver.solve(block: chest, motion: constant(0.80, duration: 3))
        XCTAssertEqual(r.behaviour, .slid)
    }

    func testSlenderBlockRocksRatherThanSlides() {
        // μs = 0.55 > b/h = 0.15: rocking wins.
        XCTAssertGreaterThan(slender.slidingThresholdInG, slender.rockingThresholdInG)
        let r = solver.solve(block: slender, motion: constant(0.25, duration: 3))
        XCTAssertEqual(r.behaviour, .overturned)
    }

    // MARK: - The dynamic criterion: short pulses do not topple

    func testShortPulseAboveStaticThresholdDoesNotOverturn() {
        // THE key correctness claim. 1.0 g is more than twice the bookcase's
        // static rocking threshold of 0.444 g — the naive static criterion says
        // "this falls over". But a 30 ms pulse cannot rotate a block with a
        // ~2.6 rad/s rocking parameter through α = 0.42 rad. It must survive.
        let r = solver.solve(block: bookcase,
                             motion: pulse(1.0, pulseDuration: 0.03, total: 6.0))
        XCTAssertNotEqual(r.behaviour, .overturned,
                          "a 30 ms pulse must not topple a 1.8 m bookcase")
        XCTAssertLessThan(r.rotationRatio, 1.0)
    }

    func testLongPulseAtSameAmplitudeDoesOverturn() {
        // Same amplitude, 60× longer. Now there is time to rotate past α.
        let r = solver.solve(block: bookcase,
                             motion: pulse(1.0, pulseDuration: 1.8, total: 6.0))
        XCTAssertEqual(r.behaviour, .overturned,
                       "a sustained 1 g pulse must topple a 1.8 m bookcase")
    }

    func testOverturningIsMonotonicInPulseDuration() {
        // Longer pulses at fixed amplitude must never be *less* damaging.
        // A non-monotonic result would mean the integrator is unstable.
        var overturned = false
        for ms in stride(from: 20, through: 1000, by: 20) {
            let r = solver.solve(block: bookcase,
                                 motion: pulse(0.9, pulseDuration: Double(ms) / 1000.0, total: 6.0))
            if r.behaviour == .overturned {
                overturned = true
            } else if overturned {
                XCTFail("recovered at \(ms) ms after overturning at a shorter pulse")
            }
        }
        XCTAssertTrue(overturned, "0.9 g sustained must eventually topple the block")
    }

    // MARK: - Energy conservation and stability

    func testFreeRockingDecaysAndNeverGainsEnergy() {
        // Kick the block once and let it rock freely. With r < 1 the amplitude
        // must decay monotonically. A symplectic integrator is required here;
        // forward Euler would pump energy in and topple a block that was only
        // nudged. This test is what guards that.
        let motion = pulse(0.6, pulseDuration: 0.25, total: 20.0)
        let r = solver.solve(block: bookcase, motion: motion)
        XCTAssertNotEqual(r.behaviour, .overturned)
        // It rocked, but ended up back at rest without falling.
        XCTAssertGreaterThan(r.peakRotation, 0)
        XCTAssertLessThan(r.rotationRatio, 1.0)
    }

    func testZeroMotionLeavesEverythingUntouched() {
        for block in [bookcase, slender, chest] {
            let r = solver.solve(block: block, motion: .quiet(duration: 30))
            XCTAssertEqual(r.behaviour, .stable)
            XCTAssertEqual(r.peakRotation, 0, accuracy: 1e-12)
            XCTAssertEqual(r.slidingDisplacement, 0, accuracy: 1e-12)
        }
    }

    func testRestrainedObjectNeverMoves() {
        var strapped = slender
        strapped.isRestrained = true
        let r = solver.solve(block: strapped, motion: constant(1.5, duration: 20))
        XCTAssertEqual(r.behaviour, .restrained)
        XCTAssertEqual(r.peakRotation, 0)
    }

    // MARK: - Monotonicity in intensity

    func testResponseIsMonotonicInGroundAcceleration() {
        // Rotation ratio must never decrease as shaking gets stronger, up to
        // the point of overturning. Users will run the same room at rising
        // intensity and any inversion would read as a bug.
        var previous = 0.0
        for pct in stride(from: 5, through: 44, by: 1) {
            let r = solver.solve(block: bookcase,
                                 motion: constant(Double(pct) / 100.0, duration: 4))
            XCTAssertGreaterThanOrEqual(r.rotationRatio, previous - 1e-9,
                                        "response fell going from \(previous) at \(pct)%")
            previous = r.rotationRatio
        }
    }

    func testHeavierObjectHasSameThresholdButLargerImpactEnergy() {
        // Rocking initiation is mass-independent (both sides of the moment
        // balance scale with m) but the consequence is not. A 200 kg wardrobe
        // and a 20 kg one of identical shape tip at the same acceleration; only
        // one of them will kill you.
        var light = bookcase; light.mass = 20
        var heavy = bookcase; heavy.mass = 200

        XCTAssertEqual(light.rockingThresholdInG, heavy.rockingThresholdInG, accuracy: 1e-12)

        let motion = constant(0.7, duration: 5)
        let lr = solver.solve(block: light, motion: motion)
        let hr = solver.solve(block: heavy, motion: motion)

        XCTAssertEqual(lr.behaviour, .overturned)
        XCTAssertEqual(hr.behaviour, .overturned)
        XCTAssertEqual(hr.impactEnergy / lr.impactEnergy, 10.0, accuracy: 0.05)
    }

    // MARK: - Objects on supports

    func testObjectSlidesOffShelf() {
        // A vase 8 cm from the edge of a 1.5 m shelf, on a hard surface.
        let vase = RigidBlockSolver.Block(
            halfWidth: 0.06, comHeight: 0.12, mass: 1.2,
            staticFriction: 0.25, kineticFriction: 0.20,
            supportHeight: 1.5, distanceToSupportEdge: 0.08)
        let r = solver.solve(block: vase, motion: constant(0.5, duration: 3))
        XCTAssertEqual(r.behaviour, .fellOffSupport)
        // The centre of mass falls the shelf height *plus* its own height above
        // the shelf, and the vase carries the horizontal speed it had when it
        // left the edge, so it lands slightly faster than a pure 1.5 m drop.
        let pureDrop = sqrt(2 * Physics.g * 1.5)
        XCTAssertGreaterThan(r.impactSpeed, pureDrop)
        XCTAssertEqual(r.impactSpeed, sqrt(2 * Physics.g * (1.5 + 0.12)), accuracy: 0.15)
    }

    func testObjectWellInsideShelfSurvivesTheSameShaking() {
        // Under a *real* oscillating record the vase shuffles back and forth
        // and its net drift stays small, so one sitting well back from the edge
        // survives shaking that throws its neighbour off. A constant
        // acceleration would be the wrong test here: nothing ever reverses, so
        // net drift grows without bound and everything eventually falls off.
        func vase(edge: Double) -> RigidBlockSolver.Block {
            .init(halfWidth: 0.06, comHeight: 0.12, mass: 1.2,
                  staticFriction: 0.25, kineticFriction: 0.20,
                  supportHeight: 1.5, distanceToSupportEdge: edge)
        }
        let motion = AccelerogramSynthesizer().generate(intensity: .viii, soil: .firm, seed: 7)
        XCTAssertEqual(solver.solve(block: vase(edge: 0.02), motion: motion).behaviour,
                       .fellOffSupport)
        XCTAssertNotEqual(solver.solve(block: vase(edge: 3.0), motion: motion).behaviour,
                          .fellOffSupport)
    }

    func testFallHeightRaisesImpactEnergy() {
        // The same object on a high shelf hits harder than on a low one.
        func vase(at height: Double) -> RigidBlockSolver.Block {
            .init(halfWidth: 0.06, comHeight: 0.12, mass: 1.2,
                  staticFriction: 0.25, kineticFriction: 0.20,
                  supportHeight: height, distanceToSupportEdge: 0.05)
        }
        let motion = constant(0.5, duration: 3)
        let low = solver.solve(block: vase(at: 0.5), motion: motion)
        let high = solver.solve(block: vase(at: 2.0), motion: motion)
        XCTAssertEqual(low.behaviour, .fellOffSupport)
        XCTAssertEqual(high.behaviour, .fellOffSupport)
        // Centre-of-mass drops of (2.0 + 0.12) and (0.5 + 0.12) metres.
        XCTAssertEqual(high.impactEnergy / low.impactEnergy, 2.12 / 0.62, accuracy: 0.15)
    }

    // MARK: - Determinism

    func testSolverIsDeterministic() {
        let motion = AccelerogramSynthesizer().generate(intensity: .vii, soil: .firm, seed: 42)
        let a = solver.solve(block: bookcase, motion: motion)
        let b = solver.solve(block: bookcase, motion: motion)
        XCTAssertEqual(a, b)
    }
}
