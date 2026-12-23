import Foundation

@MainActor
final class QABrowserMemoryCheck {
    private let client: BrowserHostClient
    private let folder: URL
    private let report: (String, Bool, String) -> Void
    private let session = UUID()

    init(client: BrowserHostClient, folder: URL, report: @escaping (String, Bool, String) -> Void) {
        self.client = client
        self.folder = folder
        self.report = report
    }

    private static let page = """
        <!doctype html><meta charset="utf-8"><title>쉬는 쪽</title><h1>쉬는 쪽</h1><input id="field">
        <iframe id="inner" srcdoc="<input id='deep' value='a'><iframe srcdoc='<p>더 안쪽</p>'></iframe>"></iframe>
        <iframe src="about:blank"></iframe><iframe sandbox="allow-scripts" srcdoc="<p>따로인 틀</p>"></iframe>
        """

    private static let shut = """
        <!doctype html><meta charset="utf-8"><title>막힌 틀</title><iframe sandbox srcdoc="<input>"></iframe>
        """

    private static let paper = """
        %PDF-1.4
        1 0 obj<</Type/Catalog/Pages 2 0 R>>endobj
        2 0 obj<</Type/Pages/Kids[3 0 R]/Count 1>>endobj
        3 0 obj<</Type/Page/Parent 2 0 R/MediaBox[0 0 200 200]>>endobj
        trailer<</Root 1 0 R>>
        """

    func run() async {
        let still = folder.appending(path: "still.html"), paper = folder.appending(path: "paper.pdf")
        let shut = folder.appending(path: "shut.html")
        try? Data(Self.shut.utf8).write(to: shut)
        try? Data(Self.page.utf8).write(to: still)
        try? Data(Self.paper.utf8).write(to: paper)
        guard let tab = await open(still.absoluteString) else { return }
        for (words, change, back) in [
            ("a page with a filled field", "document.getElementById('field').value='글'", "document.getElementById('field').value=''"),
            ("a frame with a filled field", "document.getElementById('inner').contentDocument.getElementById('deep').value='글'",
             "document.getElementById('inner').contentDocument.getElementById('deep').value='a'")
        ] {
            _ = await value(change, in: tab)
            let refusal = await refusal(of: tab)
            _ = await value(back, in: tab)
            report("\(words) stays", refusal == "form", refusal ?? "let go")
        }
        for (words, file, reason) in [("a PDF", paper, "pdf"), ("a page with a frame nobody can read", shut, "unread")] {
            guard let read = await open(file.absoluteString) else { continue }
            let refusal = await refusal(of: read)
            report("\(words) stays", refusal == reason, refusal ?? "let go")
            client.closeTab(read)
        }
        _ = await value("document.getElementById('inner').remove()", in: tab)
        try? await Task.sleep(for: .milliseconds(300))
        report("a page may drop a frame", await value("document.querySelectorAll('iframe').length", in: tab) == "2", "")
        if let server = ProcessInfo.processInfo.environment["YARDLET_QA_BROWSER_SERVER"] { await posts(tab, to: server) }
        await rests(tab)
        client.closeTabs(forSession: session)
    }

    private func posts(_ tab: BrowserTab, to server: String) async {
        let address = tab.currentURL ?? ""
        for (words, path, wanted) in [("a page a form was sent to stays", "/sent", "post"),
                                      ("a page a sent form led to does not", "/see", nil)] {
            tab.send(.navigate(tab: tab.id, url: address))
            _ = await wait { tab.title == "쉬는 쪽" && !tab.isLoading }
            _ = await value("(()=>{const f=document.createElement('form');f.method='post';f.action='\(server)\(path)';"
                            + "document.body.append(f);f.submit()})()", in: tab)
            _ = await wait { tab.title == "Sent" && !tab.isLoading }
            let refusal = await refusal(of: tab)
            report(words, refusal == wanted, "\(refusal ?? "let go"), \(tab.title)")
        }
        tab.send(.navigate(tab: tab.id, url: address))
        _ = await wait { tab.title == "쉬는 쪽" && !tab.isLoading }
    }

    private func rests(_ tab: BrowserTab) async {
        let usual = client.memorySaverTiming, address = tab.currentURL
        client.memorySaverTiming = BrowserMemorySaver.Timing(
            hiddenBeforeDiscard: .milliseconds(200), urgentInterval: .milliseconds(200), urgentProtection: .milliseconds(200),
            sweepInterval: .milliseconds(200), retryAfter: .milliseconds(100))
        client.attachPanel(to: tab)
        client.detachPanel(from: tab)
        client.memoryBecameCritical()
        let rested = await wait { tab.isDiscarded }
        client.memorySaverTiming = usual
        let gone = AppBrowser.shared.host?.view(of: tab.id) == nil
        report("a page unused for long is let go", rested && gone && tab.title == "쉬는 쪽" && tab.currentURL == address,
               "\(rested ? "resting" : "awake"), \(gone ? "closed" : "open"), \(tab.title), \(tab.currentURL ?? ""), "
                   + "refused \(tab.discardRefusal ?? "never"), hidden \(tab.hiddenSince != nil), loading \(tab.isLoading), "
                   + "active \(tab.backgroundActivityAt != nil), saver \(client.isMemorySaverOn), low \(client.isMemoryCritical())")
        client.noteAgentActivity(on: tab)
        await tab.untilRestored()
        let title = await value("document.title", in: tab)
        report("it comes back when it is used", title == "쉬는 쪽" && !tab.isDiscarded, title)
    }

    private func refusal(of tab: BrowserTab) async -> String? {
        var answer: BrowserHostEvent?
        let told = client.onTabEvent
        client.onTabEvent = { heard, event in
            told?(heard, event)
            if case .discardRefused = event, heard === tab { answer = event }
        }
        tab.send(.prepareDemotion(tab: tab.id, urgent: false, allowAgentForm: false))
        _ = await wait(4) { answer != nil }
        client.onTabEvent = told
        return if case .discardRefused(_, let reason) = answer { reason } else { nil }
    }

    private func open(_ address: String) async -> BrowserTab? {
        guard let tab = try? client.newTab(forSession: session, url: address, viewport: BrowserViewport(width: 800, height: 600, scale: 1),
                                           select: true) else {
            report("a page opens to rest", false, address)
            return nil
        }
        _ = await wait { tab.currentURL == address && !tab.isLoading }
        return tab
    }

    private func value(_ expression: String, in tab: BrowserTab) async -> String {
        let answer = try? await tab.devTools.send("Runtime.evaluate", ["expression": .string("String(\(expression))"),
                                                                      "returnByValue": .bool(true)], timeout: .seconds(20))
        return answer?["result"]?["value"]?.stringValue ?? "no answer"
    }

    private func wait(_ seconds: Double = 8, until condition: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + .milliseconds(Int(seconds * 1000))
        while !condition() {
            guard ContinuousClock.now < deadline else { return false }
            try? await Task.sleep(for: .milliseconds(25))
        }
        return true
    }
}
