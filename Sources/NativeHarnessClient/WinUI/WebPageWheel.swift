import Foundation

struct WebPageWheelAnswer: Equatable {
    private static let furthest: Int64 = 1_000_000

    var seen = 0
    var open = 0
    var isPDF = false

    init?(_ text: String?) {
        guard let value = try? JSONDecoder().decode(JSONValue.self, from: Data((text ?? "").utf8)) else { return nil }
        if value.stringValue == "pdf" {
            isPDF = true
            return
        }
        guard let told = value.arrayValue, told.count == 2, let seen = told[0].integerValue, let open = told[1].integerValue else {
            return nil
        }
        self.seen = Self.bounded(seen)
        self.open = Self.bounded(open)
    }

    private static func bounded(_ turned: Int64) -> Int { Int(min(max(turned, -furthest), furthest)) }

    static func listener(_ name: String) -> String {
        """
        (() => {
          let turns = [];
          addEventListener('wheel', (event) => {
            if (event.ctrlKey && (event.deltaY || event.shiftKey)) { turns = turns.slice(-99).concat(event); }
          }, { capture: true, passive: true });
          addEventListener('\(name)', (event) => {
            turns.filter((turn) => performance.now() - turn.timeStamp < 5000).forEach((turn) => event.detail.add(turn));
            turns = [];
          });
        })();
        """
    }

    static func question(_ name: String) -> String {
        """
        (() => {
          const told = new Set();
          const ask = (page) => {
            try { page.dispatchEvent(new CustomEvent('\(name)', { detail: told })); } catch { return; }
            for (let at = 0; at < page.length; at++) { ask(page[at]); }
          };
          ask(window);
          if (!told.size) { return document.contentType === 'application/pdf' ? 'pdf' : null; }
          const sum = (turns) => Math.round(turns.reduce((total, turn) => total + turn.wheelDelta, 0));
          return [sum([...told]), sum([...told].filter((turn) => !turn.defaultPrevented))];
        })()
        """
    }
}

struct WebPageWheelTurns: Equatable {
    static let notch = 120
    static let patience = 10
    private var unheard = 0
    private var rest = 0
    private var silence = 0
    private var wasHeard = false
    private(set) var isWaiting = false

    mutating func turned(by delta: Int) {
        guard delta != 0 else { return }
        unheard += delta
        silence = 0
        isWaiting = true
    }

    mutating func heard(_ answers: [WebPageWheelAnswer?]) -> [BrowserZoomAction] {
        let told = answers.compactMap(\.self), pages = told.filter { !$0.isPDF }
        if pages.isEmpty {
            silence += 1
            guard silence >= Self.patience else { return [] }
            if !wasHeard, told.isEmpty { rest += unheard }
            stop()
        } else {
            silence = 0
            wasHeard = true
            unheard -= pages.reduce(0) { $0 + $1.seen }
            rest += pages.reduce(0) { $0 + $1.open }
            if unheard == 0 { stop() }
        }
        let notches = rest / Self.notch
        rest -= notches * Self.notch
        return Array(repeating: notches > 0 ? .zoomIn : .zoomOut, count: min(abs(notches), WebPageZoom.steps.count))
    }

    private mutating func stop() {
        unheard = 0
        silence = 0
        wasHeard = false
        isWaiting = false
    }
}

@MainActor
final class WebPageWheel {
    private static let pause: Duration = .milliseconds(30)

    private let name = "yardlet-" + UUID().uuidString.lowercased()
    private let ask: @MainActor (String) async -> [String?]
    private let zoom: @MainActor (BrowserZoomAction) -> Void
    private var turns = WebPageWheelTurns()
    private var isAsking = false

    init(ask: @escaping @MainActor (String) async -> [String?], zoom: @escaping @MainActor (BrowserZoomAction) -> Void) {
        self.ask = ask
        self.zoom = zoom
    }

    var listener: String { WebPageWheelAnswer.listener(name) }

    func turned(by delta: Int) {
        turns.turned(by: delta)
        guard turns.isWaiting, !isAsking else { return }
        isAsking = true
        Task {
            while turns.isWaiting {
                try? await Task.sleep(for: Self.pause)
                let answers = await ask(WebPageWheelAnswer.question(name))
                turns.heard(answers.map(WebPageWheelAnswer.init)).forEach(zoom)
            }
            isAsking = false
        }
    }
}
