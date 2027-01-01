import Foundation
import Synchronization
import WinSDK
import YardletRemote

extension RemoteHostDiscovery {
    static let dnsService = RemoteHostDiscovery { discoveryID, found in
        let watch = WindowsHostWatch(discoveryID: discoveryID) { addresses in
            Task { @MainActor in found(addresses) }
        }
        watch.start()
        return { watch.stop() }
    }
}

final class WindowsHostWatch: @unchecked Sendable {
    private let prefix: String
    private let found: @Sendable ([String]) -> Void
    private let lock = NSLock()
    private let query = WideText("\(RemoteProtocol.bonjourType).local")
    private let cancel: UnsafeMutablePointer<DNS_SERVICE_CANCEL>
    private var resolution: WindowsServiceResolution?
    private var reported: [String] = []
    private var isRunning = false

    init(discoveryID: String, found: @escaping @Sendable ([String]) -> Void) {
        prefix = "Yardlet-\(discoveryID)".lowercased()
        self.found = found
        cancel = .allocate(capacity: 1)
        cancel.initialize(to: DNS_SERVICE_CANCEL())
    }

    deinit { cancel.deallocate() }

    func start() {
        lock.withLock {
            guard !isRunning else { return }
            let context = Unmanaged.passRetained(self)
            var request = DNS_SERVICE_BROWSE_REQUEST()
            request.Version = ULONG(DNS_QUERY_REQUEST_VERSION1)
            request.QueryName = UnsafePointer(query.pointer)
            request.pBrowseCallback = { status, context, records in
                defer { if let records { DnsFree(records, DnsFreeRecordList) } }
                guard let context else { return }
                let watch = Unmanaged<WindowsHostWatch>.fromOpaque(context)
                if status == DWORD(ERROR_CANCELLED) { return watch.release() }
                if status == DWORD(ERROR_SUCCESS) { watch.takeUnretainedValue().read(records) }
            }
            request.pQueryContext = context.toOpaque()
            isRunning = DnsServiceBrowse(&request, cancel) == DWORD(DNS_REQUEST_PENDING)
            if !isRunning { context.release() }
        }
    }

    func stop() {
        let (wasRunning, resolution) = lock.withLock { () -> (Bool, WindowsServiceResolution?) in
            defer { isRunning = false; self.resolution = nil }
            return (isRunning, self.resolution)
        }
        resolution?.stop()
        if wasRunning { DnsServiceBrowseCancel(cancel) }
    }

    private func read(_ records: PDNS_RECORD?) {
        var next = records, gone = false, here: String?
        while let record = next {
            next = record.pointee.pNext
            guard record.pointee.wType == WORD(DNS_TYPE_PTR), let name = record.pointee.Data.PTR.pNameHost else { continue }
            let instance = WideText.read(name)
            guard instance.lowercased().hasPrefix(prefix) else { continue }
            if record.pointee.dwTtl > 0 { here = instance } else { gone = true }
        }
        if let here { resolve(here) } else if gone { report([]) }
    }

    private func resolve(_ instance: String) {
        let next = lock.withLock { () -> WindowsServiceResolution? in
            guard isRunning, resolution == nil else { return nil }
            resolution = WindowsServiceResolution(instance) { [weak self] in self?.resolved($0) }
            return resolution
        }
        next?.start()
    }

    private func resolved(_ addresses: [String]) {
        lock.withLock { resolution = nil }
        if !addresses.isEmpty { report(addresses) }
    }

    private func report(_ addresses: [String]) {
        let isNew = lock.withLock { () -> Bool in
            guard isRunning, addresses != reported else { return false }
            reported = addresses
            return true
        }
        if isNew { found(addresses) }
    }
}

final class WindowsServiceResolution: @unchecked Sendable {
    private enum Stage { case ready, open, ended }
    private static let waiting = Mutex<(last: UInt, open: [UInt: WindowsServiceResolution])>((0, [:]))

    private let turn = NSLock()
    private var stage = Stage.ready
    private let query: WideText
    private let cancel: UnsafeMutablePointer<DNS_SERVICE_CANCEL>
    private let done: @Sendable ([String]) -> Void

    init(_ instance: String, done: @escaping @Sendable ([String]) -> Void) {
        query = WideText(instance)
        self.done = done
        cancel = .allocate(capacity: 1)
        cancel.initialize(to: DNS_SERVICE_CANCEL())
    }

    deinit { cancel.deallocate() }

    static var unanswered: Int { waiting.withLock { $0.open.count } }
    var isOpen: Bool { turn.withLock { stage == .open } }

    func start() {
        let isRefused = turn.withLock { () -> Bool in
            guard stage == .ready else { return false }
            stage = ask() ? .open : .ended
            return stage == .ended
        }
        if isRefused { done([]) }
    }

    func stop() {
        turn.withLock {
            let wasOpen = stage == .open
            stage = .ended
            if wasOpen { DnsServiceResolveCancel(cancel) }
        }
    }

    private func ask() -> Bool {
        let key = Self.waiting.withLock { waiting in
            waiting.last += 1
            waiting.open[waiting.last] = self
            return waiting.last
        }
        var request = DNS_SERVICE_RESOLVE_REQUEST()
        request.Version = ULONG(DNS_QUERY_REQUEST_VERSION1)
        request.QueryName = query.pointer
        request.pResolveCompletionCallback = { status, context, instance in
            defer { if let instance { DnsServiceFreeInstance(instance) } }
            guard let resolution = WindowsServiceResolution.take(UInt(bitPattern: context)) else { return }
            DispatchQueue.global().async { resolution.stop() }
            resolution.done(status == DWORD(ERROR_SUCCESS) ? instance.map(WindowsServiceResolution.addresses) ?? [] : [])
        }
        request.pQueryContext = UnsafeMutableRawPointer(bitPattern: key)
        let isPending = DnsServiceResolve(&request, cancel) == DWORD(DNS_REQUEST_PENDING)
        if !isPending { _ = Self.take(key) }
        return isPending
    }

    private static func take(_ key: UInt) -> WindowsServiceResolution? {
        waiting.withLock { $0.open.removeValue(forKey: key) }
    }

    private static func addresses(_ instance: PDNS_SERVICE_INSTANCE) -> [String] {
        let service = instance.pointee
        var hosts: [String] = []
        if let name = service.pszHostName {
            let host = WideText.read(name)
            hosts.append(host.hasSuffix(".") ? String(host.dropLast()) : host)
        }
        if let address = service.ip4Address {
            hosts.append(withUnsafeBytes(of: address.pointee) { $0.map(String.init).joined(separator: ".") })
        }
        return hosts.filter { !$0.isEmpty && $0 != "0.0.0.0" }.map { "\($0):\(service.wPort)" }
    }
}

private final class WideText: @unchecked Sendable {
    let pointer: UnsafeMutablePointer<WCHAR>

    init(_ text: String) {
        let units = Array(text.utf16) + [0]
        pointer = .allocate(capacity: units.count)
        pointer.initialize(from: units, count: units.count)
    }

    deinit { pointer.deallocate() }

    static func read(_ text: UnsafeMutablePointer<some Any>) -> String {
        String(decodingCString: UnsafeRawPointer(text).assumingMemoryBound(to: WCHAR.self), as: UTF16.self)
    }
}
