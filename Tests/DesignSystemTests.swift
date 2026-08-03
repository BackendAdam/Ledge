//
//  DesignSystemTests.swift
//  LedgeTests
//
//  These tests protect the three things about the design system that fail
//  *silently* — i.e. the app still builds, still runs, and just quietly looks
//  wrong or becomes unreadable:
//
//   1. A bundled font that is not registered in `UIAppFonts` falls back to the
//      system face with no error of any kind.
//   2. A risk band ramp that is not separated in luminance is invisible to a
//      deuteranope or protanope, and nothing in the build will tell you.
//   3. A token pair that drops below WCAG AA is unreadable in sunlight, and
//      nothing in the build will tell you that either.
//

import XCTest
import SwiftUI
import UIKit
@testable import Ledge

final class DesignSystemTests: XCTestCase {

    // ─────────────────────────────────────────────────────────────────────
    // MARK: - Colour maths (real implementations, per WCAG 2.1)
    // ─────────────────────────────────────────────────────────────────────

    /// sRGB components of a token, in the 0…1 range.
    private func components(_ color: Color) -> (r: Double, g: Double, b: Double, a: Double) {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        let ok = UIColor(color).getRed(&r, green: &g, blue: &b, alpha: &a)
        XCTAssertTrue(ok, "Colour could not be resolved into sRGB components")
        return (Double(r), Double(g), Double(b), Double(a))
    }

    /// WCAG 2.1 sRGB → linear channel transfer function.
    private func linearize(_ channel: Double) -> Double {
        channel <= 0.04045 ? channel / 12.92 : pow((channel + 0.055) / 1.055, 2.4)
    }

    /// WCAG 2.1 relative luminance: `L = 0.2126R + 0.7152G + 0.0722B` over
    /// linearised channels.
    private func relativeLuminance(_ color: Color) -> Double {
        let c = components(color)
        return 0.2126 * linearize(c.r) + 0.7152 * linearize(c.g) + 0.0722 * linearize(c.b)
    }

    /// WCAG 2.1 contrast ratio: `(Llighter + 0.05) / (Ldarker + 0.05)`.
    private func contrastRatio(_ a: Color, _ b: Color) -> Double {
        let la = relativeLuminance(a)
        let lb = relativeLuminance(b)
        return (max(la, lb) + 0.05) / (min(la, lb) + 0.05)
    }

    /// Sanity-check the helper itself against the two known anchors of the
    /// WCAG formula, so a broken helper cannot silently pass the real tests.
    func testContrastHelperIsCorrect() {
        let black = Color(.sRGB, red: 0, green: 0, blue: 0, opacity: 1)
        let white = Color(.sRGB, red: 1, green: 1, blue: 1, opacity: 1)
        XCTAssertEqual(contrastRatio(black, white), 21.0, accuracy: 0.001,
                       "Black on white must be exactly 21:1")
        XCTAssertEqual(contrastRatio(white, white), 1.0, accuracy: 0.001,
                       "A colour against itself must be exactly 1:1")
        XCTAssertEqual(relativeLuminance(white), 1.0, accuracy: 0.001)
        XCTAssertEqual(relativeLuminance(black), 0.0, accuracy: 0.001)
        // Mid-grey #777777 has a well-known relative luminance of ~0.1845.
        let grey = Color(hex: 0x777777)
        XCTAssertEqual(relativeLuminance(grey), 0.1845, accuracy: 0.002)
    }

    /// `Color(hex:)` must produce exactly the bytes it was given.
    func testHexHelperRoundTrips() {
        let c = components(Color(hex: 0x6542BE))
        XCTAssertEqual(c.r * 255, 101, accuracy: 0.5)
        XCTAssertEqual(c.g * 255, 66, accuracy: 0.5)
        XCTAssertEqual(c.b * 255, 190, accuracy: 0.5)
        XCTAssertEqual(c.a, 1.0, accuracy: 0.001)

        // And it must agree with the equivalent explicit sRGB token.
        XCTAssertEqual(relativeLuminance(Color(hex: 0x6542BE)),
                       relativeLuminance(LedgeColor.primary),
                       accuracy: 0.0001,
                       "Color(hex:) and the explicit sRGB token must be identical")
    }

