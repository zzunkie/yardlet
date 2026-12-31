import Foundation
import UWP
import WinSDK
import WinUI

enum WholeWords {
    struct Joints {
        private let places: [Int]

        init(in shown: some Sequence<UInt16>) {
            let units = Array(shown)
            var places: [Int] = []
            for index in units.indices where WholeWords.isJoint(index, in: units) { places.append(index - places.count) }
            self.places = places
        }

        func shown(_ index: Int) -> Int { index + count { $0 <= index } }

        func shownEnd(_ index: Int) -> Int { index + count { $0 < index } }

        func shown(_ range: NSRange) -> NSRange {
            guard !places.isEmpty, range.length > 0 else { return range }
            let start = shown(range.location)
            return NSRange(location: start, length: shownEnd(range.location + range.length) - start)
        }

        func index(ofShown offset: Int) -> Int {
            var low = 0, high = places.count
            while low < high {
                let middle = (low + high) / 2
                if places[middle] + middle < offset { low = middle + 1 } else { high = middle }
            }
            return offset - low
        }

        private func count(while isBefore: (Int) -> Bool) -> Int {
            var low = 0, high = places.count
            while low < high {
                let middle = (low + high) / 2
                if isBefore(places[middle]) { low = middle + 1 } else { high = middle }
            }
            return low
        }
    }

    private static let joiner: UInt16 = 0x2060
    private static let syllableJoiner: UInt16 = 0x200D

    static func joined(_ text: String, after before: UInt16? = nil) -> String {
        guard text.utf16.contains(where: isHangul) || before.map(isHangul) == true else { return text }
        var units: [UInt16] = [], last = before
        units.reserveCapacity(text.utf16.count * 2)
        for unit in text.utf16 {
            if let last, holds(last, unit) { units.append(isHangul(last) && isHangul(unit) ? syllableJoiner : joiner) }
            units.append(unit)
            last = unit
        }
        return String(decoding: units, as: UTF16.self)
    }

    static func joined(runs: [String]) -> [String] {
        var last: UInt16?
        return runs.map { text in
            defer { last = text.utf16.last ?? last }
            return joined(text, after: last)
        }
    }

    static func isJoined(_ text: String) -> Bool {
        guard text.utf16.contains(where: isMark) else { return false }
        let units = Array(text.utf16)
        return units.indices.contains { isJoint($0, in: units) }
    }

    static func plain(_ text: String) -> String {
        guard text.utf16.contains(where: isMark) else { return text }
        let units = Array(text.utf16)
        return String(decoding: units.indices.filter { !isJoint($0, in: units) }.map { units[$0] }, as: UTF16.self)
    }

    static func needsOwnCopy(_ text: String) -> Bool { text.utf16.contains(10) || isJoined(text) }

    private static func isMark(_ unit: UInt16) -> Bool { unit == joiner || unit == syllableJoiner }

    private static func isJoint(_ index: Int, in units: [UInt16]) -> Bool {
        guard units[index] == syllableJoiner else { return units[index] == joiner }
        let before = index > 0 ? units[index - 1] : nil, after = index + 1 < units.count ? units[index + 1] : nil
        return (before != nil || after != nil) && before.map(isHangul) != false && after.map(isHangul) != false
    }

    static func word(at index: Int, in text: String) -> NSRange? {
        let units = Array(text.utf16)
        guard units.indices.contains(index), isHangul(units[index]) else { return nil }
        var start = index, end = index + 1
        while start > 0, isLetter(units[start - 1]) { start -= 1 }
        while end < units.count, isLetter(units[end]) { end += 1 }
        return NSRange(location: start, length: end - start)
    }

    private static func holds(_ before: UInt16, _ after: UInt16) -> Bool {
        if isHangul(before) { return isHangul(after) || isLetter(after) || opening.contains(after) || signs.contains(after) }
        return isHangul(after) && (isLetter(before) || closing.contains(before) || signs.contains(before))
    }

    private static func isHangul(_ unit: UInt16) -> Bool {
        (0xAC00...0xD7A3).contains(unit) || (0x3131...0x318E).contains(unit)
    }

    private static func isLetter(_ unit: UInt16) -> Bool {
        switch unit {
        case 0x30...0x39, 0x41...0x5A, 0x61...0x7A: true
        default: isHangul(unit)
        }
    }

    private static let opening = Set("([{".utf16)
    private static let closing = Set(")]%.,:;".utf16)
    private static let signs = Set("$+\\&*#=<>@^_`~\u{B7}".utf16)
}

extension WholeWords {
    @MainActor
    static var isOn: Bool { !WindowsPseudoConsole.isScreenReaderOn }

    @MainActor
    static func show(_ text: String, in block: TextBlock) {
        let shown = isOn ? joined(text) : text
        block.text = shown
        name(block, as: text, isJoined: shown.utf16.count != text.utf16.count)
    }

    @MainActor
    static func wrap(_ block: TextBlock, lines: Int32 = 0) {
        block.textWrapping = .wrap
        block.maxLines = lines
        show(plain(block.text), in: block)
    }

    @MainActor
    static func fill(_ block: TextBlock, with runs: [Run]) {
        let joins = isOn, texts = runs.map { $0.text }
        let shown = joins ? joined(runs: texts) : texts
        for (run, words) in zip(runs, shown) {
            if joins { run.text = words }
            block.inlines.append(run)
        }
        name(block, as: texts.joined(), isJoined: shown != texts)
    }

    @MainActor
    static func name(_ block: TextBlock, as text: String, isJoined: Bool) {
        guard isJoined || (try? AutomationProperties.getName(block))?.isEmpty == false else { return }
        try? AutomationProperties.setName(block, isJoined ? text : "")
    }

    @MainActor
    static func offerCopy(on block: TextBlock, changes: Bool = false) {
        guard block.isTextSelectionEnabled, changes || needsOwnCopy(block.text) else { return }
        if block.contextFlyout == nil { TextMenu.offer(on: block) }
        block.previewKeyDown.addHandler { sender, args in
            guard let args, !args.handled, let block = sender as? TextBlock, copies(args.key, from: block) else { return }
            args.handled = true
        }
        followClicks(on: block)
    }

    @MainActor
    static func copies(_ key: UWP.VirtualKey, from block: TextBlock) -> Bool {
        guard key == .c || key == .insert, ComposerKeys.isControlDown, !ComposerKeys.isAltDown else { return false }
        let selected = block.selectedText
        guard needsOwnCopy(selected) else { return false }
        ConversationStyle.copy(plain(selected))
        return true
    }

    @MainActor
    static func followClicks(on element: UIElement) {
        var clicks = RemotePageClicks()
        element.pointerCaptureLost.addHandler { _, args in
            guard let args, let block = args.originalSource as? TextBlock, isJoined(block.text),
                  let place = (try? args.getCurrentPoint(nil))?.position else { return }
            let pause = Swift.Duration.milliseconds(Int(GetDoubleClickTime()))
            guard clicks.count(x: Double(place.x), y: Double(place.y), within: pause) == 2 else { return }
            chooseWord(in: block)
        }
    }

    @MainActor
    static func chooseWord(in block: TextBlock) {
        guard isJoined(block.text), !block.selectedText.isEmpty, let positions = TextPositions(block),
              let index = positions.index(of: block.selectionStart),
              let word = word(at: index, in: plain(block.text)) else { return }
        positions.select(word, in: block)
    }
}
