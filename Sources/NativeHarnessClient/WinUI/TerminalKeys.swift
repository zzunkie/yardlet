import Foundation

enum TerminalKeys {
    struct Press: Equatable {
        var key: Int32
        var control = false
        var shift = false
        var alt = false

        var isCopy: Bool { key == 0x43 && control && !alt }
    }

    struct Requests: Equatable {
        var keyReports = false
        var keyRecords = false
    }

    struct Letter: Equatable {
        var character: Character?
        var isAltGr = false
    }

    enum Action: Equatable {
        case send([UInt8])
        case copy, paste, selectAll, attachSelection
        case scrollPages(Int)
        case scrollLines(Int)
        case scrollToEnd(top: Bool)
    }

    private static let letters: ClosedRange<Int32> = 0x41...0x5A
    private static let numberPad: ClosedRange<Int32> = 0x60...0x6F
    private static let windowMenuKeys: Set<Int32> = [0x20, 0x73]
    private static let editingLetters: Set<Int32> = [0x41, 0x43, 0x56]

    static func keepsFromWindow(_ press: Press, table: WindowsShortcutTable = .standard) -> Bool {
        let chord = WindowsKeyChord(press)
        if table.commands(for: chord, in: .window).contains(.toggleTerminal) { return false }
        if table.commands(for: chord, in: .terminal).contains(.attachSelection) { return true }
        if press.control, !press.shift, !press.alt {
            return letters.contains(press.key) || press.key == 0xDC
        }
        if press.control, press.shift, !press.alt { return editingLetters.contains(press.key) }
        return !press.control && !press.alt && (0x70...0x7B).contains(press.key)
    }

    static func action(for press: Press, hasSelection: Bool, applicationCursor: Bool, requests: Requests = Requests(),
                       letter: Letter = Letter(), table: WindowsShortcutTable = .standard) -> Action? {
        if table.commands(for: WindowsKeyChord(press), in: .terminal).contains(.attachSelection) { return .attachSelection }
        if press.alt, press.control ? letter.isAltGr : windowMenuKeys.contains(press.key) { return nil }
        if press.control, !press.alt, let action = editing(press, hasSelection: hasSelection) { return action }
        if let action = scrolling(press) { return action }
        if let bytes = exact(press, requests) { return .send(bytes) }
        if let bytes = named(press, applicationCursor: applicationCursor) { return .send(bytes) }
        return typed(press, letter.character).map { .send($0) }
    }

    private static func editing(_ press: Press, hasSelection: Bool) -> Action? {
        switch (press.key, press.shift) {
        case (0x43, true): .copy
        case (0x43, false) where hasSelection: .copy
        case (0x2D, false): .copy
        case (0x56, _): .paste
        case (0x41, true): .selectAll
        default: nil
        }
    }

    private static func scrolling(_ press: Press) -> Action? {
        guard press.shift, !press.alt else { return nil }
        return switch (press.key, press.control) {
        case (0x2D, false): .paste
        case (0x21, false): .scrollPages(-1)
        case (0x22, false): .scrollPages(1)
        case (0x26, true): .scrollLines(-1)
        case (0x28, true): .scrollLines(1)
        case (0x24, true): .scrollToEnd(top: true)
        case (0x23, true): .scrollToEnd(top: false)
        default: nil
        }
    }

    private static func modifier(of press: Press) -> Int {
        1 + (press.shift ? 1 : 0) + (press.alt ? 2 : 0) + (press.control ? 4 : 0)
    }

    private static func exact(_ press: Press, _ requests: Requests) -> [UInt8]? {
        let modifier = modifier(of: press)
        guard modifier > 1 else { return nil }
        let code: Int? = switch press.key {
        case 0x0D: 13
        case 0x08: 127
        case 0x1B: 27
        case 0x49 where press.control: 105
        case 0x4D where press.control: 109
        default: nil
        }
        if requests.keyReports { return code.map { Array("\u{1B}[\($0);\(modifier)u".utf8) } }
        guard requests.keyRecords, press == Press(key: 0x0D, shift: true) else { return nil }
        return [1, 0].flatMap { isDown in Array("\u{1B}[13;28;13;\(isDown);16;1_".utf8) }
    }

