import Foundation

/// `show_widget`, which draws an HTML view in the conversation for the person, as the Claude app's tool of the same
/// name and arguments does and as a Codex model's inline visualizations are drawn (docs/CONVERSATION_MEDIA.md,
/// "Views from other harnesses"). Yardlet offers it to the harnesses other than Codex, which has its own skill. The
/// call changes nothing and stores nothing: the conversation draws the view from the call's arguments, which the
/// harness keeps in its own history, and Yardlet's answer. Where the app can, the answer also carries a picture of the
/// view drawn off screen, its size and the errors its scripts raised (`WidgetRender`), so the model sees what the
/// person sees.
package enum WidgetToolCatalog {
    package static let showWidget = "show_widget"
    package static let title = "title"
    package static let widgetCode = "widget_code"

    /// As much HTML as a view may hold, as a Codex visualization file may.
    package static let maximumCodeLength = 1_048_576
    package static let maximumTitleLength = 200

    /// Words only Yardlet's answer has, so the call the Claude app's own `show_widget` answered, in a conversation
    /// imported from it, stays a tool line.
    package static let resultSignature = "Shown to the person in Yardlet's conversation"

    package static let result = "\(resultSignature), drawn from this call's widget_code. They see it and you do not, "
        + "so say in words what matters."

    /// At most this many of a view's script errors are told, each cut to `maximumErrorBytes` of UTF-8, so the answer
    /// stays within `longestResult` in any script and the conversation knows it as Yardlet's (`ConversationWidget`).
    package static let maximumErrors = 5
    package static let maximumErrorBytes = 500
    /// The most UTF-8 an answer's text holds, whatever the page reported.
    package static let longestResult = 4_096

    /// The answer once the app tried to draw the view off screen: what it found, or a line saying it could not.
    package static func result(rendered render: WidgetRender?) -> AgentToolResult {
        guard let render else {
            return .text(result + " Yardlet could not draw a preview of it for you this time.")
        }
        let theme = render.isDark ? "dark" : "light"
        var lines = [
            "\(resultSignature), drawn from this call's widget_code. "
                + (render.jpeg == nil ? "Drawn off screen" : "The attached image is the view as Yardlet drew it off screen")
                + " at \(render.width) × \(render.height) pt in the \(theme) theme, as the person's conversation draws it."
        ]
        if render.height > render.maximumHeight {
            lines.append("It is taller than the \(render.maximumHeight) pt the conversation shows at once, so the person "
                + "scrolls inside it\(render.jpeg == nil ? "" : " and the image shows only its top").")
        }
        if render.errors.isEmpty {
            lines.append("Its scripts raised no errors.")
        } else {
            let shown = render.errors.prefix(maximumErrors).map { "- " + cut($0, toBytes: maximumErrorBytes) }
            let count = max(render.errorCount, render.errors.count)
            lines.append("Its page reported \(count) error\(count == 1 ? "" : "s")"
                + (count > shown.count ? ", the first \(shown.count):" : ":"))
            lines.append(contentsOf: shown)
        }
        lines.append("Fix what looks wrong by calling show_widget again; otherwise say in words what matters.")
        var content: [AgentToolContent] = [.text(lines.joined(separator: "\n"))]
        if let jpeg = render.jpeg {
            content.append(.image(data: jpeg.base64EncodedString(), mimeType: "image/jpeg"))
        }
        return AgentToolResult(content: content)
    }

    /// `text` within `bytes` of UTF-8, cut at a character and marked with "…" when cut.
    static func cut(_ text: String, toBytes bytes: Int) -> String {
        guard text.utf8.count > bytes else { return text }
        let ellipsis = "…"
        var kept = ""
        var used = ellipsis.utf8.count
        for character in text {
            let size = character.utf8.count
            guard used + size <= bytes else { break }
            kept.append(character)
            used += size
        }
        return kept + ellipsis
    }

    package static func definition(named name: String) -> AgentToolDefinition? {
        name == showWidget ? tool : nil
    }

    package static let tool = AgentToolDefinition(
        name: showWidget,
        title: "Show a view",
        description: """
            Draw an interactive HTML view in the conversation for the person: a chart, a diagram, a mockup or a small \
            tool, when seeing it beats reading it. widget_code is an HTML fragment (no <html>, <head> or <body>) \
            with its styles and scripts inline; scripts, styles and fonts may also come from cdnjs.cloudflare.com, \
            cdn.jsdelivr.net, unpkg.com or esm.sh. Nothing else is fetched. The view follows light and dark mode \
            through prefers-color-scheme. Yardlet already styles plain elements to match the app and offers --y-* \
            CSS variables (--y-text, --y-text-secondary, --y-surface, --y-border, --y-accent, --y-success, \
            --y-warning, --y-danger) and the classes y-card, y-grid, y-kpi and y-badge. The answer may include a \
            picture of the view as drawn, its size and the errors its scripts raised; check them and call again to \
            fix what is wrong. Prefer Markdown for text and tables.
            """,
        inputSchema: .object([
            "type": .string("object"),
            "properties": .object([
                title: .object([
                    "type": .string("string"),
                    "description": .string("A few words naming the view.")
                ]),
                widgetCode: .object([
                    "type": .string("string"),
                    "description": .string("The HTML fragment, under 1 MB.")
                ])
            ]),
            "required": .array([.string(title), .string(widgetCode)]),
            "additionalProperties": .bool(false)
        ]),
        readOnly: true,
        openWorld: false
    )
}

/// What drawing a `show_widget` view off screen found, as the conversation draws it: its laid-out size in points, the
/// appearance, the errors its page reported and a JPEG picture of it.
package struct WidgetRender: Equatable, Sendable {
    package var width: Int
    /// The page's height, which may be more than the conversation shows at once (`maximumHeight`).
    package var height: Int
    package var maximumHeight: Int
    package var isDark: Bool
    /// The first errors, in order: uncaught exceptions, unhandled rejections, `console.error`, blocked loads.
    package var errors: [String]
    /// How many errors the page reported in all.
    package var errorCount: Int
    package var jpeg: Data?

    package init(width: Int, height: Int, maximumHeight: Int, isDark: Bool, errors: [String] = [], errorCount: Int = 0,
                 jpeg: Data? = nil) {
        self.width = width
        self.height = height
        self.maximumHeight = maximumHeight
        self.isDark = isDark
        self.errors = errors
        self.errorCount = errorCount
        self.jpeg = jpeg
    }
}
