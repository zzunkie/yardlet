import Foundation

enum ConnectionWords {
    static func of(_ text: String) -> String? {
        let text = text.lowercased()
        func names(_ marks: [String]) -> Bool { marks.contains(where: text.contains) }
        if ProxySignIn.isWanted(text) || names(["status code 407", "status: 407"]) { return ProxySignIn.words }
        if names(["timed out", "i/o timeout", "handshake timeout", "client.timeout", "timeout awaiting", "timeout: ", "gateway timeout",
                  "request timeout", "deadline exceeded", "os error 10060"]) {
            return L10n.string("The server took too long to answer.")
        }
        if names(["x509: ", "peer certificate", "certificate chain", "certificate verify", "verify certificate", "tls: ", "tls handshake",
                  "ssl error", "schannel: ", "os error -21468930", "os error -21467624"]) {
            return L10n.string("A secure connection to the server couldn't be made.")
        }
        if names(["connection refused", "actively refused", "os error 10061"]) { return L10n.string("Couldn't connect to the server.") }
        if names(["connection reset", "forcibly closed", "os error 10054"]) {
            return L10n.string("The connection to the server was lost.")
        }
        if names(["no such host", "error connecting to", "dns error", "failed to lookup", "could not resolve host",
                  "network is unreachable", "os error 11001", "os error 10051"]) {
            return L10n.string("The server couldn't be found. Check your internet connection.")
        }
        return nil
    }

    static func status(_ status: Int) -> String {
        status >= 500 ? L10n.format("The server can't answer right now (HTTP %lld). Try again later.", Int64(status))
            : L10n.format("The server refused the request (HTTP %lld).", Int64(status))
    }

    static func isWebPage(_ data: Data) -> Bool {
        let start = String(decoding: data.prefix(1_024), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return start.hasPrefix("<") && (start.hasPrefix("<!doctype html") || start.contains("<html"))
    }
}