    private static func named(_ press: Press, applicationCursor: Bool) -> [UInt8]? {
        let modifier = modifier(of: press)
        func letter(_ final: String, usesApplicationForm: Bool = true) -> [UInt8] {
            if modifier > 1 { return Array("\u{1B}[1;\(modifier)\(final)".utf8) }
            return Array("\u{1B}\(applicationCursor && usesApplicationForm ? "O" : "[")\(final)".utf8)
        }
        func tilde(_ number: Int) -> [UInt8] {
            Array((modifier > 1 ? "\u{1B}[\(number);\(modifier)~" : "\u{1B}[\(number)~").utf8)
        }
        func plain(_ bytes: [UInt8]) -> [UInt8] { press.alt ? [0x1B] + bytes : bytes }
        return switch press.key {
        case 0x0D: plain(press.control ? [0x0A] : [0x0D])
        case 0x08: plain(press.control ? [0x08] : [0x7F])
        case 0x03: [0x03]
        case 0x09 where !press.alt: press.shift ? Array("\u{1B}[Z".utf8) : [0x09]
        case 0x1B: plain([0x1B])
        case 0x26: letter("A")
        case 0x28: letter("B")
        case 0x27: letter("C")
        case 0x25: letter("D")
        case 0x24: letter("H")
        case 0x23: letter("F")
        case 0x2D: tilde(2)
        case 0x2E: tilde(3)
        case 0x21: tilde(5)
        case 0x22: tilde(6)
        case 0x70...0x73:
            modifier > 1 ? letter(["P", "Q", "R", "S"][Int(press.key - 0x70)])
                : Array("\u{1B}O\(["P", "Q", "R", "S"][Int(press.key - 0x70)])".utf8)
        case 0x74...0x83: tilde([15, 17, 18, 19, 20, 21, 23, 24, 25, 26, 28, 29, 31, 32, 33, 34][Int(press.key - 0x74)])
        default: nil
        }
    }

    private static func typed(_ press: Press, _ character: Character?) -> [UInt8]? {
        if press.control {
            let bytes = letters.contains(press.key) ? [UInt8(press.key - 0x40)] : character.map(controlled)
            return bytes.map { press.alt ? [0x1B] + $0 : $0 }
        }
        guard press.alt, !numberPad.contains(press.key) else { return nil }
        if letters.contains(press.key) { return [0x1B, UInt8(press.key) + (press.shift ? 0 : 0x20)] }
        return character.map { [0x1B] + Array(String($0).utf8) }
    }

    private static func controlled(_ character: Character) -> [UInt8] {
        switch character {
        case "@"..."~": character.asciiValue.map { [$0 & 0x1F] } ?? Array(String(character).utf8)
        case " ", "2": [0x00]
        case "3": [0x1B]
        case "4": [0x1C]
        case "5": [0x1D]
        case "6": [0x1E]
        case "7", "/", "-": [0x1F]
        case "8", "?": [0x7F]
        default: Array(String(character).utf8)
        }
    }
}

struct TerminalTyping {
    private var sent = 0
    private(set) var composition: Range<Int>?

    mutating func compose(at start: Int, count: Int) {
        composition = start..<(start + max(0, count))
    }

    mutating func endComposition() { composition = nil }

    func keeps(_ press: TerminalKeys.Press) -> Bool {
        composition != nil && press.key == 0x08 && !press.control && !press.alt
    }

    mutating func take(from text: String) -> String {
        let units = Array(text.utf16)
        let end = min(composition?.lowerBound ?? units.count, units.count)
        if sent > units.count { sent = units.count }
        guard end > sent else { return "" }
        defer { sent = end }
        return String(decoding: units[sent..<end], as: UTF16.self)
    }

    func composing(in text: String) -> String {
        guard let composition else { return "" }
        let units = Array(text.utf16)
        let range = min(composition.lowerBound, units.count)..<min(composition.upperBound, units.count)
        return String(decoding: units[range], as: UTF16.self)
    }

    mutating func reset() {
        sent = 0
        composition = nil
    }
}
