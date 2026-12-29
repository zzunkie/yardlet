import Foundation
import XCTest
@testable import NativeHarnessClient

final class BotDefinitionTests: XCTestCase {
    private static let example = """
    # A bot written by hand
    version: 1
    name: 하루
    look: {shape: bloom, color: ochre, eyes: smile}   # or look: face.png
    agent: agent-a
    device: Studio

    access:                  # nothing unless listed
      projects: all
      mail: [개인]
      calendar: true
      drive:
        read: [Notes]

    speaks_first: when_needed   # never · when_needed

    schedules:
      - name: 하루 정리
        when: 평일 11:00
        enabled: false
        task: 일정과 답할 메일을 보고, 오늘 내가 직접 할 일이 있을 때만 알려 줘
        retry: {times: 2}

    events:
      - when: mail.received
        from: [고객 담당자]
        task: |
          답할 것이 있으면
          초안을 써 둬
    future_section:
      nested: {kept: true}
      list:
        - one
        - two: 2
    """

    func testTheExampleReadsAndUnknownKeysSurviveAnEdit() throws {
        var document = try BotDefinitionDocument.parse(Self.example).get()
        let definition = document.definition
        XCTAssertEqual(definition.name, "하루")
        XCTAssertEqual(definition.look, .parts(shape: "bloom", color: "ochre", eyes: "smile"))
        XCTAssertEqual(definition.agent, "agent-a")
        XCTAssertEqual(definition.access["projects"], .all)
        XCTAssertEqual(definition.access["mail"], BotAccessGrant(isAll: false, names: ["개인"]))
        XCTAssertEqual(definition.access["calendar"], .all)
        XCTAssertEqual(definition.access["drive.read"], BotAccessGrant(isAll: false, names: ["Notes"]))
        XCTAssertEqual(definition.speaksFirst, .whenNeeded)
        XCTAssertEqual(definition.memoryCleanup, .daily)
        XCTAssertEqual(definition.schedules.map(\.isEnabled), [false])
        XCTAssertEqual(definition.schedules.first?.when, "평일 11:00")
        XCTAssertEqual(definition.events.first?.task, "답할 것이 있으면\n초안을 써 둬\n")
        XCTAssertTrue(definition.events.first?.isEnabled ?? false)

        document.update {
            $0.name = "하루 2"
            $0.access["mail"] = nil
            $0.events = []
        }
        let text = document.text
        let reread = try BotDefinitionDocument.parse(text).get()
        XCTAssertEqual(reread.definition.name, "하루 2")
        XCTAssertNil(reread.definition.access["mail"])
        XCTAssertEqual(reread.definition.access["drive.read"], BotAccessGrant(isAll: false, names: ["Notes"]))
        XCTAssertEqual(reread.root["future_section"]?.canonical, document.root["future_section"]?.canonical)
        XCTAssertEqual(reread.root["future_section"]?["nested"]?["kept"]?.scalar?.bool, true)
        XCTAssertEqual(reread.root["schedules"]?.items?.first?["retry"]?["times"]?.scalar?.int, 2)
        XCTAssertTrue(text.contains("# A bot written by hand"))
        XCTAssertTrue(text.contains("# never · when_needed"))
        XCTAssertFalse(text.contains("conversation"))
        XCTAssertEqual(BotYAMLSerializer.serialize(reread.root), text)
    }

    func testTheSubsetReadsEveryFormAndWritesItBack() throws {
        let text = """
        plain: hello world
        single: 'it''s # not a comment'
        double: "tab\\tand \\"quote\\" \\u00e9"
        number: 42
        yes: true
        nothing: ~
        empty:
        flow: [a, "b, c", {k: v}]
        nested: {a: [1, 2], b: {c: d}}
        compact:
        - x
        - y
        literal: |-
          line one
            indented
        folded: >
          one
          two

          three
        keep: |+
          kept

        items:
          - name: first
            on: true
          -
            name: second
          - - inner
            - list
        url: https://example.com/a:b
        long: first part
          second part
        """
        let root = try BotYAMLParser.parse(text)
        XCTAssertEqual(root["plain"]?.string, "hello world")
        XCTAssertEqual(root["single"]?.string, "it's # not a comment")
        XCTAssertEqual(root["double"]?.string, "tab\tand \"quote\" é")
        XCTAssertEqual(root["number"]?.scalar?.int, 42)
        XCTAssertEqual(root["yes"]?.scalar?.bool, true)
        XCTAssertTrue(root["nothing"]?.isNull ?? false)
        XCTAssertTrue(root["empty"]?.isNull ?? false)
        XCTAssertEqual(root["flow"]?.items?.count, 3)
        XCTAssertEqual(root["flow"]?.items?[1].string, "b, c")
        XCTAssertEqual(root["flow"]?.items?[2]["k"]?.string, "v")
        XCTAssertEqual(root["nested"]?["b"]?["c"]?.string, "d")
        XCTAssertEqual(root["compact"]?.items?.compactMap(\.string), ["x", "y"])
        XCTAssertEqual(root["literal"]?.string, "line one\n  indented")
        XCTAssertEqual(root["folded"]?.string, "one two\nthree\n")
        XCTAssertEqual(root["keep"]?.string, "kept\n\n")
        XCTAssertEqual(root["items"]?.items?.count, 3)
        XCTAssertEqual(root["items"]?.items?[0]["on"]?.scalar?.bool, true)
        XCTAssertEqual(root["items"]?.items?[1]["name"]?.string, "second")
        XCTAssertEqual(root["items"]?.items?[2].items?.compactMap(\.string), ["inner", "list"])
        XCTAssertEqual(root["url"]?.string, "https://example.com/a:b")
        XCTAssertEqual(root["long"]?.string, "first part second part")

        let written = BotYAMLSerializer.serialize(root)
        let reread = try BotYAMLParser.parse(written)
        XCTAssertEqual(reread.canonical, root.canonical, written)
        XCTAssertEqual(BotYAMLSerializer.serialize(reread), written)
    }

