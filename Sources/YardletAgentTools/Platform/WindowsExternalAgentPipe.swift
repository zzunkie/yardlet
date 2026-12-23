#if os(Windows)
import Foundation
import WinSDK

package final class WindowsExternalAgentListener: Sendable {
    package let endpoint: String
    private let nameFile: String
    private let listener: WindowsNamedPipeListener

    package init(nameFile: String, handler: @escaping WindowsNamedPipeListener.Handler) throws {
        endpoint = WindowsNamedPipe.endpoint(prefix: WindowsExternalAgentPipe.prefix)
        self.nameFile = nameFile
        listener = try WindowsNamedPipeListener(path: endpoint, cancelsOnHangUp: true, handler: handler)
        do {
            try WindowsPrivateFolder.write(Data((endpoint + "\n").utf8), to: nameFile)
        } catch {
            listener.stop()
            throw error
        }
    }

    package func stop() {
        listener.stop()
        if WindowsExternalAgentPipe.endpoint(in: nameFile) == endpoint { WindowsPrivateFolder.remove(nameFile) }
    }
}

package enum WindowsExternalAgentPipe {
    static let prefix = "Yardlet-agents-"

    static func endpoint(in nameFile: String) -> String? {
        guard let data = FileManager.default.contents(atPath: WindowsPrivateFolder.native(nameFile)), data.count < 512,
              let text = String(data: data, encoding: .utf8) else { return nil }
        let name = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let start = WindowsNamedPipe.namespace + prefix
        guard name.hasPrefix(start), name.dropFirst(start.count).allSatisfy({ $0.isASCII && ($0.isHexDigit || $0 == "-") })
        else { return nil }
        return name
    }

    package static func exchange(nameFile: String, request: Data, timeout: TimeInterval,
                                 maximumReplyLength: Int) throws -> Data {
        guard let endpoint = endpoint(in: nameFile) else { throw UnixSocketError.system("connect", ENOENT) }
        return try WindowsNamedPipe.exchange(path: endpoint, request: request, timeout: timeout,
                                             maximumReplyLength: maximumReplyLength, isOwn: true)
    }
}
#endif
