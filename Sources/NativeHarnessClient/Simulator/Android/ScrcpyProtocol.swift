import Foundation

enum ScrcpyServer {
    static let version = "5.0.1"
    static let sha256 = "764eb6f79811d5211fe9df341120882ba9994c7a61b897d7bf3fb662e53bc536"
    static let byteCount = 733_930
    static let releaseURL = "https://github.com/Genymobile/scrcpy/releases/download/v5.0.1/scrcpy-server-v5.0.1"
    static let deviceNameLength = 64

    static func socketName(scid: UInt32) -> String { "scrcpy_" + hex(scid) }

    static func devicePath(scid: UInt32) -> String { "/data/local/tmp/yardlet-scrcpy-\(hex(scid)).jar" }

    static func shellArguments(scid: UInt32, video: ScrcpyVideoOptions) -> [String] {
        ["shell", "CLASSPATH=\(devicePath(scid: scid))", "app_process", "/", "com.genymobile.scrcpy.Server", version,
         "scid=\(hex(scid))", "log_level=warn", "audio=false", "tunnel_forward=true", "video_codec=h264",
         "max_size=\(video.maxSize)", "video_bit_rate=\(video.bitRate)", "clipboard_autosync=false"]
    }

    private static func hex(_ value: UInt32) -> String {
        let digits = String(value & 0x7FFF_FFFF, radix: 16)
        return String(repeating: "0", count: max(0, 8 - digits.count)) + digits
    }
}

struct ScrcpyVideoOptions: Equatable, Sendable {
    var maxSize: Int
    var bitRate: Int

    init(maxSize: Int = 1280, bitRate: Int = 8_000_000) {
        self.maxSize = min(max(maxSize, 320), 1280)
        self.bitRate = min(max(bitRate, 4_000_000), 8_000_000)
    }
}

enum ScrcpyTouchAction: UInt8, Sendable {
    case down = 0
    case up = 1
    case move = 2
}

enum ScrcpyKeyAction: UInt8, Sendable {
    case down = 0
    case up = 1
}

struct ScrcpyPosition: Equatable, Sendable {
    var x: Int32
    var y: Int32
    var screenWidth: UInt16
    var screenHeight: UInt16
}

enum ScrcpyControlMessage: Equatable, Sendable {
    case touch(ScrcpyTouchAction, pointer: UInt64, at: ScrcpyPosition, pressure: Float)
    case scroll(at: ScrcpyPosition, horizontal: Float, vertical: Float)
    case key(ScrcpyKeyAction, keycode: UInt32, repeatCount: UInt32 = 0, metaState: UInt32 = 0)
    case text(String)
    case setClipboard(String, sequence: UInt64, paste: Bool)
    case getClipboard
    case backOrScreenOn(ScrcpyKeyAction)
    case expandNotificationPanel
    case collapsePanels
    case rotateDevice
    case resetVideo

    static let fingerPointer = UInt64(bitPattern: -2)
    static let textLimit = 300
    static let clipboardLimit = (1 << 18) - 14

    var encoded: Data {
        var data = Data()
        switch self {
        case let .touch(action, pointer, position, pressure):
            data.append(2)
            data.append(action.rawValue)
            data.appendBigEndian(pointer)
            data.append(position)
            data.appendBigEndian(Self.unsignedFixedPoint(pressure))
            data.appendBigEndian(UInt32(0))
            data.appendBigEndian(UInt32(0))
        case let .scroll(position, horizontal, vertical):
            data.append(3)
            data.append(position)
            data.appendBigEndian(UInt16(bitPattern: Self.signedFixedPoint(horizontal / 16)))
            data.appendBigEndian(UInt16(bitPattern: Self.signedFixedPoint(vertical / 16)))
            data.appendBigEndian(UInt32(0))
        case let .key(action, keycode, repeatCount, metaState):
            data.append(0)
            data.append(action.rawValue)
            data.appendBigEndian(keycode)
            data.appendBigEndian(repeatCount)
            data.appendBigEndian(metaState)
        case let .text(text):
            data.append(1)
            data.appendString(text, limit: Self.textLimit)
        case let .setClipboard(text, sequence, paste):
            data.append(9)
            data.appendBigEndian(sequence)
            data.append(paste ? 1 : 0)
            data.appendString(text, limit: Self.clipboardLimit)
        case .getClipboard:
            data.append(contentsOf: [8, 0])
        case let .backOrScreenOn(action):
            data.append(contentsOf: [4, action.rawValue])
        case .expandNotificationPanel:
            data.append(5)
        case .collapsePanels:
            data.append(7)
        case .rotateDevice:
            data.append(11)
        case .resetVideo:
            data.append(17)
        }
        return data
    }

    static func unsignedFixedPoint(_ value: Float) -> UInt16 {
        let scaled = UInt32(min(max(value, 0), 1) * 65_536)
        return UInt16(min(scaled, 0xFFFF))
    }

