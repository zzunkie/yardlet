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

    private static let reachPage = """
        <!doctype html><meta charset="utf-8"><title>닿는 쪽</title>
        <style>body{font:18px 'Segoe UI'} .box{position:relative;display:inline-block;margin:6px} .over{position:absolute;inset:0;background:#8884}</style>
        <div class="box"><button onclick="say('가림')">가린 단추</button><div class="over" id="veil"></div></div>
        <div class="box"><button onclick="say('비침')">비치는 단추</button><div class="over" style="pointer-events:none"></div></div>
        <div class="box"><button onclick="say('그림')"><svg width="60" height="24"><rect width="60" height="24"/></svg>그림 단추</button></div>
        <label class="box"><input type="checkbox" aria-label="동의" onchange="say('동의 '+checked)"><span class="over"></span></label>
        <div class="box" id="host"></div>
        <div class="box"><iframe title="가린 안쪽" height="60" srcdoc="<button>틀 단추</button>"></iframe><div class="over" id="frameVeil"></div></div>
        <p><input aria-label="넘기는 칸" onfocus="document.getElementById('next').focus()"><input id="next" aria-label="받는 칸">
        <input aria-label="놓는 칸" onfocus="this.blur()"><input id="full" aria-label="채운 칸" value="지울 글"></p>
        <p id="out"></p>
        <script>
        function say(words){document.getElementById('out').textContent=words}
        const root=document.getElementById('host').attachShadow({mode:'open'});
        root.innerHTML='<button>그늘 단추</button>'; root.firstChild.onclick=()=>say('그늘');
        </script>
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
        await reaches()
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

    private func reaches() async {
        try? Data(Self.reachPage.utf8).write(to: folder.appending(path: "reach.html"))
        _ = await call(AgentToolCatalog.navigate, ["url": .string(folder.appending(path: "reach.html").absoluteString)])
        let words = await call(AgentToolCatalog.snapshot).text
        for (name, cover) in [("가린 단추", "veil"), ("틀 단추", "frameVeil")] {
            let covered = await call(AgentToolCatalog.click, ["ref": reference("button \"\(name)", in: words)])
            let said = await said()
            report("a covered button is not clicked: \(name)", covered.isError && covered.text.contains("\"\(cover)\"") && said.isEmpty,
                   "\(said) \(Self.short(covered))")
        }
        for (name, expected) in [("button \"비치는 단추", "비침"), ("button \"그림 단추", "그림"), ("checkbox \"동의", "동의 true"),
                                 ("button \"그늘 단추", "그늘")] {
            let clicked = await call(AgentToolCatalog.click, ["ref": reference(name, in: words)])
            let said = await said()
            report("a button under nothing solid is clicked: \(expected)", said == expected, "\(said) \(Self.short(clicked))")
        }
        let moved = await call(AgentToolCatalog.type, ["ref": reference("textbox \"넘기는 칸", in: words), "text": .string("옮긴 글")])
        let next = await value("document.getElementById('next').value")
        report("text follows the keyboard focus", next == "옮긴 글" && moved.text.contains("took the keyboard focus"), "\(next) \(Self.short(moved))")
        let lost = await call(AgentToolCatalog.type, ["ref": reference("textbox \"놓는 칸", in: words), "text": .string("잃은 글")])
        report("text without a field is not typed", lost.isError && lost.text.contains("Nothing was typed"), Self.short(lost))
        _ = await call(AgentToolCatalog.click, ["ref": reference("textbox \"채운 칸", in: words)])
        _ = await call(AgentToolCatalog.pressKey, ["key": .string("ControlOrMeta+a")])
        _ = await call(AgentToolCatalog.pressKey, ["key": .string("Backspace")])
        let left = await value("document.getElementById('full').value")
        report("Ctrl+A selects the whole field", left.isEmpty, left)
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
