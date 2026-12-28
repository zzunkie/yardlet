import Foundation
@preconcurrency import WebView2Core
@preconcurrency import WindowsFoundation

@MainActor
final class WebPageWatch {
    static let paintEvent = "Page.screencastFrame"
    private static let world = "yardlet-remote-fields"
    private static let binding = "__yardletRemoteField"
    private static let echoLife = Duration.milliseconds(600)

    private let core: CoreWebView2
    private let tab: BrowserTabID
    private let tell: (BrowserHostEvent) -> Void
    private var isWanted = false
    private var isOn = false
    private var isChanging = false
    private var script: String?
    private var paints: UInt64 = 0
    private var lastPicture = ""
    private var echoes = 0
    private var echoesEnd = ContinuousClock.now
    private var fieldContext: Int64?
    private var unanswered: [JSONValue?] = []

    init(core: CoreWebView2, tab: BrowserTabID, tell: @escaping (BrowserHostEvent) -> Void) {
        self.core = core
        self.tab = tab
        self.tell = tell
    }

    func setWatched(_ isWatched: Bool) {
        isWanted = isWatched
        guard !isChanging else { return }
        isChanging = true
        Task {
            while isOn != isWanted {
                isOn = isWanted
                if isOn { await begin() } else { await end() }
            }
            isChanging = false
        }
    }

    private func begin() async {
        _ = await call("Page.enable")
        unanswered = []
        _ = await call("Page.startScreencast", ["format": .string("jpeg"), "quality": .integer(1),
                                                "maxWidth": .integer(64), "maxHeight": .integer(64)])
        await followFields()
    }

    private func end() async {
        _ = await call("Page.stopScreencast")
        _ = await call("Runtime.removeBinding", ["name": .string(Self.binding)])
        if let script {
            self.script = nil
            _ = await call("Page.removeScriptToEvaluateOnNewDocument", ["identifier": .string(script)])
        }
    }

    func willCapture() {
        echoes += 1
        echoesEnd = .now + Self.echoLife
        let paints = unanswered
        unanswered = []
        paints.forEach(answer)
    }

    private func answer(_ session: JSONValue?) {
        guard let session, let words = Self.words(["sessionId": session]) else { return }
        _ = try? core.callDevToolsProtocolMethodAsync("Page.screencastFrameAck", words)
    }

    func painted(_ params: String) {
        guard let paint = Self.value(params) else { return }
        let session = paint["sessionId"]
        guard isWanted else { return answer(session) }
        let picture = paint["data"]?.stringValue ?? ""
        if ContinuousClock.now > echoesEnd { echoes = 0 }
        if echoes > 0, picture == lastPicture {
            echoes -= 1
            return answer(session)
        }
        unanswered.append(session)
        lastPicture = picture
        paints += 1
        tell(.frame(tab: tab, frame: BrowserFrame(layer: .view, surface: 0, pixelWidth: 0, pixelHeight: 0, sequence: paints,
                                                  paintedAt: 0, source: "screencast")))
    }

    func takesField(_ params: String) -> Bool {
        guard let said = Self.value(params), said["name"]?.stringValue == Self.binding else { return false }
        let context = said["executionContextId"]?.integerValue
        guard isWanted, let field = Self.field(said["payload"]?.stringValue ?? ""),
              Self.counts(field, from: context, after: fieldContext) else { return true }
        fieldContext = context
        tell(.passwordField(tab: tab, isFocused: BrowserEditableField(rawValue: field.kind) == .password))
        tell(.editableField(tab: tab, kind: field.kind, focusMoved: field.moved))
        return true
    }

    private func followFields() async {
        _ = await call("Runtime.addBinding", ["name": .string(Self.binding), "executionContextName": .string(Self.world)])
        script = await call("Page.addScriptToEvaluateOnNewDocument",
                            ["source": .string(Self.source), "worldName": .string(Self.world)])?["identifier"]?.stringValue
        guard let tree = await call("Page.getFrameTree")?["frameTree"] else { return }
        for frame in Self.frames(tree) {
            let made = await call("Page.createIsolatedWorld", ["frameId": .string(frame), "worldName": .string(Self.world)])
            guard let context = made?["executionContextId"] else { continue }
            _ = await call("Runtime.evaluate", ["expression": .string(Self.source), "contextId": context])
        }
    }

    private func call(_ method: String, _ params: [String: JSONValue] = [:]) async -> JSONValue? {
        guard let words = Self.words(params), let answer = try? core.callDevToolsProtocolMethodAsync(method, words),
              let text = try? await answer.get() else { return nil }
        return Self.value(text)
    }

    nonisolated static func field(_ payload: String) -> (kind: Int, moved: Bool)? {
        guard let said = value(payload), let kind = said["kind"]?.integerValue,
              kind == 0 || BrowserEditableField(rawValue: Int(kind)) != nil else { return nil }
        return (Int(kind), said["moved"] == .bool(true))
    }

    nonisolated static func counts(_ field: (kind: Int, moved: Bool), from context: Int64?, after last: Int64?) -> Bool {
        field.kind != 0 || field.moved || last == nil || context == last
    }

    nonisolated static func frames(_ tree: JSONValue) -> [String] {
        [tree["frame"]?["id"]?.stringValue].compactMap { $0 } + (tree["childFrames"]?.arrayValue ?? []).flatMap(frames)
    }

    nonisolated private static func words(_ params: [String: JSONValue]) -> String? {
        (try? JSONEncoder().encode(JSONValue.object(params))).map { String(decoding: $0, as: UTF8.self) }
    }

    nonisolated private static func value(_ text: String) -> JSONValue? {
        try? JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))
    }

    private static let source = """
        (() => {
          const key = '\(binding)On', send = globalThis['\(binding)'];
          if (globalThis[key]) { globalThis[key](); return; }
          if (typeof send !== 'function') return;
          const modes = { password: 2, email: 3, url: 4, tel: 5, numeric: 6, decimal: 7, number: 7, search: 8 };
          const plain = ['text', 'date', 'datetime-local', 'month', 'time', 'week', ''];
          const kindOf = element => {
            if (!element || element.nodeType !== 1 || element.readOnly || element.disabled) return 0;
            const type = String(element.type || '').toLowerCase();
            const isInput = element.tagName === 'INPUT';
            if (isInput && !(type in modes) && !plain.includes(type)) return 0;
            if (!isInput && element.tagName !== 'TEXTAREA' && !element.isContentEditable) return 0;
            if (isInput && type === 'password') return modes.password;
            const mode = String(element.inputMode || '').toLowerCase();
            return modes[mode] || (isInput && modes[type]) || 1;
          };
          const focused = () => {
            let element = document.activeElement;
            while (element && element.shadowRoot && element.shadowRoot.activeElement) element = element.shadowRoot.activeElement;
            return element;
          };
          let told = 0;
          const tell = moved => {
            const kind = kindOf(focused());
            if (kind === told && !moved) return;
            told = kind;
            try { send(JSON.stringify({ kind, moved })); } catch (e) {}
          };
          const start = () => { if (window === top || kindOf(focused())) tell(true); };
          globalThis[key] = start;
          addEventListener('focusin', () => tell(true), true);
          addEventListener('focusout', () => setTimeout(() => tell(false), 0), true);
          start();
        })()
        """
}