    // ─────────────────────────────────────────────────────────────────────
    // MARK: - Fonts
    // ─────────────────────────────────────────────────────────────────────

    /// The classic silent failure: the .ttf is in the bundle, but the
    /// PostScript name is misspelled or missing from `UIAppFonts`, so
    /// `Font.custom` falls back to San Francisco and the design quietly dies.
    ///
    /// These are the exact seven names declared in `project.yml`.
    func testEveryBundledFontPostScriptNameResolves() {
        let required = [
            "Inter-Regular",
            "Inter-Medium",
            "Inter-SemiBold",
            "Inter-Bold",
            "InstrumentSans-Medium",
            "InstrumentSans-SemiBold",
            "InstrumentSans-Bold",
        ]
        for name in required {
            XCTAssertNotNil(
                UIFont(name: name, size: 17),
                """
                Font "\(name)" did not resolve. Either the .ttf is missing from \
                Ledge/Resources/Fonts/, its PostScript name differs from the \
                filename, or it is not listed under UIAppFonts in project.yml. \
                Text will silently fall back to the system font.
                """
            )
        }
    }

    /// Every face the design system can ask for must resolve — this catches a
    /// new `LedgeFontFace` case being added without the matching bundle entry.
    func testEveryDesignSystemFaceResolves() {
        for face in LedgeFontFace.allCases {
            XCTAssertNotNil(UIFont(name: face.postScriptName, size: 17),
                            "LedgeFontFace.\(face) → \"\(face.postScriptName)\" did not resolve")
        }
    }

    /// A resolved font must actually be the requested face, not a fallback that
    /// happens to be non-nil.
    func testResolvedFontsAreNotSystemFallbacks() {
        for face in LedgeFontFace.allCases {
            guard let font = UIFont(name: face.postScriptName, size: 17) else {
                XCTFail("\(face.postScriptName) did not resolve")
                continue
            }
            XCTAssertEqual(font.fontName, face.postScriptName,
                           "\(face.postScriptName) resolved to \(font.fontName) instead")
            XCTAssertFalse(font.familyName.contains("System"),
                           "\(face.postScriptName) fell back to a system face")
        }
    }

    /// Every ramp step's face must resolve, since `.ledgeType(_:)` is the only
    /// sanctioned way to set type and it goes through these.
    func testEveryTypeRampStepResolvesItsFace() {
        for style in LedgeType.allCases {
            let spec = style.spec
            XCTAssertNotNil(UIFont(name: spec.face.postScriptName, size: spec.size),
                            "LedgeType.\(style.rawValue) uses \(spec.face.postScriptName), which did not resolve")
        }
    }

    // ─────────────────────────────────────────────────────────────────────
    // MARK: - Risk bands: the colour-blind safety guarantee
    // ─────────────────────────────────────────────────────────────────────

    /// Minimum absolute difference in WCAG relative luminance between the marks
    /// of two adjacent bands.
    ///
    /// This is the colour-blind guarantee. A deuteranope or protanope loses the
    /// red/green channel entirely, so hue alone cannot distinguish the bands;
    /// lightness must. The measured ladder is
    /// 0.1368 → 0.0923 → 0.0600 → 0.0329, whose smallest adjacent gap is 0.0271
    /// (High → Severe). The threshold is set just under that so any future
    /// tweak that flattens the ramp fails here rather than in the field.
    private let minimumAdjacentLuminanceDelta = 0.025

    /// Minimum contrast ratio between two adjacent band marks. Absolute
    /// luminance deltas mean less at the dark end of the scale, so the ramp is
    /// also asserted in *ratio* terms, which is perceptually fairer. Measured
    /// minimum is 1.294 (Moderate → High).
    private let minimumAdjacentContrastRatio = 1.25

