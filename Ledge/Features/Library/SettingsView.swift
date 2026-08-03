//
//  SettingsView.swift
//  Ledge — Features / Library (S-19)
//
//  Preferences, and the two things a safety app owes its user: a plain account
//  of what leaves the device, and a way to take everything back out again.
//
//  The section order is deliberate. Simulation defaults first, because they are
//  what people come here to change. Then units. Then the cloud opt-in, which is
//  the only place in Ledge where anything at all leaves the phone, written out
//  in full and off by default. Then the data controls — export, restore, delete.
//  Then the credibility links. Version last, where it belongs.
//
//  Everything here writes straight through to `AppSettings`, which persists on
//  set; there is no "Save" button because there is nothing to save. The one
//  exception is the OpenAI key, which goes to the keychain, and which is
//  deliberately never read back into the field — only its presence is shown.
//

import SwiftUI
import UIKit

// MARK: - Screen

struct SettingsView: View {

    @Environment(\.ledge) private var ledge
    @Environment(Router.self) private var router
    @Environment(AppState.self) private var appState
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    @State private var collapse: Double = 0
    @State private var keyDraft: String = ""
    @State private var hasStoredKey = false
    @State private var keyError: String?
    @State private var isExporting = false
    @State private var exportURLs: [URL] = []
    @State private var showsExportSheet = false
    @State private var confirmsDeleteAll = false
    @State private var storageBytes: Int64 = 0

    var body: some View {
        VStack(spacing: 0) {
            LedgeNavBar(title: "Settings", collapseProgress: collapse)

            ScrollView {
                VStack(alignment: .leading, spacing: LedgeSpacing.xl) {
                    accountSection
                    simulationSection
                    unitsSection
                    feelSection
                    cloudSection
                    dataSection
                    aboutSection
                    versionFooter
                }
                .padding(.horizontal, LedgeSpacing.md)
                .padding(.top, LedgeSpacing.xs)
                .padding(.bottom, 200)
            }
            .onScrollGeometryChange(for: CGFloat.self) { geometry in
                geometry.contentOffset.y + geometry.contentInsets.top
            } action: { _, offset in
                let distance = LedgeNavBar.largeTitleHeight(
                    hasSubtitle: false, dynamicTypeSize: dynamicTypeSize)
                collapse = distance > 0 ? min(1, max(0, Double(offset / distance))) : 0
            }
        }
        .background(LedgeColor.canvas.ignoresSafeArea())
        .task {
            hasStoredKey = SettingsSecrets.store(isPreview: ledge.isPreview).has(SecretKey.openAIAPIKey)
            storageBytes = await ledge.rooms.diskUsage()
        }
        .sheet(isPresented: $showsExportSheet) {
            SettingsShareSheet(items: exportURLs)
        }
        .confirmationDialog(
            "Delete every room?",
            isPresented: $confirmsDeleteAll,
            titleVisibility: .visible
        ) {
            Button("Delete everything", role: .destructive) { Task { await deleteAllRooms() } }
            Button("Keep my rooms", role: .cancel) {}
        } message: {
            Text("Every scan, report and fix-it plan on this iPhone will be removed. This cannot be undone, and nothing is stored anywhere else.")
        }
    }

    // MARK: Account

    private var accountSection: some View {
        SettingsGroup("You") {
            LedgeListRow(
                title: ledge.account.profile?.displayName ?? "You",
                subtitle: ledge.account.isSignedIn
                    ? "Signed in with Apple"
                    : "Local profile, no account needed",
                leading: .iconWell("person.crop.circle"),
                accessory: .chevron,
                accessibilityHint: "Opens your profile") { router.openProfile() }
        }
    }

    // MARK: Simulation

