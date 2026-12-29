import Foundation

@MainActor
final class ScreenshotHold {
    static let rest: TimeInterval = 0.1
    static let longest: TimeInterval = 2

    private struct Tab {
        var shots: [Int: UInt64] = [:]
        var heldSince: UInt64?
        var owesFrame = false
    }

    private let refresh: (Int) -> Void
    private var tabs: [Int: Tab] = [:]

    init(refresh: @escaping (Int) -> Void) {
        self.refresh = refresh
    }

    func willSend(_ message: String, tab: Int) {
        guard let id = Self.screenshotID(message) else { return }
        tabs[tab, default: Tab()].shots[id] = DispatchTime.now().uptimeNanoseconds
    }

    func notSent(_ message: String, tab: Int) {
        if let id = Self.screenshotID(message) { end(id, tab: tab) }
    }

    func answered(_ message: String, tab: Int) {
        guard let shots = tabs[tab]?.shots, !shots.isEmpty,
              let id = BrowserHost.oversizedDevToolsMessageID(message), shots[id] != nil else { return }
        MainRunLoop.after(Self.rest) { [weak self] in self?.end(id, tab: tab) }
    }

    func holdsFrame(tab: Int) -> Bool {
        guard var held = tabs[tab], let latest = held.shots.values.max() else { return false }
        let now = DispatchTime.now().uptimeNanoseconds
        let since = held.heldSince ?? now
        let holds = Self.seconds(from: latest, to: now) < Self.longest && Self.seconds(from: since, to: now) < Self.longest
        held.heldSince = holds ? since : nil
        held.owesFrame = holds
        tabs[tab] = held
        return holds
    }

    func forget(tab: Int) {
        tabs[tab] = nil
    }

    private func end(_ id: Int, tab: Int) {
        guard var held = tabs[tab], held.shots.removeValue(forKey: id) != nil else { return }
        let now = DispatchTime.now().uptimeNanoseconds
        held.shots = held.shots.filter { Self.seconds(from: $0.value, to: now) < Self.longest }
        let owes = held.shots.isEmpty && held.owesFrame
        if owes { held.owesFrame = false }
        tabs[tab] = held
        if owes { refresh(tab) }
    }

    private static func seconds(from start: UInt64, to end: UInt64) -> Double {
        Double(end &- start) / 1_000_000_000
    }

    static func screenshotID(_ message: String) -> Int? {
        guard message.utf8.count < 4_096, message.contains("Page.captureScreenshot"),
              let object = try? JSONSerialization.jsonObject(with: Data(message.utf8)) as? [String: Any],
              object["method"] as? String == "Page.captureScreenshot" else { return nil }
        return (object["id"] as? NSNumber)?.intValue
    }
}