    func testRiskBandsAreOrderedLowToSevere() {
        XCTAssertEqual(LedgeRiskBand.allCases, [.low, .moderate, .high, .severe],
                       "Band declaration order is the severity order and the colour ladder depends on it")
    }

    func testEveryRiskBandColourIsDistinct() {
        let marks = LedgeRiskBand.allCases.map { components($0.mark) }
        let surfaces = LedgeRiskBand.allCases.map { components($0.surface) }

        for i in 0..<marks.count {
            for j in (i + 1)..<marks.count {
                XCTAssertFalse(
                    abs(marks[i].r - marks[j].r) < 0.004 &&
                    abs(marks[i].g - marks[j].g) < 0.004 &&
                    abs(marks[i].b - marks[j].b) < 0.004,
                    "Marks for \(LedgeRiskBand.allCases[i]) and \(LedgeRiskBand.allCases[j]) are indistinguishable"
                )
                XCTAssertFalse(
                    abs(surfaces[i].r - surfaces[j].r) < 0.004 &&
                    abs(surfaces[i].g - surfaces[j].g) < 0.004 &&
                    abs(surfaces[i].b - surfaces[j].b) < 0.004,
                    "Surfaces for \(LedgeRiskBand.allCases[i]) and \(LedgeRiskBand.allCases[j]) are indistinguishable"
                )
            }
        }
    }

    /// The ramp must get monotonically *darker* as severity rises. Severity is
    /// encoded as weight as well as hue, which is what survives dichromacy.
    func testRiskBandMarkLuminanceIsMonotonicallyDecreasing() {
        let luminances = LedgeRiskBand.allCases.map { relativeLuminance($0.mark) }
        for i in 0..<(luminances.count - 1) {
            XCTAssertGreaterThan(
                luminances[i], luminances[i + 1],
                "\(LedgeRiskBand.allCases[i]) must be lighter than \(LedgeRiskBand.allCases[i + 1])"
            )
        }
    }

    func testAdjacentRiskBandsDifferInLuminance() {
        let bands = LedgeRiskBand.allCases
        for i in 0..<(bands.count - 1) {
            let a = bands[i], b = bands[i + 1]
            let delta = abs(relativeLuminance(a.mark) - relativeLuminance(b.mark))
            XCTAssertGreaterThanOrEqual(
                delta, minimumAdjacentLuminanceDelta,
                """
                \(a) → \(b) marks differ by only \(String(format: "%.4f", delta)) in relative \
                luminance (minimum \(minimumAdjacentLuminanceDelta)). A deuteranope or protanope \
                would not be able to tell these two bands apart.
                """
            )
            let ratio = contrastRatio(a.mark, b.mark)
            XCTAssertGreaterThanOrEqual(
                ratio, minimumAdjacentContrastRatio,
                "\(a) → \(b) marks are only \(String(format: "%.3f", ratio)):1 apart"
            )
        }
    }

    /// The soft surfaces carry the ramp at a glance — the filled chip must also
    /// get heavier as risk rises, so the ramp survives a greyscale screenshot.
    func testRiskBandSurfaceLuminanceIsMonotonicallyDecreasing() {
        let luminances = LedgeRiskBand.allCases.map { relativeLuminance($0.surface) }
        for i in 0..<(luminances.count - 1) {
            XCTAssertGreaterThan(
                luminances[i], luminances[i + 1],
                "Surface for \(LedgeRiskBand.allCases[i]) must be lighter than \(LedgeRiskBand.allCases[i + 1])"
            )
        }
    }

    /// Band surfaces are light tints, so `ink` must always be legible on them.
    func testInkIsLegibleOnEveryRiskBandSurface() {
        for band in LedgeRiskBand.allCases {
            let ratio = contrastRatio(LedgeColor.ink, band.surface)
            XCTAssertGreaterThanOrEqual(ratio, 4.5,
                                        "ink on \(band) surface is only \(String(format: "%.2f", ratio)):1")
        }
    }

    // ─────────────────────────────────────────────────────────────────────
    // MARK: - WCAG AA contrast
    // ─────────────────────────────────────────────────────────────────────

