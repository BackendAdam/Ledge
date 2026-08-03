import Combine
import RealityKit
import SwiftUI
import simd

// The room itself: a full-bleed graded 3D view with three camera modes and the earthquake.
//
// Two hosts drive this screen: the scripted demo (S-22), where the back chevron pops the
// navigation stack, and the consumer Add Room flow, where the room is the user's own and
// the quake is followed by a structured analysis. Everything the second host needs is a
// defaulted parameter, so the first one is untouched.

struct DemoExplorerView: View {
    @Bindable var model: DemoRoomModel
    var onExit: () -> Void

    /// What the capsule at the top of the screen calls this room. The demo apartment has a
    /// street address; a room the user just scanned has the name they typed.
    var roomTitle: String = DemoExplorerView.demoApartmentTitle

    /// Offered as the primary action on the results sheet when the host has an analysis to
    /// show. `nil` in the scripted demo, which ends at the results sheet.
    var onSeeAnalysis: (() -> Void)?

    @State private var padVector = CGSize.zero
    @State private var showsResults = false
    @State private var intensity: MercalliIntensity = .viii

    static let demoApartmentTitle = "Bristol Street · Unit 704"

    var body: some View {
        ZStack {
            // The room is cut open, so whatever sits behind it is visible. A soft studio
            // sweep reads as a presentation backdrop; a flat colour reads as a bug.
            LinearGradient(
                colors: [
                    Color(red: 0.20, green: 0.20, blue: 0.24),
                    Color(red: 0.44, green: 0.44, blue: 0.48),
                    Color(red: 0.30, green: 0.29, blue: 0.33)
                ],
                startPoint: .top, endPoint: .bottom
            )
            .ignoresSafeArea()

            sceneLayer
                .ignoresSafeArea()

            VStack(spacing: 0) {
                topBar
                Spacer(minLength: 0)
                if model.phase == .shaking {
                    shakeReadout
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                } else {
                    controls
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .padding(.horizontal, LedgeSpacing.lg)
            .padding(.bottom, LedgeSpacing.xl)
        }
        .animation(LedgeMotion.change, value: model.phase)
        .sheet(isPresented: $showsResults) {
            DemoResultsSheet(
                quake: model.quake,
                intensity: $intensity,
                onSeeAnalysis: onSeeAnalysis.map { analysis in
                    {
                        showsResults = false
                        analysis()
                    }
                },
                onRunAgain: {
                    showsResults = false
                    // Put the furniture back before shaking it again, so the second run
                    // starts from the same room the first one did and the two are
                    // comparable. The reset needs a frame to land.
                    model.resetRoom()
                    Task {
                        try? await Task.sleep(for: .seconds(Self.rerunSettleSeconds))
                        model.startQuake(intensity: intensity)
                    }
                },
                onReset: {
                    showsResults = false
                    model.resetRoom()
                },
                onKeep: {
                    showsResults = false
                })
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
        .onChange(of: model.phase) { _, new in
            if new == .results { showsResults = true }
        }
    }

    // MARK: - Scene

    private var sceneLayer: some View {
        DemoRealityView(
            model: model,
            sceneReady: model.isSceneReady,
            settings: .off,
            onSimulate: applyPad
        )
    }

    /// Continuous walking, applied while the thumb rests on the pad.
    private func applyPad() {
        guard model.pose.mode == .walk, padVector != .zero else { return }
        let speed: Float = 0.030
        model.pose.moveWalker(
            forward: Float(-padVector.height) * speed * 0.06,
            strafe: Float(padVector.width) * speed * 0.06
        )
    }

    // MARK: - Chrome

    private var topBar: some View {
        HStack(alignment: .top) {
            Button(action: onExit) {
                Image(systemName: "chevron.left")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(LedgeColor.inkInverse)
                    .frame(width: 40, height: 40)
                    .background(Circle().fill(.ultraThinMaterial))
            }
            .accessibilityLabel("Back")

            Spacer()

            VStack(spacing: 2) {
                Text(roomTitle)
                    .ledgeType(.captionEmphasis)
                    .foregroundStyle(LedgeColor.inkInverse)
                if let id = model.selectedPropID,
                   let prop = model.scene?.props[id] {
                    Text(prop.name)
                        .ledgeType(.caption)
                        .foregroundStyle(LedgeColor.accent)
                } else {
                    Text(model.modeHint)
                        .ledgeType(.caption)
                        .foregroundStyle(LedgeColor.inkInverse.opacity(0.62))
                }
            }
            .padding(.horizontal, LedgeSpacing.md)
            .padding(.vertical, LedgeSpacing.xs)
            .background(Capsule().fill(.ultraThinMaterial))

            Spacer()

            Color.clear.frame(width: 40, height: 40)
        }
        .padding(.top, LedgeSpacing.xs)
    }

    private var controls: some View {
        VStack(spacing: LedgeSpacing.md) {
            if model.pose.mode == .walk {
                HStack {
                    MovementPad(vector: $padVector)
                    Spacer()
                }
            }

            modePicker
            IntensityPicker(selection: $intensity, onDarkScene: true)

            LedgeButton(
                "Simulate earthquake",
                variant: .primary,
                leadingIcon: "waveform.path.ecg"
            ) {
                model.startQuake(intensity: intensity)
            }
        }
    }

    private var modePicker: some View {
        HStack(spacing: 4) {
            ForEach(DemoCameraMode.allCases) { mode in
                Button {
                    LedgeHaptic.light.play()
                    model.setMode(mode)
                } label: {
                    VStack(spacing: 3) {
                        Image(systemName: mode.symbol)
                            .font(.system(size: 15, weight: .semibold))
                        Text(mode.title)
                            .ledgeType(.caption)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, LedgeSpacing.xs)
                    .foregroundStyle(
                        model.pose.mode == mode
                            ? LedgeColor.ink
                            : LedgeColor.inkInverse.opacity(0.72)
                    )
                    .background {
                        if model.pose.mode == mode {
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(LedgeColor.inkInverse)
                        }
                    }
                }
            }
        }
        .padding(4)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(.ultraThinMaterial)
        )
    }

    private var shakeReadout: some View {
        VStack(spacing: LedgeSpacing.sm) {
            HStack(alignment: .firstTextBaseline) {
                Text("Magnitude \(model.quake.intensity.roman)")
                    .ledgeType(.headline)
                    .foregroundStyle(LedgeColor.inkInverse)
                Spacer()
                Text(String(format: "%.2f g", model.quake.currentAccelerationG))
                    .ledgeType(.headline, numeric: true)
                    .foregroundStyle(LedgeColor.accent)
            }

            AccelerationMeter(
                value: model.quake.currentAccelerationG,
                peak: model.quake.peakAccelerationG
            )

            if !model.quake.displaced.isEmpty {
                HStack(spacing: LedgeSpacing.xs) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 12))
                    Text(latestFailureText)
                        .ledgeType(.caption)
                        .lineLimit(1)
                    Spacer()
                }
                .foregroundStyle(LedgeColor.accent)
                .transition(.opacity)
            }

            LedgeButton("Stop", variant: .secondary, size: .medium) {
                model.stopQuake()
            }
        }
        .padding(LedgeSpacing.lg)
        .background(
            RoundedRectangle(cornerRadius: LedgeRadius.modal, style: .continuous)
                .fill(.ultraThinMaterial)
        )
    }

    private var latestFailureText: String {
        guard let last = model.quake.displaced.last else { return "" }
        return "\(last.name) \(last.kind.rawValue)"
    }

    /// A reset re-parents every prop and clears the solver state; starting the next quake
    /// in the same runloop turn would sample transforms that are on their way back.
    private static let rerunSettleSeconds: Double = 0.35
}

