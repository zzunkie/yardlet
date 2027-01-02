import Foundation
import XCTest
import YardletMobileCore
import YardletRemote

final class MobileContractProjectionTests: XCTestCase {
    private func cases(_ file: String, _ key: String = "cases") throws -> [[String: Any]] {
        try XCTUnwrap(MobileContract.json("fixtures/projection/\(file)")[key] as? [[String: Any]], "\(file) \(key)")
    }

    private func rows(_ rows: [MobileTaskList.Row]) -> [[String: AnyHashable]] {
        rows.map { ["id": $0.task.id, "depth": $0.depth, "children": $0.children, "latestActivityAt": Int($0.latestActivityAt)] }
    }

    private func expectedRows(_ value: Any?) throws -> [[String: AnyHashable]] {
        try XCTUnwrap(value as? [[String: Any]]).map { row in
            ["id": try XCTUnwrap(row["id"] as? String), "depth": try XCTUnwrap(row["depth"] as? Int),
             "children": try XCTUnwrap(row["children"] as? Int), "latestActivityAt": try XCTUnwrap(row["latestActivityAt"] as? Int)]
        }
    }

    func testTaskListSections() throws {
        for entry in try cases("task-list.json") {
            let name = entry["name"] as? String ?? "?"
            let tasks = try MobileContract.decode([RemoteTask].self, entry["tasks"])
            let projects = try MobileContract.decode([RemoteProject].self, entry["projects"])
            let expanded = Set(try XCTUnwrap(entry["expanded"] as? [String]))
            let expect = try XCTUnwrap(entry["expect"] as? [String: Any])

            let home = MobileTaskList.home(tasks, expanded: expanded)
            XCTAssertEqual(home.waiting.map(\.id), expect["waiting"] as? [String], name)
            XCTAssertEqual(rows(home.pinned), try expectedRows(expect["pinned"]), name)
            XCTAssertEqual(rows(home.recent), try expectedRows(expect["recent"]), name)

            let listed = MobileTaskList.projects(tasks, projects: projects, expanded: expanded,
                                                 otherName: try XCTUnwrap(entry["otherName"] as? String))
            let expected = try XCTUnwrap(expect["projects"] as? [[String: Any]])
            XCTAssertEqual(listed.map(\.project.id), expected.map { $0["id"] as? String ?? "?" }, name)
            XCTAssertEqual(listed.map(\.project.name), expected.map { $0["name"] as? String ?? "?" }, name)
            for (project, rowsExpected) in zip(listed, expected) {
                XCTAssertEqual(rows(project.rows), try expectedRows(rowsExpected["rows"]), "\(name): \(project.project.id)")
            }
        }
    }

    func testLimitRemaining() throws {
        for entry in try cases("limit-remaining.json") {
            let name = entry["name"] as? String ?? "?"
            let expect = try XCTUnwrap(entry["expect"] as? [String: Any], name)
            let remaining = UsageLimitRemaining(usedFraction: try XCTUnwrap(entry["usedFraction"] as? Double, name))
            XCTAssertEqual(remaining.percent, expect["percent"] as? Int, name)
            XCTAssertEqual(remaining.isUnderOnePercent, expect["underOnePercent"] as? Bool, name)
            XCTAssertEqual(remaining.isLow, expect["low"] as? Bool, name)
            XCTAssertEqual(remaining.fraction, try XCTUnwrap(expect["fraction"] as? Double, name), accuracy: 0.000_1, name)
        }
    }

    func testTasksBadge() throws {
        for entry in try cases("tasks-badge.json") {
            let tasks = try MobileContract.decode([RemoteTask].self, entry["tasks"])
            XCTAssertEqual(MobileTaskList.badge(tasks)?.rawValue, entry["expect"] as? String, entry["name"] as? String ?? "?")
        }
    }

    func testApprovalAnswers() throws {
        func answers(_ value: Any?) throws -> [MobileApproval.Answer] {
            try XCTUnwrap(value as? [[String: String]]).map {
                MobileApproval.Answer(id: try XCTUnwrap($0["id"]), title: try XCTUnwrap($0["title"]), role: try XCTUnwrap($0["role"]))
            }
        }
        for entry in try cases("approval-answers.json", "layout") {
            let name = entry["name"] as? String ?? "?"
            let layout = MobileApproval.layout(try answers(entry["answers"]))
            let expect = try XCTUnwrap(entry["expect"] as? [String: Any])
            XCTAssertEqual(layout.deny?.id, expect["deny"] as? String, name)
            XCTAssertEqual(layout.lead?.id, expect["lead"] as? String, name)
            XCTAssertEqual(layout.more.map(\.id), expect["more"] as? [String], name)
        }
        for entry in try cases("approval-answers.json", "legacy") {
            let built = MobileApproval.legacyAnswers(options: try XCTUnwrap(entry["options"] as? [String]),
                                                     titles: entry["optionTitles"] as? [String: String],
                                                     defaultTitles: try XCTUnwrap(entry["defaultTitles"] as? [String: String]))
            XCTAssertEqual(built, try answers(entry["expect"]), entry["name"] as? String ?? "?")
        }
        for entry in try cases("approval-answers.json", "split") {
            let title = try XCTUnwrap(entry["title"] as? String)
            let parts = MobileApproval.split(title)
            XCTAssertEqual(parts.answer, entry["answer"] as? String, title)
            XCTAssertEqual(parts.note, entry["note"] as? String, title)
        }
    }

