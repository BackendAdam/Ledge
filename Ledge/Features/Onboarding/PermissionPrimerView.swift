//
//  PermissionPrimerView.swift
//  Ledge — Features / Onboarding — S-05
//
//  SPEC §1.4 S-05: "Never trigger the system camera prompt cold."
//
//  iOS gives an app exactly one chance to ask for the camera. A user who taps
//  "Don't Allow" on a prompt they did not expect cannot be asked again — the
//  only route back is three levels deep in Settings. So this screen exists to
//  spend a sentence explaining *why* before the one prompt is spent, and to
//  handle, properly, the three ways that can end: granted, denied, and
//  restricted by Screen Time or an MDM profile.
//
//  It is raised in two situations, and `isFirstRun` is the only difference:
//  as a launch phase on a cold start, and as a full-screen cover when someone
//  taps "Scan a room" having previously declined.
//

import SwiftUI

// MARK: - What the screen says

/// The copy and the affordances for one authorisation state, as a value.
///
/// Pulled out of the view so the whole ladder — four states × two entry points —
/// is asserted in `OnboardingScreenTests` without a camera, a window server, or
/// a rendered frame.
struct PermissionPrimerModel: Equatable {

    enum IconTone: Equatable { case brand, warning, blocked, granted }

    var title: String
    var message: String
    var symbolName: String
    var tone: IconTone
    /// `nil` hides the primary pill entirely — the restricted case, where there
    /// is nothing the user can do and offering a button would be a lie.
    var primaryTitle: String?
    var primaryHint: String?
    var secondaryTitle: String
    var secondaryHint: String
    /// Whether to print the three-step route through iOS Settings.
    var showsSettingsSteps: Bool

    static func make(camera: CameraAuthorization, isFirstRun: Bool) -> PermissionPrimerModel {
        switch camera {
        case .undetermined:
            return PermissionPrimerModel(
                title: "Ledge needs the camera.",
                message: "The camera and the LiDAR scanner measure the shape of your room and the size of everything in it. Frames are processed on your iPhone as you walk around, and none of them are recorded or uploaded.",
                symbolName: "camera.viewfinder",
                tone: .brand,
                primaryTitle: "Allow camera access",
                primaryHint: "Shows the iOS permission prompt",
                secondaryTitle: "Not now",
                secondaryHint: isFirstRun
                    ? "Goes to your rooms. You can turn the camera on later."
                    : "Goes back without scanning",
                showsSettingsSteps: false)

        case .denied:
            return PermissionPrimerModel(
                title: "Camera access is off.",
                message: "Ledge can't scan a room without it. Turning it back on takes about ten seconds, and until you do, the demo rooms give you everything except the scan.",
                symbolName: "exclamationmark.triangle.fill",
                tone: .warning,
                primaryTitle: "Open Settings",
                primaryHint: "Opens Ledge's page in the iOS Settings app",
                secondaryTitle: "Use a demo room",
                secondaryHint: "Opens a room we prepared, with the real physics and the real report",
                showsSettingsSteps: true)

        case .restricted:
            return PermissionPrimerModel(
                title: "The camera is blocked on this iPhone.",
                message: "Screen Time or a device management profile is switched on and it controls the camera, so this isn't something Ledge or Settings can change. Whoever manages this iPhone can. In the meantime, the demo rooms work in full.",
                symbolName: "lock.fill",
                tone: .blocked,
                primaryTitle: nil,
                primaryHint: nil,
                secondaryTitle: "Use a demo room",
                secondaryHint: "Opens a room we prepared, with the real physics and the real report",
                showsSettingsSteps: false)

        case .granted:
            return PermissionPrimerModel(
                title: "The camera is on.",
                message: "That's everything Ledge needs. Scanning a room takes about three minutes: you walk the edges of the room slowly, and the app draws it as you go.",
                symbolName: "checkmark.circle.fill",
                tone: .granted,
                primaryTitle: isFirstRun ? "Continue" : "Scan a room",
                primaryHint: isFirstRun ? "Goes to your rooms" : "Starts a new scan",
                secondaryTitle: isFirstRun ? "" : "Not now",
                secondaryHint: "Goes back without scanning",
                showsSettingsSteps: false)
        }
    }

    /// The three steps of the route through Settings, written the way the
    /// current iOS labels read.
    static let settingsSteps = [
        "Open the Settings app",
        "Scroll down and tap Ledge",
        "Turn Camera on",
    ]
}

