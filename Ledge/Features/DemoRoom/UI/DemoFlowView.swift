import AVKit
import SwiftUI

// The scripted investor demo.
//
//   tap  →  watch the walkthrough  →  confirm  →  reconstruction  →  explore  →  shake
//
// The reconstruction is pre-built: the apartment is authored geometry, not the output of
// a pipeline run on the phone. The progress steps below name the work a real pipeline
// would do, and the screen does not claim to be doing it live.

struct DemoFlowView: View {
    @State private var model = DemoRoomModel()
    @Environment(Router.self) private var router

    var body: some View {
        ZStack {
            switch model.phase {
            case .intro:
                DemoIntroView { model.reviewScan() }
                    .transition(.opacity)
            case .reviewing:
                DemoScanReviewView(
                    onConfirm: { model.confirmScan() },
                    onRetake: { model.begin() }
                )
                .transition(.opacity)
            case .generating:
                DemoGeneratingView(
                    isRoomReady: model.isSceneReady,
                    onDone: { model.finishGenerating() }
                )
                .transition(.opacity)
            case .exploring, .shaking, .results:
                DemoExplorerView(model: model) { router.pop() }
                    .transition(.opacity)
            }
        }
        .animation(LedgeMotion.sheet, value: model.phase)
        .toolbar(.hidden, for: .navigationBar)
        // Start building immediately. Rasterising the textures takes several seconds in a
        // debug build, and the only way the generating screen can be a short, honest
        // animation rather than a stall is if the work is already well under way by the
        // time the user reaches it.
        .task {
            if await model.applyLaunchOverride() { return }
            await model.prepareScene()
        }
    }
}

// MARK: - 1. Intro

private struct DemoIntroView: View {
    var onStart: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Spacer(minLength: 0)

            VStack(alignment: .leading, spacing: LedgeSpacing.md) {
                Text("Scan a room")
                    .ledgeType(.overline)
                    .foregroundStyle(LedgeColor.inkTertiary)

                Text("Walk your room once.\nWatch the earthquake.")
                    .ledgeType(.displayM)
                    .foregroundStyle(LedgeColor.ink)

                Text("Record a slow lap of the room on any phone. Ledge rebuilds it in 3D, then shakes it with a real earthquake record so you can see exactly what falls.")
                    .ledgeType(.body)
                    .foregroundStyle(LedgeColor.inkSecondary)
            }

            Spacer(minLength: LedgeSpacing.section)

            LedgeButton("Start a scan", leadingIcon: "video.fill") { onStart() }
        }
        .ledgeScreen()
        .background(LedgeColor.canvas.ignoresSafeArea())
    }
}

// MARK: - 2. Review the capture

private struct DemoScanReviewView: View {
    var onConfirm: () -> Void
    var onRetake: () -> Void

    @State private var player: AVPlayer?
    @State private var hasWatched = false

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Your walkthrough")
                    .ledgeType(.title3)
                    .foregroundStyle(LedgeColor.ink)
                Spacer()
                Text("0:10")
                    .ledgeType(.footnote, numeric: true)
                    .foregroundStyle(LedgeColor.inkTertiary)
            }
            .padding(.horizontal, LedgeSpacing.pageInset)
            .padding(.bottom, LedgeSpacing.md)

            ZStack {
                RoundedRectangle(cornerRadius: LedgeRadius.modal, style: .continuous)
                    .fill(LedgeColor.ink)
                if let player {
                    VideoPlayer(player: player)
                        .clipShape(RoundedRectangle(cornerRadius: LedgeRadius.modal, style: .continuous))
                }
            }
            .aspectRatio(9.0 / 16.0, contentMode: .fit)
            .padding(.horizontal, LedgeSpacing.pageInset)
            .ledgeShadow(.card)

            VStack(alignment: .leading, spacing: LedgeSpacing.xs) {
                Label("Good coverage — all four walls seen", systemImage: "checkmark.circle.fill")
                    .ledgeType(.footnote)
                    .foregroundStyle(LedgeColor.success)
                Label("Kitchen, dining and living areas detected", systemImage: "checkmark.circle.fill")
                    .ledgeType(.footnote)
                    .foregroundStyle(LedgeColor.success)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, LedgeSpacing.pageInset)
            .padding(.top, LedgeSpacing.lg)

            Spacer(minLength: LedgeSpacing.lg)

            VStack(spacing: LedgeSpacing.sm) {
                LedgeButton("Use this scan", trailingIcon: "arrow.right") { onConfirm() }
                LedgeButton("Record again", variant: .tertiary) { onRetake() }
            }
            .padding(.horizontal, LedgeSpacing.pageInset)
            .padding(.bottom, LedgeSpacing.ctaBottomInset)
        }
        .padding(.top, LedgeSpacing.xl)
        .background(LedgeColor.canvas.ignoresSafeArea())
        .task {
            guard player == nil,
                  let url = Bundle.main.url(forResource: "DemoRoomScan", withExtension: "mp4")
            else { return }
            let item = AVPlayer(url: url)
            item.isMuted = true
            player = item
            item.play()
            // Loop, so the clip is still moving whenever the presenter gets to it.
            NotificationCenter.default.addObserver(
                forName: .AVPlayerItemDidPlayToEndTime,
                object: item.currentItem, queue: .main
            ) { _ in
                item.seek(to: .zero)
                item.play()
            }
        }
        .onDisappear { player?.pause() }
    }
}

