import Foundation
import WinUI

struct FileMatches: Equatable, Sendable {
    let starts: [Int]
    private let ends: [Int]

    private static let folded: [UInt16] = (0...UInt16.max).map { unit in
        guard let scalar = Unicode.Scalar(unit), scalar.properties.changesWhenLowercased else { return unit }
        let lower = Array(scalar.properties.lowercaseMapping.utf16)
        return lower[0]
    }

    init(of query: String, in text: String, matchCase: Bool = false) {
        var units = Array(text.utf16)
        var spellings: [[UInt16]] = []
        for spelling in [query, query.precomposedStringWithCanonicalMapping, query.decomposedStringWithCanonicalMapping]
        where !spellings.contains(Array(spelling.utf16)) { spellings.append(Array(spelling.utf16)) }
        if !matchCase {
            Self.folded.withUnsafeBufferPointer { folded in
                for spelling in spellings.indices {
                    for index in spellings[spelling].indices { spellings[spelling][index] = folded[Int(spellings[spelling][index])] }
                }
                units.withUnsafeMutableBufferPointer { units in
                    for index in units.indices { units[index] = folded[Int(units[index])] }
                }
            }
        }
        var found: [Range<Int>] = []
        units.withUnsafeBufferPointer { units in
            for spelling in spellings {
                let starts = spelling.withUnsafeBufferPointer { Self.starts(of: $0, in: units) }
                found += starts.map { $0..<$0 + spelling.count }
            }
        }
        if spellings.count > 1 {
            found.sort { ($0.lowerBound, $0.upperBound) < ($1.lowerBound, $1.upperBound) }
            var end = 0
            found = found.filter { range in
                guard range.lowerBound >= end else { return false }
                end = range.upperBound
                return true
            }
        }
        starts = found.map(\.lowerBound)
        ends = found.map(\.upperBound)
    }

    private static func starts(of wanted: UnsafeBufferPointer<UInt16>, in units: UnsafeBufferPointer<UInt16>) -> [Int] {
        guard let first = wanted.first else { return [] }
        var starts: [Int] = [], index = 0
        while index + wanted.count <= units.count {
            guard units[index] == first, wanted.indices.allSatisfy({ units[index + $0] == wanted[$0] }),
                  !cutsLetter(at: index + wanted.count, in: units) else {
                index += 1
                continue
            }
            starts.append(index)
            index += wanted.count
        }
        return starts
    }

    private static func cutsLetter(at end: Int, in units: UnsafeBufferPointer<UInt16>) -> Bool {
        guard end < units.count else { return false }
        switch units[end] {
        case 0x1160...0x11FF: return true
        case 0x300...0x36F, 0x3099, 0x309A:
            let pair = String(decoding: units[(end - 1)...end], as: UTF16.self)
            return pair.precomposedStringWithCanonicalMapping.unicodeScalars.count == 1
        default: return false
        }
    }

    @concurrent static func find(_ query: String, in text: String, matchCase: Bool) async -> FileMatches {
        FileMatches(of: query, in: text, matchCase: matchCase)
    }

    func range(_ index: Int) -> Range<Int> { starts[index]..<ends[index] }

    func indices(in range: Range<Int>) -> Range<Int> {
        let first = FileRows.first(in: ends.indices) { ends[$0] > range.lowerBound }
        return first..<max(first, FileRows.first(in: starts.indices) { starts[$0] >= range.upperBound })
    }

    func index(of selected: Range<Int>) -> Int? {
        let index = FileRows.first(in: starts.indices) { starts[$0] >= selected.lowerBound }
        return index < starts.count && range(index) == selected ? index : nil
    }

    func index(from offset: Int) -> Int? {
        guard !starts.isEmpty else { return nil }
        return FileRows.first(in: starts.indices) { starts[$0] >= offset } % starts.count
    }

    func index(beside selected: Range<Int>, backward: Bool) -> Int? {
        guard !starts.isEmpty else { return nil }
        if !backward { return index(from: selected.isEmpty ? selected.lowerBound : selected.lowerBound + 1) }
        let before = FileRows.first(in: starts.indices) { starts[$0] >= selected.lowerBound }
        return (before + starts.count - 1) % starts.count
    }
}

@MainActor
final class FileFind {
    private enum Waiting {
        case step(backward: Bool), replaceOne, replaceAll
    }

    let view = StackPanel()
    private let row: BrowserFindRow
    private let replacing: FileReplaceRow?
    private let text: any SearchedText
    private let editor: FileEditor?
    private let log: QAEventLog
    private let place: String
    private var matches: FileMatches?
    private var searched = ""
    private var search: Task<Void, Never>?
    private var isLooking = false
    private var waiting: Waiting?