    static func signedFixedPoint(_ value: Float) -> Int16 {
        let scaled = Int32(min(max(value, -1), 1) * 32_768)
        return Int16(min(scaled, 0x7FFF))
    }
}

enum ScrcpyDeviceMessage: Equatable, Sendable {
    case clipboard(String)
    case clipboardSet(sequence: UInt64)
    case hidOutput(id: UInt16, Data)

    static func parse(_ buffer: Data) throws -> (ScrcpyDeviceMessage, Int)? {
        let bytes = [UInt8](buffer.prefix(5))
        guard let type = bytes.first else { return nil }
        switch type {
        case 0:
            guard buffer.count >= 5 else { return nil }
            let length = Int(buffer.bigEndian(UInt32.self, at: 1))
            guard length <= buffer.count - 5 else { return nil }
            let text = String(decoding: buffer.dropFirst(5).prefix(length), as: UTF8.self)
            return (.clipboard(text), 5 + length)
        case 1:
            guard buffer.count >= 9 else { return nil }
            return (.clipboardSet(sequence: buffer.bigEndian(UInt64.self, at: 1)), 9)
        case 2:
            guard buffer.count >= 5 else { return nil }
            let size = Int(buffer.bigEndian(UInt16.self, at: 3))
            guard size <= buffer.count - 5 else { return nil }
            return (.hidOutput(id: buffer.bigEndian(UInt16.self, at: 1), Data(buffer.dropFirst(5).prefix(size))), 5 + size)
        default:
            throw ScrcpyProtocolError("Unknown device message \(type)")
        }
    }
}

enum ScrcpyVideoEvent: Equatable, Sendable {
    case session(width: Int, height: Int)
    case packet(Data, presentationMicroseconds: UInt64?, isKeyFrame: Bool)
}

struct ScrcpyVideoStreamReader: Sendable {
    static let h264 = UInt32(0x6832_3634)
    static let packetLimit = 16 << 20

    private var buffer = Data()
    private(set) var codec: UInt32?

    mutating func read(_ bytes: Data) throws -> [ScrcpyVideoEvent] {
        buffer.append(bytes)
        var events: [ScrcpyVideoEvent] = []
        if codec == nil {
            guard buffer.count >= 4 else { return events }
            let id = buffer.bigEndian(UInt32.self, at: 0)
            buffer.removeFirst(4)
            guard id == Self.h264 else {
                throw ScrcpyProtocolError(id <= 1 ? "The device could not start the video stream" : "Unexpected video codec")
            }
            codec = id
        }
        while buffer.count >= 12 {
            let first = buffer.bigEndian(UInt64.self, at: 0)
            if first & (1 << 63) != 0 {
                let width = Int(buffer.bigEndian(UInt32.self, at: 4))
                let height = Int(buffer.bigEndian(UInt32.self, at: 8))
                buffer.removeFirst(12)
                guard width > 0, height > 0 else { throw ScrcpyProtocolError("Empty video size") }
                events.append(.session(width: width, height: height))
                continue
            }
            let length = Int(buffer.bigEndian(UInt32.self, at: 8))
            guard length > 0, length <= Self.packetLimit else { throw ScrcpyProtocolError("Bad video packet length") }
            guard buffer.count >= 12 + length else { break }
            let isConfig = first & (1 << 62) != 0
            let packet = Data(buffer[buffer.startIndex + 12 ..< buffer.startIndex + 12 + length])
            buffer.removeFirst(12 + length)
            events.append(.packet(packet, presentationMicroseconds: isConfig ? nil : first & ((1 << 61) - 1),
                                  isKeyFrame: first & (1 << 61) != 0))
        }
        buffer = Data(buffer)
        return events
    }
}

struct ScrcpyProtocolError: Error, Equatable, CustomStringConvertible {
    var description: String
    init(_ description: String) { self.description = description }
}

private extension Data {
    mutating func appendBigEndian<T: FixedWidthInteger>(_ value: T) {
        Swift.withUnsafeBytes(of: value.bigEndian) { append(contentsOf: $0) }
    }

    mutating func append(_ position: ScrcpyPosition) {
        appendBigEndian(position.x)
        appendBigEndian(position.y)
        appendBigEndian(position.screenWidth)
        appendBigEndian(position.screenHeight)
    }

    mutating func appendString(_ text: String, limit: Int) {
        var utf8 = Data(text.utf8)
        if utf8.count > limit {
            var end = limit
            while end > 0, utf8[utf8.startIndex + end] & 0xC0 == 0x80 { end -= 1 }
            utf8 = utf8.prefix(end)
        }
        appendBigEndian(UInt32(utf8.count))
        append(utf8)
    }
}

private extension Data {
    func bigEndian<T: FixedWidthInteger>(_ type: T.Type, at offset: Int) -> T {
        var value: T = 0
        for byte in self[(startIndex + offset)..<(startIndex + offset + MemoryLayout<T>.size)] {
            value = value << 8 | T(byte)
        }
        return value
    }
}
