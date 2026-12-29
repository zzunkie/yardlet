import Foundation
import Observation
import Synchronization

struct WindowsKeyChord: Hashable, Sendable {
    static let tab: Int32 = 0x09
    static let enter: Int32 = 0x0D
    static let escape: Int32 = 0x1B
    static let space: Int32 = 0x20

    let key: Int32
    let control: Bool
    let shift: Bool
    let alt: Bool

    init(_ key: Int32, control: Bool = false, shift: Bool = false, alt: Bool = false) {
        self.key = control && !alt ? Self.mainKey(key) : key
        self.control = control
        self.shift = shift
        self.alt = alt
    }

    init(_ press: TerminalKeys.Press) {
        self.init(press.key, control: press.control, shift: press.shift, alt: press.alt)
    }

    init?(notation: String) {
        let parts = notation.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2, let key = Int32(parts[1]), Self.name(of: key) != nil,
              parts[0].allSatisfy({ "CAS".contains($0) }) else { return nil }
        self.init(key, control: parts[0].contains("C"), shift: parts[0].contains("S"), alt: parts[0].contains("A"))
    }

    static func letter(_ letter: Unicode.Scalar, shift: Bool = false, alt: Bool = false) -> Self {
        Self(Int32(letter.value), control: true, shift: shift, alt: alt)
    }

    var notation: String { "\(control ? "C" : "")\(alt ? "A" : "")\(shift ? "S" : ""):\(key)" }

    var displayText: String {
        ([control ? "Ctrl" : nil, alt ? "Alt" : nil, shift ? "Shift" : nil, Self.name(of: key) ?? "?"].compactMap(\.self))
            .joined(separator: "+")
    }

    var isPlain: Bool { !control && !shift && !alt }

    var choice: Int? {
        guard isPlain else { return nil }
        return switch key {
        case 0x31...0x39: Int(key - 0x30)
        case 0x61...0x69: Int(key - 0x60)
        default: nil
        }
    }

    func refusal(in scope: WindowsShortcut.Scope) -> String? {
        guard Self.name(of: key) != nil else { return L10n.string("Yardlet can't use this key.") }
        if Self.system.contains(self) { return L10n.format("Windows uses %@ itself.", displayText) }
        guard scope.hasTextBoxes else { return nil }
        if Self.editing.contains(self) { return L10n.format("Text boxes use %@.", displayText) }
        let isFunctionKey = (0x70...0x87).contains(key)
        return control || alt || isFunctionKey || (shift && key == Self.enter)
            ? nil : L10n.string("Hold Ctrl or Alt together with this key.")
    }

    private static let system: Set<Self> = [
        Self(0x73, alt: true), Self(tab, alt: true), Self(tab, shift: true, alt: true), Self(escape, alt: true),
        Self(space, alt: true), Self(escape, control: true), Self(escape, control: true, shift: true),
        Self(0x2E, control: true, alt: true)
    ]

    private static let editing: Set<Self> = {
        let keys: [Int32] = [0x41, 0x43, 0x56, 0x58, 0x59, 0x5A, 0x08, 0x21, 0x22, 0x23, 0x24, 0x25, 0x26, 0x27, 0x28, 0x2D, 0x2E]
        return Set(keys.map { Self($0, control: true) })
    }()

    private static func mainKey(_ key: Int32) -> Int32 {
        switch key {
        case 0x60...0x69: key - 0x30
        case 0x6B: 0xBB
        case 0x6D: 0xBD
        default: key
        }
    }

    private static func name(of key: Int32) -> String? {
        switch key {
        case 0x30...0x39, 0x41...0x5A: UnicodeScalar(UInt32(key)).map { String(Character($0)) }
        case 0x70...0x87: "F\(key - 0x6F)"
        default: names[key]
        }
    }

    private static let names: [Int32: String] = [
        0x08: "Backspace", tab: "Tab", enter: "Enter", escape: "Esc", space: "Space", 0x21: "Page Up", 0x22: "Page Down",
        0x23: "End", 0x24: "Home", 0x25: "Left", 0x26: "Up", 0x27: "Right", 0x28: "Down", 0x2D: "Insert", 0x2E: "Delete",
        0xBA: ";", 0xBB: "+", 0xBC: ",", 0xBD: "-", 0xBE: ".", 0xBF: "/", 0xC0: "`", 0xDB: "[", 0xDC: "\\", 0xDD: "]",
        0xDE: "'"
    ]
}

