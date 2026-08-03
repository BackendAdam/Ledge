//
//  StageConfiguratorSheet.swift
//  Ledge — S-13 Earthquake configurator
//
//  The app's signature screen. The user has to understand what they are about
//  to see *before* they see it, so every control has a plain-English consequence
//  attached to it and every number carries its unit:
//
//    • the intensity, as a scale you can point at and a slider you can drag,
//    • what that shaking does to a room, in words,
//    • the peak acceleration in g, at the ground and at *your* floor,
//    • why your floor is different from the ground, drawn,
//    • and, folded away, the record and the seed — because overturning is
//      genuinely non-monotonic and pretending otherwise would be dishonest.
//

import SwiftUI

struct StageConfiguratorSheet: View {

    @Bindable var model: StageModel

    let room: ScannedRoom?
    let isAssessing: Bool
    let onShake: () -> Void
    let onExplainMethod: () -> Void
    let onBack: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var intensity: MercalliIntensity { model.selectedIntensity }
    private var building: BuildingContext { room?.building ?? BuildingContext() }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: LedgeSpacing.md) {
                    header
                    modeSelector
                    Group {
                        switch model.mode {
                        case .intensity: intensitySection
                        case .magnitude: magnitudeSection
                        }
                    }
                    consequenceCard
                    floorStrip
                    groundCard
                    advanced
                }
                .padding(.horizontal, LedgeSpacing.lg)
                .padding(.top, LedgeSpacing.sm)
                .padding(.bottom, LedgeSpacing.md)
            }
            .scrollBounceBehavior(.basedOnSize)

            footer
        }
        .animation(
            LedgeMotion.resolved(LedgeMotion.change, reduceMotion: reduceMotion),
            value: model.mode)
    }

    // MARK: - Header

    /// Deliberately one line. At the `medium` detent the sheet is 58 % of the
    /// screen and the slider has to be above the fold — a supporting sentence
    /// under the title is exactly what pushes it below.
    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: LedgeSpacing.sm) {
            Text("How big?")
                .ledgeType(.title2)
                .foregroundStyle(LedgeColor.ink)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: LedgeSpacing.xs)
            LedgeIconButton(systemImage: "questionmark.circle",
                            style: .ghost,
                            size: .medium,
                            label: "How we work this out",
                            hint: "Opens the method and the sources",
                            action: onExplainMethod)
        }
    }

    private var modeSelector: some View {
        LedgeSegmentedControl(
            selection: $model.mode,
            label: "How to choose the earthquake") { $0.title }
    }

    // MARK: - Intensity mode

    private var intensitySection: some View {
        VStack(alignment: .leading, spacing: LedgeSpacing.md) {
            readout

            LedgeSlider(
                value: $model.intensityValue,
                in: StageModel.intensityRange,
                step: 1,
                label: "Shaking intensity",
                minimumLabel: "Felt indoors",
                maximumLabel: "Buildings damaged",
                valueLabel: { value in StageModel.intensity(fromSliderValue: value).roman },
                band: { StageModel.band(forSliderValue: $0) })

            // The whole Mercalli ladder, so the number on the slider has a scale
            // around it. Tappable, because pointing at "VIII" is faster than
            // dragging to it.
            IntensityScaleView(intensity: intensity, showsReadout: false) { level in
                model.intensityValue = Double(level.rawValue)
            }
        }
    }

    /// The number the whole screen turns on: what the *floor of this room*
    /// actually reaches. The ground value sits underneath it, because the
    /// difference between the two is the point of the floor strip below.
    private var readout: some View {
        VStack(alignment: .leading, spacing: LedgeSpacing.xxs) {
            HStack(alignment: .firstTextBaseline, spacing: LedgeSpacing.xs) {
                Text(StageModel.pgaLabel(model.floorPGAInG))
                    .ledgeType(.displayM, numeric: true)
                    .foregroundStyle(LedgeColor.ink)
                    .contentTransition(.numericText())
                    .animation(
                        LedgeMotion.resolved(LedgeMotion.change, reduceMotion: reduceMotion),
                        value: model.floorPGAInG)
                Text("at your floor")
                    .ledgeType(.callout)
                    .foregroundStyle(LedgeColor.inkTertiary)
                Spacer(minLength: LedgeSpacing.xs)
                intensityPill
            }

            Text("\(StageModel.pgaLabel(model.groundPGAInG)) at the ground · \(intensity.reference)")
                .ledgeType(.footnote)
                .foregroundStyle(LedgeColor.inkTertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Shaking at your floor")
        .accessibilityValue(
            "\(StageModel.pgaLabel(model.floorPGAInG)). "
            + "Intensity \(intensity.roman), \(intensity.shakingLabel). "
            + "\(StageModel.pgaLabel(model.groundPGAInG)) at the ground.")
    }

    private var intensityPill: some View {
        HStack(spacing: LedgeSpacing.xxs) {
            Text(intensity.roman)
                .ledgeType(.subheadline)
            Text(intensity.shakingLabel)
                .ledgeType(.captionEmphasis)
                .lineLimit(1)
        }
        .foregroundStyle(LedgeColor.primary)
        .padding(.horizontal, LedgeSpacing.sm)
        .padding(.vertical, LedgeSpacing.xxs)
        .background(Capsule(style: .continuous).fill(LedgeColor.primarySoft))
        .accessibilityHidden(true)
    }

    // MARK: - Magnitude mode

    private var magnitudeSection: some View {
        VStack(alignment: .leading, spacing: LedgeSpacing.md) {
            readout

            LedgeSlider(
                value: $model.magnitude,
                in: 5.0...8.5,
                step: 0.1,
                label: "Magnitude",
                minimumLabel: "M5.0 — a local jolt",
                maximumLabel: "M8.5 — a subduction quake",
                valueLabel: { String(format: "M%.1f", $0) },
                band: { StageConfiguratorSheet.magnitudeBand($0) })

            LedgeSlider(
                value: $model.distanceKm,
                in: 2...100,
                step: 1,
                label: "How far away",
                minimumLabel: "2 km — under your feet",
                maximumLabel: "100 km — a distant fault",
                valueLabel: { "\(Int($0.rounded())) km" },
                band: { StageConfiguratorSheet.distanceBand($0) })

            Text("A magnitude \(String(format: "%.1f", model.magnitude)) quake \(Int(model.distanceKm.rounded())) km away puts about \(StageModel.pgaLabel(model.groundPGAInG)) on \(building.soil.displayName.lowercased()) — that's intensity \(intensity.roman).")
                .ledgeType(.callout)
                .foregroundStyle(LedgeColor.inkSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    static func magnitudeBand(_ magnitude: Double) -> LedgeRiskBand {
        switch magnitude {
        case ..<5.8: return .low
        case ..<6.6: return .moderate
        case ..<7.4: return .high
        default: return .severe
        }
    }

    /// Closer is worse, so the ramp runs backwards.
    static func distanceBand(_ km: Double) -> LedgeRiskBand {
        switch km {
        case ..<8: return .severe
        case ..<20: return .high
        case ..<45: return .moderate
        default: return .low
        }
    }

    // MARK: - What it feels like

    private var consequenceCard: some View {
        LedgeCard(fill: LedgeColor.primarySoft, shadow: nil) {
            VStack(alignment: .leading, spacing: LedgeSpacing.xs) {
                Text("What that feels like")
                    .ledgeType(.overline)
                    .foregroundStyle(LedgeColor.primary)
                Text(intensity.contentsDescription)
                    .ledgeType(.body)
                    .foregroundStyle(LedgeColor.ink)
                    .fixedSize(horizontal: false, vertical: true)
                Text("Damage to buildings: \(intensity.damageLabel.lowercased()).")
                    .ledgeType(.footnote)
                    .foregroundStyle(LedgeColor.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: - Floor amplification

    private var floorStrip: some View {
        LedgeCard {
            VStack(alignment: .leading, spacing: LedgeSpacing.sm) {
                HStack(alignment: .center, spacing: LedgeSpacing.md) {
                    StageBuildingDiagram(floor: building.floor,
                                         totalStoreys: building.totalStoreys)
                    VStack(alignment: .leading, spacing: LedgeSpacing.xxs) {
                        Text(StageModel.amplificationSentence(
                            floor: building.floor,
                            factor: building.floorAmplification))
                            .ledgeType(.bodyEmphasis)
                            .foregroundStyle(LedgeColor.ink)
                            .fixedSize(horizontal: false, vertical: true)
                        Text("A building sways most at the top, so the same earthquake is harder on an upper floor than on the ground.")
                            .ledgeType(.footnote)
                            .foregroundStyle(LedgeColor.inkTertiary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: - Ground and floor context

    private var groundCard: some View {
        LedgeCard {
            VStack(alignment: .leading, spacing: LedgeSpacing.sm) {
                contextRow(title: building.soil.displayName,
                           detail: building.soil.detail,
                           symbol: "square.3.layers.3d.down.right")
                LedgeRowDivider(leadingInset: 0)
                contextRow(title: building.floorSurface.displayName,
                           detail: floorSurfaceExplanation,
                           symbol: "square.grid.3x3")
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func contextRow(title: String, detail: String, symbol: String) -> some View {
        HStack(alignment: .top, spacing: LedgeSpacing.sm) {
            Image(systemName: symbol)
                .font(.system(size: LedgeControlMetrics.glyphMedium, weight: .medium))
                .foregroundStyle(LedgeColor.primary)
                .frame(width: LedgeControlMetrics.glyphLarge)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: LedgeSpacing.hair) {
                Text(title)
                    .ledgeType(.bodyEmphasis)
                    .foregroundStyle(LedgeColor.ink)
                Text(detail)
                    .ledgeType(.footnote)
                    .foregroundStyle(LedgeColor.inkTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }

    private var floorSurfaceExplanation: String {
        switch building.floorSurface {
        case .carpet, .rug:
            return "Furniture grips carpet, so it tips before it slides — and tipping is the dangerous one."
        case .tile, .stoneCounter, .glassShelf:
            return "Hard, slick surfaces let furniture slide, which often saves it from going over."
        case .hardwood, .laminate, .woodShelf:
            return "A middling grip: some things slide, the tall ones still go over."
        case .concrete:
            return "Rough and grippy, so tall furniture tips rather than slides."
        }
    }

    // MARK: - Advanced

    private var advanced: some View {
        VStack(alignment: .leading, spacing: LedgeSpacing.sm) {
            Button {
                withAnimation(LedgeMotion.resolved(LedgeMotion.change, reduceMotion: reduceMotion)) {
                    model.isAdvancedExpanded.toggle()
                }
            } label: {
                HStack(spacing: LedgeSpacing.xs) {
                    Text("Ground motion")
                        .ledgeType(.subheadline)
                        .foregroundStyle(LedgeColor.ink)
                    Spacer(minLength: LedgeSpacing.xs)
                    Text(model.record.title)
                        .ledgeType(.footnote)
                        .foregroundStyle(LedgeColor.inkTertiary)
                    Image(systemName: "chevron.down")
                        .font(.system(size: LedgeControlMetrics.glyphSmall, weight: .semibold))
                        .foregroundStyle(LedgeColor.inkTertiary)
                        .rotationEffect(.degrees(model.isAdvancedExpanded ? 180 : 0))
                }
                .frame(minHeight: LedgeSize.minimumTapTarget)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Ground motion")
            .accessibilityValue(model.record.title)
            .accessibilityHint(model.isAdvancedExpanded ? "Collapses the options" : "Shows the record and seed options")

            if model.isAdvancedExpanded {
                advancedBody
            }
        }
    }

    private var advancedBody: some View {
        VStack(alignment: .leading, spacing: LedgeSpacing.sm) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: LedgeSpacing.xs) {
                    ForEach(StageGroundMotion.allCases) { record in
                        LedgeChip(record.title,
                                  isSelected: model.record == record,
                                  showsSelectionCheck: false) {
                            model.record = record
                        }
                    }
                }
                .padding(.horizontal, LedgeSize.hairline)
            }

            Text(model.record.detail)
                .ledgeType(.footnote)
                .foregroundStyle(LedgeColor.inkTertiary)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: LedgeSpacing.sm) {
                VStack(alignment: .leading, spacing: LedgeSpacing.hair) {
                    Text("Random seed")
                        .ledgeType(.subheadline)
                        .foregroundStyle(LedgeColor.ink)
                    Text("Same intensity, different shake. A bigger jolt can leave standing what a smaller one topples.")
                        .ledgeType(.footnote)
                        .foregroundStyle(LedgeColor.inkTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: LedgeSpacing.xs)
                LedgeIconButton(systemImage: "shuffle",
                                style: .surface,
                                size: .medium,
                                label: "Shuffle the shake",
                                hint: "Rolls a new ground motion at the same intensity") {
                    model.shuffleSeed()
                }
            }
        }
        .transition(.opacity)
    }

    // MARK: - Footer

    private var footer: some View {
        VStack(spacing: LedgeSpacing.xs) {
            LedgeButton("Shake it",
                        leadingIcon: "waveform.path.ecg",
                        isLoading: isAssessing,
                        hint: "Runs the earthquake on your room",
                        action: onShake)
            LedgeButton("Back to the room",
                        variant: .tertiary,
                        size: .small,
                        action: onBack)
        }
        .padding(.horizontal, LedgeSpacing.lg)
        .padding(.top, LedgeSpacing.sm)
        .padding(.bottom, LedgeSpacing.ctaBottomInset)
        .background(LedgeColor.surface)
    }
}

// MARK: - Building diagram

/// SPEC §1.4 S-13 item 6. A 56 pt-tall elevation of the building with the
/// user's storey highlighted — the drawing that makes floor amplification
/// obvious without a word of physics.
struct StageBuildingDiagram: View {

    let floor: Int
    let totalStoreys: Int

    private var storeys: [Int] { Array(0..<max(totalStoreys, 1)).reversed() }

    var body: some View {
        VStack(spacing: LedgeSize.hairline) {
            ForEach(storeys, id: \.self) { storey in
                RoundedRectangle(cornerRadius: LedgeRadius.xs, style: .continuous)
                    .fill(storey == floor ? LedgeColor.primary : LedgeColor.surfaceSunken)
                    .frame(height: storeyHeight)
                    .overlay(alignment: .leading) {
                        if storey == floor {
                            Image(systemName: "figure.stand")
                                .font(.system(size: LedgeControlMetrics.glyphSmall, weight: .semibold))
                                .foregroundStyle(LedgeColor.onPrimary)
                                .padding(.leading, LedgeSpacing.xxs)
                        }
                    }
            }
            Rectangle()
                .fill(LedgeColor.strokeStrong)
                .frame(height: LedgeSize.strokeEmphasis)
        }
        .frame(width: 44, height: LedgeSize.row)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Your building")
        .accessibilityValue(
            totalStoreys > 1
                ? "You are on floor \(floor) of \(totalStoreys)"
                : "A single-storey building")
    }

    private var storeyHeight: CGFloat {
        let count = CGFloat(max(totalStoreys, 1))
        return max((LedgeSize.row - LedgeSize.strokeEmphasis) / count - LedgeSize.hairline, LedgeSpacing.xxs)
    }
}

// MARK: - Previews

#Preview("S-13 configurator") {
    struct Harness: View {
        @State private var model = StageModel()
        var body: some View {
            ZStack(alignment: .bottom) {
                LedgeColor.ink.ignoresSafeArea()
                StageConfiguratorSheet(
                    model: model,
                    room: RoomFixtures.dangerousBedroom,
                    isAssessing: false,
                    onShake: {},
                    onExplainMethod: {},
                    onBack: {})
                    .frame(height: 560)
                    .background(LedgeColor.surface)
                    .clipShape(UnevenRoundedRectangle(
                        topLeadingRadius: LedgeRadius.sheet,
                        bottomLeadingRadius: 0,
                        bottomTrailingRadius: 0,
                        topTrailingRadius: LedgeRadius.sheet,
                        style: .continuous))
            }
        }
    }
    return Harness()
}

#Preview("S-13 magnitude mode") {
    struct Harness: View {
        @State private var model: StageModel = {
            let model = StageModel()
            model.mode = .magnitude
            model.isAdvancedExpanded = true
            return model
        }()
        var body: some View {
            ZStack(alignment: .bottom) {
                LedgeColor.ink.ignoresSafeArea()
                StageConfiguratorSheet(
                    model: model,
                    room: RoomFixtures.safeLivingRoom,
                    isAssessing: false,
                    onShake: {},
                    onExplainMethod: {},
                    onBack: {})
                    .frame(height: 620)
                    .background(LedgeColor.surface)
            }
        }
    }
    return Harness()
}

#Preview("S-13 computing") {
    struct Harness: View {
        @State private var model = StageModel()
        var body: some View {
            StageConfiguratorSheet(
                model: model,
                room: RoomFixtures.nursery,
                isAssessing: true,
                onShake: {},
                onExplainMethod: {},
                onBack: {})
                .frame(height: 560)
                .background(LedgeColor.surface)
        }
    }
    return Harness()
}

#Preview("S-13 accessibility text") {
    struct Harness: View {
        @State private var model = StageModel()
        var body: some View {
            StageConfiguratorSheet(
                model: model,
                room: RoomFixtures.dangerousBedroom,
                isAssessing: false,
                onShake: {},
                onExplainMethod: {},
                onBack: {})
                .frame(height: 700)
                .background(LedgeColor.surface)
                .environment(\.dynamicTypeSize, .accessibility3)
        }
    }
    return Harness()
}
