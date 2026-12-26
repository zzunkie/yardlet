import Foundation
import WinSDK

struct WindowsHTTP: @unchecked Sendable {
    typealias Handle = UnsafeMutableRawPointer
    private typealias Text = UnsafePointer<UInt16>
    private typealias Count = UnsafeMutablePointer<DWORD>
    private typealias Open = @convention(c) (Text?, DWORD, Text?, Text?, DWORD) -> Handle?
    private typealias Connect = @convention(c) (Handle?, Text?, UInt16, DWORD) -> Handle?
    private typealias OpenRequest = @convention(c) (Handle?, Text?, Text?, Text?, Text?, UnsafeMutableRawPointer?, DWORD) -> Handle?
    private typealias SetOption = @convention(c) (Handle?, DWORD, UnsafeMutableRawPointer?, DWORD) -> Int32
    private typealias QueryOption = @convention(c) (Handle?, DWORD, UnsafeMutableRawPointer?, Count?) -> Int32
    private typealias SetTimeouts = @convention(c) (Handle?, Int32, Int32, Int32, Int32) -> Int32
    private typealias SendRequest = @convention(c) (Handle?, Text?, DWORD, UnsafeMutableRawPointer?, DWORD, DWORD, UInt) -> Int32
    private typealias ReceiveResponse = @convention(c) (Handle?, UnsafeMutableRawPointer?) -> Int32
    private typealias QueryHeaders = @convention(c) (Handle?, DWORD, Text?, UnsafeMutableRawPointer?, Count?, Count?) -> Int32
    private typealias ReadData = @convention(c) (Handle?, UnsafeMutableRawPointer?, DWORD, Count?) -> Int32
    private typealias Callback = @convention(c) (Handle?, UInt, DWORD, UnsafeMutableRawPointer?, DWORD) -> Void
    private typealias SetCallback = @convention(c) (Handle?, Callback?, DWORD, UInt) -> Callback?
    private typealias UserProxy = @convention(c) (UnsafeMutableRawPointer?) -> Int32
    private typealias QueryAvailable = @convention(c) (Handle?, Count?) -> Int32
    private typealias Close = @convention(c) (Handle?) -> Int32

    enum Header: DWORD {
        case contentType = 1
        case all = 22
        case location = 33
    }

    enum Proxy: Equatable {
        case none, system
        case named(String, exceptions: String, signIn: ProxyKey? = nil)
    }

    struct ProxyKey: Equatable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
        let name: String
        let password: String

