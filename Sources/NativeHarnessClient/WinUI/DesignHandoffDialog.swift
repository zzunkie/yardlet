import Foundation
import Observation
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
}

@MainActor
final class DesignHandoffText {
    let view: Border
    private let scroller = ScrollViewer()
    private let stack = StackPanel()
    private var waiting: [String] = []
    private var drawing: Task<Void, Never>?
    private static let atOnce = 2

    init(named name: String, height: Double) {
        stack.padding = DesignParts.even(11)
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

    func show(_ text: String) {
        stop()
        stack.children.clear()
        _ = try? scroller.changeView(nil, 0, nil, true)
        guard !text.isEmpty else {
            stack.children.append(ConversationStyle.prose(L10n.string("Nothing goes with this message."),
                                                          size: ConversationStyle.smallCodeSize, tone: .secondary))
            return
        }
        waiting = HandoffPieces.cut(text).reversed()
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

    @discardableResult
    private func drawNext() -> Bool {
        guard let piece = waiting.popLast() else { return false }
        let block = ConversationStyle.text("", size: ConversationStyle.smallCodeSize)
        block.fontFamily = ConversationStyle.codeFont()
        block.lineHeight = ConversationStyle.lineHeight(ConversationStyle.smallCodeSize) + 2
        WholeWords.show(piece, in: block)
        WholeWords.offerCopy(on: block)
        stack.children.append(block)
        return true
    }
}

@MainActor
final class DesignHandoffDialog {
    struct Content: Equatable {
        var text: String
        var notes: [String] = []
        var mode: HarnessSwitchContextMode?
    }

    private static let width: Double = 560
    private static let side: Double = 24
    nonisolated private static let textHeight: Double = 300
    private static var isShown = false
    private let title: String
    private let content: @MainActor () -> Content?
    private let setMode: (@MainActor (HarnessSwitchContextMode) async -> Void)?
    private let dialog = ContentDialog()
    private let column = StackPanel()
    private let notes = StackPanel()
    private var words: DesignHandoffText?
    private var switcher: DesignSwitcher?
    private var shown: Content?
    private var wanted: HarnessSwitchContextMode?
    private var isChoosing = false
    private var isClosed = false
    private var reads = 0

    init(title: String, content: @escaping @MainActor () -> Content?,
         setMode: (@MainActor (HarnessSwitchContextMode) async -> Void)? = nil) {
        self.title = title
        self.content = content
        self.setMode = setMode
    }

    convenience init(of mark: HarnessSwitchMark) {
        self.init(title: L10n.format("What %@ received", mark.harness.displayName), content: { .init(text: mark.handoff ?? "") })
    }

    func show(over owner: FrameworkElement) {
        guard !Self.isShown, let root = owner.xamlRoot, let first = content() else { return }
        Self.isShown = true
        build(first, over: root)
        follow()
        Task {
            _ = try? await dialog.showAsync()?.get()
            Self.isShown = false
            isClosed = true
            words?.stop()
        }
    }

    nonisolated static func textHeight(window: Double, ratio: Double) -> Double {
        let whole = textHeight * max(1, ratio)
        return window > 0 ? min(whole, max(120, window - 320 * max(1, ratio))) : whole
    }

    private func build(_ first: Content, over root: XamlRoot) {
        let scale = TextScale.shared.value
        let whole = scale.width(Self.width, holding: DesignParts.wordSize, atMost: Self.width * 1.4)
        let width = ContentDialog.width(whole, over: root) - 2 * Self.side
        column.width = width
        column.spacing = 12
        if let mode = first.mode, setMode != nil {
            let switcher = DesignSwitcher(named: L10n.string("What goes"),
                                          options: HarnessSwitchContextMode.allCases.map { ($0.rawValue, $0.title) },
                                          selected: mode.rawValue) { [weak self] in self?.choose($0) }
            switcher.fit(in: width)
            self.switcher = switcher
            column.children.append(switcher.view)
        }
        let words = DesignHandoffText(named: title, height: Self.textHeight(
            window: Double(root.size.height), ratio: scale.ratio(ConversationStyle.smallCodeSize)))
        self.words = words
        column.children.append(words.view)
        notes.spacing = 5
        column.children.append(notes)
        dialog.title = title
        dialog.content = column
        dialog.closeButtonText = L10n.string("Done")
        dialog.defaultButton = .close
        _ = dialog.resources?.insert("ContentDialogMaxWidth", whole)
        dialog.place(over: root)
        dialog.leavesOutQuickPresses()
    }

    private func follow() {
        guard !isClosed else { return }
        reads += 1
        let read = reads
        let next = withObservationTracking(content) { [weak self] in
            Task { @MainActor in
                guard let self, read == self.reads else { return }
                self.follow()
            }
        }
        guard let next else {
            try? dialog.hide()
            return
        }
        draw(next)
    }

    private func draw(_ next: Content) {
        guard next != shown else { return }
        if next.text != shown?.text { words?.show(next.text) }
        if next.notes != shown?.notes { draw(notes: next.notes) }
        shown = next
        if !isChoosing, let mode = next.mode { switcher?.choose(mode.rawValue) }
    }

    private func draw(notes lines: [String]) {
        notes.children.clear()
        notes.visibility = lines.isEmpty ? .collapsed : .visible
        for line in lines {
            notes.children.append(ConversationStyle.line(
                ConversationStyle.icon(ConversationStyle.Glyph.info, size: 12),
                ConversationStyle.prose(line, size: DesignParts.captionSize, tone: .secondary), spacing: 6))
        }
    }

    private func choose(_ value: String) {
        guard let setMode, let mode = HarnessSwitchContextMode(rawValue: value) else { return }
        wanted = mode
        guard !isChoosing else { return }
        isChoosing = true
        Task {
            while let next = wanted {
                wanted = nil
                await setMode(next)
            }
            isChoosing = false
            if let mode = content()?.mode { switcher?.choose(mode.rawValue) }
        }
    }
}
