import Foundation
import UWP
import WinAppSDK
import WindowsFoundation
import WinUI

@MainActor
final class FileEditorPaint {
    private static let undoLimit: UInt32 = 1_000
    private nonisolated static let portionTime = 50.0
    private nonisolated static let leastPortion = 100
    private static let mostUndoSteps = 40
    private static let statesKept = 40
    private static let partsKept = 400_000
    private static let longestWait = 1.0
    private static let lookedAround = 80

    private let box: RichEditBox
    private let read: @MainActor () -> String
    private var colors: FileColors
    private var wanted: (shown: String, tokens: [FileColors.Token])?
    private var isLoaded = false
    private var isWaiting = false
    private var portion = 200
    private var undoPortion: Int?
    private(set) var isComposing = false
    private var keepsRedo = false
    private var painted: Set<Int> = []
    private var hasOldInks = false
    private var sinceInks: Set<Int> = []
    private var states: [(text: Int, colors: FileColors.Painted)] = []
    private var stepped: (text: String, back: Bool)?
    private var next: Task<Void, Never>?
    private var inks: Inks?
    private var askedColor: UWP.Color?
    private var askedAt: Date?
    private var hasLaidOut = false
    private var laidOut: EventCleanup?
    private(set) var isPainting = false
    var keepingPlace: @MainActor (() -> Void) -> Void = { $0() }

    init(_ box: RichEditBox, count: Int, read: @escaping @MainActor () -> String) {
        self.box = box
        self.read = read
        colors = FileColors(count: count)
        box.document.undoLimit = 0
        box.loaded.addHandler { [weak self] _, _ in self?.appeared() }
        box.textCompositionStarted.addHandler { [weak self] _, _ in self?.isComposing = true }
        box.textCompositionEnded.addHandler { [weak self] _, _ in
            self?.isComposing = false
            self?.paint()
        }
        box.actualThemeChanged.addHandler { [weak self] _, _ in
            Task { @MainActor in
                self?.inks = nil
                self?.paint()
            }
        }
        WindowsTheme.followColors(self) { [weak self] in
            Task { @MainActor in
                guard let self, self.box.isLoaded else { return }
                self.paint()
            }
        }
    }

    func edited(from old: String, to new: String) {
        keepSteps()
        keepsRedo = canStep(back: false)
        let isStep = keepsRedo || stepped?.text.isSameText(as: new) == true
        let isBack = stepped?.back ?? true
        stepped = nil
        if isStep {
            let text = Self.key(new)
            guard painted.contains(text) else {
                let change = EditableFileText.change(from: old, to: new)
                if hasOldInks, isBack, !sinceInks.contains(text),
                   !change.words.isEmpty || showsOldInk(around: change.range.lowerBound, in: new) {
                    forgetPainted()
                    keepsRedo = false
                }
                return colors.forget()
            }
            return colors.restored(to: states.last { $0.text == text }?.colors)
        }
        if hasOldInks, !painted.isEmpty { sinceInks.insert(Self.key(new)) }
        colors.edited(from: Array(old.utf16), to: Array(new.utf16), caret: Int(box.document.selection.endPosition))
    }

    func show(_ tokens: [FileColors.Token], in shown: String) {
        wanted = (shown, tokens)
        undoPortion = nil
        isWaiting = true
        paint()
    }

    func finish() {
        guard box.document.undoLimit == 0 else { return }
        if isWaiting { paint(all: true) }
        keepSteps()
    }

