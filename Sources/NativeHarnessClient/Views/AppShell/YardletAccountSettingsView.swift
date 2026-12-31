import AppKit
import SwiftUI
import YardletRemote

struct YardletAccountSettingsView: View {
    let service: RemoteControlService
    @State private var copiedLink: URL?

    var body: some View {
        HStack(spacing: ParitySpace.s12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(L10n.string("Account")).font(SettingsMetrics.titleFont)
                Text(detail)
                    .font(SettingsMetrics.detailFont)
                    .foregroundStyle(service.accountError == nil ? ParityTheme.text2 : Color.warningTint)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                if let url = service.browserSignInURL {
                    HStack(spacing: ParitySpace.s8) {
                        Button(L10n.string("Copy link")) { copy(url) }
                            .controlSize(.small)
                        if copiedLink == url {
                            Text(L10n.string("Copied"))
                                .font(SettingsMetrics.detailFont)
                                .foregroundStyle(.secondaryText)
                        }
                    }
                    .padding(.top, ParitySpace.s4)
                }
                if let error = service.accountError {
                    SendProblemReportLink(surface: .settings, failure: .init(
                        kind: "yardletSignIn", code: service.accountErrorCode), message: error)
                }
                if service.account != nil, service.isEnabled {
                    Text(L10n.string("Macs signed in to this account can connect to this Mac."))
                        .font(SettingsMetrics.detailFont)
                        .foregroundStyle(.secondaryText)
                }
                if !service.isEnabled {
                    Text(L10n.string("Turn on remote connections to connect to this Mac from another device."))
                        .font(SettingsMetrics.detailFont)
                        .foregroundStyle(.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 8)
            accessory
        }
        .padding(.vertical, SettingsMetrics.rowVerticalPadding)
        .accessibilityElement(children: .contain)
        .padding(.horizontal, SettingsMetrics.groupHorizontalPadding)
        .parityCard()
        .task { await service.refreshAccountPage() }
    }

    private func copy(_ url: URL) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(url.absoluteString, forType: .string)
        copiedLink = url
        Task {
            try? await Task.sleep(for: .seconds(2))
            if copiedLink == url { copiedLink = nil }
        }
    }

    @ViewBuilder
    private var accessory: some View {
        if service.account != nil {
            Button(L10n.string("Sign out")) { Task { await service.signOut() } }
                .controlSize(.small)
        } else if !service.accountProviders.isEmpty {
            HStack(spacing: 6) {
                ForEach(service.accountProviders, id: \.self) { provider in
                    Button(L10n.format("Sign in with %@", Self.providerName(provider))) {
                        Task { await service.signIn(with: provider) }
                    }
                    .controlSize(.small)
                    .disabled(service.isSigningIn)
                }
            }
        } else if service.accountProvidersRead == nil {
            ProgressView().controlSize(.small)
        }
    }

    private var detail: String {
        if let error = service.accountError { return error }
        if let account = service.account { return Self.name(of: account) }
        if service.awaitsBrowserSignIn { return L10n.string("Finish signing in in your browser.") }
        switch service.accountProvidersRead {
        case false?: return L10n.string("Can't reach the Yardlet server")
        case true? where service.accountProviders.isEmpty:
            return L10n.string("This Yardlet server doesn't offer sign-in.")
        default: return L10n.string("Find your Macs and connect from another device.")
        }
    }

    static func summary(_ service: RemoteControlService) -> String {
        service.account.map(name(of:)) ?? L10n.string("Not signed in")
    }

    static func name(of account: RemoteAccountClient.Account) -> String {
        [providerName(account.provider), account.name].compactMap { $0 }.joined(separator: " · ")
    }

    static func providerName(_ provider: String) -> String {
        switch provider {
        case "github": "GitHub"
        case "google": "Google"
        default: provider
        }
    }
}
