import Observation

@MainActor @Observable
final class ConnectorLateWords {
    static let shared = ConnectorLateWords()

    private(set) var lines: [String] = []
    var words: String? { lines.isEmpty ? nil : lines.joined(separator: "\n") }

    func tell(_ name: String, _ reason: String) {
        let line = "\(name): \(reason)"
        lines.removeAll { $0 == line }
        lines.append(line)
    }

    func withdraw(_ name: String, _ reason: String) {
        lines.removeAll { $0 == "\(name): \(reason)" }
    }

    func clear() {
        if !lines.isEmpty { lines = [] }
    }
}
