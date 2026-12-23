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
    private typealias Close = @convention(c) (Handle?) -> Int32

    enum Header: DWORD {
        case contentType = 1
        case location = 33
    }

    private static let noProxy: DWORD = 1
    private static let secure: DWORD = 0x0080_0000
    private static let disableFeature: DWORD = 63
    private static let cookiesRedirectsAndSignIn: DWORD = 0x7
    private static let connectionInfo: DWORD = 93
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
              let closeHandle = symbol("WinHttpCloseHandle", as: Close.self) else { return nil }
        (self.open, self.connect, self.openRequest, self.setOption) = (open, connect, openRequest, setOption)
        (self.queryOption, self.setTimeouts, self.sendRequest) = (queryOption, setTimeouts, sendRequest)
        (self.receiveResponse, self.queryHeaders, self.readData) = (receiveResponse, queryHeaders, readData)
        self.closeHandle = closeHandle
    }

    func session() -> Handle? {
        guard let session = "Yardlet".withCString(encodedAs: UTF16.self, { open($0, Self.noProxy, nil, nil, 0) }) else { return nil }
        guard setTimeouts(session, 10_000, 10_000, 10_000, 20_000) != 0 else {
            close(session)
            return nil
        }
        return session
    }

    func connection(to url: URL, in session: Handle) -> Handle? {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: true), var host = parts.percentEncodedHost,
              let port = UInt16(exactly: parts.port ?? 443) else { return nil }
        if host.contains(":"), !host.hasPrefix("[") { host = "[\(host)]" }
        return host.withCString(encodedAs: UTF16.self) { connect(session, $0, port, 0) }
    }

    func request(_ url: URL, on connection: Handle) -> Handle? {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: true) else { return nil }
        let path = parts.percentEncodedPath.isEmpty ? "/" : parts.percentEncodedPath
        let target = path + (parts.percentEncodedQuery.map { "?" + $0 } ?? "")
        let request = "GET".withCString(encodedAs: UTF16.self) { verb in
            target.withCString(encodedAs: UTF16.self) { openRequest(connection, verb, $0, nil, nil, nil, Self.secure) }
        }
        guard let request else { return nil }
        var features = Self.cookiesRedirectsAndSignIn
        guard setOption(request, Self.disableFeature, &features, DWORD(MemoryLayout<DWORD>.size)) != 0 else {
            close(request)
            return nil
        }
        return request
    }

    func send(_ request: Handle) -> Bool {
        let headers = "Accept: \(TranscriptWebImageLoader.accepted)"
        let isSent = headers.withCString(encodedAs: UTF16.self) {
            sendRequest(request, $0, DWORD(headers.utf16.count), nil, 0, 0, 0) != 0
        }
        return isSent && receiveResponse(request, nil) != 0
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
        var text = [UInt16](repeating: 0, count: 8_192)
        var size = DWORD(text.count * MemoryLayout<UInt16>.size)
        guard queryHeaders(request, header.rawValue, nil, &text, &size, nil) != 0 else { return nil }
        return String(decoding: text.prefix(Int(size) / MemoryLayout<UInt16>.size), as: UTF16.self)
    }

    func body(of request: Handle, limit: Int, isStopped: () -> Bool) -> Data? {
        var data = Data(), piece = [UInt8](repeating: 0, count: 64 * 1_024)
        while !isStopped() {
            var count: DWORD = 0
            guard readData(request, &piece, DWORD(piece.count), &count) != 0 else { return nil }
            guard count > 0 else { return data.isEmpty ? nil : data }
            data.append(contentsOf: piece.prefix(Int(count)))
            guard data.count <= limit else { return nil }
        }
        return nil
    }

    func close(_ handle: Handle) {
        _ = closeHandle(handle)
    }
}
