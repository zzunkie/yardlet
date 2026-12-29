import UWP
import WinUI

struct FileReplacement: Equatable, Sendable {
    let text: String
    let count: Int
    private let ranges: [Range<Int>]
    private let added: Int

    init?(of matches: FileMatches, at indices: Range<Int>, with words: String, in source: String,
          limit: Int = EditableFileText.characterLimit) {
        let units = Array(source.utf16), words = Array(words.utf16), ranges = indices.map(matches.range)
        let kept = units.count - ranges.reduce(0) { $0 + $1.count }
        let (put, isTooMuch) = words.count.multipliedReportingOverflow(by: ranges.count)
        guard !isTooMuch, put <= max(limit, units.count) - kept else { return nil }
        var next: [UInt16] = [], end = 0
        next.reserveCapacity(kept + put)
        for range in ranges {
            next += units[end..<range.lowerBound]
            next += words
            end = range.upperBound
        }
        next += units[end...]
        let text = String(decoding: next, as: UTF16.self)
        guard text.utf8.count <= source.utf8.count || EditableFileText.takes(text) else { return nil }
        self.text = text
        count = ranges.count
        added = words.count
        self.ranges = ranges
    }

    func place(of offset: Int) -> Int {
        let passed = ranges.prefix { $0.upperBound <= offset }
        let moved = passed.reduce(0) { $0 + added - $1.count }
        guard passed.count < ranges.count, ranges[passed.count].lowerBound < offset else { return offset + moved }
        return ranges[passed.count].lowerBound + moved
    }
}

struct EnterPress {
    private var isWithInputMethod = false

    mutating func acts(isHeld: Bool, isComposing: Bool) -> Bool {
        guard !isComposing else {
            isWithInputMethod = true
            return false
        }
        defer { isWithInputMethod = false }
        return !isHeld || isWithInputMethod
    }
}

@MainActor
final class FileReplaceRow {
    let view = Grid()
    var replace: (_ all: Bool) -> Void = { _ in }
    var close: () -> Void = {}
    private let field = TextBox()
    private(set) var isComposing = false
    private var enter = EnterPress()

    init() {
        let name = L10n.string("Replace with")
        view.minHeight = 36
        view.columnSpacing = 6
        view.padding = Thickness(left: 10, top: 0, right: 8, bottom: 0)
        view.borderBrush = WindowsTheme.separator.brush
        view.borderThickness = Thickness(left: 0, top: 0, right: 0, bottom: 1)
        view.visibility = .collapsed
        SidebarStyle.columns(view, [SidebarStyle.auto, SidebarStyle.star, SidebarStyle.auto])
        view.children.append(ComposerParts.glyph(BrowserFindRow.replaceGlyph, size: 12))
        BrowserFindRow.style(field, name: name)
        field.textCompositionStarted.addHandler { [weak self] _, _ in self?.isComposing = true }
        field.textCompositionEnded.addHandler { [weak self] _, _ in self?.isComposing = false }
        try? Grid.setColumn(field, 1)
        view.children.append(field)
        let one = ConversationStyle.grayButton(L10n.string("Replace")) { [weak self] in self?.replace(false) }
        let all = ConversationStyle.grayButton(L10n.string("Replace All")) { [weak self] in self?.replace(true) }
        let buttons = ConnectorSetupParts.line(spacing: 6, [one, all])
        buttons.verticalAlignment = .center
        try? Grid.setColumn(buttons, 2)
        view.children.append(buttons)
        view.previewKeyDown.addHandler { [weak self] _, args in
            guard let self, let args else { return }
            if args.key == .escape, !self.isComposing {
                args.handled = true
                return self.close()
            }
            guard args.key == .enter, self.field.focusState != .unfocused,
                  TaskKeys.chord(args.key) == WindowsKeyChord(WindowsKeyChord.enter) else { return }
            let isComposing = self.isComposing
            let acts = self.enter.acts(isHeld: args.keyStatus.wasKeyDown, isComposing: isComposing)
            args.handled = !isComposing
            if acts { self.replace(false) }
        }
    }

    var text: String { field.text }

    var isShown: Bool {
        get { view.visibility == .visible }
        set { view.visibility = newValue ? .visible : .collapsed }
    }

    func focus() {
        try? view.updateLayout()
        _ = try? field.focus(.programmatic)
        try? field.selectAll()
    }
}