// MARK: - S-05

struct PermissionPrimerView: View {

    /// True when this is the cold-start gate rather than a mid-flow cover. It
    /// changes only where the screen hands control back to.
    let isFirstRun: Bool

    @Environment(\.ledge) private var ledge
    @Environment(Router.self) private var router
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var camera: CameraAuthorization { ledge.permissions.camera }
    private var model: PermissionPrimerModel {
        PermissionPrimerModel.make(camera: camera, isFirstRun: isFirstRun)
    }

    var body: some View {
        VStack(spacing: 0) {
            if !isFirstRun {
                LedgeNavBar(
                    title: "",
                    leading: LedgeNavBarItem(
                        systemImage: "xmark",
                        label: "Close",
                        hint: "Goes back without scanning",
                        action: dismissWithoutGranting))
            }

            // Centred when the card fits, scrollable when the copy grows at an
            // accessibility text size. A `Spacer` inside a `ScrollView` does not
            // expand, so this is the only arrangement that does both.
            GeometryReader { geometry in
                ScrollView {
                    card
                        .frame(maxWidth: .infinity)
                        .padding(.horizontal, LedgeSpacing.pageInset)
                        .padding(.vertical, LedgeSpacing.xl)
                        .frame(minHeight: geometry.size.height, alignment: .center)
                }
                .scrollBounceBehavior(.basedOnSize)
            }

            actions
        }
        .ledgeScreen(inset: 0)
        .animation(LedgeMotion.resolved(LedgeMotion.reveal, reduceMotion: reduceMotion),
                   value: camera)
        .onChange(of: scenePhase) { _, phase in
            // The user can flip the switch in Settings while we are backgrounded.
            // Re-reading on every foreground is what turns the "Open Settings"
            // state into the "camera is on" state without a relaunch.
            guard phase == .active else { return }
            ledge.permissions.refresh()
        }
    }

    // MARK: The card

