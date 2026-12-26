import Foundation

@MainActor
final class QABrowserWheelCheck {
    private let client: BrowserHostClient
    private let folder: URL
    private let report: (String, Bool, String) -> Void
    private let session = UUID()

    init(client: BrowserHostClient, folder: URL, report: @escaping (String, Bool, String) -> Void) {
        self.client = client
        self.folder = folder
        self.report = report
    }

    private static let turns = """
        <script>
        let keeps = false;
        addEventListener('wheel', (event) => { if (keeps) { event.preventDefault(); } }, { passive: false });
        function turn(delta, kept) {
          keeps = kept;
          document.documentElement.dispatchEvent(new WheelEvent('wheel', {
            ctrlKey: true, bubbles: true, cancelable: true, deltaY: -delta, wheelDeltaY: delta
          }));
        }
        addEventListener('message', (event) => turn(event.data[0], event.data[1]));
        </script>
        """

    func run() async {
        let file = folder.appending(path: "wheel.html")
        let inner = Self.turns.replacing("&", with: "&amp;").replacing("\"", with: "&quot;")
        try? Data("""
            <!doctype html><meta charset="utf-8"><title>Wheel</title>\(Self.turns)
            <iframe sandbox="allow-scripts" srcdoc="\(inner)"></iframe>
            """.utf8).write(to: file)
        guard let tab = try? client.newTab(forSession: session, url: file.absoluteString,
                                           viewport: BrowserViewport(width: 800, height: 600, scale: 1), select: true) else {
            return report("a page opens for the wheel", false, "")
        }
        _ = await wait(8) { tab.title == "Wheel" && !tab.isLoading }
        for (words, script, kept) in [
            ("a page that leaves Ctrl+wheel alone is zoomed", "turn(120, false)", false),
            ("a page that takes Ctrl+wheel is not zoomed", "turn(120, true)", true),
            ("a frame that leaves Ctrl+wheel alone is zoomed", "frames[0].postMessage([120, false], '*')", false),
            ("a frame that takes Ctrl+wheel is not zoomed", "frames[0].postMessage([120, true], '*')", true),
            ("a page that hears no Ctrl+wheel is zoomed", "0", false)
        ] {
            tab.send(.zoom(tab: tab.id, action: .reset))
            _ = await wait(2) { tab.zoomPercent == 100 }
            _ = try? await tab.devTools.send("Runtime.evaluate", ["expression": .string(script)], timeout: .seconds(8))
            AppBrowser.shared.host?.wheel(of: tab.id)?.turned(by: 120)
            let zoomed = await wait(1.5) { tab.zoomPercent != 100 }
            report(words, zoomed != kept && tab.zoomPercent == (kept ? 100 : 110), "\(tab.zoomPercent)%")
        }
        tab.send(.zoom(tab: tab.id, action: .reset))
        _ = await wait(2) { tab.zoomPercent == 100 }
        client.closeTabs(forSession: session)
    }

    private func wait(_ seconds: Double, until condition: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + .milliseconds(Int(seconds * 1000))
        while !condition() {
            guard ContinuousClock.now < deadline else { return false }
            try? await Task.sleep(for: .milliseconds(25))
        }
        return true
    }
}
