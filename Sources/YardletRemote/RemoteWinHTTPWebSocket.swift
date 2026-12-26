#if os(Windows)
import Foundation
import FoundationNetworking
import WinSDK

final class RemoteClientWebSocket: @unchecked Sendable {
    typealias Message = URLSessionWebSocketTask.Message
    typealias CloseCode = URLSessionWebSocketTask.CloseCode

    struct Ending: LocalizedError, CustomStringConvertible {
        var description: String
        var errorDescription: String? { description }
    }

    private enum Phase {
        case idle
        case connecting
        case open
        case over
    }

    fileprivate enum Event {
        case proxyDecided
        case requestSent
        case answered
        case received(count: Int, kind: UInt32)
        case sent
        case closeSent
        case failed(DWORD)
    }

    private struct Outgoing {
        var kind: UInt32
        var bytes: Data
        var sent: (@Sendable (Error?) -> Void)?
        var closeCode: UInt16?
    }

    private static let closeLimit: TimeInterval = 5
    private static let pieceSize = 64 * 1024
    static let heldMessageLimit = 1_024
    static let heldByteLimit = 4 * 1024 * 1024

    private let url: URL
    private let headers: [String: String]
    private let maximumMessageSize: Int
    private let timeout: TimeInterval
    private let queue = DispatchQueue(label: "yardlet.remote.websocket")
    private let callbacks = DispatchQueue(label: "yardlet.remote.websocket.callbacks")
    private let lock = NSLock()
    private var code = CloseCode.invalid
    private var peerCode: Int?
    private var reason: Data?
    private var chosenProtocol: String?

    private var phase = Phase.idle
    private var goesDirect = false
    private var isProxyDecided = false
    private var proxyWantsSignIn = false
    private var connection: HINTERNET?
    private var request: HINTERNET?
    private var socket: HINTERNET?
    private var ending: Ending?
    private var isClosing = false
    private var isCloseSent = false
    private var hasPeerClosed = false
    private var outgoing: [Outgoing] = []
    private var sending: Outgoing?
    private var sendingBytes: UnsafeMutableRawBufferPointer?
    private var piece = UnsafeMutableRawBufferPointer.allocate(byteCount: RemoteClientWebSocket.pieceSize, alignment: 8)
    private let pieceCount = UnsafeMutablePointer<DWORD>.allocate(capacity: 1)
    private let pieceKind = UnsafeMutablePointer<UInt32>.allocate(capacity: 1)
    private var joined = Data()
    private var messages: [Message] = []
    private var heldBytes = 0
    private var isPaused = false
    private var receivers: [@Sendable (Result<Message, Error>) -> Void] = []

    static func connecting(to url: URL, headers: [String: String] = [:], maximumMessageSize: Int,
                           timeout: TimeInterval = 60) -> RemoteClientWebSocket {
        RemoteClientWebSocket(url: url, headers: headers, maximumMessageSize: maximumMessageSize, timeout: timeout)
    }

    private init(url: URL, headers: [String: String], maximumMessageSize: Int, timeout: TimeInterval) {
        self.url = url
        self.headers = headers
        self.maximumMessageSize = maximumMessageSize
        self.timeout = timeout
    }

    deinit {
        piece.deallocate()
        pieceCount.deallocate()
        pieceKind.deallocate()
        sendingBytes?.deallocate()
    }

    var closeCode: CloseCode { lock.withLock { code } }
    var closeNumber: Int? { lock.withLock { peerCode ?? (code == .invalid ? nil : code.rawValue) } }
    var closeReason: Data? { lock.withLock { reason } }
    var selectedProtocol: String? { lock.withLock { chosenProtocol } }

    func resume() {
        queue.async { [self] in
            guard phase == .idle else { return }
            connect()
        }
    }

    func cancel(with code: CloseCode, reason: Data?) {
        lock.withLock { if self.code == .invalid { self.code = code } }
        queue.async { [self] in
            guard phase != .over, !isClosing else { return }
            end("Cancelled")
            if phase == .open { queueClose(code.rawValue, reason: reason) } else { finish("Cancelled") }
        }
    }