    init(in text: any SearchedText, editor: FileEditor?, log: QAEventLog, place: String = "files") {
        self.text = text
        self.editor = editor
        self.log = log
        self.place = place
        row = BrowserFindRow(name: L10n.string("Find"), offersReplace: editor != nil)
        replacing = editor == nil ? nil : FileReplaceRow()
        view.children.append(row.view)
        row.search = { [weak self] _, _ in self?.look() }
        row.step = { [weak self] in self?.step(backward: $0) }
        row.close = { [weak self] in self?.close() }
        guard let replacing else { return }
        view.children.append(replacing.view)
        row.toggleReplace = { [weak self] in self?.toggleReplacing() }
        replacing.replace = { [weak self] in self?.replace(all: $0) }
        replacing.close = { [weak self] in self?.close() }
    }

    var isOpen: Bool { row.view.visibility == .visible }
    var isComposing: Bool { row.isComposing }

    func open(with words: String? = nil) {
        let wasOpen = isOpen
        row.open(with: wasOpen ? nil : words)
        if !wasOpen { look() }
    }

    func openReplacing() -> Bool {
        guard let replacing else { return false }
        if !isOpen || row.text.isEmpty { open() }
        showReplacing(true)
        if !row.text.isEmpty { replacing.focus() }
        return true
    }

    private func toggleReplacing() {
        guard let replacing else { return }
        showReplacing(!replacing.isShown)
        if replacing.isShown { replacing.focus() }
    }

    private func showReplacing(_ isShown: Bool) {
        replacing?.isShown = isShown
        row.showsReplace = isShown
    }

    func step(backward: Bool) {
        guard isOpen else { return open() }
        guard !isLooking else { return waiting = .step(backward: backward) }
        guard let matches, let index = matches.index(beside: text.selected, backward: backward) else { return }
        show(index)
    }

    func textChanged() {
        guard isOpen else { return }
        let asked = waiting
        look(after: .milliseconds(200), moves: false)
        if isLooking, case .step? = asked { waiting = asked }
    }

    private func replace(all: Bool) {
        guard isOpen, let editor, let replacing, replacing.isShown, !row.isComposing, !replacing.isComposing else { return }
        editor.edited()
        guard !isLooking else { return waiting = all ? .replaceAll : .replaceOne }
        guard let matches, !matches.starts.isEmpty else { return }
        guard searched.isSameText(as: editor.current) else { return look(moves: false) }
        let one = matches.index(of: editor.selected).map { $0..<$0 + 1 }
        guard let indices = all ? matches.starts.indices : one else { return step(backward: false) }
        let words = replacing.text
        guard let next = FileReplacement(of: matches, at: indices, with: words, in: searched) else {
            return row.tell(L10n.string("Not replaced: the file would get too large"))
        }
        let caret = all ? next.place(of: editor.selected.lowerBound) : editor.selected.lowerBound + words.utf16.count
        guard editor.put(next.text, caret: caret) else { return }
        log.write("files: replaced \(next.count) matches")
        look(moves: !all, telling: all ? L10n.format("%lld replaced", Int64(next.count)) : nil)
    }

    func close(givesKeyboard: Bool = true) {
        search?.cancel()
        isLooking = false
        waiting = nil
        matches = nil
        text.mark(nil, current: nil)
        if givesKeyboard { text.focus(line: nil) }
        showReplacing(false)
        row.hide()
    }

    private func look(after pause: Duration = .zero, moves: Bool = true, telling words: String? = nil) {
        search?.cancel()
        waiting = nil
        let query = row.text, matchCase = row.matchesCase
        isLooking = !query.isEmpty
        guard !query.isEmpty else {
            matches = nil
            text.mark(nil, current: nil)
            return row.show(nil)
        }
        search = Task { [weak self] in
            if pause > .zero { try? await Task.sleep(for: pause) }
            guard !Task.isCancelled, let searched = self?.text.words else { return }
            let found = await FileMatches.find(query, in: searched, matchCase: matchCase)
            guard !Task.isCancelled, let self else { return }
            self.matches = found
            self.searched = searched
            self.isLooking = false
            self.log.write("\(self.place): found \(found.starts.count) matches")
            self.show(found.index(from: self.text.selected.lowerBound), moves: moves, telling: words)
            self.goOn(moved: moves)
        }
    }

    private func goOn(moved: Bool) {
        guard let waiting else { return }
        self.waiting = nil
        switch waiting {
        case let .step(backward): if !moved { step(backward: backward) }
        case .replaceOne: if !moved { replace(all: false) }
        case .replaceAll: replace(all: true)
        }
    }

    private func show(_ index: Int?, moves: Bool = true, telling words: String? = nil) {
        guard let matches else { return }
        if moves, let index { text.select(matches.range(index)) }
        text.mark(matches, current: index)
        if let words { return row.tell(words) }
        row.show(BrowserFindResult(matches: matches.starts.count, activeMatch: (index ?? -1) + 1, isFinal: true))
    }
}