    /// WCAG AA: 4.5:1 for body text.
    private let aaBodyText = 4.5
    /// WCAG AA: 3:1 for large text (≥18.66pt bold / ≥24pt regular) and for
    /// non-text UI components and graphical objects.
    private let aaLargeTextAndUI = 3.0

    func testInkOnCanvasMeetsAA() {
        let ratio = contrastRatio(LedgeColor.ink, LedgeColor.canvas)
        XCTAssertGreaterThanOrEqual(ratio, aaBodyText,
                                    "ink on canvas is \(String(format: "%.2f", ratio)):1")
        // Documented value: 16.64:1.
        XCTAssertEqual(ratio, 16.64, accuracy: 0.05,
                       "ink-on-canvas contrast drifted from the documented 16.64:1")
    }

    func testInkOnSurfaceMeetsAA() {
        XCTAssertGreaterThanOrEqual(contrastRatio(LedgeColor.ink, LedgeColor.surface), aaBodyText)
        XCTAssertGreaterThanOrEqual(contrastRatio(LedgeColor.ink, LedgeColor.surfaceRaised), aaBodyText)
        XCTAssertGreaterThanOrEqual(contrastRatio(LedgeColor.ink, LedgeColor.surfaceSunken), aaBodyText)
        XCTAssertGreaterThanOrEqual(contrastRatio(LedgeColor.ink, LedgeColor.primarySoft), aaBodyText)
        // The lime accent is a fill only, and only ever carries ink.
        XCTAssertGreaterThanOrEqual(contrastRatio(LedgeColor.ink, LedgeColor.accent), aaBodyText)
    }

    func testOnPrimaryOnPrimaryMeetsAA() {
        let ratio = contrastRatio(LedgeColor.onPrimary, LedgeColor.primary)
        XCTAssertGreaterThanOrEqual(ratio, aaBodyText,
                                    "onPrimary on primary is \(String(format: "%.2f", ratio)):1")
        // Documented value: 6.81:1.
        XCTAssertEqual(ratio, 6.81, accuracy: 0.05,
                       "onPrimary-on-primary contrast drifted from the documented 6.81:1")
        // The pressed state must stay at least as readable as the resting state.
        XCTAssertGreaterThanOrEqual(contrastRatio(LedgeColor.onPrimary, LedgeColor.primaryPressed), ratio)
    }

    /// The core promise of the band ramp: every mark clears AA **for body
    /// text** on its own surface, not merely the 3:1 UI floor, so band labels
    /// can be set at caption size inside a tinted chip.
    func testEveryRiskBandMarkMeetsAAOnItsSurface() {
        for band in LedgeRiskBand.allCases {
            let ratio = contrastRatio(band.mark, band.surface)
            XCTAssertGreaterThanOrEqual(
                ratio, aaLargeTextAndUI,
                "\(band) mark on its surface is only \(String(format: "%.2f", ratio)):1 — fails the 3:1 UI floor"
            )
            XCTAssertGreaterThanOrEqual(
                ratio, aaBodyText,
                "\(band) mark on its surface is only \(String(format: "%.2f", ratio)):1 — fails 4.5:1 for body text"
            )
        }
    }

    /// Marks are also used bare on the canvas and on white cards.
    func testEveryRiskBandMarkMeetsAAOnCanvasAndSurface() {
        for band in LedgeRiskBand.allCases {
            XCTAssertGreaterThanOrEqual(contrastRatio(band.mark, LedgeColor.canvas), aaBodyText,
                                        "\(band) mark on canvas fails AA")
            XCTAssertGreaterThanOrEqual(contrastRatio(band.mark, LedgeColor.surface), aaBodyText,
                                        "\(band) mark on surface fails AA")
        }
    }

