import Foundation

struct CodexTurnErrorPresentation: Equatable, Sendable {
    enum Category: Equatable, Sendable {
        case usageLimit
        case contextWindow
        case serverOverloaded
    }

    let message: String
    let category: Category?

    init?(_ error: JSONValue?) {
        guard let error, error != .null else { return nil }
        let message = TranscriptRecoveryProjection.unwrappedErrorMessage(
            error.stringValue ?? error["message"]?.stringValue ?? ""
        )
        let category: Category? = switch error["codexErrorInfo"]?.stringValue {
        case "usageLimitExceeded": .usageLimit
        case "contextWindowExceeded": .contextWindow
        case "serverOverloaded": .serverOverloaded
        default: nil
        }
        guard !message.isEmpty || category != nil else { return nil }
        self.message = message
        self.category = category
    }

    var headline: String? {
        switch category {
        case .usageLimit: L10n.string("You've hit your usage limit.")
        case .contextWindow: L10n.string("This conversation exceeds the model's context window.")
        case .serverOverloaded: L10n.string("Server is busy.")
        case nil: nil
        }
    }

    var text: String {
        guard let headline else { return message }
        if message.isEmpty { return headline }
        let lead = headline.trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased()
        return message.lowercased().hasPrefix(lead) ? message : "\(headline)\n\(message)"
    }

    static let connectionErrorInfos: Set<String> = [
        "httpConnectionFailed", "responseStreamConnectionFailed", "responseStreamDisconnected",
        "responseTooManyFailedAttempts",
    ]

    static func isConnectionCut(_ error: JSONValue?) -> Bool {
        guard let info = error?["codexErrorInfo"] else { return false }
        if let name = info.stringValue { return connectionErrorInfos.contains(name) }
        guard let variant = info.objectValue, variant.count == 1, let (name, details) = variant.first,
              connectionErrorInfos.contains(name) else { return false }
        return details["httpStatusCode"] == nil || details["httpStatusCode"] == .null
    }

    static func notificationError(_ params: JSONValue?) -> JSONValue? {
        guard let params else { return nil }
        return params["error"] ?? (params["message"] == nil ? nil : params)
    }

    static func reconnectStatus(_ error: JSONValue?) -> String? {
        guard let error, error != .null else { return nil }
        let message = (error.stringValue ?? error["message"]?.stringValue ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let progress = reconnectProgress(message).map { "\($0.attempt)/\($0.maxAttempts)" }
        if error["codexErrorInfo"]?.stringValue == "serverOverloaded" {
            return progress.map { L10n.format("Server is busy, reconnecting %@", $0) }
                ?? L10n.string("Server is busy, reconnecting")
        }
        if let progress { return L10n.format("Reconnecting %@", progress) }
        return message.isEmpty ? L10n.string("Reconnecting") : message
    }

    static func reconnectProgress(_ message: String) -> (attempt: Int, maxAttempts: Int)? {
        let pattern = /^Reconnecting(?:\.\.\.)?\s+(\d+)\/(\d+)$/
        guard let match = message.trimmingCharacters(in: .whitespacesAndNewlines).wholeMatch(of: pattern),
              let attempt = Int(match.1), let maxAttempts = Int(match.2) else { return nil }
        return (attempt, maxAttempts)
    }
}
