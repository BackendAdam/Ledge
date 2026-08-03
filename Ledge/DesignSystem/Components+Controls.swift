//
//  Components+Controls.swift
//  Ledge — Design System / Controls
//
//  Buttons, icon buttons, chips, segmented selectors, text fields, steppers,
//  sliders and toggles. Everything a Ledge screen can tap, type into or drag.
//
//  ─────────────────────────────────────────────────────────────────────────
//  RULES THIS FILE OBEYS
//  ─────────────────────────────────────────────────────────────────────────
//
//  1. **No raw values.** Every colour comes from `LedgeColor`, every type style
//     from `LedgeType` via `.ledgeType(_:)`, every gap from `LedgeSpacing`,
//     every radius from `LedgeRadius`, every height from `LedgeSize`, every
//     curve from `LedgeMotion`. The handful of component-anatomy numbers the
//     three foundation files do not carry (switch track, segmented thumb,
//     slider geometry, glyph sizes) live in exactly one place —
//     `LedgeControlMetrics` — each with its research citation. Nothing is
//     inlined into a view body.
//
//  2. **Shape.** All buttons, chips, segmented thumbs and toggles are full
//     pills (`Capsule`). Lyft §4: "the single most identifying rule". Inputs
//     take `LedgeRadius.input`.
//
//  3. **Press.** Every interactive component darkens *and* scales to
//     `LedgeMotion.pressScale` (0.97 / 100ms, Lyft §6.1). Press is never
//     communicated by colour alone.
//
//  4. **Colour is never the only channel.** Selected chips gain a checkmark,
//     the risk-band slider bubble prints the band's *name*, error fields print
//     the message with a symbol, the toggle's thumb position carries state.
//
//  5. **Reduce Motion.** Every animation in this file is routed through
//     `LedgeMotion.resolved(_:reduceMotion:)`, which returns `nil` — i.e. an
//     instant change — when the user has asked for reduced motion.
//
//  6. **No reach-out.** These components hold no state that isn't theirs, talk
//     to no network, own no singleton, and mutate no model. Data in via
//     `let`/`Binding`, intent out via closures.
//
//  ─────────────────────────────────────────────────────────────────────────
//  A NOTE ON THE BUTTON LABEL FACE
//  ─────────────────────────────────────────────────────────────────────────
//  The brief asks for an Instrument Sans SemiBold button label. The sanctioned
//  ramp in `Typography.swift` exposes Instrument Sans SemiBold only at ≥24pt
//  (`title2`, `title1`, `displayM`) — far too large for a 56pt pill — and its
//  one Instrument Sans style at button scale is `title3` (20/26, Medium). So
//  large and medium buttons are set in `.title3`: the display face, at the
//  largest weight the ramp offers below 24pt. That is deliberately bigger and
//  more confident than Lyft's 17/500 button label, which is the Zip half of
//  the synthesis showing through. Small buttons drop to `.subheadline` (Inter
//  Medium 15) because 20pt display type in a 36pt pill has no room to breathe.
//

import SwiftUI
import UIKit

// MARK: - Component metrics

/// Component-anatomy constants that the foundation files do not carry.
///
/// Every value here is traced to a line in the research. This enum exists so
/// that no view body in this file ever contains a bare number — if you need a
/// new dimension, add it here with its provenance rather than inlining it.
public enum LedgeControlMetrics {

    // ── Interaction overlays ────────────────────────────────────────────

    /// Lyft §1.6: disabled is a **62% white veil over the component**, not a
    /// grey colour swap. Copying this keeps disabled states legible on tinted
    /// fills and means every variant disables identically.
    public static let disabledVeil: Double = 0.62

    /// Lyft §1.6 interaction states: pressed = ink @ 10% over the base fill.
    /// Applied to every filled variant except `.primary`, which has its own
    /// darkened token (`LedgeColor.primaryPressed`).
    public static let pressTint: Double = 0.10

    /// Zip §7.1 tertiary/ghost button: `active: rgba(101,66,190,0.08)` — the
    /// press is a wash of the interactive purple, not of ink.
    public static let ghostPressTint: Double = 0.08

    // ── Glyphs ──────────────────────────────────────────────────────────

    /// 24pt — Lyft §6.3/§6.6 list and nav-bar icons.
    public static let glyphLarge: CGFloat = 24
    /// 20pt — Zip §7.1 medium/large button svg size.
    public static let glyphMedium: CGFloat = 20
    /// 16pt — Zip §7.1 small button svg size; Lyft chevrons.
    public static let glyphSmall: CGFloat = 16

    // ── Segmented control (Lyft §6.7) ───────────────────────────────────

    /// Track height 40, radius full, `surface-secondary` fill.
    public static let segmentTrackHeight: CGFloat = 40
    /// 3pt internal padding, giving a 34pt thumb.
    public static let segmentPadding: CGFloat = 3

    // ── Switch (Lyft §6.8) ──────────────────────────────────────────────

    /// Track 51 × 31, thumb 27 at a 2pt inset, travel 20pt over 200ms.
    public static let switchTrackWidth: CGFloat = 51
    public static let switchTrackHeight: CGFloat = 31
    public static let switchThumbDiameter: CGFloat = 27
    public static let switchThumbInset: CGFloat = 2

    // ── Stepper (Lyft §6.8) ─────────────────────────────────────────────

    /// 40pt circular −/+ buttons with the value between them.
    public static let stepperButtonDiameter: CGFloat = 40

    // ── Slider ──────────────────────────────────────────────────────────
    //
    //  Not specified by either reference — Lyft ships a 4pt progress *bar*
    //  (§6.9) but no draggable slider, and Zip has none at all. Ledge's
    //  intensity slider is the one control the user drags for several seconds
    //  at a time, so the track is deliberately heavier than a progress bar
    //  (10pt, so the four-band gradient is actually readable as a ramp) and
    //  the thumb is a 28pt disc inside a 44pt tap row (Lyft §6.1 minimum).

    /// 10pt — thick enough for the four-band gradient to read as a ramp.
    public static let sliderTrackHeight: CGFloat = 10
    /// 28pt visible disc, white with `LedgeShadow.raised`, inside a 44pt row.
    public static let sliderThumbDiameter: CGFloat = 28
    /// Minimum width of the value bubble; also the clamp width used to keep the
    /// bubble inside the track's bounds at either end.
    public static let sliderBubbleMinWidth: CGFloat = 104

    // ── Focus ring (Zip §7.2) ───────────────────────────────────────────

    /// `--focus-ring: 0 0 0 4px rgba(131,100,191,0.15)`.
    public static let focusRingWidth: CGFloat = 4
}

// MARK: - Motion helper

extension LedgeMotion {
    /// The animation to use, or `nil` (an instant change) when the user has
    /// asked for reduced motion.
    ///
    /// Every animated property in this file goes through here. Reduce Motion
    /// removes the *movement*, never the state change: a pressed button still
    /// darkens, a segmented thumb still lands under the new segment, it just
    /// gets there in one frame.
    public static func resolved(_ animation: Animation, reduceMotion: Bool) -> Animation? {
        reduceMotion ? nil : animation
    }
}

// MARK: - Haptics

/// The Ledge haptic vocabulary.
///
/// A namespace of stateless functions, not a singleton — nothing is retained
/// between calls, so components stay free of shared mutable state. Components
/// that fire haptics in a tight loop (the slider) own a prepared generator in
/// their own `@State` instead.
public enum LedgeHaptic {
    /// Discrete value change: a detent, a segment, a chip.
    case selection
    /// Light tap: secondary/tertiary buttons, chips, steppers.
    case light
    /// Medium tap: primary and accent CTAs — the ones that commit.
    case medium
    /// Positive outcome.
    case success
    /// Destructive or boundary-hit.
    case warning
    /// Failure.
    case error

    @MainActor
    public func play() {
        switch self {
        case .selection:
            UISelectionFeedbackGenerator().selectionChanged()
        case .light:
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
        case .medium:
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        case .success:
            UINotificationFeedbackGenerator().notificationOccurred(.success)
        case .warning:
            UINotificationFeedbackGenerator().notificationOccurred(.warning)
        case .error:
            UINotificationFeedbackGenerator().notificationOccurred(.error)
        }
    }
}

// MARK: - LedgeButton

/// Visual weight of a `LedgeButton`.
public enum LedgeButtonVariant: String, CaseIterable, Sendable {
    /// Solid interactive purple. One per screen, ideally docked.
    case primary
    /// Lavender fill, purple label. Zip §7.1 secondary, verbatim.
    case secondary
    /// Text only. Zip's ghost button — transparent, but the same hue, so the
    /// press wash animates cleanly out of nothing.
    case tertiary
    /// Solid danger. Delete, discard, stop the simulation.
    case destructive
    /// The yuzu lime. Zip uses it on **2–5% of a screen** — one moment per
    /// screen, never two.
    case accent

    /// Resting fill.
    var fill: Color {
        switch self {
        case .primary: return LedgeColor.primary
        case .secondary: return LedgeColor.primarySoft
        case .tertiary: return .clear
        case .destructive: return LedgeColor.danger
        case .accent: return LedgeColor.accent
        }
    }

    /// Pressed fill. `.primary` swaps to its own darkened token rather than
    /// taking an overlay — Zip's press *lightens* (alpha reduction) which reads
    /// wrong on a warm canvas, so Ledge darkens toward the aubergine instead.
    var pressedFill: Color {
        switch self {
        case .primary: return LedgeColor.primaryPressed
        default: return fill
        }
    }

    /// Ink laid over the fill on press, on top of `pressedFill`.
    var pressOverlay: Color {
        switch self {
        case .primary: return .clear
        case .tertiary: return LedgeColor.primary.opacity(LedgeControlMetrics.ghostPressTint)
        default: return LedgeColor.ink.opacity(LedgeControlMetrics.pressTint)
        }
    }

    /// Label and glyph colour.
    var foreground: Color {
        switch self {
        case .primary: return LedgeColor.onPrimary
        case .secondary: return LedgeColor.primary
        case .tertiary: return LedgeColor.primary
        case .destructive: return LedgeColor.inkInverse
        case .accent: return LedgeColor.ink
        }
    }