    func send(_ message: Message, completionHandler: @escaping @Sendable (Error?) -> Void) {
        queue.async { [self] in
            if let ending { return callbacks.async { completionHandler(ending) } }
            switch message {
            case let .data(data):
                outgoing.append(Outgoing(kind: WinHTTP.binaryMessage, bytes: data, sent: completionHandler))
            case let .string(text):
                outgoing.append(Outgoing(kind: WinHTTP.textMessage, bytes: Data(text.utf8), sent: completionHandler))
            @unknown default:
                return callbacks.async { completionHandler(Ending(description: "Unknown message")) }
            }
            sendNext()
        }
    }

    func send(_ message: Message) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            send(message) { error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume() }
            }
        }
    }

    func receive(completionHandler: @escaping @Sendable (Result<Message, Error>) -> Void) {
        queue.async { [self] in
            if !messages.isEmpty {
                let message = messages.removeFirst()
                heldBytes -= Self.size(of: message)
                resumeReceiving()
                callbacks.async { completionHandler(.success(message)) }
            } else if let ending {
                callbacks.async { completionHandler(.failure(ending)) }
            } else {
                receivers.append(completionHandler)
            }
        }
    }

    func receive() async throws -> Message {
        try await withCheckedThrowingContinuation { continuation in
            receive { continuation.resume(with: $0) }
        }
    }

    private func connect() {
        guard let http = WinHTTP.shared else { return finish("WinHTTP could not be opened") }
        guard let address = Address(url) else { return finish("Not a WebSocket address: \(url)") }
        guard let head = Self.head(headers) else { return finish("A header of the request holds a line break") }
        phase = .connecting
        let usesProxy = address.followsProxy && !goesDirect, session = usesProxy ? http.session : http.direct
        connection = address.host.withCString(encodedAs: UTF16.self) { http.connect(session, $0, address.port, 0) }
        guard let connection else { return finish(http.describe(GetLastError())) }
        request = "GET".withCString(encodedAs: UTF16.self) { verb in
            address.target.withCString(encodedAs: UTF16.self) { target in
                http.openRequest(connection, verb, target, nil, nil, nil, address.isSecure ? WinHTTP.secure : 0)
            }
        }
        guard let request else { return finish(http.describe(GetLastError())) }
        let context = Unmanaged.passRetained(self)
        guard http.set(request, WinHTTP.contextValue, UInt(bitPattern: context.toOpaque())) else {
            context.release()
            return finish(http.describe(GetLastError()))
        }
        _ = http.setOption(request, WinHTTP.clientCertificate, nil, 0)
        guard http.set(request, WinHTTP.disableFeature, WinHTTP.cookiesRedirectsAndSignIn),
              http.setTimeouts(request, 0, usesProxy ? Int32(min(timeout, 60) * 1_000 / 3) : 0, 0, 0) != 0,
              http.setOption(request, WinHTTP.upgradeToWebSocket, nil, 0) != 0,
              head.withCString(encodedAs: UTF16.self, {
                  http.sendRequest(request, head.isEmpty ? nil : $0, head.isEmpty ? 0 : .max, nil, 0, 0,
                                   UInt(bitPattern: context.toOpaque()))
              }) != 0
        else { return failed(http.describe(GetLastError()), http) }
        queue.asyncAfter(deadline: .now() + timeout) { [weak self] in
            guard let self, self.phase == .connecting else { return }
            self.giveUp("The server did not answer in time")
        }
        guard usesProxy else { return }
        queue.asyncAfter(deadline: .now() + Self.detectionLimit(within: timeout)) { [weak self] in
            guard let self, self.phase == .connecting, !self.goesDirect, !self.isProxyDecided else { return }
            self.failed("The proxy was not found in time", http)
        }
    }

    static func detectionLimit(within timeout: TimeInterval) -> TimeInterval { min(timeout / 3, 5) }

    private func failed(_ description: String, _ http: WinHTTP) {
        guard phase == .connecting, !goesDirect, Address(url)?.followsProxy == true else { return giveUp(description) }
        goesDirect = true
        for handle in [request, connection].compactMap({ $0 }) { _ = http.close(handle) }
        (request, connection) = (nil, nil)
        connect()
    }

    private func giveUp(_ description: String) {
        finish(Self.ending(description, proxyWantsSignIn: proxyWantsSignIn))
    }

    static func ending(_ description: String, proxyWantsSignIn: Bool) -> String {
        proxyWantsSignIn ? RemoteRelayClient.proxyWantsSignIn : description
    }

    fileprivate func post(_ event: Event, from handle: UInt) {
        queue.async { [self] in
            guard let http = WinHTTP.shared, let current = socket ?? request, UInt(bitPattern: current) == handle else { return }
            take(event, http)
        }
    }

    private func take(_ event: Event, _ http: WinHTTP) {
        switch event {
        case .proxyDecided:
            isProxyDecided = true
        case .requestSent:
            if http.receiveResponse(request, nil) == 0 { failed(http.describe(GetLastError()), http) }
        case .answered:
            open(http)
        case let .received(count, kind):
            received(count, kind, http)
        case .sent:
            let done = sending?.sent
            sending = nil
            sendingBytes?.deallocate()
            sendingBytes = nil
            if let done { callbacks.async { done(nil) } }
            sendNext()
        case .closeSent:
            isCloseSent = true
            if hasPeerClosed { finish(nil) }
        case let .failed(error):
            failed(http.describe(error), http)
        }
    }

    private func open(_ http: WinHTTP) {
        var status: DWORD = 0
        var size = DWORD(MemoryLayout<DWORD>.size)
        guard http.queryHeaders(request, WinHTTP.statusNumber, nil, &status, &size, nil) != 0 else {
            return finish(http.describe(GetLastError()))
        }
        guard status == 101 else {
            let answer = "The server answered \(status) rather than switching to a WebSocket"
            if status == WinHTTP.proxyWantsSignIn { proxyWantsSignIn = true }
            return status == WinHTTP.proxyWantsSignIn || http.isProxysAnswer(request) ? failed(answer, http) : finish(answer)
        }
        let selected = http.header("Sec-WebSocket-Protocol", of: request)
        lock.withLock { chosenProtocol = selected }
        let context = Unmanaged.passRetained(self)
        socket = http.completeUpgrade(request, UInt(bitPattern: context.toOpaque()))
        guard socket != nil else {
            context.release()
            return finish(http.describe(GetLastError()))
        }
        _ = http.close(request)
        request = nil
        phase = .open
        receiveNext(http)
        sendNext()
    }

    private func receiveNext(_ http: WinHTTP) {
        guard let socket else { return }
        let error = http.receive(socket, piece.baseAddress, DWORD(piece.count), pieceCount, pieceKind)
        if error != 0 { finish(http.describe(error)) }
    }

    private func received(_ count: Int, _ kind: UInt32, _ http: WinHTTP) {
        guard kind != WinHTTP.closeFrame else { return peerClosed(http) }
        if ending == nil {
            guard joined.count + count <= maximumMessageSize else {
                joined = Data()
                end("The server's message is too big")
                queueClose(CloseCode.messageTooBig.rawValue, reason: nil)
                return receiveNext(http)
            }
            joined.append(contentsOf: UnsafeRawBufferPointer(rebasing: piece[..<count]))
            if kind == WinHTTP.binaryMessage || kind == WinHTTP.textMessage {
                deliver(kind == WinHTTP.textMessage ? .string(String(decoding: joined, as: UTF8.self)) : .data(joined))
                joined = Data()
            }
        }
        guard ending != nil || !isHoldingEnough else {
            isPaused = true
            return
        }
        receiveNext(http)
    }

    private var isHoldingEnough: Bool { messages.count >= Self.heldMessageLimit || heldBytes >= Self.heldByteLimit }

    private func resumeReceiving() {
        guard isPaused, phase == .open, ending != nil || !isHoldingEnough, let http = WinHTTP.shared else { return }
        isPaused = false
        receiveNext(http)
    }

    private static func size(of message: Message) -> Int {
        switch message {
        case let .data(data): data.count
        case let .string(text): text.utf8.count
        @unknown default: 0
        }
    }

    private func peerClosed(_ http: WinHTTP) {
        hasPeerClosed = true
        var status: UInt16 = 0
        var length: DWORD = 0
        var text = [UInt8](repeating: 0, count: 123)
        let known = http.queryCloseStatus(socket, &status, &text, DWORD(text.count), &length) == 0
        if ending == nil {
            lock.withLock {
                peerCode = known ? Int(status) : nil
                code = known ? CloseCode(rawValue: Int(status)) ?? .noStatusReceived : .noStatusReceived
                reason = known && length > 0 ? Data(text.prefix(Int(length))) : nil
            }
        }
        end("The peer closed the connection")
        if isCloseSent { finish(nil) } else { queueClose(CloseCode.normalClosure.rawValue, reason: nil) }
    }

    private func deliver(_ message: Message) {
        guard !receivers.isEmpty else {
            messages.append(message)
            heldBytes += Self.size(of: message)
            return
        }
        let receiver = receivers.removeFirst()
        callbacks.async { receiver(.success(message)) }
    }

    private func sendNext() {
        guard phase == .open, sending == nil, !outgoing.isEmpty, let http = WinHTTP.shared else { return }
        let next = outgoing.removeFirst()
        let bytes = UnsafeMutableRawBufferPointer.allocate(byteCount: max(1, next.bytes.count), alignment: 8)
        next.bytes.withUnsafeBytes { bytes.copyMemory(from: $0) }
        sending = next
        sendingBytes = bytes
        let start = next.bytes.isEmpty ? nil : bytes.baseAddress
        let error = if let closeCode = next.closeCode {
            http.shutdown(socket, closeCode, start, DWORD(next.bytes.count))
        } else {
            http.send(socket, next.kind, start, DWORD(next.bytes.count))
        }
        if error != 0 { finish(http.describe(error)) }
    }

    private func queueClose(_ rawCode: Int, reason: Data?) {
        guard phase == .open, !isClosing else { return }
        isClosing = true
        outgoing.append(Outgoing(kind: WinHTTP.closeFrame, bytes: Data((reason ?? Data()).prefix(123)),
                                 closeCode: UInt16(exactly: rawCode) ?? 1000))
        sendNext()
        queue.asyncAfter(deadline: .now() + Self.closeLimit) { [weak self] in self?.finish(nil) }
    }

    @discardableResult
    private func end(_ description: String) -> Ending {
        let first = ending ?? Ending(description: description)
        ending = first
        let waiting = receivers
        receivers = []
        if !waiting.isEmpty { callbacks.async { for receiver in waiting { receiver(.failure(first)) } } }
        resumeReceiving()
        return first
    }

    private func finish(_ description: String?) {
        guard phase != .over else { return }
        phase = .over
        let ended = end(description ?? "The connection ended")
        let unsent = ([sending].compactMap { $0 } + outgoing).compactMap(\.sent)
        outgoing = []
        sending = nil
        for handle in [socket, request, connection].compactMap({ $0 }) { _ = WinHTTP.shared?.close(handle) }
        (socket, request, connection) = (nil, nil, nil)
        if !unsent.isEmpty { callbacks.async { for sent in unsent { sent(ended) } } }
    }

    static func head(_ headers: [String: String]) -> String? {
        let lines = headers.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value)" }
        guard !lines.contains(where: { $0.contains(where: \.isNewline) }) else { return nil }
        return lines.joined(separator: "\r\n")
    }

    struct Address: Equatable {
        var host: String
        var port: UInt16
        var target: String
        var isSecure: Bool

        init?(_ url: URL) {
            guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
                  var host = components.encodedHost, !host.isEmpty else { return nil }
            switch components.scheme?.lowercased() {
            case "ws": isSecure = false
            case "wss": isSecure = true
            default: return nil
            }
            if host.contains(":"), !host.hasPrefix("[") { host = "[\(host)]" }
            self.host = host
            guard let port = UInt16(exactly: components.port ?? (isSecure ? 443 : 80)) else { return nil }
            self.port = port
            let path = components.percentEncodedPath.isEmpty ? "/" : components.percentEncodedPath
            target = path + (components.percentEncodedQuery.map { "?" + $0 } ?? "")
        }

        var followsProxy: Bool {
            guard isSecure else { return false }
            let name = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]."))
            if RemoteAddressSelection.numbers(of: name) != nil { return RemoteAddressSelection.isPublic(name) }
            return name.contains(".") && ![".local", ".localhost", ".ts.net"].contains(where: name.hasSuffix)
        }
    }
}

