//
//  OnboardingCarouselView.swift
//  Ledge — Features / Onboarding — S-02
//
//  The three pages that have to sell the idea: *scan your room* → *watch the
//  earthquake* → *find out what's dangerous*.
//
//  Layout is the Zip onboarding pattern (SPEC §1.4 S-02): the top ~35 % is type
//  only on the flat `ink` field, the bottom ~65 % is one hero artifact bleeding
//  off the bottom edge, and the page control plus the single CTA float over the
//  artifact on a gradient of the same ink.
//
//  The third page's verdict card is not a mock-up. It runs the real risk engine
//  over `RoomFixtures.dangerousBedroom` at intensity VIII while the user is
//  still reading page one, and prints whatever comes back — the object, the
//  band, the score, the engine's own sentence explaining it, and the fix the
//  mitigation library recommends. If we are going to claim the app tells you
//  what is dangerous, the first screen that says so should be telling the truth.
//

import Observation
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

// MARK: - The real verdict behind page 3

/// Runs one real assessment so the third onboarding page can show a real result.
///
/// Scoped to onboarding and thrown away with the screen. It never touches the
/// user's library — the room is a bundled fixture and nothing is saved.
@MainActor
@Observable
final class OnboardingVerdict {

    struct Result: Equatable {
        var objectName: String
        var band: RiskBand
        var score: Int
        /// The engine's own sentence. Numbers, units, and a conclusion.
        var reason: String
        var fixTitle: String
        var fixSummary: String
    }

    enum Phase: Equatable {
        case idle
        case computing
        case ready(Result)
        /// The engine returned nothing usable. The card still renders — it just
        /// makes the qualitative claim instead of the quantitative one.
        case unavailable
    }

    private(set) var phase: Phase = .idle

    /// The intensity the onboarding quotes. VIII is "Loma Prieta 1989, San
    /// Francisco" — strong enough to be the interesting case, common enough to
    /// be the honest one.
    static let intensity: MercalliIntensity = .viii

    func computeIfNeeded() {
        guard phase == .idle else { return }
        phase = .computing

        Task {
            let room = RoomFixtures.dangerousBedroom
            let engine = RiskEngine(ensembleSize: 8)
            let intensity = Self.intensity

            let assessment = await Task.detached(priority: .userInitiated) {
                engine.assess(room: room, intensity: intensity, seed: 0x1ED6E)
            }.value

            guard
                let worst = assessment.objectRisks.max(by: { $0.score < $1.score }),
                let object = room.object(id: worst.objectID)
            else {
                phase = .unavailable
                return
            }

            let advice = MitigationLibrary.advice(for: object, risk: worst, in: room)
            guard let fix = advice.first else {
                phase = .unavailable
                return
            }

            phase = .ready(Result(
                objectName: object.type.displayName,
                band: worst.band,
                score: Int(worst.score.rounded()),
                reason: worst.reasons.first ?? worst.band.detail,
                fixTitle: fix.title,
                // Not `chipSummary`: it appends the difficulty, which for a
                // free fix prints "Free · free".
                fixSummary: "\(fix.timeSummary) · \(fix.costBand.displayName)"))
        }
    }
}

// MARK: - Band colours

/// File-local bridge from the domain band to the palette. The design system
/// keeps its own bridge `private`, deliberately, so that concurrent feature work
/// cannot collide on it.
private extension RiskBand {
    var ledgeBand: LedgeRiskBand {
        switch self {
        case .low: return .low
        case .moderate: return .moderate
        case .high: return .high
        case .severe: return .severe
        }
    }
    var markColor: Color { ledgeBand.mark }
}

// MARK: - S-02

struct OnboardingCarouselView: View {

    @Environment(\.ledge) private var ledge
    @Environment(Router.self) private var router
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var page: OnboardingPage = .scan
    @State private var dragOffset: CGFloat = 0
    @State private var verdict = OnboardingVerdict()

    var body: some View {
        ZStack {
            LedgeColor.ink.ignoresSafeArea()

            pager
                .ignoresSafeArea(edges: .bottom)

            VStack(spacing: 0) {
                topBar
                Spacer(minLength: 0)
                footer
            }
        }
        .background(LedgeColor.ink)
        .task { verdict.computeIfNeeded() }
    }