    /// Haptic fired on tap. Committing actions get more weight.
    var haptic: LedgeHaptic {
        switch self {
        case .primary, .accent: return .medium
        case .destructive: return .warning
        case .secondary, .tertiary: return .light
        }
    }
}

/// Height class of a `LedgeButton`.
public enum LedgeButtonSize: String, CaseIterable, Sendable {
    /// 56pt — the docked CTA. Lyft §6.1 primary large.
    case large
    /// 48pt — in-flow actions. Lyft §6.1 primary medium.
    case medium
    /// 36pt — inline actions and toolbars. Lyft/Zip both land on 36.
    case small

    var minHeight: CGFloat {
        switch self {
        case .large: return LedgeSize.buttonLarge
        case .medium: return LedgeSize.buttonMedium
        case .small: return LedgeSize.buttonSmall
        }
    }

    var horizontalPadding: CGFloat {
        switch self {
        case .large: return LedgeSpacing.xl
        case .medium: return LedgeSpacing.lg
        case .small: return LedgeSpacing.md
        }
    }

    /// See the file header for why large/medium use the display face.
    var labelStyle: LedgeType {
        switch self {
        case .large, .medium: return .title3
        case .small: return .subheadline
        }
    }

    var glyphSize: CGFloat {
        switch self {
        case .large, .medium: return LedgeControlMetrics.glyphMedium
        case .small: return LedgeControlMetrics.glyphSmall
        }
    }

    /// Zip §7.1: 8pt icon↔label gap at medium/large, 4pt at small.
    var iconGap: CGFloat {
        switch self {
        case .large, .medium: return LedgeSpacing.xs
        case .small: return LedgeSpacing.xxs
        }
    }
}

/// The primary action control.
///
/// ```swift
/// LedgeButton("Run the earthquake") { start() }
/// LedgeButton("Rescan", variant: .secondary, size: .medium, leadingIcon: "arrow.clockwise") { rescan() }
/// LedgeButton("Saving…", isLoading: true) { }
/// ```
///
/// - Loading keeps the button's width stable: the label stays laid out and is
///   simply made invisible while a spinner is overlaid on top of it, so a
///   docked CTA never jumps as it changes state.
/// - Disabled is a 62% white veil (Lyft), applied over the finished button, so
///   fills, borders and labels all fade together.
/// - Use `.disabled(_:)` as normal; the style reads `\.isEnabled`.
public struct LedgeButton: View {
    private let title: String
    private let variant: LedgeButtonVariant
    private let size: LedgeButtonSize
    private let leadingIcon: String?
    private let trailingIcon: String?
    private let isLoading: Bool
    private let fillsWidth: Bool
    private let hint: String?
    private let action: () -> Void

    /// - Parameters:
    ///   - title: the label. Wraps to two lines before it truncates.
    ///   - variant: visual weight. Defaults to `.primary`.
    ///   - size: height class. Defaults to `.large`.
    ///   - leadingIcon: SF Symbol name shown before the label.
    ///   - trailingIcon: SF Symbol name shown after the label.
    ///   - isLoading: shows an inline spinner and blocks taps without
    ///     disabling (so the button does not also take the disabled veil).
    ///   - fillsWidth: stretch to the container width. Defaults to `true`,
    ///     which is what a docked CTA wants; pass `false` for inline actions.
    ///   - hint: VoiceOver hint, for actions whose outcome is not obvious from
    ///     the label alone.
    ///   - action: fired on tap, after the variant's haptic.
    public init(_ title: String,
                variant: LedgeButtonVariant = .primary,
                size: LedgeButtonSize = .large,
                leadingIcon: String? = nil,
                trailingIcon: String? = nil,
                isLoading: Bool = false,
                fillsWidth: Bool = true,
                hint: String? = nil,
                action: @escaping () -> Void) {
        self.title = title
        self.variant = variant
        self.size = size
        self.leadingIcon = leadingIcon
        self.trailingIcon = trailingIcon
        self.isLoading = isLoading
        self.fillsWidth = fillsWidth
        self.hint = hint
        self.action = action
    }

    public var body: some View {
        Button {
            variant.haptic.play()
            action()
        } label: {
            HStack(spacing: size.iconGap) {
                if let leadingIcon {
                    Image(systemName: leadingIcon)
                        .font(.system(size: size.glyphSize, weight: .semibold))
                }
                Text(title)
                    .ledgeType(size.labelStyle)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                if let trailingIcon {
                    Image(systemName: trailingIcon)
                        .font(.system(size: size.glyphSize, weight: .semibold))
                }
            }
        }
        .buttonStyle(LedgeButtonPillStyle(variant: variant,
                                          size: size,
                                          isLoading: isLoading,
                                          fillsWidth: fillsWidth))
        // Taps are swallowed while loading rather than disabled, so the button
        // keeps its full-strength appearance instead of taking the 62% veil.
        .allowsHitTesting(!isLoading)
        .accessibilityLabel(Text(title))
        .accessibilityValue(isLoading ? Text("In progress") : Text(""))
        .accessibilityHint(hint.map(Text.init) ?? Text(""))
    }
}

/// The pill treatment. Split out so `@Environment(\.isEnabled)` and
/// `@Environment(\.accessibilityReduceMotion)` can be read — a `ButtonStyle`
/// is not a `View`, so it cannot read the environment itself.
private struct LedgeButtonPillStyle: ButtonStyle {
    let variant: LedgeButtonVariant
    let size: LedgeButtonSize
    let isLoading: Bool
    let fillsWidth: Bool

    func makeBody(configuration: Configuration) -> some View {
        Inner(configuration: configuration,
             variant: variant,
             size: size,
             isLoading: isLoading,
             fillsWidth: fillsWidth)
    }

    fileprivate struct Inner: View {
        let configuration: Configuration
        let variant: LedgeButtonVariant
        let size: LedgeButtonSize
        let isLoading: Bool
        let fillsWidth: Bool

        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        var body: some View {
            let pressed = configuration.isPressed

            configuration.label
                .foregroundStyle(variant.foreground)
                // Label stays laid out while loading so the width never moves.
                .opacity(isLoading ? 0 : 1)
                .padding(.horizontal, size.horizontalPadding)
                .padding(.vertical, LedgeSpacing.xs)
                .frame(maxWidth: fillsWidth ? .infinity : nil, minHeight: size.minHeight)
                .background {
                    Capsule(style: .continuous)
                        .fill(pressed ? variant.pressedFill : variant.fill)
                        .overlay {
                            Capsule(style: .continuous)
                                .fill(pressed ? variant.pressOverlay : .clear)
                        }
                }
                .overlay {
                    if isLoading {
                        ProgressView()
                            .progressViewStyle(.circular)
                            .tint(variant.foreground)
                    }
                }
                .clipShape(Capsule(style: .continuous))
                .overlay {
                    // Lyft's disabled treatment: a white veil over the finished
                    // component, so fill and label fade as one material.
                    if !isEnabled {
                        Capsule(style: .continuous)
                            .fill(LedgeColor.surface.opacity(LedgeControlMetrics.disabledVeil))
                    }
                }
                .scaleEffect(pressed ? LedgeMotion.pressScale : 1)
                .animation(LedgeMotion.resolved(pressed ? LedgeMotion.tap : LedgeMotion.release,
                                                reduceMotion: reduceMotion),
                           value: pressed)
                .animation(LedgeMotion.resolved(LedgeMotion.reveal, reduceMotion: reduceMotion),
                           value: isLoading)
                .contentShape(Capsule(style: .continuous))
        }
    }
}

// MARK: - LedgeIconButton

/// Treatment of a `LedgeIconButton`.
public enum LedgeIconButtonStyleVariant: String, CaseIterable, Sendable {
    /// White disc with `LedgeShadow.raised`. Lyft's floating map control.
    case surface
    /// Translucent material. **For sitting on top of the 3D viewport**, where
    /// the content behind is arbitrary and a flat fill would either vanish or
    /// punch a hole.
    case material
    /// Solid interactive purple. A circular commit action.
    case primary
    /// No chrome at all — glyph only. Nav bars over the canvas.
    case ghost

    var foreground: Color {
        switch self {
        case .primary: return LedgeColor.onPrimary
        case .surface, .material, .ghost: return LedgeColor.ink
        }
    }

    var shadow: LedgeShadow? {
        switch self {
        case .surface, .material: return .raised
        case .primary: return .hairline
        case .ghost: return nil
        }
    }
}

/// Diameter class of a `LedgeIconButton`.
public enum LedgeIconButtonSize: String, CaseIterable, Sendable {
    /// 48pt — Lyft's floating map control.
    case large
    /// 44pt — the minimum tap target; nav bars.
    case medium
    /// 36pt — dense toolbars and overlay clusters.
    case small

    var diameter: CGFloat {
        switch self {
        case .large: return LedgeSize.buttonMedium
        case .medium: return LedgeSize.minimumTapTarget
        case .small: return LedgeSize.buttonSmall
        }
    }

    var glyphSize: CGFloat {
        switch self {
        case .large: return LedgeControlMetrics.glyphLarge
        case .medium: return LedgeControlMetrics.glyphMedium
        case .small: return LedgeControlMetrics.glyphSmall
        }
    }
}

/// A circular icon button for nav bars, overlays and 3D content.
///
/// ```swift
/// LedgeIconButton(systemImage: "xmark", label: "Close") { dismiss() }
/// LedgeIconButton(systemImage: "camera.rotate", style: .material, label: "Flip camera") { flip() }
/// ```
///
/// `label` is required, not optional: an icon-only control has no visible text,
/// so without it VoiceOver reads the SF Symbol name.
public struct LedgeIconButton: View {
    private let systemImage: String
    private let style: LedgeIconButtonStyleVariant
    private let size: LedgeIconButtonSize
    private let label: String
    private let hint: String?
    private let isSelected: Bool
    private let action: () -> Void

    /// - Parameters:
    ///   - systemImage: SF Symbol name.
    ///   - style: chrome treatment. `.material` for anything over 3D content.
    ///   - size: diameter class. Defaults to `.medium` (44pt).
    ///   - label: **required** VoiceOver label.
    ///   - hint: optional VoiceOver hint.
    ///   - isSelected: renders the selected (filled) state and reports
    ///     `.isSelected` to VoiceOver.
    ///   - action: fired on tap, after a light haptic.
    public init(systemImage: String,
                style: LedgeIconButtonStyleVariant = .surface,
                size: LedgeIconButtonSize = .medium,
                label: String,
                hint: String? = nil,
                isSelected: Bool = false,
                action: @escaping () -> Void) {
        self.systemImage = systemImage
        self.style = style
        self.size = size
        self.label = label
        self.hint = hint
        self.isSelected = isSelected
        self.action = action
    }