// MARK: - Intensity picker

/// Four intensities from "you would feel it" to "unreinforced masonry fails". Showing the
/// peak ground acceleration alongside the roman numeral is what turns this from a
/// difficulty slider into the actual USGS scale the report cites.
///
/// Used twice: floating over the 3D room before the first run, and on the results sheet so
/// the second run can be a different size without leaving the results.
private struct IntensityPicker: View {
    @Binding var selection: MercalliIntensity
    /// True over the graded 3D scene, where the unselected labels have to be light and the
    /// track is glass; false on the app's canvas, where they are ink and the track is
    /// sunken surface.
    var onDarkScene: Bool

    private static let intensities: [MercalliIntensity] = [.vi, .vii, .viii, .ix]

    var body: some View {
        HStack(spacing: LedgeSpacing.xxs) {
            ForEach(Self.intensities, id: \.self) { option in
                Button {
                    LedgeHaptic.light.play()
                    selection = option
                } label: {
                    VStack(spacing: LedgeSpacing.hair / 2) {
                        Text(option.roman)
                            .ledgeType(.captionEmphasis)
                        // Same notation as the results sheet and the report — see
                        // `RoomAnalysisView.gForce`.
                        Text(String(format: "%.2f g", option.representativePGAInG))
                            .ledgeType(.caption, numeric: true)
                            .opacity(Self.pgaOpacity)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, LedgeSpacing.xxs)
                    .foregroundStyle(foreground(for: option))
                    .background {
                        if selection == option {
                            RoundedRectangle(cornerRadius: LedgeRadius.sm, style: .continuous)
                                .fill(onDarkScene ? LedgeColor.accent : LedgeColor.ink)
                        }
                    }
                }
                .accessibilityLabel("Intensity \(option.roman)")
                .accessibilityValue(String(format: "%.2f g", option.representativePGAInG))
                .accessibilityAddTraits(selection == option ? [.isButton, .isSelected] : .isButton)
            }
        }
        .padding(LedgeSpacing.xxs)
        .background {
            RoundedRectangle(cornerRadius: LedgeRadius.input, style: .continuous)
                .fill(onDarkScene ? AnyShapeStyle(.ultraThinMaterial)
                                  : AnyShapeStyle(LedgeColor.surfaceSunken))
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Earthquake intensity")
    }

    private func foreground(for option: MercalliIntensity) -> Color {
        if selection == option { return onDarkScene ? LedgeColor.ink : LedgeColor.inkInverse }
        return onDarkScene ? LedgeColor.inkInverse.opacity(Self.restingOpacity) : LedgeColor.inkSecondary
    }

    private static let pgaOpacity: Double = 0.7
    private static let restingOpacity: Double = 0.7
}

// MARK: - Movement pad

/// A thumbstick for the walkthrough mode. Deliberately small and bottom-left, so the
/// right hand stays free to look around.
private struct MovementPad: View {
    @Binding var vector: CGSize
    private let radius: CGFloat = 46

