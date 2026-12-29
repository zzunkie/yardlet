import Foundation

enum WindowsFixedKey: String, CaseIterable, Sendable {
    case saveFile, replaceInFile, cancelDrag
    case composerEscape, pasteAttachment, bold, italic, code
    case terminalCopy, terminalPaste, terminalSelectAll, terminalScroll
    case findNext, findClose, paletteRun, paletteClose
    case previousItem, nextItem, openItem, moveLeft, moveRight, homeGroups
    case addressNext, addressPrevious, addressRemove
    case selectModel, selectOption
    case confirm, dismiss

    struct Definition {
        var place: String
        var title: String
        var chords: [WindowsKeyChord]
        var heldIn: Set<WindowsShortcut.Scope> = []
        var yieldsTo: Set<WindowsShortcut.Scope> = []
    }

    static let numbers: ClosedRange<Int32> = 1...9

    var id: String { "fixed.\(rawValue)" }
    var chords: [WindowsKeyChord] { definition.chords }
    var name: String { L10n.string(definition.place) + " · " + L10n.string(definition.title) }

    var searchWords: [String] { [definition.place, definition.title, L10n.string("Fixed keys"), "Fixed keys"] }

    func keys(in table: WindowsShortcutTable = .standard) -> String? {
        if self == .selectModel || self == .selectOption { return "\(Self.numbers.lowerBound)–\(Self.numbers.upperBound)" }
        let places = definition.yieldsTo
        let shown = chords.filter { chord in
            !places.contains { table.commands(for: chord, in: $0).contains(where: table.isCustomized) }
        }
        return shown.isEmpty ? nil : shown.map(\.displayText).joined(separator: " / ")
    }

    static func holding(_ chord: WindowsKeyChord, in scope: WindowsShortcut.Scope) -> Self? {
        allCases.first { $0.definition.heldIn.contains(scope) && $0.chords.contains(chord) }
    }

    var definition: Definition {
        typealias Chord = WindowsKeyChord
        let left = Chord(0x25), up = Chord(0x26), right = Chord(0x27), down = Chord(0x28)
        let enter = Chord(Chord.enter), escape = Chord(Chord.escape), tab = Chord(Chord.tab)
        return switch self {
        case .saveFile:
            .init(place: "Window", title: "Save the open file", chords: [.letter("S")], heldIn: [.window, .composer, .findBar],
                  yieldsTo: [.window])
        case .replaceInFile:
            .init(place: "Files", title: "Replace", chords: [.letter("H")], heldIn: [.findBar], yieldsTo: [.window, .findBar])
        case .cancelDrag: .init(place: "Window", title: "Cancel drag", chords: [escape])
        case .composerEscape: .init(place: "Composer", title: "Dismiss, deny or stop", chords: [escape])
        case .pasteAttachment: .init(place: "Composer", title: "Paste attachment", chords: [.letter("V")])
        case .bold: Self.mark("Bold", "B")
        case .italic: Self.mark("Italic", "I")
        case .code: Self.mark("Code", "E")
        case .terminalCopy: Self.terminal("Copy", [.letter("C", shift: true), .letter("C"), Chord(0x2D, control: true)])
        case .terminalPaste: Self.terminal("Paste", [.letter("V"), .letter("V", shift: true), Chord(0x2D, shift: true)])
        case .terminalSelectAll: Self.terminal("Select All", [.letter("A", shift: true)])
        case .terminalScroll:
            Self.terminal("Scroll the terminal", [Chord(0x21, shift: true), Chord(0x22, shift: true)]
                + [0x26, 0x28, 0x24, 0x23].map { Chord($0, control: true, shift: true) }, yieldsTo: [.window])
        case .findNext: .init(place: "Find bar", title: "Next result", chords: [enter])
        case .findClose: .init(place: "Find bar", title: "Close find", chords: [escape])
        case .paletteRun: .init(place: "Command palette", title: "Run command", chords: [enter])
        case .paletteClose: .init(place: "Command palette", title: "Close command palette", chords: [escape])
        case .previousItem: .init(place: "Focused list", title: "Previous item", chords: [up])
        case .nextItem: .init(place: "Focused list", title: "Next item", chords: [down])
        case .openItem: .init(place: "Focused list", title: "Open selected item", chords: [enter, Chord(Chord.space)])
        case .moveLeft: .init(place: "Focused control", title: "Move left", chords: [left])
        case .moveRight: .init(place: "Focused control", title: "Move right", chords: [right])
        case .homeGroups: .init(place: "Home", title: "Move between groups", chords: [left, right])
        case .addressNext: .init(place: "Address field", title: "Next suggestion", chords: [down, tab])
        case .addressPrevious:
            .init(place: "Address field", title: "Previous suggestion", chords: [up, Chord(Chord.tab, shift: true)])
        case .addressRemove: .init(place: "Address field", title: "Remove suggestion", chords: [Chord(0x2E, shift: true)])
        case .selectModel:
            .init(place: "Select model", title: "Select model 1–9", chords: Self.numbers.map { Chord(0x30 + $0) })
        case .selectOption:
            .init(place: "Question", title: "Select option 1–9", chords: Self.numbers.map { Chord(0x30 + $0) })
        case .confirm: .init(place: "Dialog", title: "Confirm", chords: [enter])
        case .dismiss: .init(place: "Dialog or menu", title: "Dismiss", chords: [escape])
        }
    }

    private static func mark(_ title: String, _ letter: Unicode.Scalar) -> Definition {
        Definition(place: "Composer", title: title, chords: [.letter(letter)], heldIn: [.composer], yieldsTo: [.window, .composer])
    }

    private static func terminal(_ title: String, _ chords: [WindowsKeyChord],
                                 yieldsTo: Set<WindowsShortcut.Scope> = []) -> Definition {
        Definition(place: "Terminal", title: title, chords: chords, heldIn: [.terminal], yieldsTo: yieldsTo.union([.terminal]))
    }
}