    // MARK: Top bar

    private var topBar: some View {
        HStack {
            Spacer(minLength: 0)
            InkTextButton(
                title: "Skip",
                hint: "Skips the tour and goes to sign in"
            ) {
                finish()
            }
            .opacity(page.isLast ? 0 : 1)
            .allowsHitTesting(!page.isLast)
            .accessibilityHidden(page.isLast)
        }
        .padding(.horizontal, LedgeSpacing.md)
        .frame(height: LedgeSize.topBar)
        .animation(LedgeMotion.resolved(LedgeMotion.dismiss, reduceMotion: reduceMotion),
                   value: page)
    }

    // MARK: Pager

    private var pager: some View {
        GeometryReader { geometry in
            let width = geometry.size.width

            Group {
                if reduceMotion {
                    // Reduce Motion removes the translation, not the paging: the
                    // swipe still works, it just crossfades (SPEC §1.5).
                    pageBody(page, in: geometry.size)
                        .frame(width: width)
                        .transition(.opacity)
                        .id(page)
                } else {
                    HStack(spacing: 0) {
                        ForEach(OnboardingPage.allCases) { candidate in
                            pageBody(candidate, in: geometry.size)
                                .frame(width: width)
                                .accessibilityHidden(candidate != page)
                        }
                    }
                    .offset(x: -CGFloat(page.rawValue) * width + dragOffset)
                }
            }
            .contentShape(Rectangle())
            .gesture(pageDrag(width: width))
        }
        .accessibilityElement(children: .contain)
        .accessibilityValue(page.positionDescription)
        .accessibilityScrollAction { edge in
            switch edge {
            case .leading: if let previous = page.previous { move(to: previous) }
            case .trailing: if let next = page.next { move(to: next) }
            default: break
            }
        }
    }