    public var body: some View {
        Button {
            LedgeHaptic.light.play()
            action()
        } label: {
            Image(systemName: systemImage)
                .font(.system(size: size.glyphSize, weight: .semibold))
        }
        .buttonStyle(LedgeIconButtonDiscStyle(style: style, size: size, isSelected: isSelected))
        .accessibilityLabel(Text(label))
        .accessibilityHint(hint.map(Text.init) ?? Text(""))
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }
}

private struct LedgeIconButtonDiscStyle: ButtonStyle {
    let style: LedgeIconButtonStyleVariant
    let size: LedgeIconButtonSize
    let isSelected: Bool

    func makeBody(configuration: Configuration) -> some View {
        Inner(configuration: configuration, style: style, size: size, isSelected: isSelected)
    }

    fileprivate struct Inner: View {
        let configuration: Configuration
        let style: LedgeIconButtonStyleVariant
        let size: LedgeIconButtonSize
        let isSelected: Bool

        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        var body: some View {
            let pressed = configuration.isPressed

            configuration.label
                .foregroundStyle(isSelected ? LedgeColor.onPrimary : style.foreground)
                .frame(width: size.diameter, height: size.diameter)
                .background { disc(pressed: pressed) }
                .clipShape(Circle())
                .modifier(OptionalShadow(level: style.shadow))
                .overlay {
                    if !isEnabled {
                        Circle().fill(LedgeColor.surface.opacity(LedgeControlMetrics.disabledVeil))
                    }
                }
                .scaleEffect(pressed ? LedgeMotion.pressScale : 1)
                .animation(LedgeMotion.resolved(pressed ? LedgeMotion.tap : LedgeMotion.release,
                                                reduceMotion: reduceMotion),
                           value: pressed)
                .contentShape(Circle())
        }

        @ViewBuilder
        private func disc(pressed: Bool) -> some View {
            ZStack {
                if isSelected {
                    Circle().fill(LedgeColor.primary)
                } else {
                    switch style {
                    case .surface:
                        Circle().fill(LedgeColor.surface)
                    case .material:
                        // Light-appearance-locked, so `.regularMaterial` always
                        // resolves light: the disc reads as frosted glass over
                        // the 3D scene rather than as a hole punched in it.
                        Circle().fill(.regularMaterial)
                    case .primary:
                        Circle().fill(LedgeColor.primary)
                    case .ghost:
                        Circle().fill(.clear)
                    }
                }
                if pressed {
                    Circle().fill(LedgeColor.ink.opacity(LedgeControlMetrics.pressTint))
                }
            }
        }
    }
}

/// Applies a `LedgeShadow` only when there is one — `ledgeShadow(_:)` takes a
/// non-optional level, and `if let` inside a modifier chain would change the
/// view's type.
private struct OptionalShadow: ViewModifier {
    let level: LedgeShadow?

    func body(content: Content) -> some View {
        if let level {
            content.ledgeShadow(level)
        } else {
            content
        }
    }
}

// MARK: - LedgeChip

/// A pill filter / selector chip.
///
/// Selection is expressed with **ink, not colour** (Lyft §9: "selection is
/// expressed with ink … reserving the magenta family for actions"), and a
/// checkmark appears alongside so the state survives greyscale, glare and
/// colour-vision deficiency.
///
/// ```swift
/// LedgeChip("Bookcases", isSelected: filter == .bookcases) { filter = .bookcases }
/// LedgeChip("Severe", systemImage: "exclamationmark.triangle.fill", count: 3, isSelected: false) { … }
/// ```
public struct LedgeChip: View {
    private let title: String
    private let systemImage: String?
    private let count: Int?
    private let isSelected: Bool
    private let showsSelectionCheck: Bool
    private let action: () -> Void

    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isPressed = false

    /// - Parameters:
    ///   - title: chip label.
    ///   - systemImage: optional leading SF Symbol.
    ///   - count: optional trailing count badge (e.g. how many objects match).
    ///   - isSelected: selected state.
    ///   - showsSelectionCheck: draws a checkmark when selected so selection is
    ///     not carried by fill colour alone. Defaults to `true`; turn it off
    ///     only in a single-select row where the fill is unambiguous **and**
    ///     something else already names the selection.
    ///   - action: fired on tap, after a selection haptic.
    public init(_ title: String,
                systemImage: String? = nil,
                count: Int? = nil,
                isSelected: Bool = false,
                showsSelectionCheck: Bool = true,
                action: @escaping () -> Void) {
        self.title = title
        self.systemImage = systemImage
        self.count = count
        self.isSelected = isSelected
        self.showsSelectionCheck = showsSelectionCheck
        self.action = action
    }

    private var foreground: Color { isSelected ? LedgeColor.inkInverse : LedgeColor.ink }

    public var body: some View {
        Button {
            LedgeHaptic.selection.play()
            action()
        } label: {
            HStack(spacing: LedgeSpacing.xs) {
                if let systemImage {
                    Image(systemName: systemImage)
                        .font(.system(size: LedgeControlMetrics.glyphSmall, weight: .semibold))
                }
                Text(title)
                    .ledgeType(.subheadline)
                    .lineLimit(1)
                if let count {
                    Text("\(count)")
                        .ledgeType(.captionEmphasis, numeric: true)
                        .padding(.horizontal, LedgeSpacing.xs)
                        .padding(.vertical, LedgeSpacing.hair)
                        .background {
                            Capsule().fill(isSelected
                                           ? LedgeColor.inkInverse.opacity(LedgeControlMetrics.disabledVeil / 2)
                                           : LedgeColor.surfaceSunken)
                        }
                }
                if isSelected && showsSelectionCheck {
                    Image(systemName: "checkmark")
                        .font(.system(size: LedgeControlMetrics.glyphSmall, weight: .bold))
                }
            }
            .foregroundStyle(foreground)
            .padding(.horizontal, LedgeSpacing.md)
            .padding(.vertical, LedgeSpacing.xs)
            .frame(minHeight: LedgeSize.buttonSmall)
            .background {
                ZStack {
                    Capsule(style: .continuous)
                        .fill(isSelected ? LedgeColor.ink : LedgeColor.surface)
                    Capsule(style: .continuous)
                        .strokeBorder(isSelected ? .clear : LedgeColor.stroke,
                                      lineWidth: LedgeSize.hairline)
                    if isPressed {
                        Capsule(style: .continuous)
                            .fill(isSelected
                                  ? LedgeColor.surface.opacity(LedgeControlMetrics.pressTint)
                                  : LedgeColor.ink.opacity(LedgeControlMetrics.pressTint))
                    }
                }
            }
            .clipShape(Capsule(style: .continuous))
            .overlay {
                if !isEnabled {
                    Capsule(style: .continuous)
                        .fill(LedgeColor.surface.opacity(LedgeControlMetrics.disabledVeil))
                }
            }
            .scaleEffect(isPressed ? LedgeMotion.pressScale : 1)
        }
        .buttonStyle(LedgePressReporter(isPressed: $isPressed))
        .animation(LedgeMotion.resolved(LedgeMotion.change, reduceMotion: reduceMotion),
                   value: isSelected)
        .animation(LedgeMotion.resolved(isPressed ? LedgeMotion.tap : LedgeMotion.release,
                                        reduceMotion: reduceMotion),
                   value: isPressed)
        .accessibilityLabel(Text(count.map { "\(title), \($0)" } ?? title))
        .accessibilityValue(Text(isSelected ? "Selected" : "Not selected"))
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
        .accessibilityHint(Text(isSelected ? "Double tap to remove this filter"
                                           : "Double tap to apply this filter"))
    }
}

/// A `ButtonStyle` that only reports the press back to the owning view, leaving
/// all rendering to the label. Used where the pressed treatment is easier to
/// express in the label than in a style (chips, rows).
private struct LedgePressReporter: ButtonStyle {
    @Binding var isPressed: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .contentShape(Capsule(style: .continuous))
            .onChange(of: configuration.isPressed) { _, newValue in
                isPressed = newValue
            }
    }
}

// MARK: - LedgeSegmentedControl

/// A pill-in-pill segmented selector over any `CaseIterable & Identifiable`
/// type, with a thumb that slides between segments.
///
/// ```swift
/// enum Mode: String, CaseIterable, Identifiable { case before, after; var id: Self { self } }
/// LedgeSegmentedControl(selection: $mode) { $0.rawValue.capitalized }
/// ```
///
/// The thumb is one view, not one per segment: each segment publishes an
/// invisible source frame through `matchedGeometryEffect`, and the single thumb
/// follows whichever frame matches the current selection. That is what makes it
/// *slide* rather than crossfade, and it means the animation is driven purely by
/// the selection binding.
public struct LedgeSegmentedControl<Item: CaseIterable & Identifiable & Hashable>: View {
    @Binding private var selection: Item
    private let items: [Item]
    private let title: (Item) -> String
    private let icon: (Item) -> String?
    private let accessibilityTitle: String

    @Namespace private var thumb
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var isEnabled

    /// - Parameters:
    ///   - selection: the currently selected case.
    ///   - items: the segments. Defaults to every case, in declaration order.
    ///   - label: VoiceOver label for the control as a whole.
    ///   - icon: optional SF Symbol per segment.
    ///   - title: the visible text for each segment.
    public init(selection: Binding<Item>,
                items: [Item] = Array(Item.allCases),
                label: String = "Selection",
                icon: @escaping (Item) -> String? = { _ in nil },
                title: @escaping (Item) -> String) {
        self._selection = selection
        self.items = items
        self.accessibilityTitle = label
        self.icon = icon
        self.title = title
    }

