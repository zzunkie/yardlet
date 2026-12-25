import Foundation

@MainActor
final class WebPageMessages {
    static let longestReadAtOnce = 64_000
    private var held: [BrowserDevToolsMessage] = []
    private var isReading = false
    private let deliver: @MainActor (BrowserDevToolsMessage) -> Void

    init(deliver: @escaping @MainActor (BrowserDevToolsMessage) -> Void) {
        self.deliver = deliver
    }

    func add(_ text: String) {
        guard isReading || text.utf8.count > Self.longestReadAtOnce else { return deliver(.text(text)) }
        held.append(.text(text))
        guard !isReading else { return }
        isReading = true
        Task { await self.readHeld() }
    }

    func forget() {
        held = []
    }

    private func readHeld() async {
        while !held.isEmpty {
            let messages = held
            held = []
            let read = await Task.detached(priority: .userInitiated) { messages.map(\.decoded) }.value
            for message in read { deliver(message) }
        }
        isReading = false
    }
}