    private func pageDrag(width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 12)
            .onChanged { value in
                guard !reduceMotion else { return }
                let raw = value.translation.width
                // Rubber-band past the first and last page rather than allowing
                // the stack to be dragged into empty space.
                let overshoots = (raw > 0 && page.previous == nil) || (raw < 0 && page.next == nil)
                dragOffset = overshoots ? raw * 0.28 : raw
            }
            .onEnded { value in
                let threshold = width * OnboardingMetric.pageTurnThreshold
                if value.translation.width < -threshold, let next = page.next {
                    move(to: next)
                } else if value.translation.width > threshold, let previous = page.previous {
                    move(to: previous)
                } else {
                    withAnimation(LedgeMotion.resolved(LedgeMotion.change, reduceMotion: reduceMotion)) {
                        dragOffset = 0
                    }
                }
            }
    }

    @ViewBuilder
    private func pageBody(_ candidate: OnboardingPage, in size: CGSize) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: LedgeSpacing.sm) {
                Text(candidate.headline)
                    .ledgeType(.displayL)
                    .foregroundStyle(LedgeColor.primarySoft)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)

                Text(candidate.message)
                    .ledgeType(.body)
                    .foregroundStyle(LedgeColor.inkInverse.opacity(0.76))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, LedgeSpacing.pageInset)
            .padding(.top, LedgeSpacing.md)

            // The hero is the only greedy element, so the type block keeps its
            // intrinsic height at the top and the artifact takes everything
            // that is left and bleeds off the bottom edge.
            hero(for: candidate)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.top, LedgeSpacing.lg)
        }
        .padding(.top, LedgeSize.topBar)
        .frame(width: size.width, height: size.height, alignment: .top)
    }

    @ViewBuilder
    private func hero(for candidate: OnboardingPage) -> some View {
        let isActive = candidate == page

        switch candidate {
        case .scan:
            LoopingIllustration(duration: candidate.heroDuration,
                                restPhase: candidate.heroRestPhase,
                                isActive: isActive) { phase in
                RoomAssemblyHero(phase: phase)
            }
            .frame(minHeight: OnboardingMetric.heroMinimumHeight)
            .accessibilityElement()
            .accessibilityLabel(candidate.heroDescription)

        case .shake:
            LoopingIllustration(duration: candidate.heroDuration,
                                restPhase: candidate.heroRestPhase,
                                isActive: isActive) { phase in
                TopplingHero(phase: phase)
            }
            .frame(minHeight: OnboardingMetric.heroMinimumHeight)
            .accessibilityElement()
            .accessibilityLabel(candidate.heroDescription)

        case .fix:
            VStack(spacing: LedgeSpacing.md) {
                Spacer(minLength: 0)

                LoopingIllustration(duration: candidate.heroDuration,
                                    restPhase: candidate.heroRestPhase,
                                    isActive: isActive) { phase in
                    AnchorBracketHero(phase: phase)
                }
                .frame(minHeight: OnboardingMetric.diagramMinimumHeight,
                       maxHeight: OnboardingMetric.diagramMaximumHeight)
                .accessibilityElement()
                .accessibilityLabel(candidate.heroDescription)

                OnboardingVerdictCard(phase: verdict.phase)
                    .padding(.horizontal, LedgeSpacing.pageInset)
            }
            // More than the footer's own height: the scrim starts a further
            // 64 pt above it, and a card whose bottom third fades into the ink
            // reads as a rendering fault rather than as depth.
            .padding(.bottom, OnboardingMetric.cardBottomReserve)
        }
    }

    // MARK: Footer

    private var footer: some View {
        VStack(spacing: LedgeSpacing.lg) {
            OnboardingPageDots(count: OnboardingPage.allCases.count, index: page.rawValue)

            LedgeButton(page.ctaTitle, variant: .accent, hint: page.ctaHint) {
                if let next = page.next {
                    move(to: next)
                } else {
                    finish()
                }
            }
            .padding(.horizontal, LedgeSpacing.pageInset)
        }
        .padding(.top, LedgeSpacing.xxl)
        .padding(.bottom, LedgeSpacing.ctaBottomInset)
        .background {
            // The hero bleeds up behind the CTA, so the scrim has to start well
            // above the footer and be opaque by the time it reaches the dots.
            // A plain two-stop fade leaves the page control sitting on top of a
            // piece of furniture.
            LinearGradient(
                stops: [
                    .init(color: LedgeColor.ink.opacity(0), location: 0),
                    .init(color: LedgeColor.ink.opacity(0.72), location: 0.42),
                    .init(color: LedgeColor.ink, location: 0.78),
                ],
                startPoint: .top,
                endPoint: .bottom)
            .padding(.top, -LedgeSpacing.hero)
            .ignoresSafeArea(edges: .bottom)
            .allowsHitTesting(false)
        }
    }

    // MARK: Behaviour

    private func move(to newPage: OnboardingPage) {
        guard newPage != page else { return }
        LedgeHaptic.selection.play()
        withAnimation(LedgeMotion.resolved(LedgeMotion.change, reduceMotion: reduceMotion)) {
            page = newPage
            dragOffset = 0
        }
        #if canImport(UIKit)
        UIAccessibility.post(notification: .pageScrolled, argument: newPage.positionDescription)
        #endif
    }

    /// The only exit. Recording that onboarding is done is what lets the launch
    /// gate move on; the gate itself decides where to (SPEC §1.3 — sign in next).
    private func finish() {
        ledge.settings.hasCompletedOnboarding = true
        router.advanceLaunch(with: ledge)
    }
}

// MARK: - The verdict card

/// The concrete payoff on page 3: one real object, one real band, one real
/// sentence, one real fix.
struct OnboardingVerdictCard: View {

    let phase: OnboardingVerdict.Phase