    public var body: some View {
        ZStack(alignment: .leading) {
            // The one and only thumb. `isSource: false` makes it a follower of
            // whichever segment currently owns the id.
            Capsule(style: .continuous)
                .fill(LedgeColor.surface)
                .ledgeShadow(.hairline)
                .matchedGeometryEffect(id: selection, in: thumb, isSource: false)

            HStack(spacing: 0) {
                ForEach(items) { item in
                    segment(item)
                }
            }
        }
        .padding(LedgeControlMetrics.segmentPadding)
        .background {
            Capsule(style: .continuous).fill(LedgeColor.surfaceSunken)
        }
        .clipShape(Capsule(style: .continuous))
        .overlay {
            if !isEnabled {
                Capsule(style: .continuous)
                    .fill(LedgeColor.surface.opacity(LedgeControlMetrics.disabledVeil))
            }
        }
        .animation(LedgeMotion.resolved(LedgeMotion.change, reduceMotion: reduceMotion),
                   value: selection)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text(accessibilityTitle))
    }

    @ViewBuilder
    private func segment(_ item: Item) -> some View {
        let isSelected = item == selection

        Button {
            guard item != selection else { return }
            LedgeHaptic.selection.play()
            selection = item
        } label: {
            HStack(spacing: LedgeSpacing.xxs) {
                if let name = icon(item) {
                    Image(systemName: name)
                        .font(.system(size: LedgeControlMetrics.glyphSmall, weight: .semibold))
                }
                Text(title(item))
                    .ledgeType(.subheadline)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
            .foregroundStyle(isSelected ? LedgeColor.ink : LedgeColor.inkTertiary)
            .frame(maxWidth: .infinity)
            .frame(minHeight: LedgeControlMetrics.segmentTrackHeight
                   - LedgeControlMetrics.segmentPadding * 2)
            .contentShape(Rectangle())
            // Invisible source frame the thumb tracks.
            .background {
                Color.clear.matchedGeometryEffect(id: item, in: thumb, isSource: true)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(title(item)))
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }
}

// MARK: - LedgeTextField

/// A labelled text input with a focus ring, an error state and a secure
/// variant.
///
/// ```swift
/// LedgeTextField("Room name", text: $name, placeholder: "Living room")
/// LedgeTextField("Passcode", text: $code, isSecure: true, errorMessage: wrong ? "That code didn't work" : nil)
/// ```
///
/// Focus is a **1.5pt purple border plus a 4pt purple halo** — Zip's
/// `--focus-ring: 0 0 0 4px rgba(131,100,191,0.15)` combined with Lyft's 1.5pt
/// `stroke-interactive`. Error swaps the border to `danger` and prints the
/// message beneath with a warning symbol, so the failure is never colour-only.
public struct LedgeTextField: View {
    private let label: String
    @Binding private var text: String
    private let placeholder: String
    private let isSecure: Bool
    private let errorMessage: String?
    private let helpText: String?
    private let leadingIcon: String?
    private let keyboardType: UIKeyboardType
    private let textContentType: UITextContentType?
    private let submitLabel: SubmitLabel
    private let autocapitalization: TextInputAutocapitalization
    private let onSubmit: (() -> Void)?

    @FocusState private var isFocused: Bool
    @State private var isRevealed = false
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// - Parameters:
    ///   - label: the field's visible label, above the input.
    ///   - text: the bound value.
    ///   - placeholder: shown when empty. Never the only label — a placeholder
    ///     disappears the moment the user types, so `label` always shows too.
    ///   - isSecure: renders a secure entry field with a reveal toggle.
    ///   - errorMessage: non-nil switches the field to its error state and
    ///     prints the message beneath.
    ///   - helpText: shown beneath when there is no error.
    ///   - leadingIcon: optional SF Symbol in the leading well.
    ///   - keyboardType: keyboard to present.
    ///   - textContentType: autofill semantics.
    ///   - submitLabel: return-key label.
    ///   - autocapitalization: defaults to `.sentences`.
    ///   - onSubmit: fired when the return key is pressed.
    public init(_ label: String,
                text: Binding<String>,
                placeholder: String = "",
                isSecure: Bool = false,
                errorMessage: String? = nil,
                helpText: String? = nil,
                leadingIcon: String? = nil,
                keyboardType: UIKeyboardType = .default,
                textContentType: UITextContentType? = nil,
                submitLabel: SubmitLabel = .done,
                autocapitalization: TextInputAutocapitalization = .sentences,
                onSubmit: (() -> Void)? = nil) {
        self.label = label
        self._text = text
        self.placeholder = placeholder
        self.isSecure = isSecure
        self.errorMessage = errorMessage
        self.helpText = helpText
        self.leadingIcon = leadingIcon
        self.keyboardType = keyboardType
        self.textContentType = textContentType
        self.submitLabel = submitLabel
        self.autocapitalization = autocapitalization
        self.onSubmit = onSubmit
    }

    private var hasError: Bool { errorMessage != nil }

    private var borderColor: Color {
        if hasError { return LedgeColor.danger }
        if isFocused { return LedgeColor.primary }
        return LedgeColor.stroke
    }

    private var borderWidth: CGFloat {
        (hasError || isFocused) ? LedgeSize.strokeEmphasis : LedgeSize.hairline
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: LedgeSpacing.xs) {
            Text(label)
                .ledgeType(.subheadline)
                .foregroundStyle(LedgeColor.inkSecondary)

            field
                .frame(minHeight: LedgeSize.field)
                .background {
                    RoundedRectangle(cornerRadius: LedgeRadius.input, style: .continuous)
                        .fill(LedgeColor.surface)
                }
                .overlay {
                    RoundedRectangle(cornerRadius: LedgeRadius.input, style: .continuous)
                        .strokeBorder(borderColor, lineWidth: borderWidth)
                }
                .overlay {
                    // Zip's 4pt focus halo, drawn outside the border.
                    if isFocused {
                        RoundedRectangle(cornerRadius: LedgeRadius.input + LedgeSpacing.xxs,
                                         style: .continuous)
                            .strokeBorder(LedgeColor.focusRing,
                                          lineWidth: LedgeControlMetrics.focusRingWidth)
                            .padding(-LedgeSpacing.xxs)
                    }
                }
                .overlay {
                    if !isEnabled {
                        RoundedRectangle(cornerRadius: LedgeRadius.input, style: .continuous)
                            .fill(LedgeColor.surface.opacity(LedgeControlMetrics.disabledVeil))
                    }
                }

            footer
        }
        .animation(LedgeMotion.resolved(LedgeMotion.colorShift, reduceMotion: reduceMotion),
                   value: isFocused)
        .animation(LedgeMotion.resolved(LedgeMotion.reveal, reduceMotion: reduceMotion),
                   value: hasError)
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder
    private var field: some View {
        HStack(spacing: LedgeSpacing.sm) {
            if let leadingIcon {
                Image(systemName: leadingIcon)
                    .font(.system(size: LedgeControlMetrics.glyphMedium, weight: .regular))
                    .foregroundStyle(LedgeColor.inkTertiary)
            }

            ZStack(alignment: .leading) {
                // Own placeholder, so its colour is a Ledge token rather than
                // SwiftUI's system grey.
                if text.isEmpty {
                    Text(placeholder)
                        .ledgeType(.body)
                        .foregroundStyle(LedgeColor.inkTertiary)
                        .allowsHitTesting(false)
                }
                entry
            }

            if isSecure {
                Button {
                    LedgeHaptic.light.play()
                    isRevealed.toggle()
                } label: {
                    Image(systemName: isRevealed ? "eye.slash" : "eye")
                        .font(.system(size: LedgeControlMetrics.glyphMedium, weight: .regular))
                        .foregroundStyle(LedgeColor.inkTertiary)
                        .frame(width: LedgeSize.minimumTapTarget,
                               height: LedgeSize.minimumTapTarget)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(isRevealed ? "Hide \(label)" : "Show \(label)"))
            } else if !text.isEmpty && isFocused {
                Button {
                    text = ""
                    LedgeHaptic.light.play()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: LedgeControlMetrics.glyphMedium))
                        .foregroundStyle(LedgeColor.inkTertiary)
                        .frame(width: LedgeSize.minimumTapTarget,
                               height: LedgeSize.minimumTapTarget)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("Clear \(label)"))
            }
        }
        .padding(.horizontal, LedgeSpacing.md)
        .padding(.vertical, LedgeSpacing.xs)
    }

    @ViewBuilder
    private var entry: some View {
        Group {
            if isSecure && !isRevealed {
                SecureField("", text: $text)
            } else {
                TextField("", text: $text)
            }
        }
        .ledgeType(.body)
        .foregroundStyle(LedgeColor.ink)
        .tint(LedgeColor.primary)
        .focused($isFocused)
        .keyboardType(keyboardType)
        .textContentType(textContentType)
        .textInputAutocapitalization(autocapitalization)
        .submitLabel(submitLabel)
        .onSubmit { onSubmit?() }
        .accessibilityLabel(Text(label))
        .accessibilityHint(Text(errorMessage ?? helpText ?? ""))
    }

    @ViewBuilder
    private var footer: some View {
        if let errorMessage {
            // Symbol + text, so the error is legible without colour.
            Label {
                Text(errorMessage).ledgeType(.footnote)
            } icon: {
                Image(systemName: "exclamationmark.circle.fill")
                    .font(.system(size: LedgeControlMetrics.glyphSmall))
            }
            .foregroundStyle(LedgeColor.danger)
            .accessibilityLabel(Text("Error: \(errorMessage)"))
        } else if let helpText {
            Text(helpText)
                .ledgeType(.footnote)
                .foregroundStyle(LedgeColor.inkTertiary)
        }
    }
}

// MARK: - LedgeStepper

/// A −/+ quantity stepper with the value between the two buttons.
///
/// ```swift
/// LedgeStepper("Shelves", value: $shelves, in: 1...8)
/// ```
///
/// Lyft §6.8: 40pt circular buttons, `surface-secondary` fill, value at
/// `title-w1` between them. Hitting either bound plays a warning haptic rather
/// than silently doing nothing.
public struct LedgeStepper: View {
    private let label: String
    @Binding private var value: Int
    private let range: ClosedRange<Int>
    private let step: Int
    private let format: (Int) -> String

    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// - Parameters:
    ///   - label: visible leading label, also the VoiceOver label.
    ///   - value: bound integer.
    ///   - range: inclusive bounds. Defaults to `0...99`.
    ///   - step: increment. Defaults to 1.
    ///   - format: renders the value (units, "×", "None" at zero…). Defaults to
    ///     the plain number.
    public init(_ label: String,
                value: Binding<Int>,
                in range: ClosedRange<Int> = 0...99,
                step: Int = 1,
                format: @escaping (Int) -> String = { "\($0)" }) {
        self.label = label
        self._value = value
        self.range = range
        self.step = step
        self.format = format
    }