    var body: some View {
        ZStack {
            Circle()
                .fill(.ultraThinMaterial)
                .overlay(Circle().stroke(LedgeColor.inkInverse.opacity(0.22), lineWidth: 1))
            Circle()
                .fill(LedgeColor.inkInverse.opacity(0.9))
                .frame(width: 34, height: 34)
                .offset(x: vector.width * 0.5, y: vector.height * 0.5)
            Image(systemName: "arrow.up.and.down.and.arrow.left.and.right")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(LedgeColor.ink.opacity(0.55))
                .offset(x: vector.width * 0.5, y: vector.height * 0.5)
        }
        .frame(width: radius * 2, height: radius * 2)
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { value in
                    let dx = value.translation.width
                    let dy = value.translation.height
                    let length = sqrt(dx * dx + dy * dy)
                    let limit = radius
                    if length > limit {
                        vector = CGSize(width: dx / length * limit, height: dy / length * limit)
                    } else {
                        vector = CGSize(width: dx, height: dy)
                    }
                }
                .onEnded { _ in
                    withAnimation(LedgeMotion.release) { vector = .zero }
                }
        )
        .accessibilityLabel("Move")
    }
}

// MARK: - Acceleration meter

private struct AccelerationMeter: View {
    let value: Double
    let peak: Double

    var body: some View {
        GeometryReader { geo in
            let width = geo.size.width
            // 1.2 g full scale covers everything up to MMI X.
            let fraction = min(value / 1.2, 1)
            let peakFraction = min(peak / 1.2, 1)

            ZStack(alignment: .leading) {
                Capsule()
                    .fill(LedgeColor.inkInverse.opacity(0.16))
                Capsule()
                    .fill(
                        LinearGradient(
                            colors: [LedgeColor.accent, LedgeColor.riskHighMark],
                            startPoint: .leading, endPoint: .trailing
                        )
                    )
                    .frame(width: width * fraction)
                Rectangle()
                    .fill(LedgeColor.inkInverse.opacity(0.8))
                    .frame(width: 2)
                    .offset(x: width * peakFraction - 1)
            }
        }
        .frame(height: 8)
    }
}