typealias HINTERNET = UnsafeMutableRawPointer

private let webSocketStatusChanged: WinHTTP.StatusChanged = { handle, context, status, details, _ in
    guard let pointer = UnsafeMutableRawPointer(bitPattern: context) else { return }
    let retained = Unmanaged<RemoteClientWebSocket>.fromOpaque(pointer)
    if status == WinHTTP.handleClosing { return retained.release() }
    let event: RemoteClientWebSocket.Event? = switch status {
    case WinHTTP.resolvingName, WinHTTP.connectingToServer, WinHTTP.sendingRequest: .proxyDecided
    case WinHTTP.sendRequestComplete: .requestSent
    case WinHTTP.headersAvailable: .answered
    case WinHTTP.writeComplete: .sent
    case WinHTTP.shutdownComplete: .closeSent
    case WinHTTP.readComplete:
        details.map { .received(count: Int($0.load(as: DWORD.self)), kind: $0.load(fromByteOffset: 4, as: UInt32.self)) }
    case WinHTTP.requestError: .failed(details?.load(fromByteOffset: 8, as: DWORD.self) ?? 0)
    default: nil
    }
    if let event { retained.takeUnretainedValue().post(event, from: UInt(bitPattern: handle)) }
}

struct WinHTTP: @unchecked Sendable {
    typealias StatusChanged = @convention(c) (HINTERNET?, UInt, DWORD, UnsafeMutableRawPointer?, DWORD) -> Void
    typealias Open = @convention(c) (UnsafePointer<UInt16>?, DWORD, UnsafePointer<UInt16>?, UnsafePointer<UInt16>?, DWORD) -> HINTERNET?
    typealias SetStatusCallback = @convention(c) (HINTERNET?, StatusChanged?, DWORD, UInt) -> UnsafeMutableRawPointer?
    typealias Connect = @convention(c) (HINTERNET?, UnsafePointer<UInt16>?, UInt16, DWORD) -> HINTERNET?
    typealias OpenRequest = @convention(c) (HINTERNET?, UnsafePointer<UInt16>?, UnsafePointer<UInt16>?, UnsafePointer<UInt16>?,
                                            UnsafePointer<UInt16>?, UnsafeMutableRawPointer?, DWORD) -> HINTERNET?
    typealias SetOption = @convention(c) (HINTERNET?, DWORD, UnsafeMutableRawPointer?, DWORD) -> Int32
    typealias QueryOption = @convention(c) (HINTERNET?, DWORD, UnsafeMutableRawPointer?, UnsafeMutablePointer<DWORD>?) -> Int32
    typealias SetTimeouts = @convention(c) (HINTERNET?, Int32, Int32, Int32, Int32) -> Int32
    typealias SendRequest = @convention(c) (HINTERNET?, UnsafePointer<UInt16>?, DWORD, UnsafeMutableRawPointer?, DWORD, DWORD, UInt) -> Int32
    typealias ReceiveResponse = @convention(c) (HINTERNET?, UnsafeMutableRawPointer?) -> Int32
    typealias QueryHeaders = @convention(c) (HINTERNET?, DWORD, UnsafePointer<UInt16>?, UnsafeMutableRawPointer?,
                                             UnsafeMutablePointer<DWORD>?, UnsafeMutablePointer<DWORD>?) -> Int32
    typealias CompleteUpgrade = @convention(c) (HINTERNET?, UInt) -> HINTERNET?
    typealias Send = @convention(c) (HINTERNET?, UInt32, UnsafeMutableRawPointer?, DWORD) -> DWORD
    typealias Receive = @convention(c) (HINTERNET?, UnsafeMutableRawPointer?, DWORD, UnsafeMutablePointer<DWORD>?,
                                        UnsafeMutablePointer<UInt32>?) -> DWORD
    typealias Shutdown = @convention(c) (HINTERNET?, UInt16, UnsafeMutableRawPointer?, DWORD) -> DWORD
    typealias QueryCloseStatus = @convention(c) (HINTERNET?, UnsafeMutablePointer<UInt16>?, UnsafeMutableRawPointer?, DWORD,
                                                 UnsafeMutablePointer<DWORD>?) -> DWORD
    typealias Close = @convention(c) (HINTERNET?) -> Int32