    private var canDecrement: Bool { value - step >= range.lowerBound }
    private var canIncrement: Bool { value + step <= range.upperBound }

    public var body: some View {
        HStack(spacing: LedgeSpacing.md) {
            Text(label)
                .ledgeType(.bodyEmphasis)
                .foregroundStyle(LedgeColor.ink)

            Spacer(minLength: LedgeSpacing.md)

            HStack(spacing: LedgeSpacing.md) {
                button(symbol: "minus", enabled: canDecrement, label: "Decrease \(label)") {
                    adjust(by: -step)
                }

                Text(format(value))
                    .ledgeType(.title3, numeric: true)
                    .foregroundStyle(LedgeColor.ink)
                    .frame(minWidth: LedgeControlMetrics.stepperButtonDiameter)
                    .animation(LedgeMotion.resolved(LedgeMotion.change, reduceMotion: reduceMotion),
                               value: value)

                button(symbol: "plus", enabled: canIncrement, label: "Increase \(label)") {
                    adjust(by: step)
                }
            }
        }
        .opacity(isEnabled ? 1 : 1 - LedgeControlMetrics.disabledVeil)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(label))
        .accessibilityValue(Text(format(value)))
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: adjust(by: step)
            case .decrement: adjust(by: -step)
            @unknown default: break
            }
        }
    }

    private func adjust(by delta: Int) {
        let next = value + delta
        guard range.contains(next) else {
            LedgeHaptic.warning.play()
            return
        }
        value = next
        LedgeHaptic.light.play()
    }

    @ViewBuilder
    private func button(symbol: String,
                        enabled: Bool,
                        label: String,
                        action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: LedgeControlMetrics.glyphSmall, weight: .bold))
        }
        .buttonStyle(LedgeStepperButtonStyle())
        .disabled(!enabled)
        .accessibilityLabel(Text(label))
        .accessibilityHidden(true) // The stepper as a whole is the a11y element.
    }
}

private struct LedgeStepperButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Inner(configuration: configuration)
    }

    fileprivate struct Inner: View {
        let configuration: Configuration
        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        var body: some View {
            let pressed = configuration.isPressed
            configuration.label
                .foregroundStyle(isEnabled ? LedgeColor.ink : LedgeColor.inkTertiary)
                .frame(width: LedgeControlMetrics.stepperButtonDiameter,
                       height: LedgeControlMetrics.stepperButtonDiameter)
                .background {
                    ZStack {
                        Circle().fill(LedgeColor.surfaceSunken)
                        if pressed {
                            Circle().fill(LedgeColor.ink.opacity(LedgeControlMetrics.pressTint))
                        }
                    }
                }
                .opacity(isEnabled ? 1 : 1 - LedgeControlMetrics.disabledVeil)
                .scaleEffect(pressed ? LedgeMotion.pressScale : 1)
                .animation(LedgeMotion.resolved(pressed ? LedgeMotion.tap : LedgeMotion.release,
                                                reduceMotion: reduceMotion),
                           value: pressed)
                .contentShape(Circle())
        }
    }
}

// MARK: - LedgeSlider

/// The intensity slider — the control the user drags to choose how hard the
/// earthquake shakes.
///
/// This is the most important control in the app, so it gets more than a
/// generic slider does:
///
/// - **A four-band gradient track.** The track runs Low → Moderate → High →
///   Severe through `LedgeRiskBand.mark`, at low opacity ahead of the thumb and
///   full strength behind it, so the user can see the consequence of dragging
///   further before they commit to it.
/// - **A value bubble** above the thumb carrying the number *and the band's
///   name* — the band is never communicated by hue alone.
/// - **Haptic detents.** Every integer step fires a selection tick from a
///   prepared generator, so dragging feels like a physical notched dial. The
///   two ends fire a heavier tap.
/// - **A 44pt tap row** around a 28pt thumb (Lyft's minimum target), and the
///   whole row is draggable, not just the thumb.
///
/// ```swift
/// LedgeSlider(value: $magnitude, in: 4...9, step: 0.5, label: "Magnitude")
/// ```
///
/// - Note: this is the one control in the family declared `internal` rather
///   than `public`. Its API surfaces `LedgeRiskBand`, which `Theme.swift`
///   declares internal, and Swift will not let a public signature mention an
///   internal type. Ledge ships as a single module, so inside the app the two
///   access levels are indistinguishable.
struct LedgeSlider: View {
    @Binding private var value: Double
    private let range: ClosedRange<Double>
    private let step: Double
    private let label: String
    private let valueLabel: (Double) -> String
    private let band: (Double) -> LedgeRiskBand
    private let minimumLabel: String?
    private let maximumLabel: String?

    @State private var ticker = UISelectionFeedbackGenerator()
    @State private var isDragging = false
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// - Parameters:
    ///   - value: bound value, snapped to `step`.
    ///   - range: inclusive bounds. Defaults to `1...10` (a shake-intensity
    ///     scale).
    ///   - step: detent size. Every landed detent fires a haptic tick.
    ///   - label: visible label above the track, also the VoiceOver label.
    ///   - minimumLabel: caption under the leading end (e.g. "Barely felt").
    ///   - maximumLabel: caption under the trailing end (e.g. "Destructive").
    ///   - valueLabel: renders the value into the bubble and the right-hand
    ///     readout. Defaults to a trimmed number.
    ///   - band: maps a value to a risk band. Defaults to even quartiles of
    ///     `range`. Pass your own to match a real intensity scale.
    init(value: Binding<Double>,
                in range: ClosedRange<Double> = 1...10,
                step: Double = 1,
                label: String = "Intensity",
                minimumLabel: String? = nil,
                maximumLabel: String? = nil,
                valueLabel: @escaping (Double) -> String = LedgeSlider.defaultValueLabel,
                band: ((Double) -> LedgeRiskBand)? = nil) {
        self._value = value
        self.range = range
        self.step = max(step, .leastNonzeroMagnitude)
        self.label = label
        self.minimumLabel = minimumLabel
        self.maximumLabel = maximumLabel
        self.valueLabel = valueLabel
        let bounds = range
        self.band = band ?? { LedgeSlider.defaultBand(for: $0, in: bounds) }
    }

    /// Plain number, with the decimal point dropped when it is a whole value.
    static func defaultValueLabel(_ value: Double) -> String {
        value == value.rounded() ? String(Int(value.rounded())) : String(format: "%.1f", value)
    }

    /// Even quartiles of the range, in `LedgeRiskBand`'s declaration order.
    static func defaultBand(for value: Double, in range: ClosedRange<Double>) -> LedgeRiskBand {
        let span = range.upperBound - range.lowerBound
        guard span > 0 else { return .low }
        let t = (value - range.lowerBound) / span
        switch t {
        case ..<0.25: return .low
        case ..<0.5: return .moderate
        case ..<0.75: return .high
        default: return .severe
        }
    }

    private var fraction: Double {
        let span = range.upperBound - range.lowerBound
        guard span > 0 else { return 0 }
        return min(max((value - range.lowerBound) / span, 0), 1)
    }

    private var currentBand: LedgeRiskBand { band(value) }

    private var trackGradient: LinearGradient {
        LinearGradient(colors: LedgeRiskBand.allCases.map(\.mark),
                       startPoint: .leading,
                       endPoint: .trailing)
    }

    private var rowHeight: CGFloat {
        LedgeSize.minimumTapTarget
    }