// MARK: - 3. Reconstruction

/// The reconstruction screen: a wireframe room assembling itself while a scripted
/// checklist names the work a real pipeline would do.
///
/// Shared by the scripted demo (S-22) and by the consumer Add Room flow, which is why it
/// owns no model. It knows two things — how long the script should take, and whether the
/// room has finished building — and it holds until **both** are satisfied. A room that
/// builds in three seconds still gets the full script, because a reconstruction that
/// finishes instantly reads as a stub rather than as work; and a script that finishes
/// first leaves its last step spinning rather than ticking it off, because a completed
/// checklist sitting on screen is the one thing here that would read as a hang.
///
/// It does not start the build. Whoever hosts it does that far earlier — while the user is
/// still filming — and only reports readiness here.
struct DemoGeneratingView: View {

    /// How long the scripted checklist takes end to end. The step cadence below is scaled
    /// to fit, so the rhythm is the same at 7 s and at 10 s.
    var totalSeconds: Double = DemoGeneratingView.defaultTotalSeconds
    /// True once the 3D room exists. The screen will not finish before this is true.
    var isRoomReady: Bool
    /// Copy under the title. The consumer flow names the room; the demo names the cloud.
    var subtitle: String = "This normally runs in the cloud in about a minute."
    var onDone: () -> Void

    @State private var stepIndex = 0
    @State private var scriptFinished = false
    @State private var hasFinished = false

    /// The default cadence, and the demo's original one.
    static let defaultTotalSeconds: Double = 7.0

    /// The steps a real reconstruction would run, with the relative cadence the demo plays
    /// them at. The weights sum to `defaultTotalSeconds`.
    private static let steps: [(String, String, Double)] = [
        ("Reading the walkthrough", "304 frames · 1080 × 1920", 1.1),
        ("Recovering the camera path", "Structure from motion", 1.5),
        ("Reconstructing surfaces", "Floor, walls, ceiling", 1.8),
        ("Identifying objects", "41 objects found", 1.6),
        ("Estimating mass and friction", "Ready to simulate", 1.0)
    ]

    private var isComplete: Bool { scriptFinished && isRoomReady }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Building your room")
                .ledgeType(.title2)
                .foregroundStyle(LedgeColor.ink)
                .padding(.bottom, LedgeSpacing.xs)

            Text(subtitle)
                .ledgeType(.footnote)
                .foregroundStyle(LedgeColor.inkTertiary)

            ReconstructionFigure(progress: progress)
                .frame(height: Self.figureHeight)
                .padding(.vertical, LedgeSpacing.xl)

            VStack(spacing: 0) {
                ForEach(Array(Self.steps.enumerated()), id: \.offset) { index, step in
                    GeneratingStepRow(
                        title: step.0,
                        detail: step.1,
                        state: index < stepIndex ? .done : (index == stepIndex ? .active : .pending),
                        isLast: index == Self.steps.count - 1
                    )
                }
            }

            Spacer(minLength: 0)
        }
        .ledgeScreen()
        .background(LedgeColor.canvas.ignoresSafeArea())
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Building your room")
        .accessibilityAddTraits(.updatesFrequently)
        .task { await runScript() }
        // Fires when the script lands and again when the room lands, in whichever order
        // they happen; `hasFinished` makes the second one a no-op.
        .onChange(of: isComplete, initial: true) { _, complete in
            guard complete, !hasFinished else { return }
            hasFinished = true
            Task { await finish() }
        }
    }

    private var progress: Double {
        Double(stepIndex) / Double(Self.steps.count)
    }

    private func runScript() async {
        let scale = totalSeconds / Self.steps.reduce(0) { $0 + $1.2 }
        for (index, step) in Self.steps.enumerated() {
            withAnimation(LedgeMotion.change) { stepIndex = index }
            try? await Task.sleep(for: .seconds(step.2 * scale))
        }
        scriptFinished = true
    }

    /// Ticks the last step off, holds it just long enough to be read as completion rather
    /// than as a cut, and hands over.
    private func finish() async {
        withAnimation(LedgeMotion.change) { stepIndex = Self.steps.count }
        try? await Task.sleep(for: .seconds(Self.completionHoldSeconds))
        onDone()
    }

    private static let figureHeight: CGFloat = 240
    private static let completionHoldSeconds: Double = 0.35
}

