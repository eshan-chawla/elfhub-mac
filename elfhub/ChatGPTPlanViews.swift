//
//  ChatGPTPlanViews.swift
//  elfhub
//
//  "ChatGPT plan": one of the options in the language model's "Add a model"
//  grid (onboarding's Models step and Settings › Models). Its editor signs in
//  with ChatGPT, picks the model, shows that requests use the plan with a
//  Manage usage link, and points to the fallback list for when the plan
//  can't answer. `finishesChatGPTPlanSignIn` finishes a sign-in even when the
//  editor was closed meanwhile, and shows the one-time "You're using your
//  ChatGPT plan" confirmation.
//
//  Wording follows OpenAI's Sign in with ChatGPT UI guidelines: the button
//  says "Continue with ChatGPT", and "Manage usage" opens ChatGPT's usage
//  settings.
//

import AppKit
import SwiftUI

struct ChatGPTPlanEditor: View {
    @ObservedObject var chatGPTPlanAccount: ChatGPTPlanAccount
    @ObservedObject var providerConfigurationStore: ProviderConfigurationStore

    @State private var availableModels: [ChatGPTPlanModel] = []
    @State private var modelListProblemMessage: String?
    @State private var isLoadingModels = false
    @State private var isSigningOut = false

    /// The one ChatGPT plan configuration, once a model has been picked.
    private var chatGPTPlanConfiguration: ProviderConfiguration? {
        providerConfigurationStore.configurations.first(where: { $0.kind == .chatGPTPlan })
    }

