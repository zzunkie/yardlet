import Foundation

struct ClaudeRuntimeCompatibility: HarnessRuntimeCompatibility, Equatable {
    typealias Rule = HarnessRuntimeVersionRule
    typealias Version = HarnessRuntimeVersion

    static let marker = "(Claude Code)"

    static let restorationBaseline = ClaudeRuntimeCompatibility(
        minimum: "2.1.0",
        verified: [
            .exact("2.1.227"),
            .exact("2.1.239"),
            .exact("2.1.270"),
            .exact("2.1.273"),
            .exact("2.1.275"),
            .exact("2.1.281")
        ]
    )

    let minimum: String
    let verified: [HarnessRuntimeVersionRule]

    func version(from output: String) -> String? {
        Self.version(from: output)
    }

    static func version(from output: String) -> String? {
        let trimmed = output.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.contains(marker),
              let first = trimmed.split(whereSeparator: \.isWhitespace).first
        else { return nil }
        return String(first)
    }

    static func readVersionOutput(executableURL: URL) throws -> String {
        try HarnessRuntimeVersionProbe.output(executableURL: executableURL)
    }
}
