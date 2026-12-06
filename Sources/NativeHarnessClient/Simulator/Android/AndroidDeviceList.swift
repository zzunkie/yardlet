import Foundation

enum AdbDeviceState: Equatable, Sendable {
    case device
    case offline
    case unauthorized
    case other(String)

    init(_ value: String) {
        switch value {
        case "device": self = .device
        case "offline": self = .offline
        case "unauthorized": self = .unauthorized
        default: self = .other(value)
        }
    }
}

struct AdbDevice: Equatable, Sendable {
    var serial: String
    var state: AdbDeviceState
    var properties: [String: String]

    var emulatorPort: Int? {
        guard serial.hasPrefix("emulator-"), let port = Int(serial.dropFirst("emulator-".count)) else { return nil }
        return port
    }
}

enum AndroidDeviceList {
    static func adbDevices(_ output: String) -> [AdbDevice] {
        output.split(whereSeparator: \.isNewline).compactMap { line in
            let line = line.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty, !line.hasPrefix("List of devices"), !line.hasPrefix("*") else { return nil }
            let fields = line.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
            guard fields.count >= 2 else { return nil }
            var properties: [String: String] = [:]
            for field in fields.dropFirst(2) {
                guard let colon = field.firstIndex(of: ":"), colon != field.startIndex,
                      field[..<colon].allSatisfy({ $0.isLetter || $0 == "_" }) else { continue }
                properties[String(field[..<colon])] = String(field[field.index(after: colon)...])
            }
            let state = fields[1] == "no" && fields.count > 2 ? "no permissions" : fields[1]
            return AdbDevice(serial: fields[0], state: AdbDeviceState(state), properties: properties)
        }
    }

    static let connectedDeviceCommand = "getprop ro.serialno; getprop ro.product.model; getprop ro.build.version.release; "
        + "getprop ro.build.version.sdk; settings get global device_name"

    struct ConnectedDeviceProperties: Equatable, Sendable {
        var serialNumber: String
        var name: String
        var release: String
        var apiLevel: String
    }

    static func connectedDeviceProperties(_ output: String) -> ConnectedDeviceProperties? {
        let lines = output.split(separator: "\n", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard lines.count >= 4, !lines[0].isEmpty, !lines[1].isEmpty else { return nil }
        let named = lines.count > 4 && !lines[4].isEmpty && lines[4] != "null" ? lines[4] : nil
        return ConnectedDeviceProperties(serialNumber: lines[0], name: named ?? lines[1], release: lines[2],
                                         apiLevel: lines[3])
    }

    static func avdNames(_ output: String) -> [String] {
        output.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { name in
            !name.isEmpty && name.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "._-".contains($0)) }
        }
    }

    static func iniValues(_ text: String) -> [String: String] {
        var values: [String: String] = [:]
        for line in text.split(whereSeparator: \.isNewline) {
            guard let equals = line.firstIndex(of: "=") else { continue }
            let key = line[..<equals].trimmingCharacters(in: .whitespaces)
            if values[key] == nil { values[key] = line[line.index(after: equals)...].trimmingCharacters(in: .whitespaces) }
        }
        return values
    }

    static func apiLevel(target: String?) -> String? {
        guard let target, let range = target.range(of: #"android-(\d+)"#, options: .regularExpression) else { return nil }
        return String(target[range].dropFirst("android-".count))
    }

    static func consoleValue(_ output: String) -> String? {
        output.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty && $0 != "OK" && !$0.hasPrefix("KO") }
    }

    static func processID(discoveryPath: String) -> Int32? {
        guard let range = discoveryPath.range(of: #"pid_(\d+)\.ini"#, options: .regularExpression) else { return nil }
        return Int32(discoveryPath[range].dropFirst("pid_".count).dropLast(".ini".count))
    }
}
