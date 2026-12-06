import Foundation

extension ConversationPlan {
    static func parse(_ text: String, stepIDPrefix: String = "plan") -> ConversationPlan {
        let lines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        let block = ConversationPlan(explanation: text, steps: [])
        var leading: [Substring] = []
        var steps: [Step] = []
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if steps.isEmpty, step(trimmed) == nil {
                leading.append(line)
                continue
            }
            if trimmed.isEmpty { continue }
            guard let (status, title) = step(trimmed) else { return block }
            steps.append(Step(id: "\(stepIDPrefix):plan:\(steps.count)", text: title, status: status))
        }
        guard !steps.isEmpty else { return block }
        let explanation = leading.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        if !explanation.isEmpty,
           leading.last?.trimmingCharacters(in: .whitespaces).isEmpty != true {
            return block
        }
        return ConversationPlan(explanation: explanation.isEmpty ? nil : explanation, steps: steps)
    }

    private static func step(_ line: String) -> (StepStatus, String)? {
        guard let first = line.first else { return nil }
        let markerStatus: StepStatus? = switch first {
        case "☑": .completed
        case "◉": .inProgress
        case "☐": .pending
        default: nil
        }
        if let markerStatus {
            let rest = line.dropFirst()
            guard rest.first == " " else { return nil }
            let title = rest.trimmingCharacters(in: .whitespaces)
            return title.isEmpty ? nil : (markerStatus, title)
        }
        guard first == "[", let close = line.firstIndex(of: "]") else { return nil }
        let status = line[line.index(after: line.startIndex)..<close]
        let rest = line[line.index(after: close)...]
        guard rest.first == " ", status.count <= 24, !status.contains("[") else { return nil }
        let title = rest.trimmingCharacters(in: .whitespaces)
        return title.isEmpty ? nil : (bracketStatus(String(status)), title)
    }

    private static func bracketStatus(_ status: String) -> StepStatus {
        switch status.trimmingCharacters(in: .whitespaces).lowercased() {
        case "completed", "done", "x": .completed
        case "in_progress", "inprogress", "~": .inProgress
        case "pending", "": .pending
        default: .unknown(status)
        }
    }
}