/// A wireframe room drawing itself in — vertices first, then edges, then surfaces.
struct ReconstructionFigure: View {
    let progress: Double

    var body: some View {
        TimelineView(.animation) { timeline in
            Canvas { context, size in
                let t = timeline.date.timeIntervalSinceReferenceDate
                draw(in: &context, size: size, time: t)
            }
        }
    }

    private func draw(in context: inout GraphicsContext, size: CGSize, time: TimeInterval) {
        let centre = CGPoint(x: size.width / 2, y: size.height / 2)
        let scale = min(size.width, size.height) * 0.34
        let spin = time * 0.28

        // An isometric box standing in for the apartment's proportions.
        let w: Double = 0.5, d: Double = 1.0, h: Double = 0.32
        let corners: [SIMD3<Double>] = [
            SIMD3(-w, 0, -d), SIMD3(w, 0, -d), SIMD3(w, 0, d), SIMD3(-w, 0, d),
            SIMD3(-w, h, -d), SIMD3(w, h, -d), SIMD3(w, h, d), SIMD3(-w, h, d)
        ]

        func project(_ p: SIMD3<Double>) -> CGPoint {
            let cs = cos(spin), sn = sin(spin)
            let x = p.x * cs - p.z * sn
            let z = p.x * sn + p.z * cs
            let iso = CGPoint(
                x: (x - z) * 0.86,
                y: (x + z) * 0.42 - p.y * 1.35
            )
            return CGPoint(x: centre.x + iso.x * scale, y: centre.y + iso.y * scale)
        }

        let edges: [(Int, Int)] = [
            (0, 1), (1, 2), (2, 3), (3, 0),
            (4, 5), (5, 6), (6, 7), (7, 4),
            (0, 4), (1, 5), (2, 6), (3, 7)
        ]

        // Floor fill arrives last, once the "surfaces" step is under way.
        if progress > 0.5 {
            var floor = Path()
            floor.move(to: project(corners[0]))
            for i in [1, 2, 3] { floor.addLine(to: project(corners[i])) }
            floor.closeSubpath()
            context.fill(floor, with: .color(LedgeColor.primary.opacity(0.10 * min((progress - 0.5) * 4, 1))))
        }

        let edgeReveal = min(progress * 1.8, 1)
        for (index, edge) in edges.enumerated() {
            guard Double(index) / Double(edges.count) < edgeReveal else { continue }
            var path = Path()
            path.move(to: project(corners[edge.0]))
            path.addLine(to: project(corners[edge.1]))
            context.stroke(
                path,
                with: .color(LedgeColor.primary.opacity(0.75)),
                lineWidth: 1.5
            )
        }

        // Feature points, seeded deterministically so the animation is the same every run.
        let pointCount = Int(160 * min(progress * 2.2, 1))
        var seed: UInt64 = 0x9E37_79B9
        func next() -> Double {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Double((seed >> 33) % 100_000) / 100_000
        }
        for i in 0..<pointCount {
            let px = (next() - 0.5) * 2 * w
            let py = next() * h
            let pz = (next() - 0.5) * 2 * d
            let point = project(SIMD3(px, py, pz))
            let twinkle = 0.35 + 0.4 * sin(time * 3 + Double(i))
            context.fill(
                Path(ellipseIn: CGRect(x: point.x - 1.2, y: point.y - 1.2, width: 2.4, height: 2.4)),
                with: .color(LedgeColor.accent.opacity(twinkle))
            )
        }
    }
}

private struct GeneratingStepRow: View {
    enum State { case pending, active, done }

    let title: String
    let detail: String
    let state: State
    let isLast: Bool

    var body: some View {
        HStack(alignment: .top, spacing: LedgeSpacing.md) {
            VStack(spacing: 0) {
                ZStack {
                    Circle()
                        .fill(state == .pending ? LedgeColor.surfaceSunken : LedgeColor.primary)
                        .frame(width: 22, height: 22)
                    switch state {
                    case .done:
                        Image(systemName: "checkmark")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(LedgeColor.onPrimary)
                    case .active:
                        ProgressView()
                            .controlSize(.mini)
                            .tint(LedgeColor.onPrimary)
                    case .pending:
                        EmptyView()
                    }
                }
                if !isLast {
                    Rectangle()
                        .fill(state == .pending ? LedgeColor.divider : LedgeColor.primary.opacity(0.4))
                        .frame(width: 1.5)
                        .frame(maxHeight: .infinity)
                }
            }
            .frame(width: 22)

            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .ledgeType(state == .pending ? .body : .bodyEmphasis)
                    .foregroundStyle(state == .pending ? LedgeColor.inkTertiary : LedgeColor.ink)
                Text(detail)
                    .ledgeType(.caption)
                    .foregroundStyle(LedgeColor.inkTertiary)
            }
            .padding(.bottom, isLast ? 0 : LedgeSpacing.md)

            Spacer(minLength: 0)
        }
    }
}
