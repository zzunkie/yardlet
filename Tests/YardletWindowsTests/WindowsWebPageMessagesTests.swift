import Foundation
import Testing
@testable import NativeHarnessClient

@MainActor
struct WindowsWebPageMessagesTests {
    private func identifiers(_ messages: [BrowserDevToolsMessage]) -> [Int64?] {
        messages.map { $0.value?["id"]?.integerValue }
    }

    @Test func aShortMessageIsDeliveredAtOnce() {
        var told: [BrowserDevToolsMessage] = []
        let messages = WebPageMessages { told.append($0) }
        messages.add("{\"id\":1,\"result\":{}}")
        #expect(told == [.text("{\"id\":1,\"result\":{}}")])
    }

    @Test func aLongMessageIsReadBeforeItIsDeliveredAndKeepsItsPlace() async throws {
        var told: [BrowserDevToolsMessage] = []
        let messages = WebPageMessages { told.append($0) }
        let long = String(repeating: "a", count: WebPageMessages.longestReadAtOnce)
        messages.add("{\"id\":1,\"result\":{\"text\":\"\(long)\"}}")
        messages.add("{\"id\":2,\"result\":{}}")
        #expect(told.isEmpty)
        for _ in 0..<500 where told.count < 2 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(identifiers(told) == [1, 2])
        guard case .decoded = told.first else { return #expect(Bool(false)) }
    }

    @Test func aClosedPageForgetsWhatWaits() async throws {
        var told: [BrowserDevToolsMessage] = []
        let messages = WebPageMessages { told.append($0) }
        let long = String(repeating: "a", count: WebPageMessages.longestReadAtOnce)
        messages.add("{\"id\":1,\"result\":{\"text\":\"\(long)\"}}")
        messages.forget()
        try await Task.sleep(for: .milliseconds(200))
        #expect(told.isEmpty)
    }
}