// MARK: - Results

/// What the earthquake did, and the three things a user wants next: the full analysis, a
/// second run at a different size, or the room put back.
private struct DemoResultsSheet: View {
    let quake: DemoQuake
    /// The size the *next* run will be. Bound to the explorer so the picker on the sheet
    /// and the picker over the room are the same control.
    @Binding var intensity: MercalliIntensity
    /// Absent in the scripted demo, which has no analysis screen behind it.
    var onSeeAnalysis: (() -> Void)?

    /// Outcome glyphs. Breakage is the burst, matching the analysis screen, because a
    /// broken object is not a moved object and the two must never share a mark.
    static func glyph(for kind: DemoQuake.Displacement.Kind) -> String {
        switch kind {
        case .toppled: return "arrow.down.forward.circle.fill"
        case .slid: return "arrow.left.and.right.circle.fill"
        case .broke: return "burst.fill"
        }
    }

    static func tint(for kind: DemoQuake.Displacement.Kind) -> Color {
        switch kind {
        case .toppled: return LedgeColor.riskHighMark
        case .slid: return LedgeColor.riskModerateMark
        case .broke: return LedgeColor.riskSevereMark
        }
    }

    var onRunAgain: () -> Void
    var onReset: () -> Void
    var onKeep: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: LedgeSpacing.lg) {
                VStack(alignment: .leading, spacing: LedgeSpacing.xs) {
                    Text("Magnitude \(quake.intensity.roman) — \(quake.intensity.shakingLabel)")
                        .ledgeType(.overline)
                        .foregroundStyle(LedgeColor.inkTertiary)
                    Text(quake.summary)
                        .ledgeType(.title2)
                        .foregroundStyle(LedgeColor.ink)
                    Text("Peak ground acceleration \(String(format: "%.2f", quake.peakAccelerationG)) g")
                        .ledgeType(.footnote, numeric: true)
                        .foregroundStyle(LedgeColor.inkSecondary)
                }

                if !quake.displaced.isEmpty {
                    VStack(alignment: .leading, spacing: 0) {
                        LedgeSectionHeader("What moved")
                        ForEach(quake.displaced) { item in
                            HStack(spacing: LedgeSpacing.sm) {
                                // One glyph per outcome, including breakage. The headline
                                // above says "8 objects broke" and nothing in this list
                                // used to mark a single one of them — every row wore the
                                // amber "slid" arrows, so the list contradicted its own
                                // summary.
                                Image(systemName: Self.glyph(for: item.kind))
                                    .foregroundStyle(Self.tint(for: item.kind))
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(item.name).ledgeType(.body)
                                    Text("\(item.kind.rawValue) at \(String(format: "%.1f", item.time)) s")
                                        .ledgeType(.caption, numeric: true)
                                        .foregroundStyle(LedgeColor.inkTertiary)
                                }
                                Spacer()
                            }
                            .padding(.vertical, LedgeSpacing.xs)
                            LedgeRowDivider()
                        }
                    }
                }

                if let onSeeAnalysis {
                    LedgeButton(
                        "See full analysis",
                        variant: .primary,
                        trailingIcon: "arrow.right",
                        hint: "What is dangerous, what to move, and this room's score"
                    ) { onSeeAnalysis() }
                }

                // Re-running at a different size is the point of the simulator, not an
                // afterthought: MMI VI and MMI IX are different rooms afterwards. The
                // picker lives here so the second run never costs a trip back out.
                VStack(alignment: .leading, spacing: LedgeSpacing.sm) {
                    LedgeSectionHeader("Try another size")
                    IntensityPicker(selection: $intensity, onDarkScene: false)
                    LedgeButton(
                        "Run again at \(intensity.roman)",
                        variant: onSeeAnalysis == nil ? .primary : .secondary,
                        leadingIcon: "arrow.clockwise"
                    ) { onRunAgain() }
                }

                VStack(spacing: LedgeSpacing.sm) {
                    LedgeButton("Reset the room", variant: .tertiary) { onReset() }
                    LedgeButton("Leave it as it fell", variant: .tertiary) { onKeep() }
                }
            }
            .padding(LedgeSpacing.pageInset)
        }
        .background(LedgeColor.canvas)
    }
}