    func testTextRampMeetsAAOnCanvas() {
        // inkSecondary / inkTertiary are alpha over ink, so they must be
        // flattened onto the canvas before measuring — which is exactly what
        // the user's eye does.
        for (name, opacity) in [("inkSecondary", 0.72), ("inkTertiary", 0.62)] {
            let flattened = flatten(Color(hex: 0x1A0826), opacity: opacity, over: LedgeColor.canvas)
            let ratio = contrastRatio(flattened, LedgeColor.canvas)
            XCTAssertGreaterThanOrEqual(ratio, aaBodyText,
                                        "\(name) on canvas is only \(String(format: "%.2f", ratio)):1")
        }
    }

    func testSemanticColoursMeetAAOnCanvasAndSurface() {
        let semantics: [(String, Color)] = [
            ("success", LedgeColor.success),
            ("warning", LedgeColor.warning),
            ("danger", LedgeColor.danger),
            ("info", LedgeColor.info),
            ("primary", LedgeColor.primary),
        ]
        for (name, color) in semantics {
            XCTAssertGreaterThanOrEqual(contrastRatio(color, LedgeColor.canvas), aaBodyText,
                                        "\(name) on canvas fails AA")
            XCTAssertGreaterThanOrEqual(contrastRatio(color, LedgeColor.surface), aaBodyText,
                                        "\(name) on surface fails AA")
        }
    }

    /// Strokes are non-text UI, so they only need to be *visible*, but a
    /// hairline that is invisible is a bug too. Asserted as a floor rather than
    /// against 3:1, which no 1pt hairline in either reference system meets.
    func testStrokesAreVisibleAgainstTheirBackgrounds() {
        XCTAssertGreaterThan(contrastRatio(LedgeColor.stroke, LedgeColor.surface), 1.15)
        XCTAssertGreaterThan(contrastRatio(LedgeColor.divider, LedgeColor.surface), 1.15)
        XCTAssertGreaterThan(contrastRatio(LedgeColor.strokeStrong, LedgeColor.surface), 1.8)
    }

    /// Composite `foreground` at `opacity` over `background`, in sRGB.
    private func flatten(_ foreground: Color, opacity: Double, over background: Color) -> Color {
        let f = components(foreground)
        let b = components(background)
        return Color(.sRGB,
                     red: f.r * opacity + b.r * (1 - opacity),
                     green: f.g * opacity + b.g * (1 - opacity),
                     blue: f.b * opacity + b.b * (1 - opacity),
                     opacity: 1)
    }

    // ─────────────────────────────────────────────────────────────────────
    // MARK: - Type ramp
    // ─────────────────────────────────────────────────────────────────────

    /// Declaration order is the ramp order, and the ramp must never step *up*.
    /// Adjacent steps may share a size (Lyft builds hierarchy from weight at a
    /// fixed size — `body` / `bodyEmphasis`, `callout` / `subheadline`,
    /// `caption` / `captionEmphasis`), but the sequence must be non-increasing.
    func testTypeRampIsMonotonicInSize() {
        let ramp = LedgeType.allCases
        for i in 0..<(ramp.count - 1) {
            XCTAssertGreaterThanOrEqual(
                ramp[i].spec.size, ramp[i + 1].spec.size,
                "\(ramp[i].rawValue) (\(ramp[i].spec.size)pt) must not be smaller than \(ramp[i + 1].rawValue) (\(ramp[i + 1].spec.size)pt)"
            )
        }
        XCTAssertEqual(ramp.first?.spec.size, 48, "displayXL must be the largest step")
        XCTAssertEqual(ramp.last?.spec.size, 10, "overline must be the smallest step")
    }

    /// Line height must also never step up, and must always leave room for the
    /// glyphs it contains.
    func testTypeRampLineHeightsAreMonotonicAndSane() {
        let ramp = LedgeType.allCases
        for i in 0..<(ramp.count - 1) {
            XCTAssertGreaterThanOrEqual(ramp[i].spec.lineHeight, ramp[i + 1].spec.lineHeight,
                                        "line height stepped up from \(ramp[i].rawValue) to \(ramp[i + 1].rawValue)")
        }
        for style in ramp {
            let spec = style.spec
            XCTAssertGreaterThan(spec.lineHeight, spec.size,
                                 "\(style.rawValue) line height must exceed its point size")
            XCTAssertLessThanOrEqual(spec.lineHeight, spec.size * 1.65,
                                     "\(style.rawValue) line height is unreasonably loose")
        }
    }

