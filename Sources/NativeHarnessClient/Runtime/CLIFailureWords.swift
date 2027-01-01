import Foundation

enum CLIFailureWords {
    private static let limit = 160
    private static let marks = ["npm error ", "npm ERR! "]
    private static let labels = ["code ", "syscall ", "path ", "dest ", "errno ", "command ", "A complete log of this run"]

    static func of(_ printed: String) -> String? {
        let lines = TerminalEscapes.plain(printed).split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
        let told = lines.compactMap { line in marks.first(where: line.hasPrefix).map { String(line.dropFirst($0.count)) } }
        func value(_ label: String) -> String? {
            told.first { $0.hasPrefix(label) }.map { String($0.dropFirst(label.count)).trimmingCharacters(in: .whitespaces) }
        }
        let code = value("code ") ?? ""
        if let reason = npmWords(code, path: value("path ")) { return reason }
        let others = told.filter { line in !labels.contains(where: line.hasPrefix) }
        let reason = Int(code) == nil ? others.first : PrintedReason.line(in: others.joined(separator: "\n"))
        return (told.isEmpty ? PrintedReason.line(in: printed) : reason).map { String($0.prefix(limit)) }
    }

    private static func npmWords(_ code: String, path: String?) -> String? {
        switch code {
        case "ECONNREFUSED": return L10n.string("Couldn't connect to the server.")
        case "ENOTFOUND", "EAI_AGAIN", "ENETUNREACH":
            return L10n.string("The server couldn't be found. Check your internet connection.")
        case "ETIMEDOUT", "ERR_SOCKET_TIMEOUT": return L10n.string("The server took too long to answer.")
        case "ECONNRESET": return L10n.string("The connection to the server was lost.")
        case "CERT_HAS_EXPIRED", "SELF_SIGNED_CERT_IN_CHAIN", "DEPTH_ZERO_SELF_SIGNED_CERT", "UNABLE_TO_VERIFY_LEAF_SIGNATURE",
             "UNABLE_TO_GET_ISSUER_CERT_LOCALLY":
            return L10n.string("A secure connection to the server couldn't be made.")
        case "E407": return ProxySignIn.words
        default: return fileWords(code, path)
        }
    }

    #if !os(Windows)
    private static func fileWords(_ code: String, _ path: String?) -> String? { nil }
    #endif
}
