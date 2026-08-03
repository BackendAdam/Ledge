//
//  MitigationCard.swift
//  Ledge — S-16 "How to fix it"
//
//  One card per recommended fix: what to do, what to buy, how long it takes,
//  what standard says so, and — the part that makes anyone actually buy the
//  straps — what this object scores once it is done.
//

import SwiftUI

// MARK: - Mitigation card

struct MitigationCard: View {

    let mitigation: Mitigation
    /// 1-based, so the cards read as an order of work rather than a menu.
    let index: Int
    let currentScore: Double?
    let projectedScore: Double?
    /// True while the engine is still computing the projection.
    let isProjecting: Bool
    /// The sized anchorage demand, shown only under a fix that puts a fastener
    /// into structure.
    let anchorage: AnchorageRequirement?

    @State private var showsSteps = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var projectedBand: RiskBand? { projectedScore.map(RiskBand.init(score:)) }

    private var improvement: Double? {
        guard let currentScore, let projectedScore else { return nil }
        return max(currentScore - projectedScore, 0)
    }

    var body: some View {
        LedgeCard(padding: LedgeSpacing.md) {
            VStack(alignment: .leading, spacing: LedgeSpacing.md) {
                heading
                meta
                Text(mitigation.summary)
                    .ledgeType(.callout)
                    .foregroundStyle(LedgeColor.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)

                stepsDisclosure

                if !mitigation.hardware.isEmpty {
                    hardware
                }

                if let anchorage, mitigation.effect.setsAnchored {
                    anchorageBlock(anchorage)
                }

                if let warning = mitigation.warning {
                    LedgeBanner(warning, kind: .warning)
                }

                outcome
            }
        }
    }

    // MARK: Pieces