    /// The optical split is the whole design idea: Instrument Sans above 17pt,
    /// Inter at 17pt and below.
    func testDisplaySizesUseInstrumentSansAndTextSizesUseInter() {
        for style in LedgeType.allCases {
            let spec = style.spec
            if spec.size >= 20 {
                XCTAssertTrue(spec.face.postScriptName.hasPrefix("InstrumentSans"),
                              "\(style.rawValue) at \(spec.size)pt should be set in Instrument Sans")
            } else {
                XCTAssertTrue(spec.face.postScriptName.hasPrefix("Inter"),
                              "\(style.rawValue) at \(spec.size)pt should be set in Inter")
            }
        }
    }

    /// The research's tracking rule, in both directions: display type tracks in
    /// (Instrument Sans, −0.015em at ≥28pt), text type tracks out (Inter needs
    /// +0.008em; Zip opens up small text by +0.3…+0.5pt).
    func testTrackingFollowsTheOpticalRule() {
        for style in LedgeType.allCases {
            let spec = style.spec
            if spec.size >= 24 {
                XCTAssertLessThan(spec.tracking, 0,
                                  "\(style.rawValue) at \(spec.size)pt must track negatively")
            } else if spec.size <= 17 {
                XCTAssertGreaterThan(spec.tracking, 0,
                                     "\(style.rawValue) at \(spec.size)pt must track positively")
            }
        }
        // Overline is the deliberate outlier: an all-caps micro-label tracked
        // hard, the way Zip sets its section eyebrows.
        XCTAssertTrue(LedgeType.overline.spec.uppercase)
        XCTAssertGreaterThanOrEqual(LedgeType.overline.spec.tracking, 1.0)
        // And it is the only uppercase step.
        XCTAssertEqual(LedgeType.allCases.filter { $0.spec.uppercase }, [.overline])
    }

    /// Dynamic Type must scale, and must stop scaling at the documented cap.
    func testDynamicTypeScalesButIsCapped() {
        for style in LedgeType.allCases {
            let spec = style.spec
            let base = spec.scaledSize(for: .large)
            let biggest = spec.scaledSize(for: .accessibility5)

            XCTAssertEqual(base, spec.size, accuracy: 0.01,
                           "\(style.rawValue) must render at its declared size at Dynamic Type .large")
            XCTAssertGreaterThan(biggest, base,
                                 "\(style.rawValue) must grow with Dynamic Type")
            XCTAssertLessThanOrEqual(biggest, spec.size * spec.maxScale + 0.01,
                                     "\(style.rawValue) exceeded its Dynamic Type cap of \(spec.maxScale)×")

            // Display roles are capped tighter than text roles.
            let expectedCap = spec.size >= 20 ? LedgeTypeSpec.displayCap : LedgeTypeSpec.textCap
            XCTAssertEqual(spec.maxScale, expectedCap, accuracy: 0.001,
                           "\(style.rawValue) has the wrong Dynamic Type cap")
        }
        XCTAssertEqual(LedgeTypeSpec.displayCap, 1.20, accuracy: 0.001)
        XCTAssertEqual(LedgeTypeSpec.textCap, 1.45, accuracy: 0.001)
    }

    /// Line height and tracking are specified at the base size but are
    /// conceptually em values, so they must scale with the type.
    func testLineHeightAndTrackingScaleWithType() {
        let spec = LedgeType.body.spec
        let ratio = spec.scaledSize(for: .accessibility5) / spec.size
        XCTAssertEqual(spec.scaledLineHeight(for: .accessibility5), spec.lineHeight * ratio, accuracy: 0.01)
        XCTAssertEqual(spec.scaledTracking(for: .accessibility5), spec.tracking * ratio, accuracy: 0.001)
    }