    var body: some View {
        VStack(alignment: .leading, spacing: LedgeSpacing.xs) {
            header

            GeometryReader { geo in
                track(in: geo.size.width)
                    .frame(width: geo.size.width, height: rowHeight)
                    .contentShape(Rectangle())
                    .gesture(drag(width: geo.size.width))
            }
            .frame(height: rowHeight)

            if minimumLabel != nil || maximumLabel != nil {
                HStack {
                    Text(minimumLabel ?? "")
                    Spacer(minLength: LedgeSpacing.md)
                    Text(maximumLabel ?? "")
                }
                .ledgeType(.caption)
                .foregroundStyle(LedgeColor.inkTertiary)
            }
        }
        .opacity(isEnabled ? 1 : 1 - LedgeControlMetrics.disabledVeil)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(label))
        .accessibilityValue(Text("\(valueLabel(value)), \(currentBand.title) risk"))
        .accessibilityHint(Text("Swipe up or down to change the shake intensity"))
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: nudge(by: step)
            case .decrement: nudge(by: -step)
            @unknown default: break
            }
        }
        .onAppear { ticker.prepare() }
    }

    // ── Pieces ──────────────────────────────────────────────────────────

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(label)
                .ledgeType(.subheadline)
                .foregroundStyle(LedgeColor.inkSecondary)

            Spacer(minLength: LedgeSpacing.xs)

            // Textual readout: the band's name always appears in words, so the
            // gradient is decoration rather than the sole carrier of meaning.
            Text(currentBand.title)
                .ledgeType(.captionEmphasis)
                .foregroundStyle(currentBand.mark)
                .padding(.horizontal, LedgeSpacing.xs)
                .padding(.vertical, LedgeSpacing.hair)
                .background { Capsule().fill(currentBand.surface) }

            Text(valueLabel(value))
                .ledgeType(.headline, numeric: true)
                .foregroundStyle(LedgeColor.ink)
        }
    }

    @ViewBuilder
    private func track(in width: CGFloat) -> some View {
        let thumbSize = LedgeControlMetrics.sliderThumbDiameter
        let usable = max(width - thumbSize, 0)
        let thumbX = thumbSize / 2 + usable * fraction

        ZStack(alignment: .leading) {
            // Recessed well.
            Capsule()
                .fill(LedgeColor.surfaceSunken)
                .frame(height: LedgeControlMetrics.sliderTrackHeight)

            // The whole ramp, dimmed — you can see where you are going.
            Capsule()
                .fill(trackGradient)
                .frame(height: LedgeControlMetrics.sliderTrackHeight)
                .opacity(0.28)

            // The travelled portion, at full strength.
            Capsule()
                .fill(trackGradient)
                .frame(width: max(thumbX, LedgeControlMetrics.sliderTrackHeight),
                       height: LedgeControlMetrics.sliderTrackHeight)
                .mask(alignment: .leading) {
                    Capsule().frame(width: max(thumbX, LedgeControlMetrics.sliderTrackHeight))
                }

            // Detent pips, so the notches are visible as well as felt.
            detents(usable: usable, thumbSize: thumbSize)

            // Thumb.
            Circle()
                .fill(LedgeColor.surface)
                .frame(width: thumbSize, height: thumbSize)
                .overlay {
                    Circle().strokeBorder(currentBand.mark, lineWidth: LedgeSize.strokeEmphasis)
                }
                .ledgeShadow(.raised)
                .scaleEffect(isDragging ? 1 / LedgeMotion.pressScale : 1)
                .offset(x: thumbX - thumbSize / 2)
                .overlay(alignment: .leading) {
                    bubble
                        .offset(x: thumbX - LedgeControlMetrics.sliderBubbleMinWidth / 2,
                                y: -(rowHeight / 2 + LedgeSpacing.md))
                        .opacity(isDragging ? 1 : 0)
                        .allowsHitTesting(false)
                }
        }
        .animation(LedgeMotion.resolved(LedgeMotion.change, reduceMotion: reduceMotion),
                   value: value)
        .animation(LedgeMotion.resolved(LedgeMotion.reveal, reduceMotion: reduceMotion),
                   value: isDragging)
    }

    @ViewBuilder
    private func detents(usable: CGFloat, thumbSize: CGFloat) -> some View {
        let count = Int(((range.upperBound - range.lowerBound) / step).rounded())
        // Only draw pips when they will not turn the track into a solid line.
        if count > 1 && count <= 12 {
            ZStack(alignment: .leading) {
                ForEach(0...count, id: \.self) { index in
                    let t = Double(index) / Double(count)
                    Circle()
                        .fill(LedgeColor.ink.opacity(LedgeControlMetrics.ghostPressTint * 2))
                        .frame(width: LedgeSpacing.xxs, height: LedgeSpacing.xxs)
                        .offset(x: thumbSize / 2 + usable * t - LedgeSpacing.hair)
                }
            }
            .allowsHitTesting(false)
        }
    }

    private var bubble: some View {
        VStack(spacing: 0) {
            Text(valueLabel(value))
                .ledgeType(.bodyEmphasis, numeric: true)
            Text(currentBand.title)
                .ledgeType(.caption)
        }
        .foregroundStyle(currentBand.mark)
        .padding(.horizontal, LedgeSpacing.sm)
        .padding(.vertical, LedgeSpacing.xs)
        .frame(minWidth: LedgeControlMetrics.sliderBubbleMinWidth)
        .background {
            Capsule(style: .continuous).fill(currentBand.surface)
        }
        .ledgeShadow(.raised)
    }

    // ── Interaction ─────────────────────────────────────────────────────

    private func drag(width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { gesture in
                if !isDragging { isDragging = true }
                let thumbSize = LedgeControlMetrics.sliderThumbDiameter
                let usable = max(width - thumbSize, 1)
                let raw = (gesture.location.x - thumbSize / 2) / usable
                let clamped = min(max(Double(raw), 0), 1)
                let unsnapped = range.lowerBound + clamped * (range.upperBound - range.lowerBound)
                commit(snap(unsnapped))
            }
            .onEnded { _ in
                isDragging = false
            }
    }

    private func nudge(by delta: Double) {
        let next = snap(value + delta)
        guard next != value else {
            LedgeHaptic.warning.play()
            return
        }
        commit(next)
    }

    private func snap(_ raw: Double) -> Double {
        let steps = ((raw - range.lowerBound) / step).rounded()
        let snapped = range.lowerBound + steps * step
        return min(max(snapped, range.lowerBound), range.upperBound)
    }

    private func commit(_ next: Double) {
        guard next != value else { return }
        let wasBand = currentBand
        value = next
        // A tick at every detent; a heavier tap when a new risk band is entered
        // or an end of the scale is reached, so the important moments are
        // distinguishable with the phone in your pocket.
        if band(next) != wasBand || next == range.lowerBound || next == range.upperBound {
            LedgeHaptic.medium.play()
            ticker.prepare()
        } else {
            ticker.selectionChanged()
            ticker.prepare()
        }
    }
}

// MARK: - LedgeToggle

/// A labelled switch row.
///
/// ```swift
/// LedgeToggle("Haptics during the quake", isOn: $haptics)
/// LedgeToggle("Slow motion", subtitle: "Play the simulation at quarter speed", isOn: $slowMo)
/// ```
///
/// Built on SwiftUI's `Toggle` so it inherits the correct VoiceOver traits and
/// the "on/off" value for free; only the switch itself is redrawn. Track 51×31
/// with a 27pt thumb (Lyft §6.8), off state `strokeStrong`, on state `primary`.
/// The thumb's *position* carries the state, so colour is not the only channel.
public struct LedgeToggle: View {
    private let title: String
    private let subtitle: String?
    private let systemImage: String?
    @Binding private var isOn: Bool

    /// - Parameters:
    ///   - title: the row's label.
    ///   - subtitle: optional explanatory line beneath.
    ///   - systemImage: optional leading SF Symbol.
    ///   - isOn: bound state.
    public init(_ title: String,
                subtitle: String? = nil,
                systemImage: String? = nil,
                isOn: Binding<Bool>) {
        self.title = title
        self.subtitle = subtitle
        self.systemImage = systemImage
        self._isOn = isOn
    }

