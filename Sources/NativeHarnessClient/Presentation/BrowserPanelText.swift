import Foundation

enum BrowserTabTitle {
    static func make(pageTitle: String, address: String?) -> String {
        let trimmed = pageTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty, trimmed != "about:blank" { return trimmed }
        if let address, address != "about:blank", !address.isEmpty {
            return URL(string: address)?.host() ?? address
        }
        return L10n.string("New tab")
    }
}

enum BrowserTabAddress {
    static func copiable(_ address: String?) -> String? {
        guard let address, !address.isEmpty, !address.hasPrefix("about:blank"), URL(string: address) != nil else { return nil }
        return address
    }

    static func external(_ address: String?) -> URL? {
        guard let address, let url = URL(string: address), ["http", "https"].contains(url.scheme?.lowercased() ?? "") else {
            return nil
        }
        return url
    }

    static func short(_ address: String) -> String {
        guard let url = URL(string: address), ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
              let host = url.host(), !host.isEmpty else { return address }
        return host
    }

    static func isBlank(_ address: String?) -> Bool {
        guard let address, !address.isEmpty else { return true }
        return address == "about:blank"
    }
}

enum BrowserPanelText {
    static func agentCue(_ action: BrowserAgentCue.Action) -> String {
        switch action {
        case .click: L10n.string("Clicking…")
        case .type: L10n.string("Typing…")
        case .key: L10n.string("Pressing a key…")
        case .scroll: L10n.string("Scrolling…")
        case .navigate: L10n.string("Opening a page…")
        case .select: L10n.string("Choosing an option…")
        case .upload: L10n.string("Choosing a file…")
        case .fill: L10n.string("Filling in…")
        }
    }

    static func state(isUnresponsive: Bool, isCrashed: Bool = false, hasError: Bool, isLoading: Bool, hasTab: Bool) -> String? {
        if isUnresponsive { return L10n.string("Not responding") }
        if isCrashed { return L10n.string("Crashed") }
        if hasError { return L10n.string("Unavailable") }
        if isLoading { return L10n.string("Loading") }
        return hasTab ? L10n.string("Ready") : nil
    }

    static let statusTextLength = 2048

    static func status(_ text: String?, carriesFilledValue: (String) -> Bool) -> String? {
        guard let text, !text.isEmpty, !carriesFilledValue(text) else { return nil }
        return String(text.prefix(statusTextLength))
    }

    static var filledValueBlocked: String {
        L10n.string("The page tried to put the filled password in its address. Yardlet stopped it, so the page did not move.")
    }

    static func message(for failure: BrowserTabOpenFailure) -> String {
        failure.limit != nil
            ? L10n.string("The browser has too many tabs open. Close a tab in this or another task, then try again.")
            : L10n.format("This tab could not open: %@", failure.message)
    }

    static func message(for error: any Error) -> String {
        switch error as? BrowserURLPolicy.AddressError {
        case .blockedScheme(let scheme):
            L10n.format("Blocked %@: only http, https, file, about and data addresses open here.", scheme + ":")
        case .empty, .invalid, .none:
            L10n.string("Enter a valid address.")
        }
    }

    static func isCertificateError(_ code: Int) -> Bool {
        (code <= -200 && code > -220) || code == -150
    }

    static func dialogTitle(_ dialog: BrowserJavaScriptDialog) -> String {
        if dialog.kind == .beforeUnload {
            return dialog.isReload ? L10n.string("Reload site?") : L10n.string("Leave site?")
        }
        let host = URL(string: dialog.origin)?.host() ?? ""
        return host.isEmpty ? L10n.string("This page says") : L10n.format("%@ says", host)
    }

    static func dialogMessage(_ dialog: BrowserJavaScriptDialog) -> String {
        dialog.kind == .beforeUnload ? L10n.string("Changes you made may not be saved.") : dialog.message
    }

    static func dialogAccept(_ dialog: BrowserJavaScriptDialog) -> String {
        switch dialog.kind {
        case .beforeUnload: dialog.isReload ? L10n.string("Reload") : L10n.string("Leave")
        case .alert, .confirm, .prompt: L10n.string("OK")
        }
    }

    static func externalApp(_ question: BrowserExternalAppQuestion) -> (title: String, message: String, alwaysAllow: String) {
        let site = URL(string: question.origin).map { url in
            (url.scheme == "https" ? "" : (url.scheme ?? "") + "://") + (url.host() ?? question.origin) + (url.port.map { ":\($0)" } ?? "")
        } ?? question.origin
        return (L10n.format("Open %@?", question.app),
                question.origin.isEmpty ? L10n.string("A website wants to open this application.")
                    : L10n.format("%@ wants to open this application.", question.origin),
                L10n.format("Always allow %@ to open links of this type in the associated app", site))
    }

    static func download(_ download: BrowserDownload) -> String {
        switch download.state {
        case .started, .inProgress:
            guard download.totalBytes > 0 else {
                return ByteCountFormatter.string(fromByteCount: download.receivedBytes, countStyle: .file)
            }
            return L10n.format("%@ of %@", ByteCountFormatter.string(fromByteCount: download.receivedBytes, countStyle: .file),
                               ByteCountFormatter.string(fromByteCount: download.totalBytes, countStyle: .file))
        case .completed: return L10n.string("Saved to Downloads")
        case .cancelled: return L10n.string("Cancelled")
        case .interrupted: return L10n.string("Download failed")
        }
    }

    static func question(_ prompt: BrowserPermissionPrompt, host: String? = nil) -> String {
        var names: [String: String] = [
            "notifications": "Show notifications", "geolocation": "Know your location",
            "clipboard": "See text and images copied to the clipboard", "multipleDownloads": "Download multiple files",
            "storageAccess": "Use cookies and site data from another site",
            "topLevelStorageAccess": "Use cookies and site data from another site",
            "localFonts": "Use the fonts on this Mac", "windowManagement": "Manage windows on all your displays",
            "localNetworkAccess": "Connect to devices on your local network",
            "localNetwork": "Connect to devices on your local network",
            "loopbackNetwork": "Connect to apps on this Mac", "fileSystemAccess": "Edit files on this Mac",
            "camera": "Use your camera", "microphone": "Use your microphone",
            "midiSysex": "Control and reprogram your MIDI devices", "idleDetection": "Know when you're using this Mac"
        ]
#if os(Windows)
        names.merge([
            "localFonts": "Use the fonts on this PC", "loopbackNetwork": "Connect to apps on this PC",
            "fileSystemAccess": "Edit files on this PC", "idleDetection": "Know when you're using this PC"
        ]) { $1 }
#endif
        if host != nil {
            names.merge([
                "localFonts": "Use its fonts", "loopbackNetwork": "Connect to apps running on it",
                "fileSystemAccess": "Edit its files", "idleDetection": "Know when it is in use"
            ]) { $1 }
        }
        var seen = Set<String>()
        let wants = prompt.permissions.map { names[$0].map(L10n.string) ?? $0 }.filter { seen.insert($0).inserted }
        let origin = URL(string: prompt.origin).map { url in
            (url.host() ?? prompt.origin) + (url.port.map { ":\($0)" } ?? "")
        } ?? prompt.origin
        guard let host else { return L10n.format("%@ wants to: %@", origin, wants.joined(separator: ", ")) }
        return L10n.format("On %1$@, %2$@ wants to: %3$@", host, origin, wants.joined(separator: ", "))
    }
}
