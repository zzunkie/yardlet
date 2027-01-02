import Foundation

enum WebPagePrintWindow {
    static let events = ["Target.targetCreated", "Target.targetInfoChanged", "Target.targetDestroyed"]
    private static let addresses = ["edge://print/", "chrome://print/"]

    static let heldScript = """
        (() => {
          let heard = false;
          const ear = new EventTarget();
          ear.addEventListener('ask', () => { heard = true; });
          ear.dispatchEvent(new Event('ask'));
          return !heard;
        })()
        """

    static func follow(_ isOn: Bool) -> String {
        isOn ? #"{"discover":true,"filter":[{"type":"page"},{"type":"other"}]}"# : #"{"discover":false}"#
    }

    static func opened(_ params: String) -> String? {
        guard addresses.contains(where: params.contains),
              let info = try? JSONDecoder().decode(JSONValue.self, from: Data(params.utf8))["targetInfo"],
              info["type"]?.stringValue == "page", let address = info["url"]?.stringValue,
              addresses.contains(where: address.hasPrefix) else { return nil }
        return info["targetId"]?.stringValue
    }

    static func context(_ params: String) -> String? {
        (try? JSONDecoder().decode(JSONValue.self, from: Data(params.utf8)))?["targetInfo"]?["browserContextId"]?.stringValue
    }

    static func closed(_ params: String) -> String? {
        (try? JSONDecoder().decode(JSONValue.self, from: Data(params.utf8)))?["targetId"]?.stringValue
    }

    static func attach(_ target: String) -> String { "{\"targetId\":\"\(target)\",\"flatten\":true}" }

    static func look(_ target: String) -> String { "{\"targetId\":\"\(target)\"}" }

    static func title(_ answer: String) -> String? {
        (try? JSONDecoder().decode(JSONValue.self, from: Data(answer.utf8)))?["targetInfo"]?["title"]?.stringValue
    }

    static let close = #"{"expression":"chrome.send('dialogClose')"}"#

    static func escape(_ type: String) -> String {
        #"{"type":"\#(type)","key":"Escape","code":"Escape","windowsVirtualKeyCode":27,"nativeVirtualKeyCode":27}"#
    }
}

@MainActor
protocol WebPagePrinting: AnyObject {
    var tab: BrowserTabID { get }
    var lastUse: ContinuousClock.Instant? { get }
    var printAsked: ContinuousClock.Instant? { get set }
    var isPrinting: Bool { get set }
    var followsPrints: Bool { get }
    var documentTitle: String { get }
    func askWhetherHeld(_ isHeld: @escaping @MainActor () -> Void)
    func askPrintTitle(of target: String, _ answer: @escaping @MainActor (String) -> Void)
}

@MainActor
final class WebPagePrints {
    struct Window: Equatable {
        let id: Int
        fileprivate(set) var tab: BrowserTabID?
        fileprivate(set) var isTold = false
    }

    private static let waits: [Duration] = [60, 140, 200, 200, 200, 400].map { .milliseconds($0) }
    private static let askedLately: Duration = .seconds(10)
    private static var leftOut: Set<String> = []

    static func leaveOut(_ context: String) { leftOut.insert(context) }

    private(set) var windows: [String: Window] = [:]
    private let nextID: () -> Int
    private let pages: () -> [any WebPagePrinting]
    private let changed: () -> Void

    init(nextID: @escaping () -> Int, pages: @escaping () -> [any WebPagePrinting], changed: @escaping () -> Void) {
        self.nextID = nextID
        self.pages = pages
        self.changed = changed
    }

    var told: [(tab: BrowserTabID?, id: Int)] { windows.values.filter(\.isTold).map { ($0.tab, $0.id) }.sorted { $0.id < $1.id } }

    func received(_ event: String, _ params: String) {
        if event == "Target.targetDestroyed" {
            guard !windows.isEmpty, let target = WebPagePrintWindow.closed(params) else { return }
            close([target])
        } else if let target = WebPagePrintWindow.opened(params), windows[target] == nil,
                  WebPagePrintWindow.context(params).map(Self.leftOut.contains) != true {
            windows[target] = Window(id: nextID())
            Task { await name(target) }
        }
    }

    func targets(over tabs: [BrowserTabID]?) -> [(target: String, tab: BrowserTabID?)] {
        windows.filter { window in tabs?.contains(window.value.tab ?? BrowserHostClient.unknownWindowTab) ?? true }
            .map { ($0.key, $0.value.tab) }
    }

    func forget(_ tab: BrowserTabID) { close(windows.filter { $0.value.tab == tab }.map(\.key)) }

    func forgetAll() { windows = [:] }

    func forgetUnnamed() { close(windows.filter { $0.value.tab == nil }.map(\.key)) }

    private func close(_ targets: [String]) {
        let gone = targets.compactMap { windows.removeValue(forKey: $0) }
        for tab in gone.compactMap(\.tab) { pages().first { $0.tab == tab }?.isPrinting = false }
        if gone.contains(where: \.isTold) { changed() }
    }

    private func name(_ target: String) async {
        final class Answers { var held: Set<BrowserTabID> = []; var title: String? }
        let answers = Answers()
        for (round, wait) in Self.waits.enumerated() {
            guard windows[target] != nil else { return }
            let taken = Set(windows.values.compactMap(\.tab)), free = pages().filter { !taken.contains($0.tab) }
            let asked = free.filter { page in page.printAsked.map { ContinuousClock.now - $0 < Self.askedLately } ?? false }
            if let page = Self.latest(asked, \.printAsked) { return tell(target, over: page) }
            for page in free {
                let tab = page.tab
                page.askWhetherHeld { answers.held.insert(tab) }
            }
            pages().first(where: \.followsPrints)?.askPrintTitle(of: target) { answers.title = $0 }
            try? await Task.sleep(for: wait)
            guard windows[target] != nil else { return }
            let held = pages().filter { answers.held.contains($0.tab) && !$0.isPrinting }
            let titled = held.count > 1 ? held.filter { $0.documentTitle == answers.title } : held
            guard titled.count == 1 || round == Self.waits.count - 1 else { continue }
            if let page = Self.latest(titled.isEmpty ? held : titled, \.lastUse) { return tell(target, over: page) }
        }
        tell(target, over: nil)
    }

    private static func latest(_ pages: [any WebPagePrinting], _ time: (any WebPagePrinting) -> ContinuousClock.Instant?)
        -> (any WebPagePrinting)? {
        pages.max { first, second in time(second).map { later in time(first).map { $0 < later } ?? true } ?? false }
    }

    private func tell(_ target: String, over page: (any WebPagePrinting)?) {
        windows[target]?.tab = page?.tab
        windows[target]?.isTold = true
        page?.printAsked = nil
        page?.isPrinting = true
        QAEventLog.shared.write("browser: a print window over \(page.map { "tab \($0.tab)" } ?? "a page not known")")
        changed()
    }
}