enum WindowsShortcut: Hashable, Identifiable, Sendable {
    case settings, palette, help, newTask, newWindow, toggleSidebar, searchTasks, previousTask, nextTask, nextTaskNeedingAttention
    case toggleActivityView, togglePinned, markUnread, rename, archive, toggleSessionRail, toggleSidePanel, toggleTerminal
    case openModelMenu, back, forward, newTab, closeTab, reopenClosedTab, togglePinTab, nextTab, previousTab
    case splitRight, splitDown, closePane, maximizePane, focusLeft, focusRight, focusUp, focusDown
    case conversationFind, nextResult, previousResult, surfaceChat, surfaceReview, surfaceTerminal, surfaceBrowser
    case actualSize, zoomIn, zoomOut
    case composerSend, composerAlternate, composerNewline, acceptSuggestion, complete, previousSuggestion, nextSuggestion
    case leaveBash
    case attachSelection
    case browserNew, browserClose, browserReopen, browserNext, browserPrevious, browserFind, browserFindNext
    case browserFindPrevious, browserAddress, browserReload, browserHardReload, browserBack, browserForward
    case browserZoomIn, browserZoomOut, browserReset, browserPrint, browserDevTools
    case imageCopy, imagePrevious, imageNext, imageZoomIn, imageZoomOut, imageFit, markupUndo
    case sendMail, previousFindMatch, palettePrevious, paletteNext
    case pinnedRow(Int), browserTab(Int), modelOption(Int), answerOption(Int)

    static let numbers = 1...9

    enum Scope: String, CaseIterable, Sendable {
        case window = "Window"
        case composer = "Composer"
        case terminal = "Terminal"
        case browser = "Browser"
        case images = "Images"
        case mail = "Mail"
        case findBar = "Find bar"
        case palette = "Command palette"
        case models = "Select model"
        case question = "Question"

        var title: String { L10n.string(rawValue) }
        var hasTextBoxes: Bool { ![.images, .models, .question].contains(self) }

        func meets(_ other: Self) -> Bool { self == other || ![self, other].allSatisfy([.models, .question, .images].contains) }
    }

    struct Definition {
        var scope: Scope
        var title: String
        var chords: [WindowsKeyChord]

        init(_ scope: Scope, _ title: String, _ chords: WindowsKeyChord...) {
            self.scope = scope
            self.title = title
            self.chords = chords
        }
    }

    static let all: [Self] = [
        .settings, .palette, .help, .newTask, .newWindow, .toggleSidebar, .searchTasks, .previousTask, .nextTask,
        .nextTaskNeedingAttention, .toggleActivityView, .togglePinned, .markUnread, .rename, .archive, .toggleSessionRail,
        .toggleSidePanel, .toggleTerminal, .openModelMenu, .back, .forward, .newTab, .closeTab, .reopenClosedTab,
        .togglePinTab, .nextTab, .previousTab, .splitRight, .splitDown, .closePane, .maximizePane, .focusLeft, .focusRight, .focusUp, .focusDown,
        .conversationFind, .nextResult, .previousResult, .surfaceChat, .surfaceReview, .surfaceTerminal, .surfaceBrowser,
        .actualSize, .zoomIn, .zoomOut
    ] + (1...9).map { .pinnedRow($0) } + [
        .composerSend, .composerAlternate, .composerNewline, .acceptSuggestion, .complete, .previousSuggestion, .nextSuggestion,
        .leaveBash, .attachSelection,
        .browserNew, .browserClose, .browserReopen, .browserNext, .browserPrevious, .browserFind, .browserFindNext,
        .browserFindPrevious, .browserAddress, .browserReload, .browserHardReload, .browserBack, .browserForward,
        .browserZoomIn, .browserZoomOut, .browserReset, .browserPrint, .browserDevTools
    ] + (1...9).map { .browserTab($0) } + [
        .imageCopy, .imagePrevious, .imageNext, .imageZoomIn, .imageZoomOut, .imageFit, .markupUndo, .sendMail,
        .previousFindMatch, .palettePrevious, .paletteNext
    ] + numbers.map { .modelOption($0) } + numbers.map { .answerOption($0) }