    private var card: some View {
        LedgeCard(padding: LedgeSpacing.xl, shadow: .card) {
            VStack(spacing: LedgeSpacing.md) {
                iconWell

                Text(model.title)
                    .ledgeType(.title2)
                    .foregroundStyle(LedgeColor.ink)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)

                Text(model.message)
                    .ledgeType(.callout)
                    .foregroundStyle(LedgeColor.inkSecondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)

                if model.showsSettingsSteps {
                    settingsSteps
                        .padding(.top, LedgeSpacing.xs)
                }
            }
            .frame(maxWidth: .infinity)
        }
    }

    private var iconWell: some View {
        Image(systemName: model.symbolName)
            .font(.system(size: LedgeType.displayM.spec.size, weight: .medium))
            .foregroundStyle(tint(for: model.tone))
            .frame(width: OnboardingMetric.iconWell, height: OnboardingMetric.iconWell)
            .background(fill(for: model.tone), in: Circle())
            .accessibilityHidden(true)
    }

    private func tint(for tone: PermissionPrimerModel.IconTone) -> Color {
        switch tone {
        case .brand: return LedgeColor.primary
        case .warning: return LedgeColor.warning
        case .blocked: return LedgeColor.inkSecondary
        case .granted: return LedgeColor.success
        }
    }

    private func fill(for tone: PermissionPrimerModel.IconTone) -> Color {
        switch tone {
        case .brand: return LedgeColor.primarySoft
        case .warning: return LedgeColor.warning.opacity(0.12)
        case .blocked: return LedgeColor.surfaceSunken
        case .granted: return LedgeColor.success.opacity(0.12)
        }
    }

    /// The route through Settings, spelled out. A "go to Settings" button with
    /// no instructions strands anyone who has not done it before — iOS drops you
    /// at Ledge's page most of the time, and at the root of Settings the rest.
    private var settingsSteps: some View {
        VStack(alignment: .leading, spacing: LedgeSpacing.xs) {
            ForEach(Array(PermissionPrimerModel.settingsSteps.enumerated()), id: \.offset) { index, step in
                HStack(alignment: .firstTextBaseline, spacing: LedgeSpacing.sm) {
                    Text("\(index + 1)")
                        .ledgeType(.captionEmphasis, numeric: true)
                        .foregroundStyle(LedgeColor.primary)
                        .frame(width: LedgeSpacing.lg, height: LedgeSpacing.lg)
                        .background(LedgeColor.primarySoft, in: Circle())
                        .accessibilityHidden(true)
                    Text(step)
                        .ledgeType(.callout)
                        .foregroundStyle(LedgeColor.ink)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
            }
        }
        .padding(LedgeSpacing.sm)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(LedgeColor.surfaceSunken,
                    in: RoundedRectangle(cornerRadius: LedgeRadius.thumbnail, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("How to turn the camera on: "
                            + PermissionPrimerModel.settingsSteps.joined(separator: ", then "))
    }

    // MARK: Actions

    private var actions: some View {
        VStack(spacing: LedgeSpacing.xs) {
            if let primaryTitle = model.primaryTitle {
                LedgeButton(primaryTitle,
                            isLoading: ledge.permissions.isRequesting,
                            hint: model.primaryHint) {
                    performPrimary()
                }
            }

            if !model.secondaryTitle.isEmpty {
                LedgeButton(model.secondaryTitle,
                            variant: .tertiary,
                            size: .medium,
                            hint: model.secondaryHint) {
                    performSecondary()
                }
            }
        }
        .padding(.horizontal, LedgeSpacing.pageInset)
        .padding(.top, LedgeSpacing.sm)
        .padding(.bottom, LedgeSpacing.ctaBottomInset)
        .background(LedgeColor.canvas.ignoresSafeArea(edges: .bottom))
    }

    private func performPrimary() {
        switch camera {
        case .undetermined:
            Task {
                await ledge.permissions.requestCameraAccess()
                // On a cold start, whichever way it lands is an answer, and the
                // gate takes it from here. Following a decline with a "go to
                // Settings" screen would be nagging.
                if isFirstRun {
                    finish()
                } else if ledge.permissions.camera == .granted {
                    startScanning()
                }
            }
        case .denied:
            ledge.permissions.openSystemSettings()
        case .granted:
            if isFirstRun { finish() } else { startScanning() }
        case .restricted:
            break
        }
    }

    private func performSecondary() {
        ledge.permissions.markPrimed()
        switch camera {
        case .denied, .restricted:
            useDemoRoom()
        case .undetermined, .granted:
            dismissWithoutGranting()
        }
    }

    // MARK: Exits

    private func finish() {
        ledge.permissions.markPrimed()
        router.advanceLaunch(with: ledge)
    }

    private func dismissWithoutGranting() {
        ledge.permissions.markPrimed()
        if isFirstRun {
            router.advanceLaunch(with: ledge)
        } else {
            router.dismissCover()
        }
    }

    private func startScanning() {
        if isFirstRun {
            router.advanceLaunch(with: ledge)
        } else {
            router.dismissCover()
            router.startScan(deviceCanScan: true)
        }
    }

    /// SPEC S-08: never a dead end. A camera we cannot have is a reason to show
    /// the demo rooms, not a reason to stop.
    private func useDemoRoom() {
        if isFirstRun {
            router.advanceLaunch(with: ledge)
            router.startScan(deviceCanScan: false)
        } else {
            router.dismissCover()
            router.startScan(deviceCanScan: false)
        }
    }
}

// MARK: - Previews

#Preview("S-05 undetermined — first run") {
    PermissionPrimerView(isFirstRun: true)
        .environment(\.ledge, .makePreview(camera: .undetermined, seedsFixtures: false))
        .environment(Router())
}

#Preview("S-05 denied") {
    PermissionPrimerView(isFirstRun: false)
        .environment(\.ledge, .makePreview(camera: .denied, seedsFixtures: false))
        .environment(Router())
}

#Preview("S-05 restricted") {
    PermissionPrimerView(isFirstRun: false)
        .environment(\.ledge, .makePreview(camera: .restricted, seedsFixtures: false))
        .environment(Router())
}

#Preview("S-05 granted") {
    PermissionPrimerView(isFirstRun: false)
        .environment(\.ledge, .makePreview(camera: .granted, seedsFixtures: false))
        .environment(Router())
}

#Preview("S-05 large text") {
    PermissionPrimerView(isFirstRun: true)
        .environment(\.ledge, .makePreview(camera: .undetermined, seedsFixtures: false))
        .environment(Router())
        .environment(\.dynamicTypeSize, .accessibility2)
}
