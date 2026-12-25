import Foundation

enum WindowsCommandLine {
    static func joined(_ arguments: [String]) -> String {
        arguments.map(quoted).joined(separator: " ")
    }

    static func keepingEmptyValues(_ arguments: [String]) -> [String] {
        arguments.reduce(into: []) { kept, argument in
            if argument.isEmpty, let option = kept.last, option.hasPrefix("--"), option.count > 2, !option.contains("=") {
                kept[kept.count - 1] = option + "="
            } else {
                kept.append(argument)
            }
        }
    }

    static func quoted(_ argument: String) -> String {
        let scalars = argument.unicodeScalars
        guard scalars.isEmpty || scalars.contains(where: { $0 == " " || $0 == "\t" || $0 == "\n" || $0 == "\u{0B}" || $0 == "\"" })
        else { return argument }
        var result = "\""
        var backslashes = 0
        for scalar in scalars {
            if scalar == "\\" {
                backslashes += 1
                continue
            }
            result += String(repeating: "\\", count: scalar == "\"" ? backslashes * 2 + 1 : backslashes)
            result.unicodeScalars.append(scalar)
            backslashes = 0
        }
        return result + String(repeating: "\\", count: backslashes * 2) + "\""
    }
}