    func testMistakesNameTheirLine() {
        func line(_ text: String) -> Int? {
            guard case let .failure(failure) = BotDefinitionDocument.parse(text) else { return nil }
            return failure.diagnostics.first?.line
        }
        XCTAssertEqual(line("version: 1\nname: a\naccess:\n  mail: [a\n"), 4)
        XCTAssertEqual(line("version: 1\nname: a\n  agent: b\n"), 3)
        XCTAssertEqual(line("version: 1\nname: a\nname: b\n"), 3)
        XCTAssertEqual(line("version: 1\nname: a\n\tagent: b\n"), 3)
        XCTAssertEqual(line("version: 1\nname: a\nspeaks_first: sometimes\n"), 3)
        XCTAssertEqual(line("version: 1\nname: a\nschedules:\n  - task: no time\n"), 4)
        XCTAssertEqual(line("version: 1\nname: a\nschedules:\n  - when: daily\n    enabled: maybe\n"), 5)
        XCTAssertEqual(line("version: 1\nname: a\naccess:\n  mail: 3\n"), 4)
        XCTAssertEqual(line("version: 2\nname: a\n"), 1)
        XCTAssertEqual(line("version: 1\n"), 1)
        XCTAssertEqual(line("version: 1\nname: [a, b]\n"), 2)
    }

    func testAnUnknownLookFallsBackWithoutFailing() throws {
        func look(_ value: String) throws -> (BotLook, Int) {
            let document = try BotDefinitionDocument.parse("version: 1\nname: a\nlook: \(value)\n").get()
            return (document.definition.look, document.warnings.count)
        }
        XCTAssertEqual(try look("{shape: star, color: ochre, eyes: wink}").0, .parts(shape: "bloom", color: "ochre", eyes: "smile"))
        XCTAssertEqual(try look("{shape: star, color: ochre, eyes: wink}").1, 2)
        XCTAssertEqual(try look("{shape: ears, color: sea, eyes: dot}").0, .parts(shape: "ears", color: "sea", eyes: "dot"))
        XCTAssertEqual(try look("face.png").0, .image("face.png"))
        XCTAssertEqual(try look("../face.png").0, .standard)
        XCTAssertEqual(try look("rainbow").0, .standard)
        XCTAssertEqual(try look("[1, 2]").0, .standard)
    }

    func testWideningNeedsApprovalAndNarrowingDoesNot() throws {
        let base = try BotDefinitionDocument.parse("""
            version: 1
            name: a
            agent: one
            access:
              mail: [work]
            schedules:
              - name: morning
                when: daily 9
                enabled: false
            """).get().definition
        func widenings(_ change: (inout BotDefinition) -> Void) -> [BotDefinitionChange.Widening] {
            var candidate = base
            change(&candidate)
            return BotDefinitionChangeClassifier.classify(from: base, to: candidate).widenings
        }
        XCTAssertEqual(widenings { $0.access["mail"] = BotAccessGrant(isAll: false, names: ["work", "home"]) }, [.access("mail")])
        XCTAssertEqual(widenings { $0.access["mail"] = .all }, [.access("mail")])
        XCTAssertEqual(widenings { $0.access["web"] = .all }, [.access("web")])
        XCTAssertEqual(widenings { $0.schedules[0].isEnabled = true }, [.schedule("morning")])
        XCTAssertEqual(widenings { $0.events.append(BotTrigger(when: "mail.received", isEnabled: true)) }, [.event("mail.received")])
        XCTAssertEqual(widenings { $0.agent = "two" }, [.agent])
        XCTAssertEqual(widenings { $0.device = "laptop" }, [.device])
        XCTAssertEqual(widenings { $0.sendByWord = true }, [.sendByWord])
        XCTAssertEqual(widenings { $0.access["mail"] = .nothing }, [])
        XCTAssertEqual(widenings { $0.schedules = [] }, [])
        XCTAssertEqual(widenings { $0.events.append(BotTrigger(when: "mail.received", isEnabled: false)) }, [])
        XCTAssertEqual(widenings {
            $0.name = "b"
            $0.look = .image("me.png")
            $0.speaksFirst = .never
            $0.memoryCleanup = .off
        }, [])
        XCTAssertEqual(BotDefinitionChangeClassifier.classify(from: nil, to: base).widenings, [.newBot])
    }