    static let noProxy: DWORD = 1
    static let systemProxy: DWORD = 4
    static let asynchronous: DWORD = 0x1000_0000
    static let secure: DWORD = 0x0080_0000
    static let contextValue: DWORD = 45
    static let clientCertificate: DWORD = 47
    static let disableFeature: DWORD = 63
    static let cookiesRedirectsAndSignIn: DWORD = 0x7
    static let proxysAnswer: DWORD = 104
    static let upgradeToWebSocket: DWORD = 114
    static let statusNumber: DWORD = 19 | 0x2000_0000
    static let proxyWantsSignIn: DWORD = 407
    static let namedHeader: DWORD = 65535
    static let everyNotification: DWORD = 0xFFFF_FFFF
    static let resolvingName: DWORD = 0x0000_0001
    static let connectingToServer: DWORD = 0x0000_0004
    static let sendingRequest: DWORD = 0x0000_0010
    static let handleClosing: DWORD = 0x0000_0800
    static let headersAvailable: DWORD = 0x0002_0000
    static let readComplete: DWORD = 0x0008_0000
    static let writeComplete: DWORD = 0x0010_0000
    static let requestError: DWORD = 0x0020_0000
    static let sendRequestComplete: DWORD = 0x0040_0000
    static let shutdownComplete: DWORD = 0x0400_0000
    static let binaryMessage: UInt32 = 0
    static let textMessage: UInt32 = 2
    static let closeFrame: UInt32 = 4

