import Foundation

public struct SimulatorPoint: Codable, Equatable, Sendable {
    public let x: Double
    public let y: Double

    public init?(x: Double, y: Double) {
        guard Self.isNormalized(x), Self.isNormalized(y) else { return nil }
        self.x = x
        self.y = y
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let x = try container.decode(Double.self, forKey: .x)
        let y = try container.decode(Double.self, forKey: .y)
        guard let point = SimulatorPoint(x: x, y: y) else {
            throw DecodingError.dataCorruptedError(forKey: .x, in: container,
                                                   debugDescription: "a point's coordinates are fractions of the screen, 0...1")
        }
        self = point
    }

    private static func isNormalized(_ value: Double) -> Bool { value.isFinite && value >= 0 && value <= 1 }
}

public enum SimulatorTouchPhase: String, Codable, Equatable, Sendable {
    case down, move, up
}

public enum SimulatorPressPhase: String, Codable, Equatable, Sendable {
    case down, up, press
}

public enum SimulatorButton: String, Codable, Equatable, Sendable, CaseIterable {
    case home, lock, volumeUp, volumeDown, power, action
}

public enum SimulatorImageFormat: String, Codable, Equatable, Sendable {
    case png, jpeg
}

public struct SimulatorKeyUsage: Codable, Equatable, Hashable, Sendable {
    public let rawValue: UInt32

    public init?(_ rawValue: UInt32) {
        guard Self.range.contains(rawValue) else { return nil }
        self.rawValue = rawValue
    }

    public init(from decoder: any Decoder) throws {
        let value = try decoder.singleValueContainer().decode(UInt32.self)
        guard let usage = SimulatorKeyUsage(value) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath,
                                                    debugDescription: "not a keyboard usage (0x04...0xE7)"))
        }
        self = usage
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }

    static let range: ClosedRange<UInt32> = 0x04...0xE7
}

public struct SimulatorKeyboardText: Codable, Equatable, Sendable {
    public static let maximumLength = 1000
    public let text: String

    public init?(_ text: String) {
        guard text.count <= Self.maximumLength, text.unicodeScalars.allSatisfy({ SimulatorKeyboard.stroke(for: $0) != nil })
        else { return nil }
        self.text = text
    }

    public init(from decoder: any Decoder) throws {
        let value = try decoder.singleValueContainer().decode(String.self)
        guard let text = SimulatorKeyboardText(value) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath,
                                                    debugDescription: "keyboard text is printable ASCII, newlines and tabs, up to \(Self.maximumLength) characters"))
        }
        self = text
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(text)
    }
}

public enum SimulatorHostCommand: Codable, Equatable, Sendable {
    case attach(device: UUID)
    case detach(device: UUID)
    case startFrames(device: UUID, subscription: Int, pixelWidth: Int, pixelHeight: Int)
    case stopFrames(device: UUID, subscription: Int)
    case screenshot(request: Int, device: UUID, format: SimulatorImageFormat)
    case touch(device: UUID, phase: SimulatorTouchPhase, point: SimulatorPoint)
    case button(device: UUID, button: SimulatorButton, phase: SimulatorPressPhase)
    case key(device: UUID, usage: SimulatorKeyUsage, phase: SimulatorPressPhase)
    case typeText(device: UUID, text: SimulatorKeyboardText)
    case accessibilityTree(request: Int, device: UUID)
    case diagnose(request: Int)
}

public struct SimulatorScreen: Codable, Equatable, Sendable {
    public var screenID: UInt32
    public var pixelWidth: Int
    public var pixelHeight: Int
    public var scale: Double

    public init(screenID: UInt32, pixelWidth: Int, pixelHeight: Int, scale: Double) {
        self.screenID = screenID
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.scale = scale
    }

    public var pointWidth: Int { Int((Double(pixelWidth) / scale).rounded()) }
    public var pointHeight: Int { Int((Double(pixelHeight) / scale).rounded()) }
}

public struct SimulatorFrame: Codable, Equatable, Sendable {
    public var device: UUID
    public var surface: UInt32
    public var fresh: Bool
    public var pool: UInt64
    public var pixelWidth: Int
    public var pixelHeight: Int
    public var sequence: UInt64
    public var drawnAt: UInt64

    public init(device: UUID, surface: UInt32, fresh: Bool, pool: UInt64, pixelWidth: Int, pixelHeight: Int,
                sequence: UInt64, drawnAt: UInt64) {
        self.device = device
        self.surface = surface
        self.fresh = fresh
        self.pool = pool
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.sequence = sequence
        self.drawnAt = drawnAt
    }
}

public struct SimulatorScreenshot: Codable, Equatable, Sendable {
    public var device: UUID
    public var format: SimulatorImageFormat
    public var width: Int
    public var height: Int
    public var data: Data

    public init(device: UUID, format: SimulatorImageFormat, width: Int, height: Int, data: Data) {
        self.device = device
        self.format = format
        self.width = width
        self.height = height
        self.data = data
    }
}

public struct SimulatorAccessibilityElement: Codable, Equatable, Sendable {
    public var role: String
    public var label: String?
    public var value: String?
    public var identifier: String?
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double
    public var children: [SimulatorAccessibilityElement]

    public init(role: String, label: String? = nil, value: String? = nil, identifier: String? = nil, x: Double,
                y: Double, width: Double, height: Double, children: [SimulatorAccessibilityElement] = []) {
        self.role = role
        self.label = label
        self.value = value
        self.identifier = identifier
        self.x = x
        self.y = y
        self.width = width
        self.height = height
        self.children = children
    }
}

public enum SimulatorHostEvent: Codable, Equatable, Sendable {
    case ready(xcode: String, capabilities: [String])
    case unsupported(xcode: String, missing: [String])
    case attached(device: UUID, screen: SimulatorScreen)
    case screenChanged(device: UUID, screen: SimulatorScreen)
    case detached(device: UUID, reason: String)
    case deviceFailed(device: UUID, message: String)
    case frame(SimulatorFrame)
    case screenshot(request: Int, image: SimulatorScreenshot)
    case accessibilityTree(request: Int, elements: [SimulatorAccessibilityElement], truncated: Bool)
    case requestFailed(request: Int, message: String)
    case commandFailed(device: UUID, message: String)
    case diagnosis(request: Int, processID: Int32, screenCaptureAccess: Bool, homeReadable: Bool, networkReachable: Bool)
}

public enum SimulatorHostFraming {
    public static let maximumMessageLength = 64 * 1024 * 1024

    public static func frame<T: Encodable>(_ message: T, encoder: JSONEncoder = JSONEncoder()) throws -> Data {
        let body = try encoder.encode(message)
        var length = UInt32(body.count).bigEndian
        var data = Data(bytes: &length, count: 4)
        data.append(body)
        return data
    }

    public struct MessageTooLong: Error, Equatable {
        public let length: Int
    }

    public struct Reader: Sendable {
        private var buffer = Data()

        public init() {}

        public mutating func append(_ bytes: Data) throws -> [Data] {
            buffer.append(bytes)
            var messages: [Data] = []
            while buffer.count >= 4 {
                let start = buffer.startIndex
                let length = buffer[start..<start + 4].reduce(0) { ($0 << 8) | Int($1) }
                guard length <= SimulatorHostFraming.maximumMessageLength else { throw MessageTooLong(length: length) }
                guard buffer.count >= 4 + length else { break }
                messages.append(Data(buffer[start + 4..<start + 4 + length]))
                buffer.removeSubrange(start..<start + 4 + length)
            }
            return messages
        }
    }
}
