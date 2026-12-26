@MainActor
final class DraftTyping {
    private struct Held { weak var typing: DraftTyping? }
    private static var held: [Held] = []
    var keep: @MainActor () -> Void = {}

    init() {
        Self.held.removeAll { $0.typing == nil }
        Self.held.append(Held(typing: self))
    }

    static func keepAll() {
        for typing in held.compactMap(\.typing) { typing.keep() }
    }
}
