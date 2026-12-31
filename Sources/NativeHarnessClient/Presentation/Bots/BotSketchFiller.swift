import Foundation

protocol BotSketchFilling: Sendable {
    func fill(_ sentence: String, agent: String, into sketch: BotSketch, offered: [BotAccessItem]) async throws -> BotSketch
}

enum BotSketchFillerError: Error, Equatable, Sendable {
    case noAgent
    case failed(String)
    case unreadable
}

final class BotRunnerSketchFiller: BotSketchFilling {
    static let fillingID = "bot-sketch"

    private let runner: any BotRunner
    private let scratch: URL

    init(runner: any BotRunner, scratch: URL) {
        self.runner = runner
        self.scratch = scratch
    }

    static func prompt(_ sentence: String, offered: [BotAccessItem]) -> String {
        let kinds = offered.map(\.id).joined(separator: ", ")
        return """
        Someone is setting up a personal bot in Yardlet and described it in one sentence:

        \(sentence.trimmingCharacters(in: .whitespacesAndNewlines))

        Reply with only one JSON object, written in the language of that sentence, with these keys:
        "name": a short name for the bot, one or two words.
        "job": the bot's job in one or two plain sentences, as the person would say it.
        "see": a list of what the sentence itself names, taken only from: \(kinds). Leave out anything it does not mention.
        "schedule": null, or {"name", "when", "task"} when the sentence names a regular time. "when" reads like "weekdays 11:00", "mon, thu 9:00" or "daily 08:30".
        "speaks_first": "when_needed", or "never" when the bot should only answer.
        "example": one short message the bot might send the person, as an example.
        Do not use any tool and do not open any file.
        """
    }

    func fill(_ sentence: String, agent: String, into sketch: BotSketch,
              offered: [BotAccessItem]) async throws -> BotSketch {
        guard let profile = runner.profile(for: agent) else { throw BotSketchFillerError.noAgent }
        let folder = scratch.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let policy = profile.capabilities.closesEveryWayOut ? HarnessBotSessionPolicy.toolFree
            : BotAgentFit.policy(for: BotDefinition(name: sketch.name), on: profile)
        let launch = BotRunnerLaunch(botID: Self.fillingID, workingFolder: folder, harnessID: agent, accountID: nil,
                                     instructions: nil, policy: policy)
        let session: BotRunnerSession
        do { session = try await runner.start(launch) } catch { throw BotSketchFillerError.failed("\(error)") }
        let result = await runner.send(Self.prompt(sentence, offered: offered), in: session)
        await runner.stop(session)
        if case let .failed(reason) = result.outcome { throw BotSketchFillerError.failed(reason) }
        guard result.succeeded, let filled = Self.read(result.reply, into: sketch, offered: offered) else {
            throw BotSketchFillerError.unreadable
        }
        return filled
    }

    static func read(_ reply: String, into sketch: BotSketch, offered: [BotAccessItem]) -> BotSketch? {
        guard let start = reply.firstIndex(of: "{"), let end = reply.lastIndex(of: "}"), start < end,
              let data = String(reply[start...end]).data(using: .utf8),
              let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        var sketch = sketch
        sketch.origin = .sentence
        if let name = (object["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
            sketch.name = String(name.prefix(40))
        }
        if let job = (object["job"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !job.isEmpty {
            sketch.job = job
        }
        let named = Set((object["see"] as? [String] ?? []).map { $0.lowercased() })
        sketch.access = Set(offered.filter { item in
            named.contains(item.id.lowercased())
                || named.contains(item.kind.rawValue) && offered.filter { $0.kind == item.kind }.count == 1
        })
        if let schedule = object["schedule"] as? [String: Any], let when = schedule["when"] as? String,
           !when.trimmingCharacters(in: .whitespaces).isEmpty {
            sketch.schedule = BotSketchSchedule(name: schedule["name"] as? String ?? sketch.name, when: when,
                                                task: schedule["task"] as? String ?? sketch.job, isOn: true)
        } else {
            sketch.schedule = nil
        }
        sketch.speaksFirst = (object["speaks_first"] as? String).flatMap(BotSpeaksFirst.init(rawValue:)) ?? .whenNeeded
        sketch.example = (object["example"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        return sketch
    }
}
