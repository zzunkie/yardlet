import Foundation

enum TranscriptRecoveryProjection {
    static func errorCardTitle(_ title: String?, message: String, harness: HarnessKind) -> String {
        if ProviderSignIn.needsSubscriptionPayment(message, harness: harness) { return AccountAuthState.paymentRequired.displayName }
        if let title { return title }
        if ProviderSignIn.asksToSignIn(message) { return L10n.format("%@ isn't signed in", harness.displayName) }
        switch ProviderHTTPStatus.serverError(in: message) {
        case "529": return L10n.format("%@ is temporarily overloaded", harness.displayName)
        case .some: return L10n.format("%@ server error", harness.displayName)
        case nil: return L10n.format("%@ could not complete the request", harness.displayName)
        }
    }

    static func offersRetry(_ content: TranscriptEntryContent, harness: HarnessKind) -> Bool {
        guard case let .error(message, _, _) = content else { return false }
        return ProviderSignIn.needsSubscriptionPayment(message, harness: harness) || !ProviderSignIn.asksToSignIn(message)
    }

    static func errorCardSummary(_ message: String, harness: HarnessKind) -> String {
        if ProviderSignIn.needsSubscriptionPayment(message, harness: harness) {
            return L10n.string("After paying or renewing your subscription, you can retry this request.")
        }
        if ProviderSignIn.asksToSignIn(message) { return ProviderSignIn.nextStep }
        switch ProviderHTTPStatus.serverError(in: message) {
        case "529": return L10n.format("%@ returned an overloaded error (HTTP 529). Try again in a moment.", harness.displayName)
        case let code?: return L10n.format("%@ returned a server error (HTTP %@). Try again in a moment.", harness.displayName, code)
        case nil: return errorSummary(message)
        }
    }

    static func errorSummary(_ message: String) -> String {
        if ProviderSignIn.asksToSignIn(message) { return ProviderSignIn.prompt }
        let value = try? JSONDecoder().decode(JSONValue.self, from: Data(message.utf8))
        let source = (value?["message"]?.stringValue ?? value?["error"]?["message"]?.stringValue)
            .map(unwrappedErrorMessage) ?? message
        let firstLine = source.split(whereSeparator: \.isNewline)
            .first { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            .map(String.init) ?? source
        return firstLine.count > 300 ? String(firstLine.prefix(300)) + "…" : firstLine
    }

    static func unwrappedErrorMessage(_ message: String) -> String {
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("{"),
              let value = try? JSONDecoder().decode(JSONValue.self, from: Data(trimmed.utf8)),
              let inner = value["error"]?["message"]?.stringValue ?? value["message"]?.stringValue,
              !inner.isEmpty else { return trimmed }
        return inner
    }

    static func codexErrorDetails(_ value: JSONValue?) -> String? {
        guard let value, value != .null else { return nil }
        if case let .string(message) = value {
            return message.isEmpty ? nil : message
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(value) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static let longestEnd: TimeInterval = 10

    static func unansweredRequest(in entries: [TranscriptEntry], harness: HarnessKind,
                                  now: Date = Date()) -> TranscriptEntry.ID? {
        guard let transport = HarnessCatalog.descriptor(for: harness)?.transport, [.acp, .piRPC].contains(transport),
              let asked = entries.lastIndex(where: { if case .user = $0.content { true } else { false } }),
              entries[asked].origin == nil, entries[asked].joinsRunningTurn != true,
              asked + 1 < entries.count, let last = entries.last,
              now.timeIntervalSince(last.createdAt) < longestEnd,
              entries[(asked + 1)...].allSatisfy({ if case .error = $0.content { true } else { false } })
        else { return nil }
        return entries[asked].id
    }

    static func editableRequest(
        for errorID: UUID,
        entries: [TranscriptEntry],
        status: SessionStatus
    ) -> String? {
        guard status == .ready || status == .failed,
              let errorIndex = entries.firstIndex(where: { $0.id == errorID }),
              case .error = entries[errorIndex].content,
              !entries.suffix(from: errorIndex + 1).contains(where: { entry in
                  switch entry.content {
                  case .user, .assistant, .error, .usageLimit: true
                  case .activity(_, .running), .permission(_, .pending): true
                  default: false
                  }
              }),
              let request = entries[..<errorIndex].last(where: {
                  if case .user = $0.content { return true }
                  return false
              }), case let .user(text, _) = request.content,
              request.origin == nil,
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              ClaudeBashMessage.parse(text) == nil
        else { return nil }
        return text
    }
}
