import XCTest
import SwiftUI
@testable import Ledge

/// Proves the onboarding illustrations actually put pixels on the screen.
///
/// These are `Canvas` drawings driven by a phase parameter, and every failure
/// mode they have is silent: a guard that returns early, a colour that matches
/// the background, a projection that puts the geometry off-canvas, or a frame
/// that collapses to nothing. None of that fails a build, and none of it fails
/// a normal unit test — the app just shows an empty hole where the hero should
/// be, which is exactly what shipped until this test was written.
@MainActor
final class HeroRenderTests: XCTestCase {

    private let size = CGSize(width: 340, height: 260)

    /// Renders a view and returns the fraction of pixels that differ from the
    /// app's ink background.
    private func inkCoverage<V: View>(of view: V) throws -> Double {
        let renderer = ImageRenderer(
            content: view
                .frame(width: size.width, height: size.height)
                .background(LedgeColor.ink))
        renderer.scale = 1
        let image = try XCTUnwrap(renderer.uiImage, "the view produced no image at all")
        let cg = try XCTUnwrap(image.cgImage)

        let width = cg.width, height = cg.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let context = CGContext(
            data: &pixels, width: width, height: height,
            bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        context?.draw(cg, in: CGRect(x: 0, y: 0, width: width, height: height))

        // The ink field is #1A0826. Anything meaningfully lighter than it is
        // something the illustration drew.
        var drawn = 0
        for i in stride(from: 0, to: pixels.count, by: 4) {
            let r = Int(pixels[i]), g = Int(pixels[i + 1]), b = Int(pixels[i + 2])
            if abs(r - 26) + abs(g - 8) + abs(b - 38) > 24 { drawn += 1 }
        }
        return Double(drawn) / Double(width * height)
    }

    // MARK: - Each hero draws

    func testRoomAssemblyHeroDrawsSomething() throws {
        // Mid-loop, the room is fully assembled and should occupy a serious
        // fraction of its canvas.
        let coverage = try inkCoverage(of: RoomAssemblyHero(phase: 0.6))
        XCTAssertGreaterThan(coverage, 0.05,
                             "the scan hero drew almost nothing — coverage \(coverage)")
    }

    func testTopplingHeroDrawsSomething() throws {
        let coverage = try inkCoverage(of: TopplingHero(phase: 0.6))
        XCTAssertGreaterThan(coverage, 0.05,
                             "the toppling hero drew almost nothing — coverage \(coverage)")
    }

    func testAnchorBracketHeroDrawsSomething() throws {
        let coverage = try inkCoverage(of: AnchorBracketHero(phase: 0.6))
        XCTAssertGreaterThan(coverage, 0.03,
                             "the anchor hero drew almost nothing — coverage \(coverage)")
    }

    // MARK: - Across the whole loop

    func testHeroesAreVisibleForMostOfTheirLoop() throws {
        // The loop veil deliberately fades the illustration in at the head and
        // out at the tail to hide the restart. Outside those two short windows
        // it must be solidly visible — if it is not, the page reads as broken
        // for most of the time a user is looking at it.
        for phase in stride(from: 0.15, through: 0.85, by: 0.1) {
            let coverage = try inkCoverage(of: RoomAssemblyHero(phase: phase))
            XCTAssertGreaterThan(coverage, 0.04,
                                 "the scan hero is blank at phase \(phase)")
        }
    }

    func testTheRestFrameIsNotBlank() throws {
        // Reduce Motion freezes each hero on its rest phase. That frame has to
        // stand on its own — it is the only thing those users ever see.
        for page in OnboardingPage.allCases {
            let coverage: Double
            switch page {
            case .scan: coverage = try inkCoverage(of: RoomAssemblyHero(phase: page.heroRestPhase))
            case .shake: coverage = try inkCoverage(of: TopplingHero(phase: page.heroRestPhase))
            case .fix: coverage = try inkCoverage(of: AnchorBracketHero(phase: page.heroRestPhase))
            }
            XCTAssertGreaterThan(coverage, 0.03,
                                 "\(page) has a blank Reduce Motion frame")
        }
    }

    // MARK: - The regression itself

    func testALoopingIllustrationIsNeverBlankBeforeItsClockStarts() throws {
        // This is the exact bug this file was written for. `LoopingIllustration`
        // used to render phase 0 until `onAppear` set its start date — and phase
        // 0 is inside the loop veil, where the illustration is deliberately
        // fully transparent. The result was a blank hero on the app's first
        // screen, with nothing logged and no test failing.
        //
        // A static render is the same situation as that first frame, so this
        // asserts the property directly: rendered without a running clock, the
        // wrapper must still show something.
        for page in OnboardingPage.allCases {
            let illustration = LoopingIllustration(
                duration: page.heroDuration,
                restPhase: page.heroRestPhase,
                isActive: true
            ) { phase -> AnyView in
                switch page {
                case .scan: return AnyView(RoomAssemblyHero(phase: phase))
                case .shake: return AnyView(TopplingHero(phase: phase))
                case .fix: return AnyView(AnchorBracketHero(phase: phase))
                }
            }
            let coverage = try inkCoverage(of: illustration)
            // The bar is "not blank", not "fully drawn": at the lead-in the
            // scan hero is only a few strokes into assembling its floor, which
            // is correct. Blank was exactly 0.0.
            XCTAssertGreaterThan(coverage, 0.003,
                                 "\(page)'s illustration renders blank without a clock")
        }
    }

    func testPhaseZeroIsDeliberatelyInvisible() throws {
        // The other half of the contract: phase 0 really is meant to be blank,
        // which is why nothing may ever render it. If this ever stops being
        // true, the guard above is no longer needed and should be revisited.
        XCTAssertEqual(Ease.loopVeil(0), 0, accuracy: 1e-9)
        XCTAssertEqual(Ease.loopVeil(1), 0, accuracy: 1e-9)
        XCTAssertGreaterThan(Ease.loopVeil(0.5), 0.99)
    }
}