    func testTheStoreKeepsTheLastGoodDefinitionAndWaitsForApproval() throws {
        let fixture = try BotFixture()
        let store = fixture.definitions
        var document = BotDefinitionDocument.new(BotDefinition(name: "Day", agent: "one"))
        let created = try store.create(document, instructions: "Help me plan.", workspaceID: "w", botID: "day")
        XCTAssertEqual(created.definition.name, "Day")
        XCTAssertEqual(try store.refresh(botID: "day").outcome, .unchanged)
        let file = try store.folder(for: "day").appending(path: "bot.yaml")

        try "version: 1\nname: Day\naccess:\n  mail: [all\n".write(to: file, atomically: true, encoding: .utf8)
        let broken = try store.refresh(botID: "day")
        XCTAssertEqual(broken.outcome, .invalid)
        XCTAssertEqual(broken.diagnostics.first?.line, 4)
        XCTAssertEqual(broken.active?.definition.name, "Day")
        XCTAssertEqual(broken.active?.instructions, "Help me plan.")

        document.update { $0.access["mail"] = .all }
        try document.text.write(to: file, atomically: true, encoding: .utf8)
        let widened = try store.refresh(botID: "day")
        XCTAssertEqual(widened.outcome, .pendingApproval)
        XCTAssertEqual(widened.pending?.change.widenings, [.access("mail")])
        XCTAssertEqual(try store.active(botID: "day")?.definition.access["mail"], nil)
        XCTAssertThrowsError(try store.approvePending(botID: "day", contentHash: "other"))
        let approved = try store.approvePending(botID: "day", contentHash: try XCTUnwrap(widened.pending?.snapshot.contentHash))
        XCTAssertEqual(approved.definition.access["mail"], .all)

        document.update {
            $0.access["mail"] = BotAccessGrant(isAll: false, names: ["work"])
            $0.name = "Day two"
        }
        let narrowed = try store.save(document, instructions: "Help me plan the week.", botID: "day")
        XCTAssertEqual(narrowed.outcome, .applied)
        XCTAssertEqual(narrowed.active?.definition.access["mail"], BotAccessGrant(isAll: false, names: ["work"]))
        XCTAssertEqual(narrowed.change?.changedFields, ["name", "instructions.md", "access.mail"])

        try (document.text + "unknown_power: on\n").write(to: file, atomically: true, encoding: .utf8)
        XCTAssertEqual(try store.refresh(botID: "day").pending?.change.widenings, [.otherField("unknown_power")])
        try store.rejectPending(botID: "day")
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), document.text)
        XCTAssertEqual(try store.refresh(botID: "day").outcome, .unchanged)

        let revisions = try store.revisions(botID: "day")
        XCTAssertEqual(revisions.count, 3)
        let rollback = try store.rollback(botID: "day", to: revisions[1].id)
        XCTAssertEqual(rollback.outcome, .pendingApproval)
        XCTAssertEqual(rollback.pending?.rollbackOf, revisions[1].id)
        XCTAssertEqual(try store.active(botID: "day")?.definition.name, "Day two")
        let restored = try store.approvePending(botID: "day", contentHash: revisions[1].snapshot.contentHash)
        XCTAssertEqual(restored.definition.access["mail"], .all)
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), revisions[1].snapshot.definitionText)

        let safe = try store.rollback(botID: "day", to: revisions[2].id)
        XCTAssertEqual(safe.outcome, .applied)
        XCTAssertEqual(safe.active?.definition.name, "Day two")
        XCTAssertEqual(try store.revisions(botID: "day").count, 5)
    }
}

struct BotFixture {
    let root: URL
    let state: BotStateStore
    let definitions: BotDefinitionStore

    init() throws {
        root = FileManager.default.temporaryDirectory.appending(path: "bot-tests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        state = try BotStateStore(url: BotStateStore.url(in: root))
        definitions = BotDefinitionStore(dataRoot: root, state: state)
    }
}