    private var simulationSection: some View {
        SettingsGroup("Earthquakes", subtitle: "What a new simulation starts from. You can change either one on any room.") {
            VStack(alignment: .leading, spacing: LedgeSpacing.sm) {
                HStack(alignment: .firstTextBaseline, spacing: LedgeSpacing.xs) {
                    Text("Default intensity")
                        .ledgeType(.bodyEmphasis)
                        .foregroundStyle(LedgeColor.ink)
                    Spacer(minLength: 0)
                    LedgeInfoButton(about: "the intensity scale") { router.openMethod() }
                        .padding(.trailing, -LedgeSpacing.sm)
                }

                IntensityScaleView(intensity: ledge.settings.defaultIntensity) { level in
                    ledge.settings.defaultIntensity = level
                }
            }
            .padding(.horizontal, LedgeSpacing.listInset)
            .padding(.vertical, LedgeSpacing.sm)

            LedgeRowDivider()

            SettingsMenuRow(
                title: "Ground type",
                subtitle: ledge.settings.defaultSoil.detail,
                symbol: "mountain.2",
                value: ledge.settings.defaultSoil.displayName,
                options: SoilClass.allCases,
                label: \.displayName,
                selection: Binding(
                    get: { ledge.settings.defaultSoil },
                    set: { ledge.settings.defaultSoil = $0 }))
        }
    }

    // MARK: Units

