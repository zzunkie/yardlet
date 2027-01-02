import Foundation

@MainActor
struct HandoffReading {
    struct Words: Equatable, Sendable {
        let text: String
        var isCut = false
    }

    let key: String
    let read: @MainActor () async -> Words?

    init(key: String, read: @escaping @MainActor () async -> Words?) {
        self.key = key
        self.read = read
    }
}