    func testMailCalendarAvailability() throws {
        for entry in try cases("mail-calendar-availability.json") {
            let kind = try XCTUnwrap(MobileMailCalendar.Kind(rawValue: try XCTUnwrap(entry["kind"] as? String)))
            let state = entry["state"] is NSNull ? nil : try MobileContract.decode(RemoteMailCalendarState.self, entry["state"])
            let availability = MobileMailCalendar.availability(
                kind, connected: try XCTUnwrap(entry["connected"] as? Bool), hostMail: try XCTUnwrap(entry["hostMail"] as? Bool),
                hostCalendar: try XCTUnwrap(entry["hostCalendar"] as? Bool), state: state)
            XCTAssertEqual(availability.rawValue, entry["expect"] as? String, entry["name"] as? String ?? "?")
        }
    }

    func testSettingConfirmation() throws {
        for entry in try cases("setting-confirmation.json", "newTaskSettings") {
            let settings = try MobileContract.decode([RemoteSetting].self, entry["settings"])
            XCTAssertEqual(MobileSettingConfirmation.newTaskSettings(settings).map(\.id), entry["expect"] as? [String],
                           entry["name"] as? String ?? "?")
        }
        for entry in try cases("setting-confirmation.json", "asked") {
            let setting = try MobileContract.decode(RemoteSetting.self, entry["setting"])
            let expected = entry["expect"] is NSNull ? nil : try MobileContract.decode(RemoteSetting.Confirmation.self, entry["expect"])
            XCTAssertEqual(MobileSettingConfirmation.asked(picking: try XCTUnwrap(entry["value"] as? String), in: setting),
                           expected, entry["name"] as? String ?? "?")
        }
        for entry in try cases("setting-confirmation.json", "pending") {
            let name = entry["name"] as? String ?? "?"
            let settings = try MobileContract.decode([RemoteSetting].self, entry["settings"])
            let values = try XCTUnwrap(entry["values"] as? [String: String])
            let confirmed = try XCTUnwrap(entry["confirmed"] as? [String: String])
            let pending = MobileSettingConfirmation.pending(settings, values: values, confirmed: confirmed)
            let expect = entry["expect"] as? [String: String]
            XCTAssertEqual(pending?.setting.id, expect?["setting"], name)
            XCTAssertEqual(pending?.value, expect?["value"], name)
            XCTAssertEqual(MobileSettingConfirmation.isConfirmed(settings, values: values, confirmed: confirmed),
                           try XCTUnwrap(entry["isConfirmed"] as? Bool), name)
        }
    }

    func testHandoffRecord() throws {
        func entry(_ entry: MobileHandoffRecord.Entry) -> [String: AnyHashable] {
            var shown: [String: AnyHashable] = ["style": entry.style.rawValue]
            if !entry.text.isEmpty { shown["text"] = entry.text }
            switch entry.speaker {
            case .you?: shown["speaker"] = "you"
            case .ai?: shown["speaker"] = "ai"
            case .plan?: shown["speaker"] = "plan"
            case .anotherTask?: shown["speaker"] = "anotherTask"
            case .scheduledTask?: shown["speaker"] = "scheduledTask"
            case let .from(name)?: shown["speaker"] = "from"; shown["from"] = name
            case nil: break
            }
            switch entry.note {
            case .nothing?: shown["note"] = "nothing"
            case .firstRequestLeftOut?: shown["note"] = "firstRequestLeftOut"
            case .replyBeginningLeftOut?: shown["note"] = "replyBeginningLeftOut"
            case let .olderMessagesLeftOut(count)?: shown["note"] = "olderMessagesLeftOut"; shown["count"] = count
            case let .olderRepliesLeftOut(count)?: shown["note"] = "olderRepliesLeftOut"; shown["count"] = count
            case let .olderFilesLeftOut(count)?: shown["note"] = "olderFilesLeftOut"; shown["count"] = count
            case nil: break
            }
            return shown
        }
        for test in try cases("handoff-record.json") {
            let name = test["name"] as? String ?? "?"
            let record = MobileHandoffRecord(try XCTUnwrap(test["text"] as? String, name))
            let expected = try XCTUnwrap(test["expect"] as? [[String: Any]], name)
            XCTAssertEqual(record.sections.map { $0.heading?.rawValue }, expected.map { $0["heading"] as? String }, name)
            for (section, want) in zip(record.sections, expected) {
                let entries = try XCTUnwrap(want["entries"] as? [[String: AnyHashable]], name)
                XCTAssertEqual(section.entries.map(entry), entries, name)
            }
        }
    }
}