    let library: HMODULE
    let session: HINTERNET
    let direct: HINTERNET
    let connect: Connect
    let openRequest: OpenRequest
    let setOption: SetOption
    let queryOption: QueryOption
    let setTimeouts: SetTimeouts
    let sendRequest: SendRequest
    let receiveResponse: ReceiveResponse
    let queryHeaders: QueryHeaders
    let completeUpgrade: CompleteUpgrade
    let send: Send
    let receive: Receive
    let shutdown: Shutdown
    let queryCloseStatus: QueryCloseStatus
    let close: Close

    static let shared: WinHTTP? = {
        let loaded = "winhttp.dll".withCString(encodedAs: UTF16.self) {
            LoadLibraryExW($0, nil, DWORD(LOAD_LIBRARY_SEARCH_SYSTEM32))
        }
        guard let library = loaded else { return nil }
        func symbol<T>(_ name: String, as type: T.Type) -> T? {
            GetProcAddress(library, name).map { unsafeBitCast($0, to: type) }
        }
        guard let open = symbol("WinHttpOpen", as: Open.self),
              let setStatusCallback = symbol("WinHttpSetStatusCallback", as: SetStatusCallback.self),
              let connect = symbol("WinHttpConnect", as: Connect.self),
              let openRequest = symbol("WinHttpOpenRequest", as: OpenRequest.self),
              let setOption = symbol("WinHttpSetOption", as: SetOption.self),
              let queryOption = symbol("WinHttpQueryOption", as: QueryOption.self),
              let setTimeouts = symbol("WinHttpSetTimeouts", as: SetTimeouts.self),
              let sendRequest = symbol("WinHttpSendRequest", as: SendRequest.self),
              let receiveResponse = symbol("WinHttpReceiveResponse", as: ReceiveResponse.self),
              let queryHeaders = symbol("WinHttpQueryHeaders", as: QueryHeaders.self),
              let completeUpgrade = symbol("WinHttpWebSocketCompleteUpgrade", as: CompleteUpgrade.self),
              let send = symbol("WinHttpWebSocketSend", as: Send.self),
              let receive = symbol("WinHttpWebSocketReceive", as: Receive.self),
              let shutdown = symbol("WinHttpWebSocketShutdown", as: Shutdown.self),
              let queryCloseStatus = symbol("WinHttpWebSocketQueryCloseStatus", as: QueryCloseStatus.self),
              let close = symbol("WinHttpCloseHandle", as: Close.self),
              let session = open(nil, systemProxy, nil, nil, asynchronous),
              let direct = open(nil, noProxy, nil, nil, asynchronous)
        else { return nil }
        for session in [session, direct] {
            guard setStatusCallback(session, webSocketStatusChanged, everyNotification, 0) != UnsafeMutableRawPointer(bitPattern: -1)
            else { return nil }
        }
        return WinHTTP(library: library, session: session, direct: direct, connect: connect, openRequest: openRequest,
                       setOption: setOption, queryOption: queryOption, setTimeouts: setTimeouts, sendRequest: sendRequest,
                       receiveResponse: receiveResponse, queryHeaders: queryHeaders, completeUpgrade: completeUpgrade,
                       send: send, receive: receive, shutdown: shutdown, queryCloseStatus: queryCloseStatus, close: close)
    }()

