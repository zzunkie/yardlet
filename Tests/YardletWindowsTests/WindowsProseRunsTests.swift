import Foundation
import Testing
@testable import NativeHarnessClient

struct WindowsProseRunsTests {
    private static let pieces = [
        "Plain words that go on for a while, with nothing else in them.",
        "Some **bold words** and *slanted* ones, then ***both*** and ~~gone~~.",
        "Run `swift build` and then `swift test --filter Prose`, please.",
        "See [the forum thread](https://forums.swift.org/t/1) and [another **bold** one](https://example.com/a?b=c) here.",
        "Go to https://example.com/a/long/path?with=words and then www.example.com, or write to dana@example.com today.",
        "\u{ADF8}\u{B798}\u{C11C} **\u{BA3C}\u{C800}** `\u{D655}\u{C778}`\u{D569}\u{B2C8}\u{B2E4}. "
            + "\u{B2E4}\u{C74C}\u{C740} [\u{D398}\u{C774}\u{C9C0}](https://example.com)\u{C785}\u{B2C8}\u{B2E4}(3\u{BC88}).",
        "A family \u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467} and **\u{1F44D}\u{1F3FD} one** "
            + "with e\u{301}t\u{E9} \u{AC00}\u{1F468}\u{200D}\u{1F4BB}\u{B098}.",
        "One line\nand *another\nline* with `code`",
        "Two * three ** four `five and [six](seven"
    ]

    private func runs(_ markdown: String, joins: Bool, after old: ProseRuns = ProseRuns()) -> ProseRuns {
        ProseRuns(TranscriptInlineContent(line: markdown).attributed, joins: joins, after: old) { $0 }
    }

    private func grow(_ parts: [String], joins: Bool) -> (shown: ProseRuns, drawn: [ProseRuns.Piece], made: Int) {
        var shown = ProseRuns(), drawn: [ProseRuns.Piece] = [], made = 0
        for part in parts {
            let next = runs(part, joins: joins, after: shown), change = shown.show(next)
            var index = change.kept
            if let changed = change.changed {
                #expect(drawn[index].intent == changed.intent)
                #expect((drawn[index].link == nil) == (changed.link == nil))
                drawn[index] = changed
                index += 1
            }
            drawn.replaceSubrange(index..<(index + change.gone), with: change.new)
            made += change.new.count
            #expect(drawn == next.pieces)
        }
        return (shown, drawn, made)
    }

    private func growing(_ text: String, by step: Int) -> [String] {
        let scalars = Array(text.unicodeScalars)
        return (stride(from: 1, to: scalars.count, by: step).map { Array(scalars[..<$0]) } + [scalars]).map { part in
            var text = String.UnicodeScalarView()
            text.append(contentsOf: part)
            return String(text)
        }
    }

    @Test(arguments: pieces) func aGrownTextEqualsTheOneDrawnAtOnce(_ markdown: String) {
        for joins in [false, true] {
            let whole = runs(markdown, joins: joins)
            for step in [1, 3, 7] {
                let grown = grow(growing(markdown, by: step), joins: joins)
                #expect(grown.drawn == whole.pieces)
                #expect(grown.shown == whole)
            }
            #expect(whole.pieces.map(\.shown).joined() == (joins ? WholeWords.joined(whole.text) : whole.text))
            #expect(whole.text == TranscriptInlineContent(line: markdown).plainText)
        }
    }

    @Test func plainWordsGrowInOneRun() {
        let text = String(repeating: "Some words of a long paragraph. ", count: 100) + "End."
        let grown = grow(growing(text, by: 40), joins: true)
        #expect(grown.made == 1)
        #expect(grown.shown.plain?.text == text)
    }

    @Test func aFinishedLinkIsKeptWhileTheTextAfterItGrows() {
        let start = "See [the page](https://example.com) now"
        var shown = runs(start, joins: true)
        let change = shown.show(runs(start + " and **later**", joins: true, after: shown))
        #expect(change.kept == 2)
        #expect(change.changed?.text == " now and ")
        #expect(change.gone == 0)
        #expect(change.new.map(\.text) == ["later"])
    }

    @Test func aGrowingAddressStaysOneLink() {
        var shown = runs("Go to https://example.com/a", joins: true)
        let change = shown.show(runs("Go to https://example.com/abc", joins: true, after: shown))
        #expect(change.kept == 1)
        #expect(change.changed?.link == URL(string: "https://example.com/abc"))
        #expect(change.gone == 0 && change.new.isEmpty)
    }

    @Test func aChangeInTheMiddleLeavesTheEndAlone() {
        var shown = runs("one `a.swift` two **three**", joins: true)
        let next = ProseRuns(TranscriptInlineContent(line: "one [a.swift](https://example.com) two **three**").attributed,
                             joins: true, after: shown) { $0 }
        let change = shown.show(next)
        #expect(change.kept == 1 && change.gone == 1 && change.new.count == 1)
    }

    @Test func theSameTextDrawsNothing() {
        var shown = runs(Self.pieces[3], joins: true)
        let change = shown.show(runs(Self.pieces[3], joins: true, after: shown))
        #expect(change.changed == nil && change.gone == 0 && change.new.isEmpty)
    }
}
