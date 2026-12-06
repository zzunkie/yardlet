import Foundation

struct SimulatorToolScreen: Equatable, Sendable {
    var width: Int
    var height: Int
}

struct SimulatorScreenFraction: Equatable, Sendable {
    var x: Double
    var y: Double

    init?(x: Double, y: Double, on screen: SimulatorToolScreen) {
        guard screen.width > 0, screen.height > 0, x.isFinite, y.isFinite,
              (0...Double(screen.width)).contains(x), (0...Double(screen.height)).contains(y) else { return nil }
        self.x = x / Double(screen.width)
        self.y = y / Double(screen.height)
    }

    init(fractionX x: Double, y: Double) {
        self.x = min(max(x, 0), 1)
        self.y = min(max(y, 0), 1)
    }
}

enum SimulatorToolTouchPhase: Sendable {
    case down
    case move
    case up
}

enum SimulatorToolImageFormat: String, Sendable {
    case png
    case jpeg
}

struct SimulatorToolImage: Sendable {
    var data: Data
    var format: SimulatorToolImageFormat
    var width: Int
    var height: Int
}

enum SimulatorToolButton: String, CaseIterable, Sendable {
    case home
    case lock
    case volumeUp = "volume_up"
    case volumeDown = "volume_down"
    case action
    case back
    case recents
    case power
}

enum SimulatorToolKey: String, CaseIterable, Sendable {
    case returnKey = "return"
    case delete
    case tab
    case escape
    case space
    case up
    case down
    case left
    case right
    case selectAll = "select_all"
}

struct SimulatorDriveError: Error, Equatable, Sendable {
    var message: String
}

@MainActor
protocol SimulatorDeviceDriving: AnyObject {
    var buttons: [SimulatorToolButton] { get }
    func prepare(_ device: SimulatorDevice, with toolchain: SimulatorToolchain) async throws -> SimulatorToolScreen
    func screenshot(of device: SimulatorDevice, format: SimulatorToolImageFormat) async throws -> SimulatorToolImage
    func touch(_ phase: SimulatorToolTouchPhase, at point: SimulatorScreenFraction, on device: SimulatorDevice) throws
    func press(_ button: SimulatorToolButton, on device: SimulatorDevice) async throws
    func press(_ key: SimulatorToolKey, on device: SimulatorDevice) async throws
    func paste(_ text: String, on device: SimulatorDevice, with toolchain: SimulatorToolchain) async throws
    func typeKeys(_ text: String, on device: SimulatorDevice) async throws
    func snapshot(of device: SimulatorDevice) async throws -> SimulatorUITree
    func release(_ device: SimulatorDevice)
}
