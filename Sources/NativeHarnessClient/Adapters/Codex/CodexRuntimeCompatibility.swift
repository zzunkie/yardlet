import Foundation

struct CodexRuntimeCompatibility: HarnessRuntimeCompatibility, Equatable {
    typealias Rule = HarnessRuntimeVersionRule
    typealias Version = HarnessRuntimeVersion

    static let marker = "codex-cli"

    static let restorationBaseline = CodexRuntimeCompatibility(
        minimum: "0.147.0",
        verified: [
            .prefix("0.147."),
            .prefix("0.148."),
            .prefix("0.149."),
            .exact("0.152.1"),
            .exact("0.153.4"),
            .exact("0.154.0-alpha.6.2"),
            .exact("0.155.0-alpha.2.6"),
            .exact("0.155.0-alpha.9.2"),
            .exact("0.155.0-alpha.16.4"),
            .exact("0.158.0-alpha.2.1")
        ]
    )

    let minimum: String
    let verified: [HarnessRuntimeVersionRule]

    func version(from output: String) -> String? {
        Self.version(from: output)
    }

    static func version(from output: String) -> String? {
        let tokens = output.split(whereSeparator: \.isWhitespace)
        guard let markerIndex = tokens.firstIndex(of: Substring(marker)),
              tokens.indices.contains(tokens.index(after: markerIndex))
        else { return nil }
        return String(tokens[tokens.index(after: markerIndex)])
    }

    static func readVersionOutput(executableURL: URL) throws -> String {
        try HarnessRuntimeVersionProbe.output(executableURL: executableURL)
    }
}
