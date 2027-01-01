import Foundation
import UWP
import WinAppSDK
import WinUI

@MainActor
final class NoteBoxPaint {
    private struct Inks: Equatable {
        var size: Float
        var text: UWP.Color
        var pale: UWP.Color?
        var codeName: String
    }

    private struct Given: Equatable {
        var place: Int
        var look: NoteSpans.Look
    }

    private static let linesAtOnce = 50
    private static let leastDifference: Float = 0.2

    private let box: RichEditBox
    private var spans = NoteSpans()
    private var inks: Inks?
    private var given: Given?
    private var hasNewCodeFont = false
    private var isOn = false
    private var next: Task<Void, Never>?
    private(set) var isPainting = false
    var onPainted: @MainActor () -> Void = {}
    var mayPaint: @MainActor () -> Bool = { true }

    init(_ box: RichEditBox) { self.box = box }

    func put(_ text: String) {
        next?.cancel()
        given = nil
        hasNewCodeFont = false
        isOn = text.utf16.count <= NoteBoxText.styledLetters
        spans.put(isOn ? text : "")
    }

    func take(_ text: String) {
        given = nil
        guard isOn else { return }
        guard text.utf16.count <= NoteBoxText.styledLetters * 3 / 2 else { return isOn = false }
        spans.take(text)
    }

    func lookAgain() {
        spans.forget()
        settle()
    }

    func renew() {
        if inks != nil, !spans.isFresh || !spans.isWaiting { spans.forget() }
        given = nil
        settle()
    }

    func settle() {
        next?.cancel()
        guard isOn, box.isLoaded, mayPaint() else { return }
        guard let inks = lookAtInks(), let document = box.document else { return }
        if spans.isWaiting {
            let isFresh = spans.isFresh, pieces = spans.next(Self.linesAtOnce)
            let wrong = isFresh ? pieces : pieces.filter {
                (hasNewCodeFont && $0.look.size == .code) || !shows($0, in: inks)
            }
            if !spans.isWaiting { hasNewCodeFont = false }
            if !wrong.isEmpty {
                isPainting = true
                let hadSteps = (try? document.canUndo()) ?? false
                _ = try? document.batchDisplayUpdates()
                try? document.beginUndoGroup()
                for piece in wrong { give(piece.look, to: range(piece.range)?.characterFormat, in: inks) }
                try? document.endUndoGroup()
                _ = try? document.applyDisplayUpdates()
                if isFresh || !hadSteps { try? document.clearUndoRedoHistory() }
                isPainting = false
                onPainted()
            }
        }
        settleCaret(in: inks)
        guard spans.isWaiting else { return }
        next = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(20))
            if !Task.isCancelled { self?.settle() }
        }
    }

    private func settleCaret(in inks: Inks) {
        guard let selection = box.document.selection, selection.startPosition == selection.endPosition,
              let look = spans.lookOfEmptyLine(at: Int(selection.startPosition)) else { return given = nil }
        let now = Given(place: Int(selection.startPosition), look: look)
        guard now != given, let caret = selection.characterFormat, !shows(look, caret, in: inks) else { return }
        given = now
        give(look, to: caret, in: inks)
    }

    func caretMoved() {
        guard isOn, box.isLoaded, !isPainting, mayPaint(), !spans.isWaiting, let inks = readInks() else { return }
        guard inks == self.inks else { return settle() }
        settleCaret(in: inks)
    }

    private func lookAtInks() -> Inks? {
        guard let now = readInks() else { return nil }
        if let inks, now != inks {
            spans.forget()
            if now.codeName != inks.codeName { hasNewCodeFont = true }
        }
        inks = now
        return now
    }

    private func range(_ range: NSRange) -> AnyITextRange? {
        try? box.document.getRange(Int32(range.location), Int32(NSMaxRange(range)))
    }

    private func give(_ look: NoteSpans.Look, to words: AnyITextCharacterFormat?, in inks: Inks) {
        guard let words, let plain = try? box.document.getDefaultCharacterFormat(),
              let format = try? plain.getClone() else { return }
        format.size = Self.points(look, in: inks)
        format.weight = Self.weight(look)
        if look.size == .code { format.name = inks.codeName }
        if look.isPale, let pale = inks.pale { format.foregroundColor = pale }
        if look.isStruck { format.strikethrough = .on }
        try? words.setClone(format)
    }

    private func shows(_ piece: NoteSpans.Piece, in inks: Inks) -> Bool {
        var place = piece.range.location
        while place < NSMaxRange(piece.range) {
            guard let run = range(NSRange(location: place, length: 1)) else { return true }
            _ = try? run.expand(.characterFormat)
            guard let words = run.characterFormat, shows(piece.look, words, in: inks) else { return false }
            place = max(place + 1, Int(run.endPosition))
        }
        return true
    }

    private func shows(_ look: NoteSpans.Look, _ words: AnyITextCharacterFormat, in inks: Inks) -> Bool {
        abs(words.size - Self.points(look, in: inks)) < Self.leastDifference
            && abs(words.weight - Self.weight(look)) < 50 && (words.strikethrough == .on) == look.isStruck
            && words.foregroundColor == (look.isPale ? inks.pale ?? inks.text : inks.text)
    }

    private static func points(_ look: NoteSpans.Look, in inks: Inks) -> Float {
        let size = switch look.size {
        case .title: Double(DesignTypeMetrics.writingTitle)
        case .section: Double(DesignTypeMetrics.writingSection)
        case .minor: Double(DesignTypeMetrics.writingMinor)
        case .body: Double(DesignTypeMetrics.writingBody)
        case .code: Double(DesignTypeMetrics.control)
        }
        return inks.size * Float(size / Double(DesignTypeMetrics.writingBody))
    }

    private static func weight(_ look: NoteSpans.Look) -> Int32 {
        look.size == .title ? 700 : look.isStrong ? 600 : 400
    }

    private func readInks() -> Inks? {
        guard let format = try? box.document.getDefaultCharacterFormat() else { return nil }
        let base = WindowsThemeSurface.canvas.native(in: WindowsTheme.isDark ? .dark : .light)
        let ground = ThemeTone(WindowsTheme.canvas.color).over(base)
        let pale = WindowsTheme.isContrast ? nil : UWP.Color(ThemeTone(WindowsTheme.secondaryText.color).over(ground))
        let codeFont = CodeFont.shared.value.name
        return Inks(size: format.size, text: format.foregroundColor, pale: pale,
                    codeName: codeFont.isEmpty ? "Consolas" : codeFont)
    }
}