    /// True while the ChatGPT plan is the model elfhub answers with.
    private var isPlanTheActiveModel: Bool {
        guard let chatGPTPlanConfiguration else { return false }
        return providerConfigurationStore.activeConfigurationID == chatGPTPlanConfiguration.id
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            switch chatGPTPlanAccount.signInStatus {
            case .signedOut:
                signedOutContent(signInExpired: false)
            case .needsSignInAgain:
                signedOutContent(signInExpired: true)
            case .signingIn:
                signingInContent
            case let .signedIn(email, canUsePlan):
                if canUsePlan {
                    signedInContent(email: email)
                } else {
                    planUseNotAllowedContent(email: email)
                }
            }

            if let lastProblemMessage = chatGPTPlanAccount.lastProblemMessage {
                problemText(lastProblemMessage)
            }
        }
        .task(id: chatGPTPlanAccount.canUsePlan) {
            if chatGPTPlanAccount.canUsePlan {
                await loadModels()
            } else {
                availableModels = []
            }
        }
    }

    // MARK: - States

    private func signedOutContent(signInExpired: Bool) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(signInExpired
                 ? String(
                     localized: "Your ChatGPT sign-in has expired. Continue with ChatGPT to keep using your plan.",
                     comment: "ChatGPT plan card: signed out because the sign-in expired."
                 )
                 : String(
                     localized: "Answer with OpenAI models included in your ChatGPT plan, instead of an API key. How your Elf hears and its voice are set separately.",
                     comment: "ChatGPT plan card: explanation while signed out."
                 ))
                .font(DS.Typography.interface(size: 11))
                .foregroundColor(DS.Colors.textTertiary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 12) {
                ContinueWithChatGPTButton { chatGPTPlanAccount.startSignIn() }
                if chatGPTPlanAccount.hasSavedRegistration {
                    linkButton(
                        String(
                            localized: "Use a different ChatGPT account",
                            comment: "ChatGPT plan card: link to sign in with another account."
                        ),
                        help: String(
                            localized: "Signs in with another ChatGPT account or workspace",
                            comment: "ChatGPT plan card: tooltip of the different-account link."
                        )
                    ) {
                        chatGPTPlanAccount.startSignIn(asDifferentAccount: true)
                    }
                }
            }
        }
    }

    private var signingInContent: some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text("Finish signing in in your browser…")
                .font(DS.Typography.interface(size: 12))
                .foregroundColor(DS.Colors.textSecondary)
            Spacer()
            Button("Cancel") { chatGPTPlanAccount.cancelSignIn() }
                .pointerCursor()
        }
    }

    private func planUseNotAllowedContent(email: String?) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(email.map {
                String(
                    localized: "Signed in as \($0), but we weren't allowed to use your ChatGPT plan. Continue with ChatGPT again and allow it, or add another model.",
                    comment: "ChatGPT plan card: signed in (with the account's email) but plan use was refused."
                )
            } ?? String(
                localized: "Signed in, but we weren't allowed to use your ChatGPT plan. Continue with ChatGPT again and allow it, or add another model.",
                comment: "ChatGPT plan card: signed in but plan use was refused."
            ))
                .font(DS.Typography.interface(size: 11))
                .foregroundColor(DS.Colors.textTertiary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 12) {
                ContinueWithChatGPTButton { chatGPTPlanAccount.startSignIn(requestingPlanConsent: true) }
                signOutButton
            }
            linkButton(
                String(localized: "Use a different ChatGPT account", comment: "ChatGPT plan card: link to sign in with another account."),
                help: String(
                    localized: "Signs in with another ChatGPT account or workspace",
                    comment: "ChatGPT plan card: tooltip of the different-account link."
                )
            ) {
                chatGPTPlanAccount.startSignIn(asDifferentAccount: true)
            }
        }
    }

    private func signedInContent(email: String?) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Text(email.map { String(localized: "Signed in as \($0)", comment: "ChatGPT plan card: the signed-in account's email.") }
                     ?? String(localized: "Signed in", comment: "ChatGPT plan card: signed in, no email known."))
                    .font(DS.Typography.interface(size: 12))
                    .foregroundColor(DS.Colors.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(Text(email.map { String(localized: "Signed in as \($0)", comment: "ChatGPT plan card: the signed-in account's email.") } ?? String(localized: "Signed in", comment: "ChatGPT plan card: signed in, no email known.")))
                Spacer()
                signOutButton
            }

            // Only says "Using" while the plan answers; signed in but with
            // another model active, it's just ready.
            HStack(spacing: 6) {
                Image(systemName: isPlanTheActiveModel ? "checkmark.seal.fill" : "checkmark.seal")
                    .foregroundColor(isPlanTheActiveModel ? DS.Colors.success : DS.Colors.textTertiary)
                Text(isPlanTheActiveModel
                     ? String(localized: "Using ChatGPT plan", comment: "ChatGPT plan card: the plan is the active model.")
                     : String(localized: "ChatGPT plan ready — not in use", comment: "ChatGPT plan card: signed in, another model active."))
                    .font(DS.Typography.interface(size: 12, weight: .medium))
                    .foregroundColor(isPlanTheActiveModel ? DS.Colors.textPrimary : DS.Colors.textSecondary)
                Spacer()
                linkButton(
                    String(localized: "Manage usage", comment: "ChatGPT plan card: link to ChatGPT's usage settings."),
                    help: String(
                        localized: "Opens ChatGPT's usage settings in your browser",
                        comment: "ChatGPT plan card: tooltip of the Manage usage link."
                    )
                ) {
                    NSWorkspace.shared.open(ChatGPTPlanOAuthConstants.manageUsageURL)
                }
            }

            if let chatGPTPlanConfiguration,
               let planCooldown = providerConfigurationStore.activeCooldown(for: chatGPTPlanConfiguration),
               planCooldown.reason.kind == .chatGPTPlanLimit {
                usageLimitNotice(planCooldown: planCooldown, chatGPTPlanConfiguration: chatGPTPlanConfiguration)
            }

            modelPicker

            if let chatGPTPlanConfiguration {
                Toggle(isOn: Binding(
                    get: { chatGPTPlanConfiguration.supportsVision },
                    set: { supportsVision in
                        var updatedConfiguration = chatGPTPlanConfiguration
                        updatedConfiguration.supportsVision = supportsVision
                        providerConfigurationStore.upsert(updatedConfiguration)
                    }
                )) {
                    Text("Sees your screen")
                        .font(DS.Typography.interface(size: 12, weight: .medium))
                        .foregroundColor(DS.Colors.textSecondary)
                }
                .tint(DS.Colors.controlTint)
                .pointerCursor()

                fallbackListPointer

                // Secondary, not blue: while another model is in use, the
                // blue on this page belongs to that model.
                if !isPlanTheActiveModel {
                    Button("Use ChatGPT plan") {
                        providerConfigurationStore.setActiveConfiguration(id: chatGPTPlanConfiguration.id)
                    }
                    .dsSecondaryButtonStyle(size: .small)
                    .help("Makes the ChatGPT plan the model elfhub answers with")
                }
            }
        }
    }

    // MARK: - Pieces

    /// While the plan's usage limit or ineligibility cools it down for the hour, and which model answers meanwhile.
    private func usageLimitNotice(planCooldown: LanguageModelCooldown, chatGPTPlanConfiguration: ProviderConfiguration) -> some View {
        let planSelection = providerConfigurationStore.selection(primary: chatGPTPlanConfiguration, requirement: .answersTurn)
        let answeringInsteadConfiguration = planSelection.isOnFallback ? planSelection.answering : nil
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill")
                Text(planCooldown.reason == .chatGPTPlanUnavailable(.notEligible)
                     ? String(
                         localized: "Your ChatGPT plan can't be used here",
                         comment: "ChatGPT plan card: notice title, plan not eligible."
                     )
                     : String(localized: "Usage limit reached", comment: "ChatGPT plan card: notice title, plan's usage limit reached."))
                    .font(DS.Typography.interface(size: 12, weight: .semibold))
            }
            .foregroundColor(DS.Colors.warning)
            Text(answeringInsteadConfiguration.map {
                String(
                    localized: "elfhub is answering with \($0.displayName) for now and will try your ChatGPT plan again in about an hour.",
                    comment: "ChatGPT plan card: which fallback model answers while the plan cools down."
                )
            } ?? String(
                localized: "Add a fallback under Language model to keep answering meanwhile.",
                comment: "ChatGPT plan card: no fallback model while the plan cools down."
            ))
                .font(DS.Typography.interface(size: 11))
                .foregroundColor(DS.Colors.textTertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: DS.CornerRadius.small).fill(DS.Colors.warning.opacity(0.1)))
    }

    @ViewBuilder
    private var modelPicker: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Model")
                .font(DS.Typography.interface(size: 10, weight: .semibold))
                .foregroundColor(DS.Colors.textTertiary)
            if isLoadingModels && availableModels.isEmpty {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("Loading your models…")
                        .font(DS.Typography.interface(size: 11))
                        .foregroundColor(DS.Colors.textTertiary)
                }
            } else if availableModels.isEmpty {
                HStack(spacing: 8) {
                    Text(modelListProblemMessage
                         ?? String(
                             localized: "No models listed for this account.",
                             comment: "ChatGPT plan card: the account lists no models."
                         ))
                        .font(DS.Typography.interface(size: 11))
                        .foregroundColor(DS.Colors.textTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Try again") { Task { await loadModels() } }
                        .pointerCursor()
                }
            } else {
                Picker("", selection: Binding(
                    get: { chatGPTPlanConfiguration?.model ?? "" },
                    set: { selectedModelSlug in useModel(slug: selectedModelSlug) }
                )) {
                    if chatGPTPlanConfiguration == nil {
                        Text("Pick a model").tag("")
                    }
                    ForEach(availableModels) { availableModel in
                        Text(availableModel.displayName).tag(availableModel.slug)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .pointerCursor()
            }
        }
    }

    /// The plan's fallbacks are the list every model shares, set under Language model.
    private var fallbackListPointer: some View {
        Text("When the plan can't answer, elfhub uses your fallbacks under Language model.")
            .font(DS.Typography.interface(size: 11))
            .foregroundColor(DS.Colors.textTertiary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var signOutButton: some View {
        Button(isSigningOut
               ? String(localized: "Signing out…", comment: "ChatGPT plan card: sign-out button while signing out.")
               : String(localized: "Sign out", comment: "ChatGPT plan card: sign-out button.")) {
            isSigningOut = true
            Task {
                await chatGPTPlanAccount.signOut()
                isSigningOut = false
            }
        }
        .disabled(isSigningOut)
        .pointerCursor(isEnabled: !isSigningOut)
    }

    private func linkButton(_ title: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 3) {
                Text(title)
                Image(systemName: "arrow.up.right")
                    .font(DS.Typography.interface(size: 10, weight: .semibold))
            }
            .font(DS.Typography.interface(size: 11, weight: .medium))
            .foregroundColor(DS.Colors.accentText)
        }
        .buttonStyle(.plain)
        .help(help)
        .pointerCursor()
    }

    private func problemText(_ message: String) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: "exclamationmark.circle")
            Text(message)
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(DS.Typography.interface(size: 11))
        .foregroundColor(DS.Colors.warning)
    }

    // MARK: - Actions

    private func loadModels() async {
        isLoadingModels = true
        modelListProblemMessage = nil
        do {
            availableModels = try await chatGPTPlanAccount.listModels()
        } catch {
            modelListProblemMessage = String(
                localized: "Couldn't list your models: \(String(error.localizedDescription.prefix(120)))",
                comment: "ChatGPT plan card: the model list failed to load, with the error."
            )
        }
        isLoadingModels = false
    }

    private func useModel(slug selectedModelSlug: String) {
        guard !selectedModelSlug.isEmpty else { return }
        if var existingConfiguration = chatGPTPlanConfiguration {
            existingConfiguration.model = selectedModelSlug
            providerConfigurationStore.upsert(existingConfiguration)
        } else {
            let newConfiguration = ProviderConfiguration.chatGPTPlan(model: selectedModelSlug)
            providerConfigurationStore.upsert(newConfiguration)
            providerConfigurationStore.setActiveConfiguration(id: newConfiguration.id)
        }
    }
}

