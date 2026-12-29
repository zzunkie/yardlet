import AppKit
import SwiftUI

struct TranscriptCodeBlock: View {
    let language: String?
    let text: String
    var findKey: ConversationFindSegmentKey? = nil
    var accessory: AnyView? = nil
    let copyPayload: () -> String?
    @Environment(\.yardletInterfaceScale) private var interfaceScale
    @Environment(\.yardletCodeFont) private var codeFont
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.yardletColorTheme) private var theme
    @Environment(\.yardletOnGlass) private var onGlass
    @Environment(\.conversationFindSlot) private var findSlot
    @State private var fullCode: FullCode?
    @State private var focusBookmark: WindowFocusBookmark?
    @Environment(\.pauseTranscriptFollowing) private var pauseFollowing
    @Environment(\.transcriptTerminalRun) private var terminalRun

    private struct FullCode: Identifiable {
        let id = UUID()
        let text: String
    }

    var body: some View {
        let card = ConversationCodeCard(
            skin: ThemeResolution.skin(theme: theme, scheme: colorScheme, contrast: contrast, glass: onGlass))
        let window = TranscriptCodeWindow(text)
        var code = Self.highlighted(window.text, language: language, isDark: colorScheme == .dark,
                                    comment: card?.label.nsColor)
        let findFraction = findKey.flatMap { key in
            findSlot.flatMap { slot in
                ConversationFindStyle.mark(&code, query: slot.query, active: slot.active,
                                           key: key, scheme: colorScheme, byLine: true)
            }
        }
        return VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(language ?? L10n.string("Code"))
                    .font(.yardlet(.caption, scale: interfaceScale).monospaced()).fontDesign(nil)
                    .foregroundStyle(card.map { AnyShapeStyle(Color(nsColor: $0.label.nsColor)) }
                        ?? AnyShapeStyle(HierarchicalShapeStyle.secondary))
                Spacer(minLength: 12)
                if let accessory { accessory }
                if let run = terminalRun.run, let command = TerminalCodeBlockCommand.command(language: language, code: text) {
                    TranscriptRunInTerminalButton { run(command) }
                }
                TranscriptCopyButton(title: L10n.string("Copy code"), payload: copyPayload)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(card == nil ? ParityTheme.subtleFill : Color.clear)
            if card == nil { Divider() }
            ScrollView(.horizontal) {
                Text(code)
                    .font(codeFont.font(ofSize: codeFont.size(12.5, scale: interfaceScale))).fontDesign(nil)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: true, vertical: false)
                    .padding(12)
            }
            .conversationFindAnchor(findFraction)
            if window.isTruncated {
                if let card {
                    Rectangle().fill(Color(nsColor: card.line.nsColor)).frame(height: 1).padding(.horizontal, 12)
                } else {
                    Divider()
                }
                Button(L10n.string("View full code")) {
                    guard let text = copyPayload() else { return }
                    focusBookmark = WindowFocusBookmark(window: NSApp.keyWindow)
                    pauseFollowing()
                    fullCode = FullCode(text: text)
                }
                .buttonStyle(.borderless)
                .parityPointer()
                .font(.yardlet(.caption, scale: interfaceScale))
                .padding(10)
            }
        }
        .background(card.map { Color(nsColor: $0.fill.nsColor) } ?? ParityTheme.subtleFill)
        .clipShape(RoundedRectangle(cornerRadius: card == nil ? 9 : ParityRadius.surface))
        .overlay {
            if card == nil { RoundedRectangle(cornerRadius: 9).stroke(ParityTheme.separator) }
        }
        .sheet(item: $fullCode, onDismiss: {
            focusBookmark?.restore()
            focusBookmark = nil
        }) { code in
            TranscriptFullCodeSheet(language: language, text: code.text, fontSize: 12.5 * interfaceScale) { fullCode = nil }
        }
    }

    static func highlighted(_ text: String, language: String?, isDark: Bool,
                            comment: NSColor? = nil) -> AttributedString {
        AttributedString(highlightedText(text, language: language, isDark: isDark, comment: comment))
    }

    static func highlightedText(_ text: String, language: String?, isDark: Bool,
                                comment: NSColor? = nil) -> NSMutableAttributedString {
        let result = NSMutableAttributedString(string: text)
        for token in TranscriptCodeSyntax.tokens(in: text, language: language) {
            let color = token.kind == .comment ? comment ?? .secondaryLabelColor : color(for: token.kind, isDark: isDark)
            result.addAttribute(.foregroundColor, value: color, range: token.range)
        }
        return result
    }

    private static func color(for kind: TranscriptCodeSyntax.Kind, isDark dark: Bool) -> NSColor {
        switch kind {
        case .comment: return .secondaryLabelColor
        case .string: return dark
            ? NSColor(calibratedRed: 0.65, green: 0.84, blue: 0.60, alpha: 1)
            : NSColor(calibratedRed: 0.17, green: 0.39, blue: 0.22, alpha: 1)
        case .keyword: return dark
            ? NSColor(calibratedRed: 0.83, green: 0.67, blue: 0.96, alpha: 1)
            : NSColor(calibratedRed: 0.45, green: 0.21, blue: 0.64, alpha: 1)
        case .number: return dark
            ? NSColor(calibratedRed: 0.58, green: 0.77, blue: 0.96, alpha: 1)
            : NSColor(calibratedRed: 0.12, green: 0.34, blue: 0.62, alpha: 1)
        }
    }
}

struct TranscriptFullCodeSheet: View {
    @Environment(\.yardletInterfaceScale) private var interfaceScale
    let language: String?
    let text: String
    let fontSize: CGFloat
    let done: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(language ?? L10n.string("Code")).font(.yardlet(.headline, scale: interfaceScale))
                Spacer()
                TranscriptCopyButton(title: L10n.string("Copy code")) { text }
                Button(L10n.string("Done"), action: done)
                    .keyboardShortcut(MacShortcut.dismiss.binding)
            }
            .padding(14)
            Divider()
            TranscriptTextReader(text: text, fontSize: fontSize)
        }
        .frame(minWidth: 420, idealWidth: 680, minHeight: 300, idealHeight: 500)
    }
}
