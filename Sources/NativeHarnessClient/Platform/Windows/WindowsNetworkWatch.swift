import Foundation
import WinSDK

@MainActor
final class NetworkWatch {
    static let shared = NetworkWatch()
    static let settling: Duration = .milliseconds(500)

    private var handles: [HANDLE] = []
    private var changes: Unmanaged<Changes>?
    private var reading: Task<Void, Never>?
    private var reported: Bool?

    func start(reporting model: AppModel) {
        model.continuations.resolvesHost = { await NetworkWatch.reaches($0) }
        start { [weak model] in model?.networkPathChanged(isSatisfied: $0) }
    }

    func start(_ report: @escaping @MainActor (Bool) -> Void) {
        guard changes == nil else { return }
        let changes = Unmanaged.passRetained(Changes { [weak self] in
            Task { @MainActor in self?.read(after: NetworkWatch.settling, report) }
        })
        self.changes = changes
        var routes: HANDLE?, interfaces: HANDLE?
        _ = NotifyRouteChange2(ADDRESS_FAMILY(AF_UNSPEC), { @Sendable context, _, _ in
            if let context { Unmanaged<Changes>.fromOpaque(context).takeUnretainedValue().changed() }
        }, changes.toOpaque(), 0, &routes)
        _ = NotifyIpInterfaceChange(ADDRESS_FAMILY(AF_UNSPEC), { @Sendable context, _, _ in
            if let context { Unmanaged<Changes>.fromOpaque(context).takeUnretainedValue().changed() }
        }, changes.toOpaque(), 0, &interfaces)
        handles = [routes, interfaces].compactMap(\.self)
        read(after: .zero, report)
    }

    func stop() {
        for handle in handles { _ = CancelMibChangeNotify2(handle) }
        handles = []
        changes?.release()
        changes = nil
        reading?.cancel()
        reported = nil
    }

    private func read(after delay: Duration, _ report: @escaping @MainActor (Bool) -> Void) {
        guard changes != nil else { return }
        reading?.cancel()
        reading = Task {
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            let isReachable = await Task.detached { Self.hasRouteOut() }.value
            guard !Task.isCancelled, reported != isReachable else { return }
            reported = isReachable
            QAEventLog.shared.write("network: \(isReachable ? "there" : "gone")")
            report(isReachable)
        }
    }

    nonisolated static func reaches(_ host: String, environment: [String: String] = ProcessInfo.processInfo.environment,
                                    resolves: @Sendable (String) async -> Bool = HostLookup.resolves) async -> Bool {
        if await resolves(host) { return true }
        guard let proxy = WindowsHTTPTransport.proxyHost(in: environment) else { return false }
        return await resolves(proxy)
    }

    nonisolated static func hasRouteOut() -> Bool {
        hasRoute(AF_INET, to: "192.0.2.1") || hasRoute(AF_INET6, to: "2001:db8::1")
    }

    private nonisolated static func hasRoute(_ family: Int32, to address: String) -> Bool {
        var target = SOCKADDR_INET(), source = SOCKADDR_INET(), route = MIB_IPFORWARD_ROW2()
        target.si_family = ADDRESS_FAMILY(family)
        let isRead = family == AF_INET ? inet_pton(family, address, &target.Ipv4.sin_addr) : inet_pton(family, address, &target.Ipv6.sin6_addr)
        guard isRead == 1 else { return false }
        return GetBestRoute2(nil, 0, nil, &target, 0, &route, &source) == DWORD(NO_ERROR)
    }

    private final class Changes: Sendable {
        let changed: @Sendable () -> Void

        init(_ changed: @escaping @Sendable () -> Void) {
            self.changed = changed
        }
    }
}