    var id: String {
        switch self {
        case let .pinnedRow(number): "pinnedRow.\(number)"
        case let .browserTab(number): "browserTab.\(number)"
        case let .modelOption(number): "modelOption.\(number)"
        case let .answerOption(number): "answerOption.\(number)"
        default: String(describing: self)
        }
    }

    var scope: Scope { definition.scope }
    var title: String { L10n.string(definition.title) }

    func defaults(send: SendShortcut = .return) -> [WindowsKeyChord] {
        guard send != .return else { return definition.chords }
        return switch self {
        case .composerSend: [WindowsKeyChord(WindowsKeyChord.enter, control: true)]
        case .composerAlternate: [WindowsKeyChord(WindowsKeyChord.enter, control: true, shift: true)]
        default: definition.chords
        }
    }

    var definition: Definition {
        typealias Chord = WindowsKeyChord
        return switch self {
        case .settings: .init(.window, "Settings", Chord(0xBC, control: true))
        case .palette: .init(.window, "Command palette", .letter("K"))
        case .help: .init(.window, "Yardlet Help", Chord(0x70))
        case .newTask: .init(.window, "New task", .letter("N"))
        case .newWindow: .init(.window, "New window", .letter("N", shift: true))
        case .toggleSidebar: .init(.window, "Show sidebar", Chord(0xDC, control: true), .letter("B"))
        case .searchTasks: .init(.window, "Search tasks", .letter("F", shift: true))
        case .previousTask: .init(.window, "Previous task", Chord(0xDB, control: true, shift: true))
        case .nextTask: .init(.window, "Next task", Chord(0xDD, control: true, shift: true))
        case .nextTaskNeedingAttention: .init(.window, "Next task needing attention", .letter("A", alt: true))
        case .toggleActivityView: .init(.window, "View activity", .letter("U", alt: true))
        case .togglePinned: .init(.window, "Pin task", .letter("P", alt: true))
        case .markUnread: .init(.window, "Mark task as unread", .letter("U", shift: true))
        case .rename: .init(.window, "Rename task", Chord(0x71))
        case .archive: .init(.window, "Archive task", .letter("A", shift: true))
        case .toggleSessionRail: .init(.window, "Show session rail", .letter("I", alt: true))
        case .toggleSidePanel: .init(.window, "Show side panel", .letter("B", alt: true))
        case .toggleTerminal: .init(.window, "Show terminal", .letter("J"), Chord(0xC0, control: true))
        case .openModelMenu: .init(.window, "Select model", .letter("M", shift: true))
        case .back: .init(.window, "Back", Chord(0x25, alt: true))
        case .forward: .init(.window, "Forward", Chord(0x27, alt: true))
        case .newTab: .init(.window, "New Tab", .letter("T"))
        case .closeTab: .init(.window, "Close Tab", .letter("W"))
        case .reopenClosedTab: .init(.window, "Reopen Closed Tab", .letter("T", shift: true))
        case .togglePinTab: .init(.window, "Pin Tab")
        case .nextTab: .init(.window, "Show Next Tab", Chord(Chord.tab, control: true), Chord(0x22, control: true))
        case .previousTab:
            .init(.window, "Show Previous Tab", Chord(Chord.tab, control: true, shift: true), Chord(0x21, control: true))
        case .splitRight: .init(.window, "Split pane right", .letter("D", shift: true))
        case .splitDown: .init(.window, "Split pane down", .letter("D", shift: true, alt: true))
        case .closePane: .init(.window, "Close pane", .letter("W", alt: true))
        case .maximizePane: .init(.window, "Maximize pane", Chord(Chord.enter, control: true, alt: true))
        case .focusLeft: .init(.window, "Focus pane left", Chord(0x25, control: true, alt: true))
        case .focusRight: .init(.window, "Focus pane right", Chord(0x27, control: true, alt: true))
        case .focusUp: .init(.window, "Focus pane above", Chord(0x26, control: true, alt: true))
        case .focusDown: .init(.window, "Focus pane below", Chord(0x28, control: true, alt: true))
        case .conversationFind: .init(.window, "Find", .letter("F"))
        case .nextResult: .init(.window, "Next result", Chord(0x72))
        case .previousResult: .init(.window, "Previous result", Chord(0x72, shift: true))
        case .surfaceChat: .init(.window, "Chat", .letter("1"))
        case .surfaceReview: .init(.window, "Review", .letter("2"))
        case .surfaceTerminal: .init(.window, "Terminal", .letter("3"))
        case .surfaceBrowser: .init(.window, "Browser", .letter("4"))
        case .actualSize: .init(.window, "Actual Size", .letter("0"))
        case .zoomIn: .init(.window, "Zoom In", Chord(0xBB, control: true), Chord(0xBB, control: true, shift: true))
        case .zoomOut: .init(.window, "Zoom Out", Chord(0xBD, control: true))
        case let .pinnedRow(number):
            .init(.window, L10n.format("Open pinned item %lld", Int64(number)), Chord(0x30 + Int32(number), alt: true))
        case .composerSend: .init(.composer, "Send or allow once", Chord(Chord.enter))
        case .composerAlternate: .init(.composer, "Send alternate follow-up", Chord(Chord.enter, control: true))
        case .composerNewline: .init(.composer, "Insert newline", Chord(Chord.enter, shift: true))
        case .acceptSuggestion: .init(.composer, "Accept suggestion", Chord(0x27))
        case .complete: .init(.composer, "Complete selection", Chord(Chord.tab))
        case .previousSuggestion: .init(.composer, "Previous suggestion", Chord(0x26))
        case .nextSuggestion: .init(.composer, "Next suggestion", Chord(0x28))
        case .leaveBash: .init(.composer, "Leave shell mode", Chord(0x08))
        case .attachSelection: .init(.terminal, "Attach Selection to Message", .letter("L", shift: true))
        case .browserNew: .init(.browser, "New Tab", .letter("T"))
        case .browserClose: .init(.browser, "Close Tab", .letter("W"), Chord(0x73, control: true))
        case .browserReopen: .init(.browser, "Reopen Closed Tab", .letter("T", shift: true))
        case .browserNext: .init(.browser, "Show Next Tab", Chord(Chord.tab, control: true), Chord(0x22, control: true))
        case .browserPrevious:
            .init(.browser, "Show Previous Tab", Chord(Chord.tab, control: true, shift: true), Chord(0x21, control: true))
        case .browserFind: .init(.browser, "Find", .letter("F"))
        case .browserFindNext: .init(.browser, "Find next", .letter("G"), Chord(0x72))
        case .browserFindPrevious: .init(.browser, "Find previous", .letter("G", shift: true), Chord(0x72, shift: true))
        case .browserAddress: .init(.browser, "Focus address field", .letter("L"), Chord(0x44, alt: true))
        case .browserReload: .init(.browser, "Reload", .letter("R"), Chord(0x74))
        case .browserHardReload:
            .init(.browser, "Reload ignoring cache", .letter("R", shift: true), Chord(0x74, control: true), Chord(0x74, shift: true))
        case .browserBack: .init(.browser, "Back", Chord(0x25, alt: true))
        case .browserForward: .init(.browser, "Forward", Chord(0x27, alt: true))
        case .browserZoomIn: .init(.browser, "Zoom in", Chord(0xBB, control: true), Chord(0xBB, control: true, shift: true))
        case .browserZoomOut: .init(.browser, "Zoom out", Chord(0xBD, control: true))
        case .browserReset: .init(.browser, "Reset zoom", .letter("0"))
        case .browserPrint: .init(.browser, "Print", .letter("P"))
        case .browserDevTools: .init(.browser, "Developer tools", Chord(0x7B), .letter("I", shift: true))
        case let .browserTab(number):
            .init(.browser, number == 9 ? "Last browser tab" : L10n.format("Browser tab %lld", Int64(number)),
                  Chord(0x30 + Int32(number), control: true))
        case .imageCopy: .init(.images, "Copy", .letter("C"))
        case .imagePrevious: .init(.images, "Previous image", Chord(0x25))
        case .imageNext: .init(.images, "Next image", Chord(0x27))
        case .imageZoomIn: .init(.images, "Zoom in", Chord(0xBB, control: true), Chord(0xBB, control: true, shift: true))
        case .imageZoomOut: .init(.images, "Zoom out", Chord(0xBD, control: true))
        case .imageFit: .init(.images, "Fit to window", .letter("0"))
        case .markupUndo: .init(.images, "Undo markup", .letter("Z"))
        case .sendMail: .init(.mail, "Send mail", Chord(Chord.enter, control: true))
        case .previousFindMatch: .init(.findBar, "Previous result", Chord(Chord.enter, shift: true))
        case .palettePrevious: .init(.palette, "Previous command", Chord(0x26))
        case .paletteNext: .init(.palette, "Next command", Chord(0x28))
        case let .modelOption(number):
            .init(.models, L10n.format("Select model %lld", Int64(number)), Chord(0x30 + Int32(number)))
        case let .answerOption(number):
            .init(.question, L10n.format("Select option %lld", Int64(number)), Chord(0x30 + Int32(number)))
        }
    }
}

