import Foundation

struct LiveLoopbackSockets: LoopbackSocketOpening {
    func open(port: Int) async throws -> any LoopbackSocket {
        throw ScrcpyProtocolError("Device screens are not available on this platform yet")
    }
}
