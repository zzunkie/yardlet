import Foundation

enum SimulatorPlatform: String, Codable, Hashable, Sendable, CaseIterable {
    case iOS
    case android
}

enum SimulatorDeviceKind: String, Codable, Hashable, Sendable {
    case iOSSimulator
    case androidEmulator
    case androidDevice

    var platform: SimulatorPlatform {
        switch self {
        case .iOSSimulator: .iOS
        case .androidEmulator, .androidDevice: .android
        }
    }

    var isPhysical: Bool { self == .androidDevice }
}

struct SimulatorDeviceIdentity: Codable, Hashable, Sendable {
    var kind: SimulatorDeviceKind
    var value: String

    static func iOSSimulator(udid: String) -> Self { Self(kind: .iOSSimulator, value: udid.uppercased()) }
    static func androidEmulator(avd: String) -> Self { Self(kind: .androidEmulator, value: avd) }
    static func androidDevice(serialNumber: String) -> Self { Self(kind: .androidDevice, value: serialNumber) }
}

struct SimulatorBootIdentity: Codable, Hashable, Sendable {
    var processID: Int32
    var processStartMicroseconds: Int64?
    var avdName: String?
}

enum SimulatorDeviceState: String, Codable, Hashable, Sendable {
    case off
    case booting
    case on
    case shuttingDown

    var isRunning: Bool { self == .on || self == .booting }
}

struct SimulatorDevice: Equatable, Sendable, Identifiable {
    var identity: SimulatorDeviceIdentity
    var name: String
    var state: SimulatorDeviceState
    var osName: String
    var osVersion: String
    var runtimeIdentifier: String? = nil
    var deviceTypeIdentifier: String? = nil
    var adbSerial: String? = nil

    var id: SimulatorDeviceIdentity { identity }
    var platform: SimulatorPlatform { identity.kind.platform }

    var toolID: String { adbSerial ?? identity.value }
}

enum SimulatorAvailability: Equatable, Sendable {
    case available
    case xcodeMissing
    case xcodeNotSetUp
    case runtimeMissing
    case xcodeNotSupportedYet(xcodeVersion: String?)
    case sdkMissing

    var listsDevices: Bool {
        switch self {
        case .available, .xcodeNotSupportedYet: true
        case .xcodeMissing, .xcodeNotSetUp, .runtimeMissing, .sdkMissing: false
        }
    }
}

struct SimulatorToolchain: Equatable, Sendable {
    var directory: String
    var version: String? = nil
}

struct SimulatorPlatformCheck: Equatable, Sendable {
    var availability: SimulatorAvailability
    var toolchain: SimulatorToolchain?
}

enum SimulatorBootStart: Equatable, Sendable {
    case started
    case alreadyOn
}

struct SimulatorCommandError: Error, Equatable, Sendable {
    var message: String
}

protocol SimulatorBackend: Sendable {
    var platform: SimulatorPlatform { get }
    func check() async -> SimulatorPlatformCheck
    func devices(with toolchain: SimulatorToolchain) async throws -> [SimulatorDevice]
    func boot(_ device: SimulatorDevice, with toolchain: SimulatorToolchain) async throws -> SimulatorBootStart
    func waitUntilReady(_ device: SimulatorDevice, with toolchain: SimulatorToolchain) async throws
    func shutDown(_ device: SimulatorDevice, with toolchain: SimulatorToolchain) async throws
    func bootIdentity(of device: SimulatorDeviceIdentity, with toolchain: SimulatorToolchain) async
        -> SimulatorBootIdentity?
    func makeCopy(of device: SimulatorDevice, with toolchain: SimulatorToolchain) async throws -> SimulatorDevice
    func deleteCopy(_ device: SimulatorDeviceIdentity, with toolchain: SimulatorToolchain) async throws
}

extension SimulatorBackend {
    func makeCopy(of device: SimulatorDevice, with toolchain: SimulatorToolchain) async throws -> SimulatorDevice {
        throw SimulatorCommandError(message: "This platform makes no copies of its devices")
    }

    func deleteCopy(_ device: SimulatorDeviceIdentity, with toolchain: SimulatorToolchain) async throws {}
}