        var description: String { "proxy sign-in" }
        var debugDescription: String { description }
        var customMirror: Mirror { Mirror(self, children: []) }
    }

    private static let noProxy: DWORD = 1
    private static let namedProxy: DWORD = 3
    private static let systemProxy: DWORD = 4
    private static let answerTimeout: DWORD = 7
    private static let decompression: DWORD = 118
    private static let gzip: DWORD = 0x1
    private static let quickFallback: DWORD = 140
    private static let secure: DWORD = 0x0080_0000
    private static let disableFeature: DWORD = 63
    private static let cookiesRedirectsAndSignIn: DWORD = 0x7
    private static let cookiesAndRedirects: DWORD = 0x3
    private static let windowsSignIn: DWORD = 77
    private static let neverByItself: DWORD = 2
    private static let proxyName: DWORD = 0x1002
    private static let proxyPassword: DWORD = 0x1003
    private static let clientCertificate: DWORD = 47
    private static let connectionInfo: DWORD = 93
    private static let secureFailure: DWORD = 0x0001_0000
    static let wrongDate: DWORD = 0x20
    private static let statusNumber: DWORD = 19 | 0x2000_0000
    private static let connectionInfoSize = 264
    private static let peerOffset = 136

    private let open: Open
    private let connect: Connect
    private let openRequest: OpenRequest
    private let setOption: SetOption
    private let queryOption: QueryOption
    private let setTimeouts: SetTimeouts
    private let sendRequest: SendRequest
    private let receiveResponse: ReceiveResponse
    private let queryHeaders: QueryHeaders
    private let readData: ReadData
    private let queryAvailable: QueryAvailable
    private let setCallback: SetCallback
    private let readUserProxy: UserProxy
    private let closeHandle: Close

    static let shared = WindowsHTTP()

    private init?() {
        let loaded = "winhttp.dll".withCString(encodedAs: UTF16.self) {
            LoadLibraryExW($0, nil, DWORD(LOAD_LIBRARY_SEARCH_SYSTEM32))
        }
        guard let library = loaded else { return nil }
        func symbol<T>(_ name: String, as type: T.Type) -> T? {
            GetProcAddress(library, name).map { unsafeBitCast($0, to: type) }
        }
        guard let open = symbol("WinHttpOpen", as: Open.self),
              let connect = symbol("WinHttpConnect", as: Connect.self),
              let openRequest = symbol("WinHttpOpenRequest", as: OpenRequest.self),
              let setOption = symbol("WinHttpSetOption", as: SetOption.self),
              let queryOption = symbol("WinHttpQueryOption", as: QueryOption.self),
              let setTimeouts = symbol("WinHttpSetTimeouts", as: SetTimeouts.self),
              let sendRequest = symbol("WinHttpSendRequest", as: SendRequest.self),
              let receiveResponse = symbol("WinHttpReceiveResponse", as: ReceiveResponse.self),
              let queryHeaders = symbol("WinHttpQueryHeaders", as: QueryHeaders.self),
              let readData = symbol("WinHttpReadData", as: ReadData.self),
              let queryAvailable = symbol("WinHttpQueryDataAvailable", as: QueryAvailable.self),
              let setCallback = symbol("WinHttpSetStatusCallback", as: SetCallback.self),
              let readUserProxy = symbol("WinHttpGetIEProxyConfigForCurrentUser", as: UserProxy.self),
              let closeHandle = symbol("WinHttpCloseHandle", as: Close.self) else { return nil }
        (self.open, self.connect, self.openRequest, self.setOption) = (open, connect, openRequest, setOption)
        (self.queryOption, self.setTimeouts, self.sendRequest) = (queryOption, setTimeouts, sendRequest)
        (self.receiveResponse, self.queryHeaders, self.readData) = (receiveResponse, queryHeaders, readData)
        (self.queryAvailable, self.setCallback, self.closeHandle) = (queryAvailable, setCallback, closeHandle)
        self.readUserProxy = readUserProxy
    }

    func session(through proxy: Proxy = .none) -> Handle? {
        let opened = "Yardlet".withCString(encodedAs: UTF16.self) { name in
            switch proxy {
            case .none: open(name, Self.noProxy, nil, nil, 0)
            case .system: open(name, Self.systemProxy, nil, nil, 0)
            case let .named(address, exceptions, _):
                address.withCString(encodedAs: UTF16.self) { address in
                    guard !exceptions.isEmpty else { return open(name, Self.namedProxy, address, nil, 0) }
                    return exceptions.withCString(encodedAs: UTF16.self) { open(name, Self.namedProxy, address, $0, 0) }
                }
            }
        }
        guard let session = opened else { return nil }
        var isQuick: DWORD = 1
        _ = setOption(session, Self.quickFallback, &isQuick, DWORD(MemoryLayout<DWORD>.size))
        guard setTimeouts(session, 10_000, 10_000, 10_000, 20_000) != 0 else {
            close(session)
            return nil
        }
        return session
    }

    func userProxy() -> String? {
        let word = MemoryLayout<UnsafeMutableRawPointer?>.stride
        let config = UnsafeMutableRawBufferPointer.allocate(byteCount: 4 * word, alignment: word)
        defer { config.deallocate() }
        config.initializeMemory(as: UInt8.self, repeating: 0)
        guard let start = config.baseAddress, readUserProxy(start) != 0 else { return nil }
        let texts = (1...3).map { start.load(fromByteOffset: $0 * word, as: UnsafeMutablePointer<UInt16>?.self) }
        defer { for text in texts where text != nil { _ = GlobalFree(text) } }
        return texts[1].map { String(decodingCString: $0, as: UTF16.self) }
    }

    func connection(to url: URL, in session: Handle) -> Handle? {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: true), var host = parts.encodedHost,
              let port = UInt16(exactly: parts.port ?? (Self.isSecure(url) ? 443 : 80)) else { return nil }
        if host.contains(":"), !host.hasPrefix("[") { host = "[\(host)]" }
        return host.withCString(encodedAs: UTF16.self) { connect(session, $0, port, 0) }
    }

    private static func isSecure(_ url: URL) -> Bool { url.scheme?.lowercased() != "http" }

    func request(_ url: URL, method: String = "GET", on connection: Handle, proxySignIn: ProxyKey? = nil) -> Handle? {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: true) else { return nil }
        let path = parts.percentEncodedPath.isEmpty ? "/" : parts.percentEncodedPath
        let target = path + (parts.percentEncodedQuery.map { "?" + $0 } ?? "")
        let flags = Self.isSecure(url) ? Self.secure : 0
        let request = method.withCString(encodedAs: UTF16.self) { verb in
            target.withCString(encodedAs: UTF16.self) { openRequest(connection, verb, $0, nil, nil, nil, flags) }
        }
        guard let request else { return nil }
        var features = proxySignIn == nil ? Self.cookiesRedirectsAndSignIn : Self.cookiesAndRedirects
        guard setOption(request, Self.disableFeature, &features, DWORD(MemoryLayout<DWORD>.size)) != 0,
              proxySignIn.map({ signIn(request, with: $0) }) ?? true else {
            close(request)
            return nil
        }
        _ = setOption(request, Self.clientCertificate, nil, 0)
        return request
    }

    private func signIn(_ request: Handle, with key: ProxyKey) -> Bool {
        var policy = Self.neverByItself
        guard setOption(request, Self.windowsSignIn, &policy, DWORD(MemoryLayout<DWORD>.size)) != 0 else { return false }
        return [(Self.proxyName, key.name), (Self.proxyPassword, key.password)].allSatisfy { option, text in
            var units = Array(text.utf16) + [0]
            return setOption(request, option, &units, DWORD(units.count - 1)) != 0
        }
    }

    func prepare(_ request: Handle, timeout: TimeInterval) -> Bool {
        var limit = DWORD(min(max(timeout, 1), 86_400) * 1_000), packings = Self.gzip
        let size = DWORD(MemoryLayout<DWORD>.size)
        _ = setOption(request, Self.decompression, &packings, size)
        return setTimeouts(request, 0, Int32(limit), Int32(limit), Int32(limit)) != 0
            && setOption(request, Self.answerTimeout, &limit, size) != 0
    }

    func send(_ request: Handle) -> Bool {
        send(request, headers: "Accept: \(TranscriptWebImageLoader.accepted)", body: UnsafeRawBufferPointer(start: nil, count: 0)) && receive(request)
    }

    func send(_ request: Handle, headers: String, body: UnsafeRawBufferPointer,
              certificateFaults: UnsafeMutablePointer<DWORD>? = nil) -> Bool {
        if certificateFaults != nil {
            _ = setCallback(request, { _, context, status, details, _ in
                guard status == WindowsHTTP.secureFailure, let faults = UnsafeMutablePointer<DWORD>(bitPattern: context),
                      let details else { return }
                faults.pointee |= details.load(as: DWORD.self)
            }, Self.secureFailure, 0)
        }
        let context = UInt(bitPattern: certificateFaults)
        return headers.withCString(encodedAs: UTF16.self) { text in
            sendRequest(request, headers.isEmpty ? nil : text, DWORD(headers.utf16.count),
                        UnsafeMutableRawPointer(mutating: body.baseAddress), DWORD(body.count), DWORD(body.count), context) != 0
        }
    }

    func receive(_ request: Handle) -> Bool { receiveResponse(request, nil) != 0 }

    func read(_ request: Handle, into piece: inout [UInt8]) -> Int? {
        var count: DWORD = 0
        return readData(request, &piece, DWORD(piece.count), &count) != 0 ? Int(count) : nil
    }

    func readWhatCame(_ request: Handle, into piece: inout [UInt8]) -> Int? {
        var ready: DWORD = 0, count: DWORD = 0
        guard queryAvailable(request, &ready) != 0 else { return nil }
        guard ready > 0 else { return 0 }
        return readData(request, &piece, min(ready, DWORD(piece.count)), &count) != 0 ? Int(count) : nil
    }

    func peer(of request: Handle) -> String? {
        let info = UnsafeMutableRawBufferPointer.allocate(byteCount: Self.connectionInfoSize, alignment: 8)
        defer { info.deallocate() }
        info.initializeMemory(as: UInt8.self, repeating: 0)
        info.storeBytes(of: DWORD(info.count), as: DWORD.self)
        var size = DWORD(info.count)
        guard let start = info.baseAddress, queryOption(request, Self.connectionInfo, start, &size) != 0 else { return nil }
        let address = (start + Self.peerOffset).assumingMemoryBound(to: sockaddr.self)
        let length = Int32(address.pointee.sa_family) == AF_INET6 ? MemoryLayout<sockaddr_in6>.size : MemoryLayout<sockaddr_in>.size
        return WindowsSockets.isStarted ? WindowsSockets.numericHost(address, length: Int32(length)) : nil
    }

    func status(of request: Handle) -> Int? {
        var status: DWORD = 0
        var size = DWORD(MemoryLayout<DWORD>.size)
        return queryHeaders(request, Self.statusNumber, nil, &status, &size, nil) != 0 ? Int(status) : nil
    }

    func header(_ header: Header, of request: Handle) -> String? {
        var size: DWORD = 0
        _ = queryHeaders(request, header.rawValue, nil, nil, &size, nil)
        guard size > 0 else { return nil }
        var text = [UInt16](repeating: 0, count: Int(size) / MemoryLayout<UInt16>.size + 1)
        size = DWORD(text.count * MemoryLayout<UInt16>.size)
        guard queryHeaders(request, header.rawValue, nil, &text, &size, nil) != 0 else { return nil }
        return String(decoding: text.prefix(Int(size) / MemoryLayout<UInt16>.size), as: UTF16.self)
    }

    func body(of request: Handle, limit: Int, isStopped: () -> Bool) -> Data? {
        var data = Data(), piece = [UInt8](repeating: 0, count: 64 * 1_024)
        while !isStopped() {
            guard let count = read(request, into: &piece) else { return nil }
            guard count > 0 else { return data.isEmpty ? nil : data }
            data.append(contentsOf: piece.prefix(count))
            guard data.count <= limit else { return nil }
        }
        return nil
    }

    func close(_ handle: Handle) {
        _ = closeHandle(handle)
    }
}