    // ─────────────────────────────────────────────────────────────────────
    // MARK: - Layout
    // ─────────────────────────────────────────────────────────────────────

    func testSpacingScaleIsStrictlyIncreasing() {
        let scale: [CGFloat] = [
            LedgeSpacing.hair, LedgeSpacing.xxs, LedgeSpacing.xs, LedgeSpacing.sm,
            LedgeSpacing.md, LedgeSpacing.lg, LedgeSpacing.xl, LedgeSpacing.xxl,
            LedgeSpacing.xxxl, LedgeSpacing.section, LedgeSpacing.hero,
        ]
        for i in 0..<(scale.count - 1) {
            XCTAssertLessThan(scale[i], scale[i + 1], "Spacing scale is not strictly increasing at index \(i)")
        }
        // Every step must sit on the 4pt base (2pt is the documented half-step).
        for value in scale where value != 2 {
            XCTAssertEqual(value.truncatingRemainder(dividingBy: 4), 0,
                           "\(value)pt is off the 4pt base grid")
        }
    }

    func testRadiiMatchTheResearch() {
        XCTAssertEqual(LedgeRadius.card, 16)
        XCTAssertEqual(LedgeRadius.sheet, 24)
        XCTAssertEqual(LedgeRadius.thumbnail, 12)
        XCTAssertEqual(LedgeRadius.input, 12)
        // Buttons and chips are pills, per Lyft's most identifying rule.
        XCTAssertGreaterThanOrEqual(LedgeRadius.button, 999)
        XCTAssertGreaterThanOrEqual(LedgeRadius.chip, 999)
    }

    /// Lyft's shadows are soft and low-contrast; nothing in the set may be a
    /// heavy drop shadow.
    func testShadowsAreSoftAndPurpleTinted() {
        for level in LedgeShadow.allCases {
            let layers = level.layers
            XCTAssertFalse(layers.isEmpty, "\(level) has no shadow layers")
            for layer in layers {
                let c = components(layer.color)
                XCTAssertLessThanOrEqual(c.a, 0.16,
                                         "\(level) has a layer at \(c.a) alpha — too heavy")
                XCTAssertLessThanOrEqual(layer.radius, 10,
                                         "\(level) has a \(layer.radius)pt blur — too diffuse for this system")
                XCTAssertLessThanOrEqual(layer.y, 8, "\(level) is offset too far")
                // Purple-tinted, never black: blue channel must exceed green.
                XCTAssertGreaterThan(c.b, c.g, "\(level) shadow is not purple-tinted")
            }
        }
        // The bottom-sheet panel shadow is omnidirectional, not a drop shadow.
        XCTAssertTrue(LedgeShadow.panel.layers.allSatisfy { $0.y == 0 && $0.x == 0 },
                      "The panel elevation must be an omnidirectional glow")
    }

    func testMotionDurationsFollowTheEnterExitAsymmetry() {
        // Lyft's deliberate asymmetry: exits are always shorter than enters.
        XCTAssertLessThan(LedgeMotion.mediumExit, LedgeMotion.medium)
        XCTAssertLessThan(LedgeMotion.longExit, LedgeMotion.long)
        XCTAssertLessThan(LedgeMotion.quick, LedgeMotion.short)
        XCTAssertLessThan(LedgeMotion.short, LedgeMotion.medium)
        XCTAssertLessThan(LedgeMotion.medium, LedgeMotion.long)
        // Verbatim Lyft token values.
        XCTAssertEqual(LedgeMotion.quick, 0.10, accuracy: 0.0001)
        XCTAssertEqual(LedgeMotion.short, 0.20, accuracy: 0.0001)
        XCTAssertEqual(LedgeMotion.medium, 0.30, accuracy: 0.0001)
        XCTAssertEqual(LedgeMotion.long, 0.35, accuracy: 0.0001)
        // Zip's stagger delay.
        XCTAssertEqual(LedgeMotion.staggerDelay, 0.125, accuracy: 0.0001)
    }
}