extension WindowsShortcut {
    func standing(canSelectTab: Bool) -> Self {
        switch self {
        case .nextTab where !canSelectTab: .nextTask
        case .previousTab where !canSelectTab: .previousTask
        default: self
        }
    }
}

struct WindowsShortcutTable: Equatable, Sendable {
    enum Proposal: Equatable {
        case ready
        case conflicts([WindowsShortcut])
        case refused(String)
    }

    static let standard = Self()

    let overrides: [String: String]
    private let holders: [WindowsKeyChord: [WindowsShortcut]]
    private let commands: [WindowsKeyChord: [WindowsShortcut]]

    init(overrides: [String: String] = [:]) {
        self.overrides = overrides
        var holders: [WindowsKeyChord: [WindowsShortcut]] = [:]
        for command in WindowsShortcut.all {
            guard let chord = overrides[command.id].flatMap(WindowsKeyChord.init(notation:)),
                  holders[chord]?.contains(where: { $0.scope.meets(command.scope) }) != true else { continue }
            holders[chord, default: []].append(command)
        }
        self.holders = holders
        var commands: [WindowsKeyChord: [WindowsShortcut]] = [:]
        for command in WindowsShortcut.all {
            for chord in Self.chords(for: command, overrides: overrides, holders: holders, send: .return) {
                commands[chord, default: []].append(command)
            }
        }
        self.commands = commands
    }