    private var unitsSection: some View {
        SettingsGroup("Units", subtitle: "Shaking is always reported in g and on the Mercalli scale — those don't change with units.") {
            VStack(alignment: .leading, spacing: LedgeSpacing.sm) {
                LedgeSegmentedControl(
                    selection: Binding(
                        get: { ledge.settings.units },
                        set: { ledge.settings.units = $0 }),
                    label: "Units") { $0.displayName }

                Text(unitsExample)
                    .ledgeType(.footnote)
                    .foregroundStyle(LedgeColor.inkTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, LedgeSpacing.listInset)
            .padding(.vertical, LedgeSpacing.sm)
        }
    }

    private var unitsExample: String {
        let settings = ledge.settings
        return "A tall bookcase reads as \(settings.formatHeight(1.83)) and \(settings.formatMass(48))."
    }

    // MARK: Feel

    private var feelSection: some View {
        SettingsGroup("Feel") {
            LedgeToggle(
                "Haptics",
                subtitle: "The phone taps in time with the shaking and every time something falls. Turns itself off in Low Power Mode.",
                systemImage: "iphone.gen3.radiowaves.left.and.right",
                isOn: Binding(
                    get: { ledge.settings.hapticsEnabled },
                    set: { ledge.settings.hapticsEnabled = $0 }))
            .padding(.horizontal, LedgeSpacing.listInset)

            LedgeRowDivider()

            LedgeToggle(
                "Reduce camera shake",
                subtitle: "Keeps the 3D camera still during a quake. Your furniture still moves — that's the point of it.",
                systemImage: "camera.metering.center.weighted",
                isOn: Binding(
                    get: { ledge.settings.reduceMotion },
                    set: { ledge.settings.reduceMotion = $0 }))
            .padding(.horizontal, LedgeSpacing.listInset)
        }
    }

    // MARK: Cloud identification

    private var cloudSection: some View {
        SettingsGroup("Smarter object details",
                      subtitle: "Off by default. Ledge works completely without it.") {
            LedgeToggle(
                "Use smarter details",
                subtitle: "Ledge can send a small cropped photo of each piece of furniture to OpenAI to identify what it is and estimate its weight more accurately.",
                systemImage: "sparkles",
                isOn: Binding(
                    get: { ledge.settings.cloudIdentificationEnabled },
                    set: { ledge.settings.cloudIdentificationEnabled = $0 }))
            .padding(.horizontal, LedgeSpacing.listInset)

            LedgeRowDivider()

            VStack(alignment: .leading, spacing: LedgeSpacing.xs) {
                Text("What actually leaves your iPhone")
                    .ledgeType(.subheadline)
                    .foregroundStyle(LedgeColor.ink)

                ForEach(Self.cloudFacts, id: \.self) { fact in
                    HStack(alignment: .firstTextBaseline, spacing: LedgeSpacing.xs) {
                        Image(systemName: "circle.fill")
                            .font(.system(size: LedgeSpacing.xxs))
                            .foregroundStyle(LedgeColor.primary)
                            .accessibilityHidden(true)
                        Text(fact)
                            .ledgeType(.footnote)
                            .foregroundStyle(LedgeColor.inkSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }

                Text("Your room layout, floor plan and location never leave your device. Photos are sent over an encrypted connection, are not used to train any model, and are not stored by Ledge.")
                    .ledgeType(.footnote)
                    .foregroundStyle(LedgeColor.inkTertiary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, LedgeSpacing.xxs)

                if let recorded = ledge.settings.cloudConsentRecordedAt {
                    Text("You turned this on \(LibraryFormatting.shortDate(recorded)).")
                        .ledgeType(.caption)
                        .foregroundStyle(LedgeColor.inkTertiary)
                }

                if !ledge.network.isOnline, ledge.network.hasResolved {
                    Text("You're offline right now, so objects are being identified on-device. Nothing is queued or sent later.")
                        .ledgeType(.footnote)
                        .foregroundStyle(LedgeColor.warning)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.horizontal, LedgeSpacing.listInset)
            .padding(.vertical, LedgeSpacing.sm)

            if ledge.settings.cloudIdentificationEnabled {
                LedgeRowDivider()
                apiKeyBlock
            }
        }
    }

    private var apiKeyBlock: some View {
        VStack(alignment: .leading, spacing: LedgeSpacing.sm) {
            if hasStoredKey {
                HStack(spacing: LedgeSpacing.xs) {
                    Image(systemName: "key.fill")
                        .font(.system(size: LedgeControlMetrics.glyphMedium))
                        .foregroundStyle(LedgeColor.success)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: LedgeSpacing.hair) {
                        Text("Your OpenAI key is saved")
                            .ledgeType(.bodyEmphasis)
                            .foregroundStyle(LedgeColor.ink)
                        Text("It's in the iPhone keychain, and it never appears in a report or an export.")
                            .ledgeType(.footnote)
                            .foregroundStyle(LedgeColor.inkTertiary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                }

                LedgeButton("Remove key", variant: .tertiary, size: .small, fillsWidth: false) {
                    removeKey()
                }
            } else {
                LedgeTextField(
                    "Your OpenAI API key",
                    text: $keyDraft,
                    placeholder: "sk-…",
                    isSecure: true,
                    errorMessage: keyError,
                    helpText: "Ledge has no key of its own, so smarter details use yours. Billed to your OpenAI account, roughly a cent per room.",
                    leadingIcon: "key",
                    keyboardType: .asciiCapable,
                    submitLabel: .done,
                    autocapitalization: .never,
                    onSubmit: saveKey)

                LedgeButton("Save key", variant: .secondary, size: .medium, action: saveKey)
                    .disabled(keyDraft.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(.horizontal, LedgeSpacing.listInset)
        .padding(.vertical, LedgeSpacing.sm)
    }

    // MARK: Data

    private var dataSection: some View {
        SettingsGroup("Your data",
                      subtitle: "Everything Ledge knows lives on this iPhone. \(LibraryFormatting.fileSize(storageBytes)) of it right now.") {
            LedgeListRow(
                title: isExporting ? "Preparing your rooms…" : "Export everything",
                subtitle: "One file per room, with its geometry, reports and photos",
                leading: .iconWell("square.and.arrow.up"),
                accessory: isExporting ? .custom(AnyView(ProgressView())) : .chevron,
                accessibilityHint: "Opens the share sheet with one file per room") {
                Task { await exportEverything() }
            }
            .disabled(isExporting)

            LedgeRowDivider()

            LedgeListRow(
                title: "Restore the demo rooms",
                subtitle: "Puts the three rooms we prepared back in your library",
                leading: .iconWell("arrow.counterclockwise"),
                accessory: .chevron) {
                Task { await restoreDemos() }
            }

            LedgeRowDivider()

            LedgeListRow(
                title: "Delete all rooms",
                subtitle: "Irreversible, and it takes your reports with it",
                leading: .iconWell(symbol: "trash", tint: LedgeColor.danger,
                                   fill: LedgeColor.danger.opacity(0.12)),
                accessory: .chevron,
                accessibilityHint: "Asks you to confirm first") {
                confirmsDeleteAll = true
            }
        }
    }

    // MARK: About

    private var aboutSection: some View {
        SettingsGroup("How Ledge works") {
            LedgeListRow(title: "The method",
                         subtitle: "The physics, the scale, and what we're unsure about",
                         leading: .iconWell("function"),
                         accessory: .chevron) { router.push(.method) }
            LedgeRowDivider()
            LedgeListRow(title: "Sources and citations",
                         subtitle: "Every paper and standard the numbers come from",
                         leading: .iconWell("book"),
                         accessory: .chevron) { router.push(.sources) }
            LedgeRowDivider()
            LedgeListRow(title: "Privacy",
                         leading: .iconWell("hand.raised"),
                         accessory: .chevron) { router.push(.privacy) }
            LedgeRowDivider()
            LedgeListRow(title: "Licences",
                         leading: .iconWell("doc.text"),
                         accessory: .chevron) { router.push(.licences) }
        }
    }

    private var versionFooter: some View {
        VStack(spacing: LedgeSpacing.xxs) {
            Text(SettingsInfo.versionLine)
                .ledgeType(.footnote)
                .foregroundStyle(LedgeColor.inkTertiary)
            Text("Made for people who'd rather not find out the hard way.")
                .ledgeType(.caption)
                .foregroundStyle(LedgeColor.inkTertiary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, LedgeSpacing.md)
        .accessibilityElement(children: .combine)
    }

    // MARK: Actions

    private func saveKey() {
        let trimmed = keyDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let error = SettingsSecrets.validationError(for: trimmed) else {
            let store = SettingsSecrets.store(isPreview: ledge.isPreview)
            do {
                try store.setString(trimmed, for: SecretKey.openAIAPIKey)
                keyDraft = ""
                keyError = nil
                hasStoredKey = true
                appState.post("Key saved", message: "Smarter details are ready to use.", style: .success)
            } catch {
                keyError = "Couldn't save the key to the keychain. Try again."
            }
            return
        }
        keyError = error
    }

    private func removeKey() {
        let store = SettingsSecrets.store(isPreview: ledge.isPreview)
        try? store.delete(SecretKey.openAIAPIKey)
        hasStoredKey = false
        keyDraft = ""
        keyError = nil
        appState.post("Key removed", style: .info)
    }

    private func exportEverything() async {
        isExporting = true
        defer { isExporting = false }

        let summaries = (try? await ledge.rooms.list()) ?? []
        guard !summaries.isEmpty else {
            appState.post("Nothing to export",
                          message: "Scan a room first, and it'll show up here.",
                          style: .info)
            return
        }

        var urls: [URL] = []
        for summary in summaries where !summary.isDamaged {
            if let url = try? await ledge.rooms.export(id: summary.id) { urls.append(url) }
        }

        guard !urls.isEmpty else {
            appState.post("Couldn't export",
                          message: "None of your rooms could be packaged up. Their files may be damaged.",
                          style: .error)
            return
        }
        exportURLs = urls
        showsExportSheet = true
    }

    private func restoreDemos() async {
        try? await ledge.rooms.resetSamples()
        storageBytes = await ledge.rooms.diskUsage()
        appState.post("Demo rooms restored", style: .success)
        router.select(.rooms)
    }

    private func deleteAllRooms() async {
        let summaries = (try? await ledge.rooms.list()) ?? []
        for summary in summaries {
            try? await ledge.rooms.delete(id: summary.id)
        }
        storageBytes = await ledge.rooms.diskUsage()
        appState.post("All rooms deleted",
                      message: "Your library is empty. You can restore the demo rooms any time.",
                      style: .info)
    }

    // MARK: Constants

    /// The four true statements about the cloud pass, each independently
    /// verifiable in `Core/Understanding`.
    static let cloudFacts: [String] = [
        "One cropped photo of each object — never a whole camera frame, so no faces, no windows, no room.",
        "Its size in centimetres, and the category the scanner guessed.",
        "Nothing else: no name, no account, no location, no floor plan.",
    ]
}

// MARK: - Group

/// A settings section: an overline, an optional explanatory line, and a white
/// card holding the rows.
struct SettingsGroup<Content: View>: View {

    private let title: String
    private let subtitle: String?
    private let content: Content

    init(_ title: String, subtitle: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.subtitle = subtitle
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: LedgeSpacing.xs) {
            LedgeSectionHeader(title, subtitle: subtitle)

            LedgeCard(padding: 0, shadow: .card) {
                VStack(spacing: 0) { content }
                    // Rows paint a full-bleed press wash, so they are clipped to
                    // the card's own radius rather than overflowing its corners.
                    .clipShape(RoundedRectangle(cornerRadius: LedgeRadius.card, style: .continuous))
            }
        }
    }
}

// MARK: - Menu row

/// A row whose value is chosen from a short list. A menu rather than a push,
/// because a four-item choice does not deserve its own screen.
struct SettingsMenuRow<Option: Hashable>: View {

    var title: String
    var subtitle: String?
    var symbol: String
    var value: String
    var options: [Option]
    var label: KeyPath<Option, String>
    @Binding var selection: Option

    var body: some View {
        Menu {
            Picker(title, selection: $selection) {
                ForEach(options, id: \.self) { option in
                    Text(option[keyPath: label]).tag(option)
                }
            }
        } label: {
            HStack(spacing: LedgeSpacing.md) {
                Image(systemName: symbol)
                    .font(.system(size: LedgeControlMetrics.glyphMedium))
                    .foregroundStyle(LedgeColor.primary)
                    .frame(width: LedgeSpacing.xxxl, height: LedgeSpacing.xxxl)
                    .background(LedgeColor.primarySoft, in: Circle())
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: LedgeSpacing.hair) {
                    Text(title)
                        .ledgeType(.bodyEmphasis)
                        .foregroundStyle(LedgeColor.ink)
                        .multilineTextAlignment(.leading)
                    if let subtitle {
                        Text(subtitle)
                            .ledgeType(.footnote)
                            .foregroundStyle(LedgeColor.inkTertiary)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                HStack(spacing: LedgeSpacing.xxs) {
                    Text(value)
                        .ledgeType(.subheadline)
                        .foregroundStyle(LedgeColor.inkSecondary)
                        .lineLimit(1)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: LedgeControlMetrics.glyphSmall, weight: .semibold))
                        .foregroundStyle(LedgeColor.inkTertiary)
                }
                .layoutPriority(1)
            }
            .padding(.horizontal, LedgeSpacing.listInset)
            .padding(.vertical, LedgeSpacing.sm)
            .frame(minHeight: LedgeSize.rowTwoLine)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityValue(value)
        .accessibilityHint("Opens a list of options")
    }
}

// MARK: - Secrets

/// Where the OpenAI key goes.
///
/// Previews must never touch the real keychain — they run in the same simulator
/// as the app — so a preview environment gets a throwaway in-memory store and
/// the shipped app gets `SecretStore.live`.
enum SettingsSecrets {

    @MainActor private static let previewStore: any SecretStoring = InMemorySecretStore()

    @MainActor
    static func store(isPreview: Bool) -> any SecretStoring {
        isPreview ? previewStore : SecretStore.live
    }

    /// Returns a sentence explaining what is wrong with a key, or `nil` when it
    /// looks usable. Deliberately forgiving: we check the shape, not the key.
    static func validationError(for key: String) -> String? {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return "Paste your key first."
        }
        if trimmed.contains(where: { $0.isWhitespace }) {
            return "That has a space in it — keys don't. Try pasting it again."
        }
        if !trimmed.hasPrefix("sk-") {
            return "OpenAI keys start with \"sk-\". Check you copied the whole thing."
        }
        if trimmed.count < 20 {
            return "That looks too short to be a whole key."
        }
        return nil
    }
}

// MARK: - Bundle info

enum SettingsInfo {
    static var versionLine: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "1.0"
        let build = info?["CFBundleVersion"] as? String ?? "1"
        return "Ledge \(version) (\(build))"
    }
}

// MARK: - Share sheet

/// `UIActivityViewController`, for handing exported packages to another app.
struct SettingsShareSheet: UIViewControllerRepresentable {
    var items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

// MARK: - Previews

#Preview("S-19 — settings") {
    RootPreviewHost(env: .makePreview(), phase: .ready, tab: .settings)
}

#Preview("S-19 — offline") {
    RootPreviewHost(env: .makePreview(online: false), phase: .ready, tab: .settings)
}

#Preview("S-19 — accessibility 3") {
    RootPreviewHost(env: .makePreview(), phase: .ready, tab: .settings)
        .environment(\.dynamicTypeSize, .accessibility3)
}
