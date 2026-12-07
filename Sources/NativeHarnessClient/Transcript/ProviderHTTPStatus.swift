import Foundation

enum ProviderHTTPStatus {
    private static let status = try! NSRegularExpression(pattern:
        #"(?ix)(?:\b(?:api(?:\s+error)?|http(?:/\d+(?:\.\d+)?)?(?:\s+error)?|status(?:\s+code)?)"#
        + #"(?:\s*[:=(]\s*|\s+)|"(?:httpStatusCode|api_error_status|status_code|statusCode|status)"\s*:\s*"?)"#
        + #"([1-5][0-9]{2})\b"#)
    private static let overload = try! NSRegularExpression(pattern: #"(?i)\b(?:overloaded_error|529\s+overloaded)\b"#)

    static func code(in message: String) -> String? {
        let range = NSRange(message.startIndex..., in: message)
        guard let match = status.firstMatch(in: message, range: range),
              let digits = Range(match.range(at: 1), in: message) else { return nil }
        return String(message[digits])
    }

    static func serverError(in message: String) -> String? {
        if overload.firstMatch(in: message, range: NSRange(message.startIndex..., in: message)) != nil { return "529" }
        guard let code = code(in: message), ["500", "502", "503", "504", "529"].contains(code) else { return nil }
        return code
    }
}
