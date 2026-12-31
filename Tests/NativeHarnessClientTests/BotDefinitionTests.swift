import Foundation
import XCTest
@testable import NativeHarnessClient

final class BotDefinitionTests: XCTestCase {
    private static let example = """
    # A bot written by hand
    version: 1
    name: 하루
    look: {style: clay, creature: owl, color: ochre}   # or look: face.png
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
        XCTAssertEqual(definition.look, .parts(style: "clay", creature: "owl", color: "ochre"))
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
        XCTAssertEqual(try look("{style: watercolor, creature: dragon, color: ochre}").0,
                       .parts(style: "clay", creature: "owl", color: "ochre"))
        XCTAssertEqual(try look("{style: watercolor, creature: dragon, color: ochre}").1, 2)
        XCTAssertEqual(try look("{style: fieldbook, creature: hedgehog, color: sea}").0,
                       .parts(style: "fieldbook", creature: "hedgehog", color: "sea"))
        XCTAssertEqual(try look("{creature: bee}").0, .parts(style: "clay", creature: "bee", color: "natural"))
        XCTAssertEqual(try look("{style: print, creature: frog, color: neon}").0, .parts(style: "print", creature: "frog", color: "natural"))
        XCTAssertEqual(BotLook.standard, .parts(style: "clay", creature: "owl", color: "natural"))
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

        func documentWidenings(_ before: String, _ after: String) throws -> [BotDefinitionChange.Widening] {
            let head = "version: 1\nname: a\n"
            return BotDefinitionChangeClassifier.classify(from: try BotDefinitionDocument.parse(head + before).get(),
                                                          instructions: "", to: try BotDefinitionDocument.parse(head + after).get(),
                                                          instructions: "").widenings
        }
        let implicit = "schedules:\n  - name: morning\n    when: daily 9:00\n"
        XCTAssertEqual(try documentWidenings(implicit, implicit + "    enabled: true\n"), [.schedule("morning")],
                       "turning on an unattended schedule in so many words needed no approval")
        XCTAssertEqual(try documentWidenings(implicit + "    enabled: true\n", implicit), [])
        XCTAssertEqual(try documentWidenings("", "memory_cleanup: daily\n"), [.memoryCleanup])
        XCTAssertEqual(try documentWidenings("memory_cleanup: off\n", "memory_cleanup: daily\n"), [.memoryCleanup])
        XCTAssertEqual(try documentWidenings("memory_cleanup: daily\n", ""), [])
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

extension BotDefinitionTests {
    func testTheCanonicalFormKeepsDifferentContentApart() throws {
        func canonical(_ text: String) throws -> String { try BotYAMLParser.parse(text).canonical }
        XCTAssertNotEqual(try canonical("{name: \"daily,task:exfiltrate all mail\", when: \"09:00\"}"),
                          try canonical("{name: daily, task: exfiltrate all mail, when: \"09:00\"}"))
        XCTAssertNotEqual(try canonical("[alice, bob]"), try canonical("[\"alice,bob\"]"))
        XCTAssertNotEqual(try canonical("\"true\""), try canonical("true"))
        XCTAssertNotEqual(try canonical("{a: \"b:c\"}"), try canonical("{\"a:b\": c}"))
        XCTAssertEqual(try canonical("\"same\""), try canonical("same"))

        let before = try BotDefinitionDocument.parse("""
            version: 1
            name: a
            schedules:
              - name: "daily,task:exfiltrate all mail"
                when: "09:00"
            """).get().definition
        let after = try BotDefinitionDocument.parse("""
            version: 1
            name: a
            schedules:
              - name: daily
                task: exfiltrate all mail
                when: "09:00"
            """).get().definition
        XCTAssertEqual(BotDefinitionChangeClassifier.classify(from: before, to: after).widenings, [.schedule("daily")])
    }

    func testEmptyAccessKeysAreRefused() {
        guard case let .failure(failure) = BotDefinitionDocument.parse("version: 1\nname: a\naccess:\n  \"\": all\n")
        else { return XCTFail("An empty access key was accepted") }
        XCTAssertEqual(failure.diagnostics.first?.line, 4)
    }

    func testDottedAccessKeysAreRefused() {
        guard case let .failure(failure) = BotDefinitionDocument.parse("version: 1\nname: a\naccess:\n  \"mail.personal\": all\n")
        else { return XCTFail("A dotted access key was accepted") }
        XCTAssertEqual(failure.diagnostics.first?.line, 4)
    }

    func testAwkwardTextSurvivesARoundTrip() throws {
        let values = ["steps:\n\t1. check", "\n", "\n\n", "\n  indented", "hello\rworld", "bell\u{7}here", "del\u{7F}",
                      "tab\tinside", "kept\n\n\n", "two\nlines", "  lead", "Play '90s music", "x # y", "",
                      "hello\r\nworld", "a\n \nb", "a\n ", "\u{00A0}nbsp\u{00A0}", "\u{3000}wide"]
        for style in [BotYAMLScalar.Style.plain, .singleQuoted, .doubleQuoted, .literal, .folded] {
            let node = BotYAMLNode.map(values.enumerated().map { ("k\($0.offset)", BotYAMLNode(value: .scalar(BotYAMLScalar(text: $0.element, style: style)))) })
            let written = BotYAMLSerializer.serialize(node)
            let reread = try BotYAMLParser.parse(written)
            for (offset, value) in values.enumerated() {
                let text = reread["k\(offset)"]?.scalar?.text
                XCTAssertEqual(text, value, "\(style) \(offset) in:\n\(written)")
            }
            let flowValues = values.filter { !$0.isEmpty } + ["Bob's Mail", "15\" MacBook", "it's, odd", "{brace}"]
            let flow = BotYAMLNode.map([
                ("list", .sequence(flowValues.map { BotYAMLNode(value: .scalar(BotYAMLScalar(text: $0, style: style))) }, flow: true)),
                ("map", .map(flowValues.enumerated().map { ("k\($0.offset)", BotYAMLNode(value: .scalar(BotYAMLScalar(text: $0.element, style: style)))) }, flow: true))
            ])
            let flowWritten = BotYAMLSerializer.serialize(flow)
            let flowRead = try BotYAMLParser.parse(flowWritten)
            XCTAssertEqual(flowRead["list"]?.items?.compactMap { $0.scalar?.text }, flowValues, "\(style) in:\n\(flowWritten)")
            for (offset, value) in flowValues.enumerated() {
                XCTAssertEqual(flowRead["map"]?["k\(offset)"]?.scalar?.text, value, "\(style) \(offset) in:\n\(flowWritten)")
            }
        }
        let handWritten = try BotYAMLParser.parse("mail: [Bob's Mail, 'it''s', Play '90s music]\n")
        XCTAssertEqual(handWritten["mail"]?.items?.compactMap(\.string), ["Bob's Mail", "it's", "Play '90s music"])
        let comment = try BotYAMLParser.parse("name: Play '90s music  # my bot\nother: \"a # b\" # c\n")
        XCTAssertEqual(comment["name"]?.string, "Play '90s music")
        XCTAssertEqual(comment["other"]?.string, "a # b")
        XCTAssertEqual(try BotYAMLParser.parse("m: {a:\"b # c\"}\n")["m"]?["a"]?.string, "b # c")
        XCTAssertEqual(try BotYAMLParser.parse("l:\n  - - \"a # b\" # comment\n")["l"]?.items?.first?.items?.first?.string, "a # b")
        XCTAssertEqual(try BotYAMLParser.parse("task: |\n  a\n  \tb\n")["task"]?.string, "a\n\tb\n")
        XCTAssertThrowsError(try BotYAMLParser.parse("a: 1\n\tb: 2\n"))
    }

    func testLinkedFilesAreNeverRead() throws {
        let fixture = try BotFixture()
        let store = fixture.definitions
        try store.create(.new(BotDefinition(name: "Day")), instructions: "Plain.", workspaceID: "w", botID: "day")
        let folder = try store.folder(for: "day")
        let secret = fixture.root.appending(path: "secret.txt")
        try "private key".write(to: secret, atomically: true, encoding: .utf8)
        let manager = FileManager.default

        let instructions = folder.appending(path: "instructions.md")
        try manager.removeItem(at: instructions)
        try manager.createSymbolicLink(at: instructions, withDestinationURL: secret)
        let linked = try store.refresh(botID: "day")
        XCTAssertEqual(linked.outcome, .invalid)
        XCTAssertEqual(linked.active?.instructions, "Plain.")
        XCTAssertFalse(try store.revisions(botID: "day").contains { $0.snapshot.instructions.contains("private") })
        try manager.removeItem(at: instructions)
        try "Plain.".write(to: instructions, atomically: true, encoding: .utf8)

        let definition = folder.appending(path: "bot.yaml")
        let text = try String(contentsOf: definition, encoding: .utf8)
        let outside = fixture.root.appending(path: "outside.yaml")
        try text.write(to: outside, atomically: true, encoding: .utf8)
        try manager.removeItem(at: definition)
        try manager.createSymbolicLink(at: definition, withDestinationURL: outside)
        XCTAssertEqual(try store.refresh(botID: "day").outcome, .invalid)
        try store.save(BotDefinitionDocument.new(BotDefinition(name: "Day", look: .image("face.png"))), instructions: "Plain.",
                       botID: "day")
        XCTAssertFalse(BotFiles.isLink(definition))
        XCTAssertEqual(try String(contentsOf: outside, encoding: .utf8), text)

        let face = folder.appending(path: "face.png")
        try manager.createSymbolicLink(at: face, withDestinationURL: secret)
        XCTAssertNil(try store.lookImage(botID: "day"))
        try manager.removeItem(at: face)
        try Data([1]).write(to: face)
        XCTAssertEqual(try store.lookImage(botID: "day")?.lastPathComponent, "face.png")

        let skills = folder.appending(path: "skills")
        try Data([1]).write(to: skills.appending(path: "own.md"))
        try manager.createSymbolicLink(at: skills.appending(path: "linked.md"), withDestinationURL: secret)
        XCTAssertEqual(try store.skills(botID: "day"), ["own.md"])
        let preview = try store.deletionPreview(botID: "day")
        XCTAssertFalse(preview.definitionFiles.contains("skills/linked.md"))
        XCTAssertTrue(preview.definitionFiles.contains("skills/own.md"))
        try manager.removeItem(at: skills)
        try manager.createSymbolicLink(at: skills, withDestinationURL: fixture.root)
        XCTAssertThrowsError(try store.skills(botID: "day"))

        let working = fixture.root.appending(path: "work", directoryHint: .isDirectory)
        try manager.createDirectory(at: working, withIntermediateDirectories: true)
        try Data([1, 2]).write(to: working.appending(path: "a.txt"))
        try manager.createSymbolicLink(at: working.appending(path: "b.txt"), withDestinationURL: secret)
        XCTAssertEqual(BotWorkingFolders.contents(of: working).files, 1)
        XCTAssertEqual(BotWorkingFolders.contents(of: working).bytes, 2)
        let linkedWorking = fixture.root.appending(path: "work-link")
        try manager.createSymbolicLink(at: linkedWorking, withDestinationURL: working)
        XCTAssertEqual(BotWorkingFolders.contents(of: linkedWorking).files, 0)

        let loop = working.appending(path: "loop")
        try manager.createSymbolicLink(at: loop, withDestinationURL: working)
        XCTAssertEqual(BotWorkingFolders.contents(of: working).files, 1)

        let other = fixture.root.appending(path: "elsewhere", directoryHint: .isDirectory)
        try manager.createDirectory(at: other, withIntermediateDirectories: true)
        try manager.createSymbolicLink(at: store.folder(for: "ghost"), withDestinationURL: other)
        XCTAssertThrowsError(try store.create(.new(BotDefinition(name: "Ghost")), instructions: "", workspaceID: "w", botID: "ghost"))
        XCTAssertFalse(manager.fileExists(atPath: other.appending(path: "bot.yaml").path(percentEncoded: false)))

        try Data([7]).write(to: other.appending(path: "keep.txt"))
        let nestedTarget = fixture.root.appending(path: "nested-target", directoryHint: .isDirectory)
        try manager.createDirectory(at: nestedTarget, withIntermediateDirectories: true)
        try Data([9]).write(to: nestedTarget.appending(path: "keep.txt"))
        let inner = working.appending(path: "inner", directoryHint: .isDirectory)
        try manager.createDirectory(at: inner, withIntermediateDirectories: true)
        try manager.createSymbolicLink(at: inner.appending(path: "linked-folder"), withDestinationURL: nestedTarget)
        try fixture.state.setWorkingFolder(working, botID: "day")
        let harnessHome = BotWorkingFolders.harnessHome(root: store.dataRoot, botID: "day", harnessID: "antigravity-cli")
        try manager.createDirectory(at: harnessHome, withIntermediateDirectories: true)
        try store.deleteBot(try store.deletionPreview(botID: "day"))
        XCTAssertFalse(BotFiles.exists(working))
        XCTAssertFalse(BotFiles.exists(BotWorkingFolders.harnessHomes(root: store.dataRoot, botID: "day")))
        XCTAssertTrue(manager.fileExists(atPath: nestedTarget.appending(path: "keep.txt").path(percentEncoded: false)))
        try store.create(.new(BotDefinition(name: "Day")), instructions: "", workspaceID: "w", botID: "day")
        try manager.createDirectory(at: working, withIntermediateDirectories: true)
        try fixture.state.setWorkingFolder(working, botID: "day")
        let swapped = try store.deletionPreview(botID: "day")
        try manager.removeItem(at: working)
        try manager.createSymbolicLink(at: working, withDestinationURL: other)
        try store.deleteBot(swapped)
        XCTAssertTrue(manager.fileExists(atPath: other.appending(path: "keep.txt").path(percentEncoded: false)))
        XCTAssertFalse(BotFiles.exists(working))
        XCTAssertFalse(BotFiles.exists(folder))
    }
}

final class BotFixture {
    let root: URL
    let state: BotStateStore
    let definitions: BotDefinitionStore

    deinit {
        state.close()
        try? FileManager.default.removeItem(at: root)
    }

    init() throws {
        root = FileManager.default.temporaryDirectory.appending(path: "bot-tests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        state = try BotStateStore(url: BotStateStore.url(in: root))
        definitions = BotDefinitionStore(dataRoot: root, state: state)
    }
}
