import Foundation
import Observation

struct SessionRailPreview: Equatable {
    enum Source: Equatable {
        case browser(tab: BrowserTabID)
        case hostBrowser(tabID: String)
        case computer(SessionRailComputerFrame)
    }

    var source: Source
    var caption: String

    var title: String {
        switch source {
        case .browser, .hostBrowser: L10n.string("Browser")
        case .computer: L10n.string("Computer use")
        }
    }

    static func browser(tab: BrowserTabID?, title: String?, isTurnRunning: Bool, panelShowsBrowser: Bool) -> Self? {
        browser(from: tab.map(Source.browser), title: title, isTurnRunning: isTurnRunning, panelShowsBrowser: panelShowsBrowser)
    }

    static func hostBrowser(tabID: String?, title: String?, isTurnRunning: Bool, panelShowsBrowser: Bool) -> Self? {
        browser(from: tabID.map(Source.hostBrowser), title: title, isTurnRunning: isTurnRunning, panelShowsBrowser: panelShowsBrowser)
    }

    private static func browser(from source: Source?, title: String?, isTurnRunning: Bool, panelShowsBrowser: Bool) -> Self? {
        guard let source, isTurnRunning, !panelShowsBrowser else { return nil }
        let caption = title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return SessionRailPreview(source: source, caption: caption.isEmpty ? L10n.string("Browser") : caption)
    }
}

struct SessionRailComputerFrame: Equatable {
    let id: String
    let data: Data
    let mimeType: String

    static func == (left: Self, right: Self) -> Bool { left.id == right.id }

    static func isComputerUse(server: String) -> Bool {
        let name = server.lowercased()
        return name == "computer-use" || name == "computer_use" || name.hasSuffix("computer-use")
    }

    @MainActor
    static func latest(in state: CodexTaskState?) -> SessionRailComputerFrame? {
        guard let state, let turnID = state.activeTurnID,
              let turn = state.thread?.turns.last(where: { $0.id == turnID }) else { return nil }
        for item in turn.items.reversed() {
            guard case let .mcpToolCall(tool) = item.content, isComputerUse(server: tool.server),
                  let result = tool.result else { continue }
            let key = "\(state.thread?.id ?? "")|\(turnID)|\(item.id)"
            if let cached = cache[key] { return cached }
            let blocks = CodexMCPResultProjection(result: result, itemID: item.id).blocks
            for block in blocks.reversed() {
                if case let .image(id, data, mimeType) = block {
                    let frame = SessionRailComputerFrame(id: id, data: data, mimeType: mimeType)
                    remember(frame, for: key)
                    return frame
                }
            }
        }
        return nil
    }

    @MainActor private static var cache: [String: SessionRailComputerFrame] = [:]
    @MainActor private static var cacheOrder: [String] = []

    @MainActor private static func remember(_ frame: SessionRailComputerFrame, for key: String) {
        cache[key] = frame
        cacheOrder.append(key)
        while cacheOrder.count > 4 { cache[cacheOrder.removeFirst()] = nil }
    }
}

@MainActor
@Observable
final class BrowserAgentUse {
    static let shared = BrowserAgentUse()

    private(set) var tabs: [UUID: BrowserTabID] = [:]

    func noteUse(session: UUID, tab: BrowserTabID) {
        guard tabs[session] != tab else { return }
        tabs[session] = tab
    }

    func endTurn(session: UUID) {
        guard tabs[session] != nil else { return }
        tabs[session] = nil
    }

    func tabClosed(_ tab: BrowserTabID) {
        for (session, used) in tabs where used == tab { tabs[session] = nil }
    }
}