// MARK: - Finishing a sign-in

/// Finishes a ChatGPT sign-in wherever the language model layer is shown,
/// whether or not the plan's editor is still open: right after a sign-in
/// (only then) it picks the account's first model and makes the plan the
/// model in use, so onboarding can go straight on, and it shows the one-time
/// welcome. Opening Settings later never re-creates a removed ChatGPT model
/// or changes which model is in use.
private struct ChatGPTPlanSignInFinisher: ViewModifier {
    @ObservedObject var chatGPTPlanAccount: ChatGPTPlanAccount
    @ObservedObject var providerConfigurationStore: ProviderConfigurationStore

    func body(content: Content) -> some View {
        content
            .task(id: chatGPTPlanAccount.canUsePlan) {
                guard chatGPTPlanAccount.canUsePlan,
                      chatGPTPlanAccount.consumeNewlyCompletedSignIn(),
                      !providerConfigurationStore.configurations.contains(where: { $0.kind == .chatGPTPlan }),
                      let firstModel = try? await chatGPTPlanAccount.listModels().first else { return }
                let newConfiguration = ProviderConfiguration.chatGPTPlan(model: firstModel.slug)
                providerConfigurationStore.upsert(newConfiguration)
                providerConfigurationStore.setActiveConfiguration(id: newConfiguration.id)
            }
            .sheet(isPresented: Binding(
                get: { chatGPTPlanAccount.shouldShowPlanWelcome },
                set: { isPresented in if !isPresented { chatGPTPlanAccount.dismissPlanWelcome() } }
            )) {
                ChatGPTPlanWelcomeSheet(onDismiss: chatGPTPlanAccount.dismissPlanWelcome)
            }
    }
}

