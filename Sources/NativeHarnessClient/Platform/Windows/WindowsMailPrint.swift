import Foundation
import YardletRemote

enum WindowsMailPrint {
    enum Way: Equatable {
        case paper, pdf
    }

    struct Paper: Equatable {
        let width: Double
        let height: Double

        static let letter = Self(width: 8.5, height: 11)
        static let a4 = Self(width: 210 / 25.4, height: 297 / 25.4)

        static func of(_ setting: String) -> Self { ["1", "5"].contains(setting) ? letter : a4 }
    }

    static let margin = MailPrintDocument.margin / 72
    static let began = "printing"
    static let ended = "printed"
    static let listener = """
        for (const [kind, word] of [['beforeprint', '\(began)'], ['afterprint', '\(ended)']]) {
          addEventListener(kind, event => { if (event.isTrusted) chrome.webview.postMessage(word); });
        }
        """

    @concurrent static func filling(_ document: MailPrintDocument, with pictures: [String: String]) async throws -> String {
        let bodies = String(decoding: try JSONEncoder().encode(document.bodies(with: pictures)), as: UTF8.self)
        let call = Call(expression: "(async bodies => {\(MailPrintDocument.fillScript)})(\(bodies))")
        return String(decoding: try JSONEncoder().encode(call), as: UTF8.self)
    }

    static func filled(_ reply: String) -> Int? {
        let answer = try? JSONDecoder().decode(JSONValue.self, from: Data(reply.utf8))
        guard let answer, answer["exceptionDetails"] == nil else { return nil }
        return answer["result"]?["value"]?.doubleValue.map { Int(saturating: $0) }
    }

    @concurrent static func keep(_ data: Data, at place: URL) async throws { try KeptFile.replace(place, with: data) }

    private struct Call: Encodable {
        let expression: String
        let awaitPromise = true
        let returnByValue = true
    }
}
