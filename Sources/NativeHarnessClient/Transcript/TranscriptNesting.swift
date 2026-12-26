import Foundation

enum TranscriptNesting {
    static let ownStackDepth = 100
    static let deepestBlocks = 10_000
    static let deepestInlines = 50_000
    private static let stackSize = 256 << 20

    private final class Reading<Value>: @unchecked Sendable {
        let read: () -> Value
        let isDone = DispatchSemaphore(value: 0)
        var value: Value?

        init(_ read: @escaping () -> Value) { self.read = read }

        func run() {
            value = read()
            isDone.signal()
        }
    }

    static func read<Value>(_ source: String, plain: @autoclosure () -> Value, _ read: @escaping () -> Value) -> Value {
        let depth = depth(of: source)
        guard depth.blocks <= deepestBlocks, depth.inlines <= deepestInlines else { return plain() }
        guard max(depth.blocks, depth.inlines) > ownStackDepth else { return read() }
        let reading = Reading(read)
#if os(Windows)
        WindowsThread.start("Yardlet deep text", stackSize: stackSize) { reading.run() }
#else
        let thread = Thread { reading.run() }
        thread.stackSize = stackSize
        thread.qualityOfService = .userInteractive
        thread.start()
#endif
        reading.isDone.wait()
        return reading.value ?? plain()
    }

    static func depth(of source: String) -> (blocks: Int, inlines: Int) {
        var blocks = 0, inlines = 0
        var markers = 0, spaces = 0, marks = 0
        var isLeading = true, isBlank = true, endsMarker = false
        for byte in source.utf8 {
            switch byte {
            case UInt8(ascii: "\n"), UInt8(ascii: "\r"):
                if isBlank, byte == UInt8(ascii: "\n") { marks = 0 }
                (markers, spaces, isLeading, endsMarker) = (0, 0, true, false)
                if byte == UInt8(ascii: "\n") { isBlank = true }
                continue
            case UInt8(ascii: " "), UInt8(ascii: "\t"):
                guard isLeading else { continue }
                spaces += byte == UInt8(ascii: "\t") ? 4 : 1
                if endsMarker { markers += 1 }
                endsMarker = false
                blocks = max(blocks, markers + spaces / 2)
                continue
            case UInt8(ascii: ">"):
                if isLeading { markers += 1 }
                blocks = max(blocks, markers + spaces / 2)
                endsMarker = false
            case UInt8(ascii: "-"), UInt8(ascii: "+"), UInt8(ascii: "."), UInt8(ascii: ")"):
                endsMarker = true
            case UInt8(ascii: "*"):
                marks += 1
                endsMarker = true
            case UInt8(ascii: "0")...UInt8(ascii: "9"):
                endsMarker = false
            case UInt8(ascii: "_"), UInt8(ascii: "~"), UInt8(ascii: "["):
                marks += 1
                isLeading = false
            default:
                isLeading = false
            }
            isBlank = false
            inlines = max(inlines, marks / 2)
        }
        return (blocks, inlines)
    }
}
