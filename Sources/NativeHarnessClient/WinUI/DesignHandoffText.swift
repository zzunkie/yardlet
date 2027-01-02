import Foundation
import UWP
@preconcurrency import WindowsFoundation
import WinUI

enum HandoffPieces {
    static let length = 1_500

    static func cut(_ text: String, length: Int = length) -> [String] {
        var pieces: [String] = [], rest = text[...]
        while !rest.isEmpty {
            guard let least = rest.index(rest.startIndex, offsetBy: length, limitedBy: rest.endIndex),
                  least < rest.endIndex else {
                pieces.append(String(rest))
                break
            }
            let most = rest.index(least, offsetBy: length, limitedBy: rest.endIndex) ?? rest.endIndex
            if let end = rest[least..<most].firstIndex(where: \.isNewline) {
                pieces.append(String(rest[..<end]))
                rest = rest[rest.index(after: end)...]
            } else {
                let end = most == rest.endIndex ? most : rest[least..<most].lastIndex(of: " ") ?? most
                pieces.append(String(rest[..<end]))
                rest = rest[end...]
            }
        }
        return pieces
    }

    struct Line: Equatable {
        enum Part: Equatable {
            case title
            case speaker
            case text(HandoffRecord.Style)
        }

        let part: Part
        let text: String
        var gap: Double = 0
    }

    static func lines(of record: HandoffRecord) -> [Line] {
        var lines: [Line] = []
        for section in record.sections {
            var gap: Double = lines.isEmpty ? 0 : 20
            if let title = section.title {
                lines.append(Line(part: .title, text: title, gap: gap))
                gap = 10
            }
            for entry in section.entries {
                if let speaker = entry.speaker {
                    lines.append(Line(part: .speaker, text: speaker, gap: gap))
                    gap = 3
                }
                let pieces = entry.style == .reply ? [entry.text] : cut(entry.text)
                for (index, piece) in pieces.enumerated() {
                    lines.append(Line(part: .text(entry.style), text: piece, gap: index == 0 ? gap : 0))
                }
                gap = 10
            }
        }
        return lines
    }
}

@MainActor
final class DesignHandoffText {
    let view: Border
    private let name: String
    private let scroller = ScrollViewer()
    private let stack = StackPanel()
    private let choices = ConversationDisclosureChoices()
    private var waiting: [HandoffPieces.Line] = []
    private var replies: [GrowingMarkdown] = []
    private var drawing: Task<Void, Never>?
    private static let atOnce = 8
    private static let side: Double = 13

    init(named name: String, height: Double) {
        self.name = name
        stack.padding = DesignParts.even(Self.side)
        scroller.height = height
        scroller.verticalScrollBarVisibility = .auto
        scroller.horizontalScrollBarVisibility = .disabled
        scroller.isTabStop = true
        scroller.useSystemFocusVisuals = true
        scroller.content = stack
        try? AutomationProperties.setName(scroller, name)
        view = DesignSwitchHeader.well(scroller, padding: DesignParts.even(0))
        view.cornerRadius = ConversationStyle.corners(Double(DesignRadiusMetrics.row))
    }

    func wait() {
        clear()
        let ring = ConversationStyle.spinner(size: 16)
        ring.horizontalAlignment = .center
        try? AutomationProperties.setName(ring, L10n.string("Loading"))
        stack.children.append(ring)
    }

    func tell(_ words: String) {
        clear()
        stack.children.append(ConversationStyle.prose(words, size: DesignParts.wordSize, tone: .secondary))
        ScreenReader.say(words, from: scroller)
    }

    func show(_ text: String) {
        let lines = HandoffPieces.lines(of: HandoffRecord(text))
        clear()
        guard !lines.isEmpty else {
            stack.children.append(ConversationStyle.prose(L10n.string("The new AI gets only this message."),
                                                          size: DesignParts.wordSize, tone: .secondary))
            return
        }
        waiting = lines.reversed()
        for _ in 0..<Self.atOnce { drawNext() }
        guard !waiting.isEmpty else { return }
        drawing = Task { [weak self] in
            while true {
                try? await Task.sleep(for: .milliseconds(8))
                guard !Task.isCancelled, let self, self.drawNext() else { return }
            }
        }
    }

    func stop() {
        drawing?.cancel()
        drawing = nil
        waiting = []
    }

    private func clear() {
        stop()
        replies = []
        stack.children.clear()
        _ = try? scroller.changeView(nil, 0, nil, true)
    }

    @discardableResult
    private func drawNext() -> Bool {
        guard let line = waiting.popLast() else { return false }
        let element = element(line)
        element.margin = DesignParts.sides(0, line.gap, 0, 0)
        stack.children.append(element)
        return true
    }

    private func element(_ line: HandoffPieces.Line) -> FrameworkElement {
        switch line.part {
        case .title:
            let title = ConversationStyle.prose(line.text, size: DesignParts.wordSize, semibold: true, selectable: false)
            try? AutomationProperties.setHeadingLevel(title, .level3)
            return title
        case .speaker:
            let speaker = ConversationStyle.prose(line.text, size: DesignParts.captionSize, tone: .secondary, selectable: false)
            speaker.fontWeight = UWP.FontWeight(weight: 500)
            return speaker
        case .text(.reply):
            let reply = GrowingMarkdown(id: "\(name) \(replies.count)", choices: choices, dialect: .standard,
                                        texts: FindableTexts(), links: ConversationLinks())
            reply.show(line.text, isStreaming: false)
            replies.append(reply)
            return reply.view
        case .text(.quote):
            let quote = Border()
            quote.borderBrush = WindowsTheme.separator.brush
            quote.borderThickness = DesignParts.sides(2, 0, 0, 0)
            quote.padding = DesignParts.sides(10, 0, 0, 0)
            quote.child = ConversationStyle.prose(line.text, size: DesignParts.wordSize, tone: .secondary)
            return quote
        case .text(.words):
            return ConversationStyle.prose(line.text, size: DesignParts.wordSize)
        case .text(.note):
            return ConversationStyle.prose(line.text, size: DesignParts.wordSize, tone: .secondary)
        }
    }
}
