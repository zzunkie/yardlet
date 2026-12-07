import Darwin
import Foundation
import Security
import YardletAgentTools

struct HelperLinkError: Error, CustomStringConvertible {
    var description: String
}

final class HelperLink: @unchecked Sendable {
    private let descriptor: Int32
    private let writing = NSLock()

    init(connectingTo path: String) throws {
        let requirement = try Self.yardletRequirement()
        let connection = socket(AF_UNIX, SOCK_STREAM, 0)
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard connection >= 0, bytes.count < MemoryLayout.size(ofValue: address.sun_path) else {
            if connection >= 0 { close(connection) }
            throw HelperLinkError(description: "only Yardlet starts this helper")
        }
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(connection, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        var token = audit_token_t()
        var length = socklen_t(MemoryLayout<audit_token_t>.size)
        var code: SecCode?
        guard connected == 0,
              getsockopt(connection, SOL_LOCAL, LOCAL_PEERTOKEN, &token, &length) == 0,
              SecCodeCopyGuestWithAttributes(nil, [kSecGuestAttributeAudit: withUnsafeBytes(of: &token) { Data($0) }] as CFDictionary,
                                             [], &code) == errSecSuccess, let code,
              SecCodeCheckValidity(code, [], requirement) == errSecSuccess else {
            close(connection)
            throw HelperLinkError(description: "only Yardlet starts this helper")
        }
        var on: Int32 = 1
        setsockopt(connection, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        _ = fcntl(connection, F_SETFD, FD_CLOEXEC)
        descriptor = connection
    }

    static func ownSigning() throws -> (identifier: String, team: String?) {
        var code: SecCode?
        var staticCode: SecStaticCode?
        var information: CFDictionary?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code,
              SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode,
              SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation),
                                            &information) == errSecSuccess,
              let information = information as? [String: Any],
              let identifier = information[kSecCodeInfoIdentifier as String] as? String else {
            throw HelperLinkError(description: "cannot read its own signature")
        }
        return (identifier, information[kSecCodeInfoTeamIdentifier as String] as? String)
    }

    static let yardletIdentifier: String? = (try? ownSigning()).flatMap {
        ComputerUseWire.appIdentifier(ofHelper: $0.identifier)
    }

    private static func yardletRequirement() throws -> SecRequirement {
        let signing = try ownSigning()
        guard let app = ComputerUseWire.appIdentifier(ofHelper: signing.identifier) else {
            throw HelperLinkError(description: "unexpected identifier \(signing.identifier)")
        }
        var requirement: SecRequirement?
        let text = ComputerUseWire.requirement(identifier: app, team: signing.team)
        guard SecRequirementCreateWithString(text as CFString, [], &requirement) == errSecSuccess, let requirement else {
            throw HelperLinkError(description: "cannot describe Yardlet's signature")
        }
        return requirement
    }

    func receive() -> ComputerUseRequest? {
        while let header = read(4), let length = ComputerUseWire.length(ofHeader: header), let body = read(length) {
            if let request = try? JSONDecoder().decode(ComputerUseRequest.self, from: body) { return request }
        }
        return nil
    }

    func send(_ response: ComputerUseResponse) {
        guard let body = try? JSONEncoder().encode(response) else { return }
        let framed = ComputerUseWire.frame(body)
        writing.withLock {
            framed.withUnsafeBytes { bytes in
                var offset = 0
                while offset < bytes.count {
                    let written = write(descriptor, bytes.baseAddress! + offset, bytes.count - offset)
                    if written < 0, errno == EINTR { continue }
                    guard written > 0 else { return }
                    offset += written
                }
            }
        }
    }

    private func read(_ count: Int) -> Data? {
        var data = Data(count: count)
        var offset = 0
        let complete = data.withUnsafeMutableBytes { bytes -> Bool in
            while offset < count {
                let got = Darwin.read(descriptor, bytes.baseAddress! + offset, count - offset)
                if got < 0, errno == EINTR { continue }
                guard got > 0 else { return false }
                offset += got
            }
            return true
        }
        return complete ? data : nil
    }
}