    func set<Value: BitwiseCopyable>(_ handle: HINTERNET, _ option: DWORD, _ value: Value) -> Bool {
        withUnsafePointer(to: value) {
            setOption(handle, option, UnsafeMutableRawPointer(mutating: $0), DWORD(MemoryLayout<Value>.size)) != 0
        }
    }

    func isProxysAnswer(_ request: HINTERNET?) -> Bool {
        var answer: Int32 = 0
        var size = DWORD(MemoryLayout<Int32>.size)
        return queryOption(request, Self.proxysAnswer, &answer, &size) != 0 && answer != 0
    }

    func header(_ name: String, of request: HINTERNET?) -> String? {
        var text = [UInt16](repeating: 0, count: 2_048)
        var size = DWORD(text.count * MemoryLayout<UInt16>.size)
        let found = name.withCString(encodedAs: UTF16.self) {
            queryHeaders(request, Self.namedHeader, $0, &text, &size, nil) != 0
        }
        return found ? String(decoding: text.prefix(Int(size) / MemoryLayout<UInt16>.size), as: UTF16.self) : nil
    }

    func describe(_ error: DWORD) -> String {
        var text = [UInt16](repeating: 0, count: 512)
        let flags = DWORD(FORMAT_MESSAGE_FROM_HMODULE) | DWORD(FORMAT_MESSAGE_FROM_SYSTEM) | DWORD(FORMAT_MESSAGE_IGNORE_INSERTS)
            | DWORD(FORMAT_MESSAGE_MAX_WIDTH_MASK)
        let count = FormatMessageW(flags, library, error, 0, &text, DWORD(text.count), nil)
        let message = String(decoding: text.prefix(Int(count)), as: UTF16.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return message.isEmpty ? "WinHTTP error \(error)" : "\(message) (\(error))"
    }
}
#endif
