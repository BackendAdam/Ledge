//
//  SignInView.swift
//  Ledge — Features / Onboarding — S-03
//
//  Sign in with Apple, and — at the same weight, in the same shape, on the same
//  row of the page — "Continue without an account".
//
//  That symmetry is deliberate and it is not generosity. Ledge has no server.
//  Rooms, assessments, reports and fix-it plans are files in the app's own
//  container. An account buys exactly one thing (carrying them to another device
//  later) and costs the user an identifier. Presenting the account as the way in
//  and the local profile as a grudging escape hatch would be a lie about the
//  architecture, so both are 56 pt pills and the copy says plainly what each one
//  is worth.
//

import SwiftUI
#if canImport(AuthenticationServices)
import AuthenticationServices
#endif

struct SignInView: View {

    @Environment(\.ledge) private var ledge
    @Environment(Router.self) private var router
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var isAuthenticating = false
    @State private var errorMessage: String?

    private var appleIsOffered: Bool { ledge.account.isSignInWithAppleAvailable }

    var body: some View {
        ZStack {
            LedgeColor.ink.ignoresSafeArea()

            // Centred when it fits, scrollable when it does not. A top-aligned
            // block on a tall phone leaves a third of the screen empty between
            // the copy and the buttons, which reads as an unfinished screen.
            GeometryReader { geometry in
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        Text("Save your rooms.")
                            .ledgeType(.displayM)
                            .foregroundStyle(LedgeColor.primarySoft)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityAddTraits(.isHeader)

                        Text(bodyCopy)
                            .ledgeType(.body)
                            .foregroundStyle(LedgeColor.inkInverse.opacity(0.76))
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.top, LedgeSpacing.sm)

                        reassurance
                            .padding(.top, LedgeSpacing.xl)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, LedgeSpacing.pageInset)
                    .padding(.vertical, LedgeSpacing.xl)
                    .frame(minHeight: geometry.size.height, alignment: .center)
                }
                .scrollBounceBehavior(.basedOnSize)
            }
            .safeAreaInset(edge: .bottom, spacing: 0) { actions }
        }
    }

    // MARK: Copy

    private var bodyCopy: String {
        appleIsOffered
            ? "An account keeps your scans, your reports and your fix-it plans if you change iPhone. It's the only thing it does — everything else works either way."
            : "Ledge keeps your scans, your reports and your fix-it plans on this iPhone. Nothing here needs an account, and this build doesn't offer one."
    }

    /// Three plain facts, because "we never see your room" is a claim the user
    /// is entitled to see spelled out before they decide.
    private var reassurance: some View {
        VStack(alignment: .leading, spacing: LedgeSpacing.sm) {
            reassuranceRow("iphone", "Your scans stay on this iPhone.")
            reassuranceRow("eye.slash", "We never see the inside of your home.")
            reassuranceRow("checkmark.seal", "Every feature works without an account.")
        }
        .accessibilityElement(children: .combine)
    }

    private func reassuranceRow(_ symbol: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: LedgeSpacing.sm) {
            // Lavender rather than the yuzu accent: Zip spends the lime on one
            // moment per screen, and on this screen that moment is the pair of
            // buttons, not a bullet list.
            Image(systemName: symbol)
                .font(.system(size: LedgeControlMetrics.glyphSmall, weight: .semibold))
                .foregroundStyle(LedgeColor.primarySoft.opacity(0.85))
                .frame(width: LedgeControlMetrics.glyphMedium)
                .accessibilityHidden(true)
            Text(text)
                .ledgeType(.callout)
                .foregroundStyle(LedgeColor.inkInverse.opacity(0.66))
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: Actions

    private var actions: some View {
        VStack(spacing: LedgeSpacing.sm) {
            if let errorMessage {
                inlineError(errorMessage)
            }

            if appleIsOffered {
                appleButton
                if !ledge.network.isOnline && ledge.network.hasResolved {
                    Text("Signing in with Apple needs a connection. Continuing without an account works offline, and gives you everything.")
                        .ledgeType(.footnote)
                        .foregroundStyle(LedgeColor.inkInverse.opacity(0.6))
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            LedgeButton("Continue without an account",
                        variant: .secondary,
                        hint: "Creates a profile that lives only on this iPhone. Nothing is locked.") {
                ledge.account.continueWithoutAccount()
                router.advanceLaunch(with: ledge)
            }
            .disabled(isAuthenticating)
        }
        .padding(.horizontal, LedgeSpacing.pageInset)
        .padding(.top, LedgeSpacing.md)
        .padding(.bottom, LedgeSpacing.ctaBottomInset)
        .background {
            LinearGradient(
                colors: [LedgeColor.ink.opacity(0), LedgeColor.ink],
                startPoint: .top,
                endPoint: .bottom)
            .ignoresSafeArea(edges: .bottom)
            .allowsHitTesting(false)
        }
        .animation(LedgeMotion.resolved(LedgeMotion.reveal, reduceMotion: reduceMotion),
                   value: errorMessage)
        .animation(LedgeMotion.resolved(LedgeMotion.reveal, reduceMotion: reduceMotion),
                   value: appleIsOffered)
    }

    @ViewBuilder
    private var appleButton: some View {
        #if canImport(AuthenticationServices)
        SignInWithAppleButton(.signIn) { request in
            errorMessage = nil
            isAuthenticating = true
            request.requestedScopes = [.fullName, .email]
        } onCompletion: { result in
            handle(result)
        }
        .signInWithAppleButtonStyle(.white)
        .frame(height: LedgeSize.buttonLarge)
        .clipShape(Capsule(style: .continuous))
        // Lyft's disabled treatment, applied to a system control we cannot
        // restyle: the finished button takes one veil, and the spinner sits on
        // top of it, so the row never changes height while Apple's sheet is up.
        .overlay {
            if isAuthenticating {
                ZStack {
                    Capsule(style: .continuous)
                        .fill(LedgeColor.ink.opacity(0.62))
                    ProgressView()
                        .progressViewStyle(.circular)
                        .tint(LedgeColor.inkInverse)
                }
            }
        }
        .allowsHitTesting(!isAuthenticating)
        .accessibilityLabel("Sign in with Apple")
        .accessibilityValue(isAuthenticating ? "In progress" : "")
        #endif
    }

    private func inlineError(_ message: String) -> some View {
        HStack(alignment: .top, spacing: LedgeSpacing.xs) {
            Image(systemName: "exclamationmark.circle.fill")
                .font(.system(size: LedgeControlMetrics.glyphSmall))
                .foregroundStyle(LedgeColor.riskSevereSurface)
                .accessibilityHidden(true)
            Text(message)
                .ledgeType(.footnote)
                .foregroundStyle(LedgeColor.riskSevereSurface)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isStaticText)
    }

    // MARK: Outcome

    #if canImport(AuthenticationServices)
    private func handle(_ result: Result<ASAuthorization, Error>) {
        isAuthenticating = false

        switch result {
        case .success(let authorization):
            guard let credential = authorization.credential as? ASAuthorizationAppleIDCredential else {
                errorMessage = "Couldn't sign in. Try again."
                return
            }
            ledge.account.adopt(AppleCredential(
                userIdentifier: credential.user,
                fullName: Self.formattedName(credential.fullName),
                email: credential.email))
            router.advanceLaunch(with: ledge)

        case .failure(let error):
            switch AppleSignInController.translate(error) {
            case .cancelled:
                // SPEC S-03: a cancellation is a decision, not a failure.
                errorMessage = nil
            case .signInWithAppleUnavailable:
                // A build without the entitlement. Stop offering a button that
                // cannot work, and say so once.
                ledge.account.markSignInWithAppleUnavailable()
                errorMessage = "Sign in with Apple isn't available in this build. Carry on without an account — nothing is missing."
            case .authorizationFailed:
                errorMessage = "Couldn't sign in. Try again."
            }
        }
    }

    private static func formattedName(_ components: PersonNameComponents?) -> String? {
        guard let components else { return nil }
        let formatter = PersonNameComponentsFormatter()
        formatter.style = .default
        let formatted = formatter.string(from: components).trimmingCharacters(in: .whitespaces)
        return formatted.isEmpty ? nil : formatted
    }
    #endif
}

// MARK: - Previews

#Preview("S-03 idle") {
    SignInView()
        .environment(\.ledge, .makePreview(signedIn: false, seedsFixtures: false))
        .environment(Router())
}

#Preview("S-03 offline") {
    SignInView()
        .environment(\.ledge, .makePreview(online: false, signedIn: false, seedsFixtures: false))
        .environment(Router())
}

#Preview("S-03 large text") {
    SignInView()
        .environment(\.ledge, .makePreview(signedIn: false, seedsFixtures: false))
        .environment(Router())
        .environment(\.dynamicTypeSize, .accessibility2)
}