    private static func chords(for command: WindowsShortcut, overrides: [String: String],
                               holders: [WindowsKeyChord: [WindowsShortcut]], send: SendShortcut) -> [WindowsKeyChord] {
        let defaults = command.defaults(send: send)
        let chords = overrides[command.id].map { [WindowsKeyChord(notation: $0)].compactMap(\.self) } ?? defaults
        guard !holders.isEmpty, command.scope != .composer || overrides[command.id] != nil else { return chords }
        return chords.filter { chord in
            guard let holder = holders[chord]?.first(where: { $0.scope.meets(command.scope) }), holder != command
            else { return true }
            return defaults.contains(chord) && holder.defaults(send: send).contains(chord)
        }
    }

    func isCustomized(_ command: WindowsShortcut) -> Bool { overrides[command.id] != nil }

    func chords(for command: WindowsShortcut, send: SendShortcut = .return) -> [WindowsKeyChord] {
        Self.chords(for: command, overrides: overrides, holders: holders, send: send)
    }

    func commands(for chord: WindowsKeyChord, in scope: WindowsShortcut.Scope) -> [WindowsShortcut] {
        commands[chord]?.filter { $0.scope == scope } ?? []
    }

    func number(_ chord: WindowsKeyChord, in scope: WindowsShortcut.Scope) -> Int? {
        let chord = chord.choice.map { WindowsKeyChord(0x30 + Int32($0)) } ?? chord
        return commands(for: chord, in: scope).lazy.compactMap { command in
            switch command {
            case let .modelOption(number), let .answerOption(number): number
            default: nil
            }
        }.first
    }