    var body: some View {
        LedgeCard(padding: LedgeSpacing.md, shadow: .lifted) {
            VStack(alignment: .leading, spacing: LedgeSpacing.sm) {
                switch phase {
                case .idle, .computing:
                    placeholder
                case .ready(let result):
                    ready(result)
                case .unavailable:
                    unavailable
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: States

    private var placeholder: some View {
        VStack(alignment: .leading, spacing: LedgeSpacing.sm) {
            HStack(spacing: LedgeSpacing.sm) {
                Text("Working it out…")
                    .ledgeType(.headline)
                    .foregroundStyle(LedgeColor.inkSecondary)
                Spacer(minLength: 0)
                ProgressView()
                    .progressViewStyle(.circular)
                    .tint(LedgeColor.primary)
            }
            Text("Ledge is running the physics on our demo bedroom right now, so what you see next is a real result.")
                .ledgeType(.footnote)
                .foregroundStyle(LedgeColor.inkTertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityLabel("Working out an example verdict")
    }

    private func ready(_ result: OnboardingVerdict.Result) -> some View {
        VStack(alignment: .leading, spacing: LedgeSpacing.sm) {
            HStack(alignment: .firstTextBaseline, spacing: LedgeSpacing.xs) {
                Text(result.objectName)
                    .ledgeType(.headline)
                    .foregroundStyle(LedgeColor.ink)
                    .lineLimit(1)
                Spacer(minLength: LedgeSpacing.xs)
                Text("\(result.score)")
                    .ledgeType(.title2, numeric: true)
                    .foregroundStyle(result.band.markColor)
                RiskBadge(result.band)
            }

            Text(result.reason)
                .ledgeType(.footnote)
                .foregroundStyle(LedgeColor.inkSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .lineLimit(3)

            Rectangle()
                .fill(LedgeColor.divider)
                .frame(height: LedgeSize.hairline)

            HStack(spacing: LedgeSpacing.sm) {
                Image(systemName: "wrench.and.screwdriver.fill")
                    .font(.system(size: LedgeControlMetrics.glyphSmall, weight: .semibold))
                    .foregroundStyle(LedgeColor.primary)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: LedgeSpacing.hair) {
                    Text(result.fixTitle)
                        .ledgeType(.subheadline)
                        .foregroundStyle(LedgeColor.ink)
                        .lineLimit(2)
                    Text(result.fixSummary)
                        .ledgeType(.caption)
                        .foregroundStyle(LedgeColor.inkTertiary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
        }
        .accessibilityLabel(
            "\(result.objectName). \(result.band.displayName) risk, \(result.score) out of 100. "
            + "\(result.reason) The fix: \(result.fixTitle), \(result.fixSummary).")
    }

    private var unavailable: some View {
        VStack(alignment: .leading, spacing: LedgeSpacing.xs) {
            Text("A tall bookcase beside a bed")
                .ledgeType(.headline)
                .foregroundStyle(LedgeColor.ink)
            Text("It's the hazard Ledge finds most often, and two brackets and twenty minutes take care of it. You'll see your own version of this card after your first scan.")
                .ledgeType(.footnote)
                .foregroundStyle(LedgeColor.inkSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: - Previews

#Preview("S-02 carousel") {
    OnboardingCarouselView()
        .environment(\.ledge, .makePreview(onboarded: false, signedIn: false, seedsFixtures: false))
        .environment(Router())
}

/// Reduce Motion cannot be injected through the environment (the key is
/// read-only), so this previews what it actually produces: the settled rest
/// frame of every hero, which is what the setting freezes each page on.
#Preview("S-02 reduce-motion rest frames") {
    ZStack {
        LedgeColor.ink.ignoresSafeArea()
        VStack(spacing: 0) {
            RoomAssemblyHero(phase: OnboardingPage.scan.heroRestPhase)
            TopplingHero(phase: OnboardingPage.shake.heroRestPhase)
            AnchorBracketHero(phase: OnboardingPage.fix.heroRestPhase)
        }
    }
}

#Preview("S-02 large text") {
    OnboardingCarouselView()
        .environment(\.ledge, .makePreview(onboarded: false, signedIn: false, seedsFixtures: false))
        .environment(Router())
        .environment(\.dynamicTypeSize, .accessibility2)
}

#Preview("Verdict card — states") {
    VStack(spacing: LedgeSpacing.md) {
        OnboardingVerdictCard(phase: .computing)
        OnboardingVerdictCard(phase: .ready(.init(
            objectName: "Tall bookcase",
            band: .severe,
            score: 91,
            reason: "It starts to tip at 0.15g and this quake reaches 0.42g — 2.8 times what it takes — so it goes over.",
            fixTitle: "Move it away from the bed",
            fixSummary: "10 min · Free")))
        OnboardingVerdictCard(phase: .unavailable)
    }
    .padding(LedgeSpacing.md)
    .frame(maxHeight: .infinity)
    .background(LedgeColor.ink)
}
