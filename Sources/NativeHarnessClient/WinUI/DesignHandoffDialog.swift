import Foundation
import Observation
import UWP
@preconcurrency import WindowsFoundation
import WinUI

@MainActor
final class DesignHandoffDialog {
    struct Content {
        var text = ""
        var notes: [String] = []
        var mode: HarnessSwitchContextMode?
        var reading: HandoffReading?
    }

    private static let width: Double = 560
    private static let side: Double = 24
    nonisolated private static let textHeight: Double = 300
    private let title: String
    private let content: @MainActor () -> Content?
    private let setMode: (@MainActor (HarnessSwitchContextMode) async -> Void)?
    private let dialog = ContentDialog()
    private let column = StackPanel()
    private let notes = StackPanel()
    private var words: DesignHandoffText?
    private var switcher: DesignSwitcher?
    private var shown: Content?
    private var isCut = false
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
        self.init(of: mark) { .init(text: mark.handoff ?? "") }
    }

    convenience init(of mark: HarnessSwitchMark, content: @escaping @MainActor () -> Content?) {
        self.init(title: L10n.format("What %@ received", mark.harness.displayName), content: content)
    }

    func show(over owner: FrameworkElement) {
        guard let root = owner.xamlRoot, let first = content() else { return }
        build(first, over: root)
        follow()
        Task {
            _ = try? await dialog.showAsync()?.get()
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
            window: Double(root.size.height), ratio: scale.ratio(DesignParts.wordSize)))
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
        let before = shown
        shown = next
        if let reading = next.reading {
            if reading.key != before?.reading?.key { read(reading) }
        } else if next.text != before?.text {
            words?.show(next.text)
        }
        if before == nil || next.notes != before?.notes { drawNotes() }
        if !isChoosing, let mode = next.mode { switcher?.choose(mode.rawValue) }
    }

    private func read(_ reading: HandoffReading) {
        isCut = false
        words?.wait()
        Task {
            let answer = await reading.read()
            guard !isClosed, shown?.reading?.key == reading.key else { return }
            guard let answer else {
                words?.tell(L10n.string("This record couldn't be read."))
                return
            }
            words?.show(answer.text)
            guard answer.isCut else { return }
            isCut = true
            drawNotes()
        }
    }

    private func drawNotes() {
        draw(notes: (shown?.notes ?? []) + (isCut ? [L10n.string("Only the first part is shown here.")] : []))
    }

    private func draw(notes lines: [String]) {
        notes.children.clear()
        notes.visibility = lines.isEmpty ? .collapsed : .visible
        for line in lines {
            notes.children.append(ConversationStyle.prose(line, size: DesignParts.captionSize, tone: .secondary))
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