    public var body: some View {
        Toggle(isOn: $isOn) {
            HStack(spacing: LedgeSpacing.sm) {
                if let systemImage {
                    Image(systemName: systemImage)
                        .font(.system(size: LedgeControlMetrics.glyphMedium, weight: .regular))
                        .foregroundStyle(LedgeColor.primary)
                        .frame(width: LedgeControlMetrics.glyphLarge)
                }
                VStack(alignment: .leading, spacing: LedgeSpacing.hair) {
                    Text(title)
                        .ledgeType(.bodyEmphasis)
                        .foregroundStyle(LedgeColor.ink)
                    if let subtitle {
                        Text(subtitle)
                            .ledgeType(.footnote)
                            .foregroundStyle(LedgeColor.inkTertiary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
        .toggleStyle(LedgeSwitchToggleStyle())
        .frame(minHeight: LedgeSize.row)
        .accessibilityHint(Text(subtitle ?? ""))
    }
}

/// The Ledge switch. Usable on its own `Toggle` if you need a bare switch:
/// `Toggle("", isOn: $x).toggleStyle(LedgeSwitchToggleStyle()).labelsHidden()`.
public struct LedgeSwitchToggleStyle: ToggleStyle {
    public init() {}

    public func makeBody(configuration: Configuration) -> some View {
        Inner(configuration: configuration)
    }

    /// Public only because `ToggleStyle.makeBody` is public and this is its
    /// return type; it is not meant to be constructed directly.
    public struct Inner: View {
        let configuration: Configuration
        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        public var body: some View {
            HStack(spacing: LedgeSpacing.md) {
                configuration.label
                Spacer(minLength: LedgeSpacing.xs)
                switchTrack
            }
            .contentShape(Rectangle())
            .onTapGesture {
                LedgeHaptic.light.play()
                configuration.isOn.toggle()
            }
            .opacity(isEnabled ? 1 : 1 - LedgeControlMetrics.disabledVeil)
        }

        private var switchTrack: some View {
            let travel = LedgeControlMetrics.switchTrackWidth
                - LedgeControlMetrics.switchThumbDiameter
                - LedgeControlMetrics.switchThumbInset * 2

            return ZStack(alignment: configuration.isOn ? .trailing : .leading) {
                Capsule()
                    .fill(configuration.isOn ? LedgeColor.primary : LedgeColor.strokeStrong)
                Circle()
                    .fill(LedgeColor.surface)
                    .frame(width: LedgeControlMetrics.switchThumbDiameter,
                           height: LedgeControlMetrics.switchThumbDiameter)
                    .ledgeShadow(.hairline)
                    .padding(LedgeControlMetrics.switchThumbInset)
            }
            .frame(width: LedgeControlMetrics.switchTrackWidth,
                   height: LedgeControlMetrics.switchTrackHeight)
            .animation(LedgeMotion.resolved(LedgeMotion.change, reduceMotion: reduceMotion),
                       value: configuration.isOn)
            .accessibilityHidden(true) // The Toggle itself is the a11y element.
            .frame(minWidth: travel) // Keeps the layout honest if the track ever changes.
        }
    }
}

// ─────────────────────────────────────────────────────────────────────────
// MARK: - Previews
// ─────────────────────────────────────────────────────────────────────────
//
//  These are the review surface for the control family. Each block labels
//  every case it shows, including the ugly ones — long text, disabled,
//  loading, error, both ends of a range — because that is where a component
//  actually fails.
//

/// A tiny holder so previews can be stateful without `@Previewable`, which
/// would tie this file to a newer toolchain than the project targets.
private struct PreviewState<Value, Content: View>: View {
    @State private var value: Value
    private let content: (Binding<Value>) -> Content

    init(_ initial: Value, @ViewBuilder content: @escaping (Binding<Value>) -> Content) {
        _value = State(initialValue: initial)
        self.content = content
    }

    var body: some View { content($value) }
}

private struct PreviewSection<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: LedgeSpacing.sm) {
            Text(title)
                .ledgeType(.overline)
                .foregroundStyle(LedgeColor.inkTertiary)
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: Preview fixtures

private enum PreviewViewMode: String, CaseIterable, Identifiable {
    case before, during, after
    var id: Self { self }
    var title: String {
        switch self {
        case .before: return "Before"
        case .during: return "During"
        case .after: return "After"
        }
    }
    var symbol: String {
        switch self {
        case .before: return "house"
        case .during: return "waveform.path"
        case .after: return "checkmark.seal"
        }
    }
}

private enum PreviewLongMode: String, CaseIterable, Identifiable {
    case recommended, everything
    var id: Self { self }
    var title: String {
        switch self {
        case .recommended: return "Recommended fixes"
        case .everything: return "Everything we found"
        }
    }
}

// MARK: LedgeButton previews

#Preview("LedgeButton — variants") {
    ScrollView {
        VStack(spacing: LedgeSpacing.xl) {
            PreviewSection(title: "Primary") {
                LedgeButton("Run the earthquake") {}
            }
            PreviewSection(title: "Secondary — lavender fill, purple label") {
                LedgeButton("Scan another room", variant: .secondary) {}
            }
            PreviewSection(title: "Tertiary — text only") {
                LedgeButton("Not now", variant: .tertiary) {}
            }
            PreviewSection(title: "Destructive") {
                LedgeButton("Delete this scan", variant: .destructive) {}
            }
            PreviewSection(title: "Accent — the yuzu moment, once per screen") {
                LedgeButton("See what you can fix", variant: .accent) {}
            }
        }
        .padding(.vertical, LedgeSpacing.xl)
    }
    .ledgeScreen()
}

#Preview("LedgeButton — sizes & icons") {
    ScrollView {
        VStack(spacing: LedgeSpacing.xl) {
            PreviewSection(title: "Large 56 · Medium 48 · Small 36") {
                VStack(spacing: LedgeSpacing.sm) {
                    LedgeButton("Large", size: .large) {}
                    LedgeButton("Medium", size: .medium) {}
                    LedgeButton("Small", size: .small) {}
                }
            }
            PreviewSection(title: "Leading icon") {
                LedgeButton("Rescan the room", variant: .secondary, leadingIcon: "arrow.clockwise") {}
            }
            PreviewSection(title: "Trailing icon") {
                LedgeButton("Continue", trailingIcon: "arrow.right") {}
            }
            PreviewSection(title: "Both icons, small, hugging") {
                HStack {
                    LedgeButton("Filter",
                                variant: .secondary,
                                size: .small,
                                leadingIcon: "line.3.horizontal.decrease",
                                trailingIcon: "chevron.down",
                                fillsWidth: false) {}
                    Spacer()
                }
            }
        }
        .padding(.vertical, LedgeSpacing.xl)
    }
    .ledgeScreen()
}

#Preview("LedgeButton — states & edge cases") {
    ScrollView {
        VStack(spacing: LedgeSpacing.xl) {
            PreviewSection(title: "Disabled — 62% white veil, every variant") {
                VStack(spacing: LedgeSpacing.sm) {
                    LedgeButton("Primary disabled") {}.disabled(true)
                    LedgeButton("Secondary disabled", variant: .secondary) {}.disabled(true)
                    LedgeButton("Tertiary disabled", variant: .tertiary) {}.disabled(true)
                    LedgeButton("Destructive disabled", variant: .destructive) {}.disabled(true)
                    LedgeButton("Accent disabled", variant: .accent) {}.disabled(true)
                }
            }
            PreviewSection(title: "Loading — width is unchanged from the resting label") {
                VStack(spacing: LedgeSpacing.sm) {
                    LedgeButton("Simulating") {}
                    LedgeButton("Simulating", isLoading: true) {}
                    LedgeButton("Simulating", variant: .secondary, isLoading: true) {}
                }
            }
            PreviewSection(title: "Long label — wraps to two lines, pill keeps its shape") {
                LedgeButton("Save this report and share it with everyone in the building") {}
            }
            PreviewSection(title: "Very long label, small size") {
                LedgeButton("Show me every single object we identified in this room",
                            variant: .secondary,
                            size: .small) {}
            }
            PreviewSection(title: "Two buttons stacked — Lyft's dialog order") {
                VStack(spacing: LedgeSpacing.xs) {
                    LedgeButton("Delete scan", variant: .destructive, size: .medium) {}
                    LedgeButton("Keep it", variant: .tertiary, size: .medium) {}
                }
            }
        }
        .padding(.vertical, LedgeSpacing.xl)
    }
    .ledgeScreen()
}

#Preview("LedgeButton — accessibility sizes") {
    ScrollView {
        VStack(spacing: LedgeSpacing.xl) {
            PreviewSection(title: "Default") {
                LedgeButton("Run the earthquake", trailingIcon: "arrow.right") {}
            }
            PreviewSection(title: "xxxLarge") {
                LedgeButton("Run the earthquake", trailingIcon: "arrow.right") {}
                    .environment(\.dynamicTypeSize, .xxxLarge)
            }
            PreviewSection(title: "accessibility5 — capped at 1.20× for display roles") {
                LedgeButton("Run the earthquake", trailingIcon: "arrow.right") {}
                    .environment(\.dynamicTypeSize, .accessibility5)
            }
            PreviewSection(title: "Reduce Motion — toggle it in Settings › Accessibility › Motion; the press lands instantly") {
                LedgeButton("Press me", variant: .secondary) {}
            }
        }
        .padding(.vertical, LedgeSpacing.xl)
    }
    .ledgeScreen()
}

// MARK: LedgeIconButton previews

#Preview("LedgeIconButton") {
    ScrollView {
        VStack(spacing: LedgeSpacing.xl) {
            PreviewSection(title: "Surface — 48 / 44 / 36") {
                HStack(spacing: LedgeSpacing.md) {
                    LedgeIconButton(systemImage: "xmark", size: .large, label: "Close") {}
                    LedgeIconButton(systemImage: "xmark", size: .medium, label: "Close") {}
                    LedgeIconButton(systemImage: "xmark", size: .small, label: "Close") {}
                }
            }
            PreviewSection(title: "Primary · Ghost · Selected") {
                HStack(spacing: LedgeSpacing.md) {
                    LedgeIconButton(systemImage: "play.fill", style: .primary, label: "Play") {}
                    LedgeIconButton(systemImage: "ellipsis", style: .ghost, label: "More") {}
                    LedgeIconButton(systemImage: "bookmark.fill",
                                    label: "Saved",
                                    isSelected: true) {}
                }
            }
            PreviewSection(title: "Disabled") {
                HStack(spacing: LedgeSpacing.md) {
                    LedgeIconButton(systemImage: "arrow.uturn.backward", label: "Undo") {}
                        .disabled(true)
                    LedgeIconButton(systemImage: "play.fill", style: .primary, label: "Play") {}
                        .disabled(true)
                }
            }
            PreviewSection(title: "Material — over 3D content") {
                ZStack {
                    // Stand-in for the RoomPlan viewport.
                    LinearGradient(colors: [LedgeColor.riskSevereMark, LedgeColor.primary],
                                   startPoint: .topLeading,
                                   endPoint: .bottomTrailing)
                    .frame(height: LedgeSpacing.hero * 2)
                    .clipShape(RoundedRectangle(cornerRadius: LedgeRadius.card, style: .continuous))

                    HStack(spacing: LedgeSpacing.md) {
                        LedgeIconButton(systemImage: "chevron.left",
                                        style: .material,
                                        size: .large,
                                        label: "Back") {}
                        LedgeIconButton(systemImage: "camera.rotate",
                                        style: .material,
                                        size: .large,
                                        label: "Flip camera") {}
                        LedgeIconButton(systemImage: "questionmark",
                                        style: .material,
                                        size: .large,
                                        label: "Help",
                                        hint: "Explains what the colours mean") {}
                    }
                }
            }
        }
        .padding(.vertical, LedgeSpacing.xl)
    }
    .ledgeScreen()
}

// MARK: LedgeChip previews

#Preview("LedgeChip") {
    PreviewState(Set<String>(["Bookcases"])) { selected in
        ScrollView {
            VStack(spacing: LedgeSpacing.xl) {
                PreviewSection(title: "Interactive — tap to toggle") {
                    HStack(spacing: LedgeSpacing.xs) {
                        ForEach(["Bookcases", "TVs", "Lamps"], id: \.self) { name in
                            LedgeChip(name, isSelected: selected.wrappedValue.contains(name)) {
                                if selected.wrappedValue.contains(name) {
                                    selected.wrappedValue.remove(name)
                                } else {
                                    selected.wrappedValue.insert(name)
                                }
                            }
                        }
                        Spacer()
                    }
                }
                PreviewSection(title: "Unselected · Selected — ink fill plus a checkmark") {
                    HStack(spacing: LedgeSpacing.xs) {
                        LedgeChip("All objects") {}
                        LedgeChip("All objects", isSelected: true) {}
                        Spacer()
                    }
                }
                PreviewSection(title: "With icon and count") {
                    HStack(spacing: LedgeSpacing.xs) {
                        LedgeChip("Severe",
                                  systemImage: "exclamationmark.triangle.fill",
                                  count: 3) {}
                        LedgeChip("Low", systemImage: "checkmark.circle.fill", count: 12) {}
                        Spacer()
                    }
                }
                PreviewSection(title: "Long label — truncates rather than wrapping") {
                    LedgeChip("Everything on a shelf above shoulder height", isSelected: true) {}
                }
                PreviewSection(title: "Disabled") {
                    HStack(spacing: LedgeSpacing.xs) {
                        LedgeChip("Unavailable") {}.disabled(true)
                        LedgeChip("Unavailable", isSelected: true) {}.disabled(true)
                        Spacer()
                    }
                }
                PreviewSection(title: "Scrolling row — 8pt gaps, Lyft filter row") {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: LedgeSpacing.xs) {
                            ForEach(["All", "Unsafe", "Bookcases", "TVs", "Lamps", "Mirrors", "Cabinets"],
                                    id: \.self) { name in
                                LedgeChip(name, isSelected: name == "Unsafe") {}
                            }
                        }
                    }
                }
            }
            .padding(.vertical, LedgeSpacing.xl)
        }
        .ledgeScreen()
    }
}

// MARK: LedgeSegmentedControl previews

