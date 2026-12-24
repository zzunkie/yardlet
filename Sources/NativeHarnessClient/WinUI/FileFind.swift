import Foundation
import WinUI

struct FileMatches: Equatable, Sendable {
    let starts: [Int]
    let length: Int

    private static let folded: [UInt16] = (0...UInt16.max).map { unit in
        guard let scalar = Unicode.Scalar(unit), scalar.properties.changesWhenLowercased else { return unit }
        let lower = Array(scalar.properties.lowercaseMapping.utf16)
        return lower.count == 1 ? lower[0] : unit
    }

    init(of query: String, in text: String, matchCase: Bool = false) {
        var wanted = Array(query.utf16), units = Array(text.utf16)
        if !matchCase {
            Self.folded.withUnsafeBufferPointer { folded in
                for index in wanted.indices { wanted[index] = folded[Int(wanted[index])] }
                units.withUnsafeMutableBufferPointer { units in
                    for index in units.indices { units[index] = folded[Int(units[index])] }
                }
            }
        }
        length = wanted.count
        starts = units.withUnsafeBufferPointer { units in wanted.withUnsafeBufferPointer { Self.starts(of: $0, in: units) } }
    }

    private static func starts(of wanted: UnsafeBufferPointer<UInt16>, in units: UnsafeBufferPointer<UInt16>) -> [Int] {
        guard let first = wanted.first else { return [] }
        var starts: [Int] = [], index = 0
        while index + wanted.count <= units.count {
            guard units[index] == first, wanted.indices.allSatisfy({ units[index + $0] == wanted[$0] }) else {
                index += 1
                continue
            }
            starts.append(index)
            index += wanted.count
        }
        return starts
    }

    @concurrent static func find(_ query: String, in text: String, matchCase: Bool) async -> FileMatches {
        FileMatches(of: query, in: text, matchCase: matchCase)
    }

    func range(_ index: Int) -> Range<Int> { starts[index]..<starts[index] + length }

    func indices(in range: Range<Int>) -> Range<Int> {
        let first = FileRows.first(in: starts.indices) { starts[$0] + length > range.lowerBound }
        return first..<max(first, FileRows.first(in: starts.indices) { starts[$0] >= range.upperBound })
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
    let row = BrowserFindRow(name: L10n.string("Find"))
    private let text: any FileTextView
    private let log: QAEventLog
    private var matches: FileMatches?
    private var search: Task<Void, Never>?
    private var isLooking = false
    private var waitingStep: Bool?

    init(in text: any FileTextView, log: QAEventLog) {
        self.text = text
        self.log = log
        row.search = { [weak self] _, _ in self?.look() }
        row.step = { [weak self] in self?.step(backward: $0) }
        row.close = { [weak self] in self?.close() }
    }

    private var isOpen: Bool { row.view.visibility == .visible }

    func open() {
        let wasOpen = isOpen
        row.open()
        if !wasOpen { look() }
    }

    func step(backward: Bool) {
        guard isOpen else { return open() }
        guard !isLooking else { return waitingStep = backward }
        guard let matches, let index = matches.index(beside: text.selected, backward: backward) else { return }
        show(index)
    }

    func textChanged() {
        if isOpen { look(after: .milliseconds(200), moves: false) }
    }

    private func close() {
        search?.cancel()
        isLooking = false
        matches = nil
        text.mark(nil, current: nil)
        text.focus(line: nil)
        row.hide()
    }

    private func look(after pause: Duration = .zero, moves: Bool = true) {
        search?.cancel()
        waitingStep = nil
        let query = row.text, matchCase = row.matchesCase
        isLooking = !query.isEmpty
        guard !query.isEmpty else {
            matches = nil
            text.mark(nil, current: nil)
            return row.show(nil)
        }
        search = Task { [weak self] in
            if pause > .zero { try? await Task.sleep(for: pause) }
            guard !Task.isCancelled, let words = self?.text.words else { return }
            let found = await FileMatches.find(query, in: words, matchCase: matchCase)
            guard !Task.isCancelled, let self else { return }
            self.matches = found
            self.isLooking = false
            self.log.write("files: found \(found.starts.count) matches")
            self.show(found.index(from: self.text.selected.lowerBound), moves: moves)
            if !moves, let backward = self.waitingStep { self.step(backward: backward) }
        }
    }

    private func show(_ index: Int?, moves: Bool = true) {
        guard let matches else { return }
        if moves, let index { text.select(matches.range(index)) }
        text.mark(matches, current: index)
        row.show(BrowserFindResult(matches: matches.starts.count, activeMatch: (index ?? -1) + 1, isFinal: true))
    }
}