extension View {
    func finishesChatGPTPlanSignIn(providerConfigurationStore: ProviderConfigurationStore) -> some View {
        modifier(ChatGPTPlanSignInFinisher(
            chatGPTPlanAccount: ChatGPTPlanAccount.shared,
            providerConfigurationStore: providerConfigurationStore
        ))
    }
}

// MARK: - Continue with ChatGPT

/// OpenAI's sign-in button: black, "Continue with ChatGPT", with the ChatGPT
/// logo when the approved artwork is in the asset catalog (`ChatGPTLogo`).
struct ContinueWithChatGPTButton: View {
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if let chatGPTLogo = NSImage(named: "ChatGPTLogo") {
                    Image(nsImage: chatGPTLogo)
                        .resizable()
                        .renderingMode(.template)
                        .frame(width: 16, height: 16)
                }
                Text("Continue with ChatGPT")
                    .font(DS.Typography.interface(size: 13, weight: .semibold))
            }
            .foregroundColor(.white)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: DS.CornerRadius.control, style: .continuous)
                    .fill(Color.black.opacity(isHovered ? 0.8 : 1))
            )
            .overlay(
                RoundedRectangle(cornerRadius: DS.CornerRadius.control, style: .continuous)
                    .stroke(Color.white.opacity(0.2), lineWidth: 0.5)
            )
        }
        .buttonStyle(.plain)
        .help("Opens ChatGPT's sign-in in your browser")
        .onHover { isHovered = $0 }
        .pointerCursor()
    }
}

// MARK: - First sign-in confirmation

struct ChatGPTPlanWelcomeSheet: View {
    let onDismiss: () -> Void

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "checkmark.seal.fill")
                .font(DS.Typography.icon(.hero))
                .foregroundColor(DS.Colors.success)
            Text("You're using your ChatGPT plan")
                .font(DS.Typography.interface(size: 18, weight: .semibold))
                .foregroundColor(DS.Colors.textPrimary)
            Text("elfhub's answers now use your ChatGPT plan instead of an API key. You can review and limit what elfhub uses in ChatGPT's settings, under Usage.")
                .font(DS.Typography.interface(size: 12))
                .foregroundColor(DS.Colors.textSecondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                Button("Manage usage") { NSWorkspace.shared.open(ChatGPTPlanOAuthConstants.manageUsageURL) }
                    .pointerCursor()
                Button("Got it", action: onDismiss)
                    .keyboardShortcut(.defaultAction)
                    .pointerCursor()
            }
        }
        .padding(24)
        .frame(width: 360)
        .background(DS.Colors.background)
    }
}