#Preview("LedgeSegmentedControl") {
    ScrollView {
        VStack(spacing: LedgeSpacing.xl) {
            PreviewSection(title: "Three segments — drag the thumb by tapping") {
                PreviewState(PreviewViewMode.before) { mode in
                    LedgeSegmentedControl(selection: mode, label: "View mode") { $0.title }
                }
            }
            PreviewSection(title: "With icons") {
                PreviewState(PreviewViewMode.during) { mode in
                    LedgeSegmentedControl(selection: mode,
                                          label: "View mode",
                                          icon: { $0.symbol }) { $0.title }
                }
            }
            PreviewSection(title: "Two segments, long labels — scale down, never wrap") {
                PreviewState(PreviewLongMode.recommended) { mode in
                    LedgeSegmentedControl(selection: mode, label: "List mode") { $0.title }
                }
            }
            PreviewSection(title: "Explicit subset of cases") {
                PreviewState(PreviewViewMode.after) { mode in
                    LedgeSegmentedControl(selection: mode,
                                          items: [.before, .after],
                                          label: "Comparison") { $0.title }
                }
            }
            PreviewSection(title: "Disabled") {
                PreviewState(PreviewViewMode.before) { mode in
                    LedgeSegmentedControl(selection: mode, label: "View mode") { $0.title }
                        .disabled(true)
                }
            }
            PreviewSection(title: "Reduce Motion — toggle it in Settings; the thumb jumps instead of sliding") {
                PreviewState(PreviewViewMode.before) { mode in
                    LedgeSegmentedControl(selection: mode, label: "View mode") { $0.title }
                }
            }
        }
        .padding(.vertical, LedgeSpacing.xl)
    }
    .ledgeScreen()
}

// MARK: LedgeTextField previews

#Preview("LedgeTextField") {
    ScrollView {
        VStack(spacing: LedgeSpacing.xl) {
            PreviewSection(title: "Empty with placeholder") {
                PreviewState("") { text in
                    LedgeTextField("Room name", text: text, placeholder: "Living room")
                }
            }
            PreviewSection(title: "Filled — tap to see the focus ring") {
                PreviewState("Living room") { text in
                    LedgeTextField("Room name", text: text, placeholder: "Living room")
                }
            }
            PreviewSection(title: "With help text and a leading icon") {
                PreviewState("") { text in
                    LedgeTextField("Search objects",
                                   text: text,
                                   placeholder: "Bookcase, TV, lamp…",
                                   helpText: "We'll match anything we found in the scan.",
                                   leadingIcon: "magnifyingglass")
                }
            }
            PreviewSection(title: "Error state — colour plus symbol plus message") {
                PreviewState("!!") { text in
                    LedgeTextField("Room name",
                                   text: text,
                                   placeholder: "Living room",
                                   errorMessage: "Use letters and numbers only.")
                }
            }
            PreviewSection(title: "Secure — reveal toggle in the trailing well") {
                PreviewState("hunter2") { text in
                    LedgeTextField("Share passcode",
                                   text: text,
                                   placeholder: "6 digits",
                                   isSecure: true,
                                   helpText: "Anyone with this code can open your report.")
                }
            }
            PreviewSection(title: "Secure with an error") {
                PreviewState("123") { text in
                    LedgeTextField("Share passcode",
                                   text: text,
                                   isSecure: true,
                                   errorMessage: "That passcode is too short.")
                }
            }
            PreviewSection(title: "Long value — scrolls inside the field") {
                PreviewState("The upstairs bedroom with the tall bookcase by the window") { text in
                    LedgeTextField("Room name", text: text)
                }
            }
            PreviewSection(title: "Disabled") {
                PreviewState("Living room") { text in
                    LedgeTextField("Room name", text: text).disabled(true)
                }
            }
        }
        .padding(.vertical, LedgeSpacing.xl)
    }
    .ledgeScreen()
}

// MARK: LedgeStepper previews

#Preview("LedgeStepper") {
    ScrollView {
        VStack(spacing: LedgeSpacing.xl) {
            PreviewSection(title: "Default") {
                PreviewState(3) { value in
                    LedgeStepper("Shelves", value: value, in: 1...8)
                }
            }
            PreviewSection(title: "At the lower bound — minus is disabled") {
                PreviewState(1) { value in
                    LedgeStepper("Shelves", value: value, in: 1...8)
                }
            }
            PreviewSection(title: "At the upper bound — plus is disabled") {
                PreviewState(8) { value in
                    LedgeStepper("Shelves", value: value, in: 1...8)
                }
            }
            PreviewSection(title: "Custom format and step") {
                PreviewState(30) { value in
                    LedgeStepper("Shake length", value: value, in: 10...120, step: 10) { "\($0)s" }
                }
            }
            PreviewSection(title: "Long label") {
                PreviewState(2) { value in
                    LedgeStepper("People sleeping in this room", value: value, in: 0...6)
                }
            }
            PreviewSection(title: "Disabled") {
                PreviewState(3) { value in
                    LedgeStepper("Shelves", value: value, in: 1...8).disabled(true)
                }
            }
        }
        .padding(.vertical, LedgeSpacing.xl)
    }
    .ledgeScreen()
}

// MARK: LedgeSlider previews

#Preview("LedgeSlider — intensity") {
    ScrollView {
        VStack(spacing: LedgeSpacing.xxl) {
            PreviewSection(title: "Default 1–10, whole steps — drag it") {
                PreviewState(3.0) { value in
                    LedgeSlider(value: value,
                                minimumLabel: "Barely felt",
                                maximumLabel: "Destructive")
                }
            }
            PreviewSection(title: "Lower bound") {
                PreviewState(1.0) { value in
                    LedgeSlider(value: value, minimumLabel: "Barely felt", maximumLabel: "Destructive")
                }
            }
            PreviewSection(title: "Upper bound — Severe") {
                PreviewState(10.0) { value in
                    LedgeSlider(value: value, minimumLabel: "Barely felt", maximumLabel: "Destructive")
                }
            }
            PreviewSection(title: "Magnitude 4.0–9.0 in half steps") {
                PreviewState(6.5) { value in
                    LedgeSlider(value: value,
                                in: 4...9,
                                step: 0.5,
                                label: "Magnitude",
                                minimumLabel: "M4.0",
                                maximumLabel: "M9.0")
                }
            }
            PreviewSection(title: "Many detents — pips are dropped above 12 steps") {
                PreviewState(40.0) { value in
                    LedgeSlider(value: value,
                                in: 0...100,
                                step: 5,
                                label: "Ground acceleration",
                                minimumLabel: "0 %g",
                                maximumLabel: "100 %g") { "\(Int($0)) %g" }
                }
            }
            PreviewSection(title: "No end captions") {
                PreviewState(5.0) { value in
                    LedgeSlider(value: value)
                }
            }
            PreviewSection(title: "Disabled") {
                PreviewState(7.0) { value in
                    LedgeSlider(value: value,
                                minimumLabel: "Barely felt",
                                maximumLabel: "Destructive")
                    .disabled(true)
                }
            }
            PreviewSection(title: "Reduce Motion — toggle it in Settings; the thumb tracks without easing") {
                PreviewState(4.0) { value in
                    LedgeSlider(value: value)
                }
            }
        }
        .padding(.vertical, LedgeSpacing.xl)
    }
    .ledgeScreen()
}

#Preview("LedgeSlider — every band") {
    VStack(alignment: .leading, spacing: LedgeSpacing.xl) {
        ForEach(Array(LedgeRiskBand.allCases.enumerated()), id: \.element) { index, band in
            PreviewSection(title: band.title) {
                PreviewState(Double(index) * 3 + 1) { value in
                    LedgeSlider(value: value, label: "Intensity")
                }
            }
        }
    }
    .padding(.vertical, LedgeSpacing.xl)
    .ledgeScreen()
}

// MARK: LedgeToggle previews

#Preview("LedgeToggle") {
    ScrollView {
        VStack(spacing: LedgeSpacing.md) {
            PreviewSection(title: "Off · On") {
                VStack(spacing: 0) {
                    PreviewState(false) { on in
                        LedgeToggle("Haptics during the quake", isOn: on)
                    }
                    Divider().background(LedgeColor.divider)
                    PreviewState(true) { on in
                        LedgeToggle("Haptics during the quake", isOn: on)
                    }
                }
            }
            PreviewSection(title: "With subtitle") {
                PreviewState(true) { on in
                    LedgeToggle("Slow motion",
                                subtitle: "Play the simulation at quarter speed so you can see what moves first.",
                                isOn: on)
                }
            }
            PreviewSection(title: "With leading icon") {
                PreviewState(true) { on in
                    LedgeToggle("Sound", systemImage: "speaker.wave.2.fill", isOn: on)
                }
            }
            PreviewSection(title: "Long title, no subtitle") {
                PreviewState(false) { on in
                    LedgeToggle("Include objects we are not confident about in the safety report",
                                isOn: on)
                }
            }
            PreviewSection(title: "Disabled off · disabled on") {
                VStack(spacing: 0) {
                    PreviewState(false) { on in
                        LedgeToggle("Needs a LiDAR scan first", isOn: on).disabled(true)
                    }
                    PreviewState(true) { on in
                        LedgeToggle("Needs a LiDAR scan first", isOn: on).disabled(true)
                    }
                }
            }
            PreviewSection(title: "Reduce Motion — toggle it in Settings; the switch snaps") {
                PreviewState(false) { on in
                    LedgeToggle("Haptics during the quake", isOn: on)
                }
            }
        }
        .padding(.vertical, LedgeSpacing.xl)
    }
    .ledgeScreen()
}

// MARK: Everything together

#Preview("Control gallery — one screen") {
    ScrollView {
        VStack(alignment: .leading, spacing: LedgeSpacing.xl) {
            Text("Shake it")
                .ledgeType(.displayM)
                .foregroundStyle(LedgeColor.ink)

            PreviewState(6.0) { value in
                LedgeSlider(value: value,
                            label: "Intensity",
                            minimumLabel: "Barely felt",
                            maximumLabel: "Destructive")
            }

            PreviewState(PreviewViewMode.during) { mode in
                LedgeSegmentedControl(selection: mode, label: "View mode", icon: { $0.symbol }) {
                    $0.title
                }
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: LedgeSpacing.xs) {
                    LedgeChip("All", isSelected: true) {}
                    LedgeChip("Unsafe", systemImage: "exclamationmark.triangle.fill", count: 4) {}
                    LedgeChip("Bookcases") {}
                    LedgeChip("TVs") {}
                }
            }

            PreviewState(true) { on in
                LedgeToggle("Haptics during the quake", isOn: on)
            }

            PreviewState(3) { count in
                LedgeStepper("Shelves", value: count, in: 1...8)
            }

            VStack(spacing: LedgeSpacing.xs) {
                LedgeButton("Run the earthquake", trailingIcon: "waveform.path") {}
                LedgeButton("Scan another room", variant: .tertiary, size: .medium) {}
            }
        }
        .padding(.vertical, LedgeSpacing.xl)
    }
    .ledgeScreen()
}
