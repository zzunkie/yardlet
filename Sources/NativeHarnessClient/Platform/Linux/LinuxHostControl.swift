import Foundation
import Glibc
import YardletAgentTools
import YardletRemote

struct HostControlRequest: Codable, Equatable {
    enum Command: String, Codable {
        case status
        case pair
        case cancelPairing
        case addProject
        case projects
        case login
        case loginState
        case cancelLogin
        case checkAccount
    }

    var command: Command
    var path: String?
    var harness: String?
}

struct HostControlReply: Codable, Equatable {
    var error: String?
    var status: HostStatus?
    var pairing: HostStatus.Pairing?
    var projects: [HostStatus.Project]?
    var signIn: HostSignIn?

    static func failure(_ message: String) -> HostControlReply { HostControlReply(error: message) }
}

struct HostStatus: Codable, Equatable {
    struct Remote: Codable, Equatable {
        var enabled: Bool
        var listensOn: String
        var keys: String
        var keysUnread: Bool
        var direct: String
        var port: UInt16?
        var directFailure: String?
        var addresses: [String]
        var relay: String?
        var relayFailure: String?
    }

    struct Device: Codable, Equatable {
        var name: String
        var platform: String?
        var connected: Bool
        var path: String?
        var lastSeenAt: Date?
    }

    struct Harness: Codable, Equatable {
        var id: String
        var name: String
        var runtime: String?
        var account: String?
    }

    struct Project: Codable, Equatable {
        var name: String
        var folder: String
    }

    struct Pairing: Codable, Equatable {
        var link: String?
        var expiresAt: Date?
        var pairedDevice: String?
    }

    var version: String
    var processID: Int32
    var name: String
    var dataFolder: String
    var remote: Remote
    var devices: [Device]
    var harnesses: [Harness]
    var projects: [Project]
    var tasks: Int
    var runningTasks: Int
    var pairing: Pairing?
}

enum HostControlClient {
    enum Failure: Error, CustomStringConvertible {
        case notRunning
        case failed(String)

        var description: String {
            switch self {
            case .notRunning: "The Yardlet host is not running. Start it with `yardlet host start`, or as a service with `yardlet host service install`."
            case let .failed(message): message
            }
        }
    }

    static func send(_ request: HostControlRequest, timeout: TimeInterval = 30) throws -> HostControlReply {
        let body = try JSONEncoder.hostControl.encode(request)
        let data: Data
        do {
            data = try UnixDomainSocket.exchange(path: LinuxHostPaths.controlSocket(), request: body, timeout: timeout,
                                                 maximumReplyLength: 4 * 1024 * 1024)
        } catch let error as UnixSocketError where error.meansNothingIsListening {
            throw Failure.notRunning
        } catch {
            throw Failure.failed("The Yardlet host did not answer: \(error)")
        }
        let reply = try JSONDecoder.hostControl.decode(HostControlReply.self, from: data)
        if let error = reply.error { throw Failure.failed(error) }
        return reply
    }
}

extension JSONEncoder {
    static var hostControl: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }
}

extension JSONDecoder {
    static var hostControl: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}