    func actsOnce(_ chord: WindowsKeyChord) -> Bool {
        let once: [WindowsShortcut] = [
            .archive, .closeTab, .closePane, .newWindow, .splitRight, .splitDown, .browserClose, .help, .newTab, .browserNew,
            .togglePinTab, .togglePinned, .rename, .markUnread, .toggleSidebar, .toggleActivityView, .toggleSessionRail, .toggleSidePanel, .toggleTerminal,
            .maximizePane, .surfaceReview, .surfaceTerminal, .surfaceBrowser, .browserPrint, .browserDevTools, .sendMail
        ]
        return commands[chord]?.contains(where: once.contains) == true
    }

    func displayText(for command: WindowsShortcut, send: SendShortcut = .return) -> String? {
        chords(for: command, send: send).first?.displayText
    }

    func allKeys(for command: WindowsShortcut, send: SendShortcut) -> String? {
        let chords = chords(for: command, send: send)
        return chords.isEmpty ? nil : chords.map(\.displayText).joined(separator: " / ")
    }

    func proposal(_ chord: WindowsKeyChord?, for command: WindowsShortcut, send: SendShortcut) -> Proposal {
        guard let chord else { return .ready }
        let isOwnDefault = command.defaults(send: send).contains(chord)
        if !isOwnDefault, let refusal = chord.refusal(in: command.scope) { return .refused(refusal) }
        if !isOwnDefault, let fixed = WindowsFixedKey.holding(chord, in: command.scope) {
            return .refused(L10n.format("%1$@ is a fixed key: %2$@.", chord.displayText, fixed.name))
        }
        let conflicts = WindowsShortcut.all.filter { other in
            other != command && other.scope.meets(command.scope) && (!isOwnDefault || isCustomized(other))
                && chords(for: other, send: send).contains(chord)
        }
        return conflicts.isEmpty ? .ready : .conflicts(conflicts)
    }

    func assigning(_ chord: WindowsKeyChord?, to command: WindowsShortcut, send: SendShortcut,
                   replacing others: [WindowsShortcut] = []) -> Self {
        var next = overrides
        for other in others { next[other.id] = "" }
        next[command.id] = chord == command.defaults(send: send).first ? nil : chord?.notation ?? ""
        return Self(overrides: next)
    }

    func restoring(_ command: WindowsShortcut) -> Self {
        var next = overrides
        next[command.id] = nil
        return Self(overrides: next)
    }
}

@Observable
final class WindowsShortcutPreferences: Sendable {
    static let key = "YardletWindowsKeyboardShortcuts"
    static let shared = WindowsShortcutPreferences(defaults: .yardlet)

    private let state: Mutex<WindowsShortcutTable>
    nonisolated(unsafe) private let defaults: UserDefaults

    init(defaults: UserDefaults) {
        self.defaults = defaults
        state = Mutex(WindowsShortcutTable(overrides: defaults.dictionary(forKey: Self.key) as? [String: String] ?? [:]))
    }

    var table: WindowsShortcutTable {
        access(keyPath: \.table)
        return state.withLock { $0 }
    }

    @MainActor
    func save(_ table: WindowsShortcutTable) {
        guard table != state.withLock({ $0 }) else { return }
        withMutation(keyPath: \.table) { state.withLock { $0 = table } }
        defaults.set(table.overrides, forKey: Self.key)
    }
}

extension WindowsShortcut {
    var keys: String? { WindowsShortcutPreferences.shared.table.displayText(for: self) }

    func named(_ title: String) -> String { keys.map { "\(title) (\($0))" } ?? title }
}

extension SendShortcut {
    var sendSymbol: String { WindowsShortcutPreferences.shared.table.displayText(for: .composerSend, send: self) ?? "" }
    var alternateSymbol: String {
        WindowsShortcutPreferences.shared.table.displayText(for: .composerAlternate, send: self) ?? ""
    }
    var sendKeyName: String { sendSymbol }
    var alternateKeyName: String { alternateSymbol }
}