    private var heading: some View {
        HStack(alignment: .top, spacing: LedgeSpacing.sm) {
            Text("\(index)")
                .ledgeType(.subheadline, numeric: true)
                .foregroundStyle(LedgeColor.onPrimary)
                .frame(width: LedgeSpacing.xl, height: LedgeSpacing.xl)
                .background(LedgeColor.primary, in: Circle())
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: LedgeSpacing.xxs) {
                Text(mitigation.title)
                    .ledgeType(.title3)
                    .foregroundStyle(LedgeColor.ink)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                Text(mitigation.femaReference)
                    .ledgeType(.caption)
                    .foregroundStyle(LedgeColor.inkTertiary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Image(systemName: mitigation.symbolName)
                .font(LedgeFont.title3)
                .foregroundStyle(LedgeColor.primary)
                .accessibilityHidden(true)
        }
    }

    private var meta: some View {
        // Wrapping row: at accessibility sizes three chips will not sit side by
        // side, and truncating "10 min · $12 · basic tools" loses the cost.
        FindingsWrap(spacing: LedgeSpacing.xs) {
            FindingsTag(FindingsFormat.duration(mitigation.minutes), systemImage: "clock")
            FindingsTag(FindingsFormat.money(mitigation.estimatedCostUSD), systemImage: "tag")
            FindingsTag(mitigation.difficulty.displayName, systemImage: mitigation.difficulty.symbolName)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            "\(FindingsFormat.duration(mitigation.minutes)), "
            + "\(FindingsFormat.money(mitigation.estimatedCostUSD)), "
            + mitigation.difficulty.displayName.lowercased())
    }

    @ViewBuilder
    private var stepsDisclosure: some View {
        if !mitigation.steps.isEmpty {
            VStack(alignment: .leading, spacing: LedgeSpacing.sm) {
                Button {
                    withAnimation(LedgeMotion.resolved(LedgeMotion.change, reduceMotion: reduceMotion)) {
                        showsSteps.toggle()
                    }
                } label: {
                    HStack(spacing: LedgeSpacing.xs) {
                        Text(showsSteps ? "Hide the steps" : "How to do it")
                            .ledgeType(.subheadline)
                        Image(systemName: "chevron.down")
                            .font(LedgeFont.caption)
                            .rotationEffect(.degrees(showsSteps ? 180 : 0))
                    }
                    .foregroundStyle(LedgeColor.primary)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint(showsSteps ? "Hides the instructions" : "Shows the instructions")

                if showsSteps {
                    VStack(alignment: .leading, spacing: LedgeSpacing.sm) {
                        ForEach(Array(mitigation.steps.enumerated()), id: \.offset) { pair in
                            HStack(alignment: .top, spacing: LedgeSpacing.sm) {
                                Text("\(pair.offset + 1).")
                                    .ledgeType(.footnote, numeric: true)
                                    .foregroundStyle(LedgeColor.inkTertiary)
                                    .frame(minWidth: LedgeSpacing.lg, alignment: .trailing)
                                Text(pair.element)
                                    .ledgeType(.callout)
                                    .foregroundStyle(LedgeColor.ink)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                    }
                    .transition(.opacity)
                }
            }
        }
    }

    private var hardware: some View {
        VStack(alignment: .leading, spacing: LedgeSpacing.xs) {
            FindingsSectionLabel("What to buy")
            ForEach(mitigation.hardware) { item in
                HStack(alignment: .top, spacing: LedgeSpacing.sm) {
                    Image(systemName: "circle.fill")
                        .font(LedgeFont.caption)
                        .foregroundStyle(LedgeColor.stroke)
                        .padding(.top, LedgeSpacing.xxs)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: LedgeSpacing.hair) {
                        Text("\(item.quantity)× \(item.name)")
                            .ledgeType(.subheadline)
                            .foregroundStyle(LedgeColor.ink)
                            .fixedSize(horizontal: false, vertical: true)
                        Text(item.specification)
                            .ledgeType(.footnote)
                            .foregroundStyle(LedgeColor.inkSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    Text(ReportFormat.money(item.totalCostUSD))
                        .ledgeType(.footnote, numeric: true)
                        .foregroundStyle(LedgeColor.inkTertiary)
                }
                .accessibilityElement(children: .combine)
            }
        }
        .padding(LedgeSpacing.sm)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(LedgeColor.surfaceSunken,
                    in: RoundedRectangle(cornerRadius: LedgeRadius.sm, style: .continuous))
    }

    private func anchorageBlock(_ requirement: AnchorageRequirement) -> some View {
        VStack(alignment: .leading, spacing: LedgeSpacing.xs) {
            FindingsSectionLabel("How hard it has to pull")
            Text(requirement.summary)
                .ledgeType(.footnote)
                .foregroundStyle(LedgeColor.inkSecondary)
                .fixedSize(horizontal: false, vertical: true)
            if let fixing = requirement.recommendedFixing {
                Text("Use \(fixing.displayName.lowercased()).")
                    .ledgeType(.subheadline)
                    .foregroundStyle(LedgeColor.ink)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let warning = requirement.plasterboardWarning {
                Text(warning)
                    .ledgeType(.footnote)
                    .foregroundStyle(LedgeColor.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text(requirement.derivation)
                .ledgeType(.caption)
                .foregroundStyle(LedgeColor.inkTertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(LedgeSpacing.sm)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(LedgeColor.primarySoft,
                    in: RoundedRectangle(cornerRadius: LedgeRadius.sm, style: .continuous))
    }

    @ViewBuilder
    private var outcome: some View {
        if let projectedScore, let projectedBand, let improvement, improvement >= 1 {
            HStack(spacing: LedgeSpacing.sm) {
                Image(systemName: "arrow.down.right.circle.fill")
                    .font(LedgeFont.title3)
                    .foregroundStyle(LedgeColor.success)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: LedgeSpacing.hair) {
                    Text("After this fix: \(projectedBand.displayName) (\(FindingsFormat.score(projectedScore))/100)")
                        .ledgeType(.bodyEmphasis, numeric: true)
                        .foregroundStyle(LedgeColor.ink)
                        .fixedSize(horizontal: false, vertical: true)
                    Text("\(Int(improvement.rounded())) points better, worked out by shaking the room again with this fix in place.")
                        .ledgeType(.caption)
                        .foregroundStyle(LedgeColor.inkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(LedgeSpacing.sm)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(LedgeColor.surfaceSunken,
                        in: RoundedRectangle(cornerRadius: LedgeRadius.sm, style: .continuous))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(
                "After this fix: \(projectedBand.spokenScore(projectedScore)). "
                + "\(Int(improvement.rounded())) points better.")
        } else if isProjecting, mitigation.effect.isModelled {
            HStack(spacing: LedgeSpacing.sm) {
                ProgressView().controlSize(.small).tint(LedgeColor.primary)
                Text("Working out what this fix is worth…")
                    .ledgeType(.footnote)
                    .foregroundStyle(LedgeColor.inkTertiary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            // Honest: a cabinet latch is worth doing and changes no number a
            // rigid-block solution can produce. Saying "8% safer" here would be
            // an invention.
            Text(unmodelledNote)
                .ledgeType(.caption)
                .foregroundStyle(LedgeColor.inkTertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var unmodelledNote: String {
        if mitigation.effect.isModelled {
            return "This one does not change the score much on its own — it is worth doing alongside the fix above."
        }
        return "This protects what is inside rather than stopping the piece moving, so it does not change the score. Worth doing anyway."
    }
}

// MARK: - Wrapping row

/// A row that wraps to the next line instead of squeezing or truncating.
///
/// Used for chip rows, which is the one place in these screens where three short
/// labels must all stay readable at `.accessibility3`.
struct FindingsWrap: Layout {

    var spacing: CGFloat = LedgeSpacing.xs

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.replacingUnspecifiedDimensions().width
        let rows = layout(subviews: subviews, width: width)
        let height = rows.reduce(0) { $0 + $1.height } + spacing * CGFloat(max(rows.count - 1, 0))
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize,
                       subviews: Subviews, cache: inout ()) {
        let rows = layout(subviews: subviews, width: bounds.width)
        var y = bounds.minY
        for row in rows {
            var x = bounds.minX
            for index in row.indices {
                let size = subviews[index].sizeThatFits(.unspecified)
                subviews[index].place(at: CGPoint(x: x, y: y), anchor: .topLeading,
                                      proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += row.height + spacing
        }
    }

    private struct Row {
        var indices: [Int] = []
        var height: CGFloat = 0
    }

    private func layout(subviews: Subviews, width: CGFloat) -> [Row] {
        var rows: [Row] = []
        var current = Row()
        var x: CGFloat = 0
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(.unspecified)
            if !current.indices.isEmpty, x + size.width > width {
                rows.append(current)
                current = Row()
                x = 0
            }
            current.indices.append(index)
            current.height = max(current.height, size.height)
            x += size.width + spacing
        }
        if !current.indices.isEmpty { rows.append(current) }
        return rows
    }
}

// MARK: - Previews

#Preview("Mitigation card") {
    ScrollView {
        VStack(spacing: LedgeSpacing.md) {
            MitigationCard(
                mitigation: MitigationLibrary.anchorTallFurniture,
                index: 1,
                currentScore: 88,
                projectedScore: 12,
                isProjecting: false,
                anchorage: AnchorageCalculator.worked140kgBookcaseOnSecondFloor)

            MitigationCard(
                mitigation: MitigationLibrary.doorLatches,
                index: 2,
                currentScore: 88,
                projectedScore: nil,
                isProjecting: false,
                anchorage: nil)

            MitigationCard(
                mitigation: MitigationLibrary.loadBottomFirst,
                index: 3,
                currentScore: 88,
                projectedScore: nil,
                isProjecting: true,
                anchorage: nil)
        }
        .padding(.vertical, LedgeSpacing.xl)
    }
    .ledgeScreen()
}