    func paint(all: Bool = false) {
        var goesOn = false
        defer { if !goesOn { keepSteps() } }
        takeColors()
        guard isLoaded, isWaiting, let wanted, colors.isRestored || (!isComposing && !keepsRedo && !box.isReadOnly),
              let inks, let document = box.document, read().isSameText(as: wanted.shown) else { return }
        guard hasNewDefault() else { return goesOn = true }
        next?.cancel()
        let started = Date()
        let change = colors.change(to: wanted.tokens, count: wanted.shown.utf16.count) { left in
            guard !all, document.undoLimit > 0 else { return all ? left : portion }
            let least = undoPortion ?? left / Self.mostUndoSteps
            undoPortion = least
            return max(portion, least)
        }
        isWaiting = colors.isPartlyColored
        if !isWaiting { remember(wanted.shown, colored: wanted.tokens) }
        guard let change else { return }
        isPainting = true
        defer { isPainting = false }
        let begun = ContinuousClock.now
        keepingPlace {
            _ = try? document.batchDisplayUpdates()
            try? document.beginUndoGroup()
            color(change.range, inks.text)
            for token in change.tokens { color(token.range, inks.kinds[token.kind.rawValue]) }
            try? document.endUndoGroup()
            _ = try? document.applyDisplayUpdates()
        }
        let spent = Int(Date().timeIntervalSince(started) * 1_000)
        QAEventLog.shared.write("files: colored \(change.tokens.count) parts of \(change.range.length) characters in \(spent) ms")
        guard isWaiting else { return }
        portion = Self.portion(after: change.tokens.count, in: begun.duration(to: .now))
        goesOn = true
        next = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(20))
            if !Task.isCancelled { self?.paint() }
        }
    }

    nonisolated static func portion(after parts: Int, in time: Duration) -> Int {
        let wanted = Double(parts) * portionTime / max(1, time / .milliseconds(1))
        return max(leastPortion, Int(min(wanted, Double(parts) * 4)))
    }

    func step(back: Bool) {
        guard !box.isReadOnly else { return }
        let before = read()
        defer { if !read().isSameText(as: before) { stepped = (read(), back) } }
        var left = Self.undoLimit
        while left > 0, read().isSameText(as: before), move(back: back) { left -= 1 }
        guard !back else {
            if read().isSameText(as: before) { while left < Self.undoLimit, move(back: false) { left += 1 } }
            return
        }
        let reached = read()
        while left > 0, !reached.isSameText(as: before), move(back: false) {
            left -= 1
            guard read().isSameText(as: reached) else {
                _ = move(back: true)
                return
            }
        }
    }

    private func remember(_ shown: String, colored tokens: [FileColors.Token]) {
        let text = Self.key(shown)
        painted.insert(text)
        states.removeAll { $0.text == text }
        states.append((text, .init(tokens: tokens, count: shown.utf16.count)))
        var parts = states.reduce(0) { $0 + $1.colors.tokens.count }
        while states.count > 1, states.count > Self.statesKept || parts > Self.partsKept {
            parts -= states.removeFirst().colors.tokens.count
        }
    }

    private static func key(_ text: String) -> Int {
        var hasher = Hasher(), text = text
        text.withUTF8 { hasher.combine(bytes: UnsafeRawBufferPointer($0)) }
        return hasher.finalize()
    }

    private func canStep(back: Bool) -> Bool {
        (try? back ? box.document.canUndo() : box.document.canRedo()) ?? false
    }

    private func move(back: Bool) -> Bool {
        guard canStep(back: back) else { return false }
        return (try? back ? box.document.undo() : box.document.redo()) != nil
    }

    private func appeared() {
        guard !isLoaded else { return paint() }
        isLoaded = true
        paint()
    }

    private func keepSteps() {
        guard isLoaded, box.document.undoLimit == 0 else { return }
        box.document.undoLimit = Self.undoLimit
    }

    private func takeColors() {
        let shown = Self.inks()
        guard shown != inks else { return }
        inks = shown
        hasOldInks = box.document.undoLimit > 0
        colors.forget()
        forgetPainted()
        undoPortion = nil
        isWaiting = true
        keepsRedo = false
    }

    private func hasNewDefault() -> Bool {
        let color = WindowsTheme.text.brush.color
        if askedColor == nil, isDefault(color) { askedColor = color }
        guard askedColor == color else {
            ask(for: color)
            return false
        }
        guard let askedAt else { return true }
        guard hasLaidOut && isDefault(color) || Date().timeIntervalSince(askedAt) >= Self.longestWait else { return false }
        stopWaiting()
        self.askedAt = nil
        return true
    }

    private func isDefault(_ color: UWP.Color) -> Bool {
        guard let now = try? box.document.getDefaultCharacterFormat()?.foregroundColor else { return true }
        return now.r == color.r && now.g == color.g && now.b == color.b
    }

    private func ask(for color: UWP.Color) {
        let now = Date()
        stopWaiting()
        askedColor = color
        askedAt = now
        hasLaidOut = false
        laidOut = box.layoutUpdated.addHandler { [weak self] _, _ in
            Task { @MainActor in
                guard let self, self.askedAt == now else { return }
                self.hasLaidOut = true
                self.paint()
            }
        }
        keepingPlace { box.foreground = SolidColorBrush(color) }
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.longestWait))
            guard let self, self.askedAt == now else { return }
            self.stopWaiting()
            self.paint()
        }
    }

    private func stopWaiting() {
        laidOut?.dispose()
        laidOut = nil
    }

    private func showsOldInk(around place: Int, in text: String) -> Bool {
        guard let inks else { return false }
        let units = Array(text.utf16)
        return (max(0, place - Self.lookedAround)..<min(units.count, place + Self.lookedAround)).contains { index in
            guard units[index] > 0x20, let letter = try? box.document.getRange(Int32(index), Int32(index + 1)),
                  let ink = letter.characterFormat?.foregroundColor, !isDefault(ink) else { return false }
            return !([inks.text] + inks.kinds).contains { $0.r == ink.r && $0.g == ink.g && $0.b == ink.b }
        }
    }

    private func forgetPainted() {
        painted = []
        states = []
        sinceInks = []
    }

    private func color(_ range: NSRange, _ color: UWP.Color) {
        guard let text = try? box.document.getRange(Int32(range.location), Int32(NSMaxRange(range))) else { return }
        text.characterFormat.foregroundColor = color
    }

    private struct Inks: Equatable {
        let text: UWP.Color
        let kinds: [UWP.Color]
    }

    private static func inks() -> Inks {
        let base = WindowsThemeSurface.canvas.native(in: WindowsTheme.isDark ? .dark : .light)
        let ground = ThemeTone(WindowsTheme.canvas.color).over(base)
        func solid(_ color: ThemeColor) -> UWP.Color { UWP.Color(ThemeTone(color.color).over(ground)) }
        return Inks(text: solid(WindowsTheme.text),
                    kinds: TranscriptCodeSyntax.Kind.allCases.map { solid(ConversationStyle.codeColor($0)) })
    }
}
