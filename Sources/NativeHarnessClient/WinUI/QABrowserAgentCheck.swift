import Foundation
import YardletAgentTools

@MainActor
final class QABrowserAgentCheck {
    private let client: BrowserHostClient
    private let folder: URL
    private let report: @MainActor (String, Bool, String) -> Void
    private let session = UUID()
    private let tabs: BrowserAgentTabs
    private let tools: BrowserAgentTools

    init(client: BrowserHostClient, folder: URL, report: @escaping @MainActor (String, Bool, String) -> Void) {
        self.client = client
        self.folder = folder
        self.report = report
        tabs = BrowserAgentTabs { client }
        tools = BrowserAgentTools(usesMacEditingCommands: false, tabs: tabs, workspaceRoots: { _ in [folder] })
        tools.marksPicture = WindowsScreenshotMarks.marked
        tools.uploadFolder = folder.deletingLastPathComponent().appending(path: "uploads", directoryHint: .isDirectory)
    }

    private static let page = """
        <!doctype html><meta charset="utf-8"><meta name="viewport" content="width=device-width"><title>에이전트 쪽</title>
        <body style="font:18px 'Segoe UI'"><h1>도구 시험</h1>
        <label>이름 <input id="who"></label>
        <button onclick="say('안녕 '+who.value+' '+event.isTrusted)">보내기</button>
        <select id="color" aria-label="색" onchange="say(this.value)"><option>빨강<option>파랑</select>
        <input type="file" id="files" aria-label="파일" multiple accept=".txt" onchange="say(this.files[0].name)">
        <button onclick="say('지움 '+confirm('지울까요?'))">지우기</button>
        <p id="out"></p><iframe title="안쪽" srcdoc="<button onclick='this.textContent=1'>안쪽 단추</button>"></iframe>
        <script>function say(words){document.getElementById('out').textContent=words}</script>
        """

    func run() async {
        try? Data(Self.page.utf8).write(to: folder.appending(path: "agent.html"))
        try? Data("note".utf8).write(to: folder.appending(path: "note.txt"))
        let opened = await call(AgentToolCatalog.navigate, ["url": .string(folder.appending(path: "agent.html").absoluteString)])
        report("an agent opens a page", !opened.isError && opened.text.contains("에이전트 쪽"), Self.short(opened))
        var words = await call(AgentToolCatalog.snapshot).text
        report("an agent reads the page and its frame", words.contains("도구 시험") && words.contains("안쪽 단추"), "\(words.count) characters")
        _ = await call(AgentToolCatalog.type, ["ref": reference("textbox \"이름", in: words), "text": .string("한글 이름")])
        let clicked = await call(AgentToolCatalog.click, ["ref": reference("button \"보내기", in: words)])
        let said = await said()
        report("an agent types and clicks", said == "안녕 한글 이름 true", "\(said) \(clicked.isError ? Self.short(clicked) : "")")
        let chosen = await call(AgentToolCatalog.selectOption, ["ref": reference("combobox \"색", in: words),
                                                               "values": .array([.string("파랑")])])
        let color = await self.said()
        report("an agent chooses an option", color == "파랑", "\(color) \(chosen.isError ? Self.short(chosen) : "")")
        _ = await call(AgentToolCatalog.click, ["ref": reference("button \"안쪽 단추", in: words)])
        words = await call(AgentToolCatalog.snapshot).text
        report("an agent clicks in a frame", words.contains("button \"1\""), "")
        await uploads(words)
        await answersDialog(words)
        await pictures()
        await resizes()
        await keepsTabs()
        tools.closeTab(for: session)
        report("an agent's tabs close with its task", client.tabs(forSession: session).isEmpty, "")
    }

    private func uploads(_ words: String) async {
        let click = await call(AgentToolCatalog.click, ["ref": reference("button \"파일", in: words)])
        let outside = await call(AgentToolCatalog.fileUpload, ["paths": .array([.string("C:\\Windows\\win.ini")])])
        let given = await call(AgentToolCatalog.fileUpload, ["paths": .array([.string("note.txt")])])
        var name = await said()
        for _ in 0..<20 where name != "note.txt" {
            try? await Task.sleep(for: .milliseconds(100))
            name = await said()
        }
        report("a file outside the task's folders is refused", outside.isError, Self.short(outside))
        report("a page gets the agent's file", name == "note.txt", "\(name), \(Self.short(click)), \(Self.short(given))")
    }

    private func answersDialog(_ words: String) async {
        let click = await call(AgentToolCatalog.click, ["ref": reference("button \"지우기", in: words)])
        let answer = await call(AgentToolCatalog.handleDialog, ["accept": .bool(true)])
        let said = await said()
        report("an agent answers a dialog", click.text.contains("지울까요?") && said == "지움 true", "\(said), \(Self.short(answer))")
    }

    private func pictures() async {
        let plain = picture(await call(AgentToolCatalog.screenshot))
        let marked = picture(await call(AgentToolCatalog.screenshot, ["annotate": .bool(true)]))
        try? marked?.write(to: folder.appending(path: "agent.png"))
        report("an agent sees the page", (plain?.count ?? 0) > 4_000, "\(plain?.count ?? 0) bytes")
        report("references are drawn on the picture", marked != nil && marked != plain, "\(marked?.count ?? 0) bytes")
    }

    private func resizes() async {
        let phone = await call(AgentToolCatalog.resize, ["preset": .string("mobile")])
        let width = await value("innerWidth")
        _ = await call(AgentToolCatalog.resize, ["preset": .string("desktop")])
        var back = await value("innerWidth")
        for _ in 0..<20 where back == "375" {
            try? await Task.sleep(for: .milliseconds(100))
            back = await value("innerWidth")
        }
        report("an agent tries a phone's size", width == "375" && back != "375", "\(width), then \(back) \(phone.isError ? Self.short(phone) : "")")
    }

    private func keepsTabs() async {
        _ = await call(AgentToolCatalog.tabNew)
        let many = client.tabs(forSession: session).count
        report("an agent opens a second tab", many == 2, "\(many) tabs")
        let steps = await call(AgentToolCatalog.batch, ["actions": .array([
            .object(["name": .string(AgentToolCatalog.tabList)]),
            .object(["name": .string(AgentToolCatalog.evaluate), "input": .object(["function": .string("() => 40 + 2")])])
        ])])
        report("an agent runs steps together", !steps.isError && steps.text.contains("42"), Self.short(steps))
    }

    private func call(_ tool: String, _ arguments: [String: JSONValue] = [:]) async -> AgentToolResult {
        await tools.run(tool: tool, arguments: .object(arguments), sessionID: session)
    }

    private func value(_ expression: String) async -> String {
        let text = await call(AgentToolCatalog.evaluate, ["function": .string("() => String(\(expression))")]).text
        return text.trimmingCharacters(in: CharacterSet(charactersIn: "\"\n "))
    }

    private func said() async -> String { await value("document.getElementById('out').textContent") }

    private func reference(_ words: String, in snapshot: String) -> JSONValue {
        let line = snapshot.split(separator: "\n").first { $0.contains(words) && $0.contains("[ref=") }
        return .string(line?.components(separatedBy: "[ref=").last?.components(separatedBy: "]").first ?? "none")
    }

    private func picture(_ result: AgentToolResult) -> Data? {
        result.content.lazy.compactMap { if case .image(let data, _) = $0 { Data(base64Encoded: data) } else { nil } }.first
    }

    private static func short(_ result: AgentToolResult) -> String {
        String(result.text.replacingOccurrences(of: "\n", with: " ").prefix(140))
    }
}
