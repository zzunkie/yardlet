import Foundation

enum CredentialText {
    static let marker = "[hidden credential]"

    private struct Shape {
        var anchors: [String]
        var pattern: NSRegularExpression
        var template = "$1" + CredentialText.marker

        init(_ anchors: [String], _ pattern: String, template: String? = nil) {
            self.anchors = anchors
            self.pattern = try! NSRegularExpression(pattern: pattern)
            if let template { self.template = template }
        }

        init(_ anchors: [String], prefix: String, body: String) {
            self.init(anchors, wordStart + "(" + prefix + ")" + joiningMarks + body)
        }
    }

    private static let wordStart = "(?<![0-9A-Za-z_])(?=[0-9A-Za-z_])"
    private static let joiningMarks = #"[\u00AD\u0300-\u036F\u0600-\u0605\u061C\u200B-\u200F\u202A-\u202E\u2060-\u2069\uFE00-\uFE0F\uFEFF]*"#

    private static let shapes: [Shape] = [
        Shape(["xox"], prefix: #"xox[abposre](?:\.xox[abposr])?-"#, body: #"(?=[A-Za-z0-9-]*[0-9])[A-Za-z0-9-]{10,}"#),
        Shape(["xapp-"], prefix: #"xapp-"#, body: #"[A-Za-z0-9-]{10,}"#),
        Shape(["hooks.slack.com"], #"(hooks\.slack\.com(?:/|%2[Ff])(?:services|workflows|triggers)(?:/|%2[Ff]))"#
            + joiningMarks + #"[A-Za-z0-9]+(?:(?:/|%2[Ff])[A-Za-z0-9]+)*"#),
        Shape(["gh"], prefix: #"gh[pousr]_"#, body: #"[A-Za-z0-9]{30,}"#),
        Shape(["github_pat_"], prefix: #"github_pat_"#, body: #"[A-Za-z0-9_]{30,}"#),
        Shape(["sk-"], prefix: #"sk-(?:ant-[a-z]+[0-9]*-|proj-|svcacct-|admin-)?"#, body: #"(?=[A-Za-z0-9_-]*[0-9])[A-Za-z0-9_-]{32,}"#),
        Shape(["k_live_", "k_test_"], prefix: #"[sr]k_(?:live|test)_"#, body: #"[A-Za-z0-9]{16,}"#),
        Shape(["whsec_"], prefix: #"whsec_"#, body: #"[A-Za-z0-9+/=]{16,}"#),
        Shape(["AKIA", "ASIA"], prefix: #"AKIA|ASIA"#, body: #"[0-9A-Z]{16}(?![0-9A-Za-z_])"#),
        Shape(["AIza"], prefix: #"AIza"#, body: #"[0-9A-Za-z_-]{35}"#),
        Shape(["PRIVATE KEY"], #"(-----BEGIN ((?:[A-Z0-9]+ )*PRIVATE KEY(?: BLOCK)?)-----)"#
            + joiningMarks + #"(?:[\s\S]*?(-----END \2-----)|[A-Za-z0-9+/=\s\\]*)"#, template: "$1" + marker + "$3"),
        Shape(["eyJ"], prefix: #"eyJ"#, body: #"[A-Za-z0-9_-]{10,}\.eyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{16,}"#),
        Shape(["earer"], prefix: #"[Bb]earer\s+"#, body: #"(?=[A-Za-z0-9._~+/-]*[0-9])[A-Za-z0-9._~+/-]{19,}[A-Za-z0-9_~+/-]=*"#),
        Shape(secretNames, wordStart + #"([A-Za-z0-9_.-]{0,40}(?:"# + secretNames.joined(separator: "|")
                + #")(?:\\?["'])?\s*[:=]\s*(?:\\?["'])?)"#
                + #"(?![0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}(?!"#
                + "\(valueCharacter)*\(valueEnd)))"
                + "(?=\(valueCharacter)*[0-9])(?=\(valueCharacter)*[A-Za-z])\(valueCharacter){15,}\(valueEnd)"),
    ]

    private static let secretNames = ["key", "token", "secret", "password", "passwd"].flatMap {
        [$0.uppercased(), $0.prefix(1).uppercased() + $0.dropFirst(), $0]
    }
    private static let valueCharacter = #"[^\s"'`\\<>,;&()|\[\]]"#
    private static let valueEnd = #"[^\s"'`\\<>,;&()|\[\].]"#

    static func scrub(_ text: String) -> String {
        let held = anchors(in: text)
        guard !held.isEmpty else { return text }
        var text = text
        for shape in shapes where shape.anchors.contains(where: held.contains) {
            text = shape.pattern.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text),
                                                          withTemplate: shape.template)
        }
        return text
    }

    private static func anchors(in text: String) -> Set<String> {
        var text = text
        text.makeContiguousUTF8()
        let bytes = Data(text.utf8)
        return Set(anchorBytes.filter { bytes.range(of: $0.bytes) != nil }.map(\.text))
    }

    private static let anchorBytes = Set(shapes.flatMap(\.anchors)).map { (text: $0, bytes: Data($0.utf8)) }
}

extension CredentialText {
    static let pageShapes: String = {
        let list = JSONValue.array(shapes.map { .array([.array($0.anchors.map(JSONValue.string)), .string($0.pattern.pattern)]) })
        return (try? JSONEncoder().encode(list)).map { String(decoding: $0, as: UTF8.self) } ?? "[]"
    }()

    @MainActor
    static func covering<T>(_ cdp: any BrowserAgentCDP, when hides: Bool, wait: Duration,
                            _ capture: () async throws -> T) async throws -> T {
        guard hides else { return try await capture() }
        let covered = await cover(cdp, wait: wait)
        let result: Result<T, any Error>
        do { result = .success(try await capture()) } catch { result = .failure(error) }
        for frame in covered {
            _ = try? await cdp.send("Runtime.evaluate", [
                "expression": .string("window.__yardletKeyCover?.release()"), "contextId": .integer(frame.context)
            ], session: frame.session, timeout: frameTimeout)
        }
        return try result.get()
    }

    private static let frameTimeout: Duration = .seconds(5)

    @MainActor
    private static func cover(_ cdp: any BrowserAgentCDP, wait: Duration) async -> [(session: String?, context: Int64)] {
        let expression = "(\(coverScript))(\(pageShapes), \(wait.components.seconds * 1000))"
        let remote = Set(cdp.frameSessions.map(\.frameID))
        var covered: [(session: String?, context: Int64)] = []
        for session in [nil] + cdp.frameSessions.map({ Optional($0.id) }) {
            guard let top = try? await cdp.send("Page.getFrameTree", [:], session: session, timeout: frameTimeout)["frameTree"]
            else { continue }
            var frames = [top]
            while let frame = frames.popLast() {
                frames += (frame["childFrames"]?.arrayValue ?? []).filter { !remote.contains($0["frame"]?["id"]?.stringValue ?? "") }
                guard let id = frame["frame"]?["id"]?.stringValue,
                      let context = try? await cdp.send("Page.createIsolatedWorld", [
                          "frameId": .string(id), "worldName": .string(BrowserAgentTools.vaultWorldName)
                      ], session: session, timeout: frameTimeout)["executionContextId"]?.integerValue,
                      let count = try? await cdp.send("Runtime.evaluate", [
                          "expression": .string(expression), "contextId": .integer(context), "returnByValue": .bool(true)
                      ], session: session, timeout: frameTimeout)["result"]?["value"]?.integerValue,
                      count > 0 else { continue }
                covered.append((session, context))
            }
        }
        return covered
    }

    static let coverScript = """
        (shapes, wait) => {
          const patterns = shapes.map(([anchors, source]) => [anchors, new RegExp(source)]);
          const holds = text => !!text && patterns.some(([anchors, pattern]) =>
            anchors.some(anchor => text.includes(anchor)) && pattern.test(text));
          const cover = window.__yardletKeyCover ||= {
            count: 0, saved: new Map(),
            end() {
              clearTimeout(this.timer);
              this.saved.forEach(([had, styles], element) => {
                for (const [name, value, priority] of styles) {
                  value ? element.style.setProperty(name, value, priority) : element.style.removeProperty(name);
                }
                // Chromium writes the inline style into the attribute when it is read, which removing it does not do.
                if (!had && !element.style.length && element.hasAttribute('style')) element.removeAttribute('style');
              });
              delete window.__yardletKeyCover;
            },
            release() { if (--this.count <= 0) this.end(); }
          };
          // No transition lets the text fade out during the capture.
          const styles = [['color', 'transparent'], ['-webkit-text-fill-color', 'transparent'], ['text-shadow', 'none'],
            ['transition-property', 'none']];
          const hide = element => {
            if (!element.style || cover.saved.has(element)) return;
            cover.saved.set(element, [element.hasAttribute('style'), styles.map(([name]) =>
              [name, element.style.getPropertyValue(name), element.style.getPropertyPriority(name)])]);
            for (const [name, value] of styles) element.style.setProperty(name, value, 'important');
          };
          const undrawn = new Set(['script', 'style', 'noscript', 'template']);
          const own = node => Array.from(node.childNodes, child => child.nodeType === Node.TEXT_NODE ? child.data : '').join('');
          const drawn = node => Array.from(node.childNodes, child => child.nodeType === Node.TEXT_NODE ? child.data
            : child.nodeType === Node.ELEMENT_NODE && !undrawn.has(child.localName) ? child.textContent : '').join('');
          const search = root => {
            for (const field of root.querySelectorAll('input:not([type=hidden]), textarea')) {
              if (holds(field.value)) hide(field);
            }
            let level = holds(root.textContent) ? [root] : [];
            while (level.length) {
              const next = [];
              for (const node of level) {
                const inner = Array.from(node.children).filter(child => !undrawn.has(child.localName) && holds(child.textContent));
                if (inner.length ? holds(own(node)) : holds(drawn(node))) hide(node instanceof ShadowRoot ? node.host : node);
                next.push(...inner);
              }
              level = next;
            }
            for (const element of root.querySelectorAll('*')) if (element.shadowRoot) search(element.shadowRoot);
          };
          if (document.body) search(document.body);
          if (!cover.saved.size) { cover.end(); return 0; }
          cover.count += 1;
          clearTimeout(cover.timer);
          cover.timer = setTimeout(() => cover.end(), wait);
          return cover.saved.size;
        }
        """
}
