#if canImport(Darwin)
import Darwin
#elseif canImport(WinSDK)
import WinSDK
#elseif canImport(Glibc)
import Glibc
#endif
import Foundation

public struct RemoteInterfaceAddress: Equatable, Hashable, Sendable {
    public enum Family: Sendable {
        case ipv4
        case ipv6
    }

    public var interface: String
    public var address: String
    public var family: Family

    public init(interface: String, address: String, family: Family) {
        self.interface = interface
        self.address = address
        self.family = family
    }
}

public enum RemoteAddressSelection {
    public static func isTailscale(_ address: String) -> Bool {
        if let ipv4 = bytes(of: address, family: AF_INET, count: 4) {
            return ipv4[0] == 100 && ipv4[1] & 0xC0 == 64
        }
        let bare = address.split(separator: "%", maxSplits: 1).first.map(String.init) ?? address
        if let ipv6 = bytes(of: bare, family: AF_INET6, count: 16) {
            return ipv6.prefix(6).elementsEqual([0xFD, 0x7A, 0x11, 0x5C, 0xA1, 0xE0])
        }
        return false
    }

    public static func isPrivateLAN(_ address: String) -> Bool {
        guard let ipv4 = bytes(of: address, family: AF_INET, count: 4) else { return false }
        return ipv4[0] == 10 || ipv4[0] == 172 && ipv4[1] & 0xF0 == 16 || ipv4[0] == 192 && ipv4[1] == 168
    }

    public static func path(ofPeer address: String) -> RemotePath {
        let bare = address.split(separator: "%").first.map(String.init) ?? address
        if bare == "127.0.0.1" || bare == "::1" || bare.hasPrefix("::ffff:127.") { return .loopback }
        let unmapped = bare.hasPrefix("::ffff:") ? String(bare.dropFirst(7)) : bare
        return isTailscale(unmapped) ? .tailscale : .local
    }

    public static func numbers(of address: String) -> [UInt8]? {
        bytes(of: address, family: AF_INET, count: 4) ?? bytes(of: address, family: AF_INET6, count: 16)
    }

    private static func bytes(of address: String, family: Int32, count: Int) -> [UInt8]? {
        var bytes = [UInt8](repeating: 0, count: count)
        let read = bytes.withUnsafeMutableBytes { inet_pton(family, address, $0.baseAddress) }
        return read == 1 ? bytes : nil
    }

    #if canImport(Darwin)

    public static func systemInterfaces() -> [RemoteInterfaceAddress] {
        var first: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&first) == 0, let start = first else { return [] }
        defer { freeifaddrs(first) }
        var result: [RemoteInterfaceAddress] = []
        for pointer in sequence(first: start, next: { $0.pointee.ifa_next }) {
            let entry = pointer.pointee
            guard entry.ifa_flags & UInt32(IFF_UP) != 0, let address = entry.ifa_addr else { continue }
            let family: RemoteInterfaceAddress.Family
            switch Int32(address.pointee.sa_family) {
            case AF_INET: family = .ipv4
            case AF_INET6: family = .ipv6
            default: continue
            }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            let length = socklen_t(family == .ipv4 ? MemoryLayout<sockaddr_in>.size : MemoryLayout<sockaddr_in6>.size)
            guard getnameinfo(address, length, &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let text = String(decoding: host.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
            result.append(RemoteInterfaceAddress(interface: String(cString: entry.ifa_name), address: text, family: family))
        }
        return result
    }

    public static func magicDNSName(for ipv4: String) -> String? {
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        guard inet_pton(AF_INET, ipv4, &address.sin_addr) == 1 else { return nil }
        var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        let status = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                getnameinfo($0, socklen_t(MemoryLayout<sockaddr_in>.size), &host, socklen_t(host.count), nil, 0, NI_NAMEREQD)
            }
        }
        guard status == 0 else { return nil }
        return tailnetName(host)
    }

    static func numericHost(_ address: UnsafePointer<sockaddr>, length: Int32) -> String? {
        var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        guard getnameinfo(address, socklen_t(length), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 else { return nil }
        return String(decoding: host.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    #elseif os(Windows)

    public static func systemInterfaces() -> [RemoteInterfaceAddress] {
        guard RemoteWinsock.isStarted else { return [] }
        let flags = ULONG(GAA_FLAG_SKIP_ANYCAST | GAA_FLAG_SKIP_MULTICAST | GAA_FLAG_SKIP_DNS_SERVER)
        var size: ULONG = 16 * 1024
        var buffer = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: 8)
        defer { buffer.deallocate() }
        var status = GetAdaptersAddresses(ULONG(AF_UNSPEC), flags, nil, buffer.assumingMemoryBound(to: IP_ADAPTER_ADDRESSES.self), &size)
        while status == ULONG(ERROR_BUFFER_OVERFLOW) {
            buffer.deallocate()
            buffer = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: 8)
            status = GetAdaptersAddresses(ULONG(AF_UNSPEC), flags, nil, buffer.assumingMemoryBound(to: IP_ADAPTER_ADDRESSES.self), &size)
        }
        guard status == ULONG(ERROR_SUCCESS) else { return [] }
        var result: [RemoteInterfaceAddress] = []
        var adapter: UnsafeMutablePointer<IP_ADAPTER_ADDRESSES>? = buffer.assumingMemoryBound(to: IP_ADAPTER_ADDRESSES.self)
        while let current = adapter {
            adapter = current.pointee.Next
            guard current.pointee.OperStatus == IfOperStatusUp else { continue }
            let name = current.pointee.FriendlyName.map { String(decodingCString: $0, as: UTF16.self) } ?? ""
            var unicast = current.pointee.FirstUnicastAddress
            while let entry = unicast {
                unicast = entry.pointee.Next
                guard let address = entry.pointee.Address.lpSockaddr else { continue }
                let family: RemoteInterfaceAddress.Family
                switch Int32(address.pointee.sa_family) {
                case AF_INET: family = .ipv4
                case AF_INET6: family = .ipv6
                default: continue
                }
                guard let text = numericHost(address, length: entry.pointee.Address.iSockaddrLength) else { continue }
                result.append(RemoteInterfaceAddress(interface: name, address: text, family: family))
            }
        }
        return result
    }

    public static func magicDNSName(for ipv4: String) -> String? {
        guard RemoteWinsock.isStarted else { return nil }
        var address = sockaddr_in()
        address.sin_family = ADDRESS_FAMILY(AF_INET)
        guard inet_pton(AF_INET, ipv4, &address.sin_addr) == 1 else { return nil }
        var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        let status = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                getnameinfo($0, socklen_t(MemoryLayout<sockaddr_in>.size), &host, DWORD(host.count), nil, 0, NI_NAMEREQD)
            }
        }
        guard status == 0 else { return nil }
        return tailnetName(host)
    }

    public static func watchSystemInterfaces(_ changed: @escaping @Sendable () -> Void) -> () -> Void {
        let handler = Unmanaged.passRetained(RemoteInterfaceChanges(changed))
        var interfaces: HANDLE?
        var addresses: HANDLE?
        _ = NotifyIpInterfaceChange(ADDRESS_FAMILY(AF_UNSPEC), { @Sendable context, _, _ in
            if let context { Unmanaged<RemoteInterfaceChanges>.fromOpaque(context).takeUnretainedValue().changed() }
        }, handler.toOpaque(), 0, &interfaces)
        _ = NotifyUnicastIpAddressChange(ADDRESS_FAMILY(AF_UNSPEC), { @Sendable context, _, _ in
            if let context { Unmanaged<RemoteInterfaceChanges>.fromOpaque(context).takeUnretainedValue().changed() }
        }, handler.toOpaque(), 0, &addresses)
        return {
            if let interfaces { _ = CancelMibChangeNotify2(interfaces) }
            if let addresses { _ = CancelMibChangeNotify2(addresses) }
            handler.release()
        }
    }

    static func numericHost(_ address: UnsafePointer<sockaddr>, length: Int32) -> String? {
        var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        guard getnameinfo(address, socklen_t(length), &host, DWORD(host.count), nil, 0, NI_NUMERICHOST) == 0 else { return nil }
        return String(decoding: host.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    #elseif canImport(Glibc)

    public static func systemInterfaces() -> [RemoteInterfaceAddress] {
        var first: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&first) == 0, let start = first else { return [] }
        defer { freeifaddrs(first) }
        var result: [RemoteInterfaceAddress] = []
        for pointer in sequence(first: start, next: { $0.pointee.ifa_next }) {
            let entry = pointer.pointee
            guard entry.ifa_flags & UInt32(IFF_UP) != 0, let address = entry.ifa_addr else { continue }
            let family: RemoteInterfaceAddress.Family
            let length: Int
            switch Int32(address.pointee.sa_family) {
            case AF_INET:
                family = .ipv4
                length = MemoryLayout<sockaddr_in>.size
            case AF_INET6:
                family = .ipv6
                length = MemoryLayout<sockaddr_in6>.size
            default: continue
            }
            guard let text = numericHost(address, length: Int32(length)) else { continue }
            result.append(RemoteInterfaceAddress(interface: String(cString: entry.ifa_name), address: text, family: family))
        }
        return result
    }

    public static func magicDNSName(for ipv4: String) -> String? {
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        guard inet_pton(AF_INET, ipv4, &address.sin_addr) == 1 else { return nil }
        var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        let status = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                getnameinfo($0, socklen_t(MemoryLayout<sockaddr_in>.size), &host, socklen_t(host.count), nil, 0, NI_NAMEREQD)
            }
        }
        guard status == 0 else { return nil }
        return tailnetName(host)
    }

    public static func watchSystemInterfaces(_ changed: @escaping @Sendable () -> Void) -> (() -> Void)? {
        RemoteNetlinkWatch.start(changed).map { watch in { watch.stop() } }
    }

    static func numericHost(_ address: UnsafePointer<sockaddr>, length: Int32) -> String? {
        var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        guard getnameinfo(address, socklen_t(length), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 else { return nil }
        return String(decoding: host.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }
    #endif

    public static func isPrivateListeningAddress(_ address: String) -> Bool {
        address == "127.0.0.1" || address == "::1" || isPrivateLAN(address) || isTailscale(address)
    }

    public static func isPublic(_ address: String) -> Bool {
        if let ipv4 = bytes(of: address, family: AF_INET, count: 4) {
            return !(ipv4[0] == 127 || ipv4[0] == 0 || ipv4[0] >= 224 || ipv4[0] == 169 && ipv4[1] == 254
                || isPrivateLAN(address) || isTailscale(address))
        }
        let bare = address.split(separator: "%", maxSplits: 1).first.map(String.init) ?? address
        guard let ipv6 = bytes(of: bare, family: AF_INET6, count: 16) else { return false }
        return ipv6[0] & 0xE0 == 0x20
    }

    #if canImport(Darwin) || os(Windows) || canImport(Glibc)
    public static func resolvedAddresses(of host: String) -> [String] {
        #if os(Windows)
        guard RemoteWinsock.isStarted else { return [] }
        #endif
        var list: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, nil, nil, &list) == 0, let first = list else { return [] }
        defer { freeaddrinfo(first) }
        var result: [String] = []
        for entry in sequence(first: first, next: { $0.pointee.ai_next }) {
            guard let address = entry.pointee.ai_addr,
                  let text = numericHost(address, length: Int32(truncatingIfNeeded: entry.pointee.ai_addrlen)),
                  !result.contains(text) else { continue }
            result.append(text)
        }
        return result
    }

    private static func tailnetName(_ host: [CChar]) -> String? {
        var name = String(decoding: host.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
        if name.hasSuffix(".") { name.removeLast() }
        return name.lowercased().hasSuffix(".ts.net") ? name : nil
    }
    #endif
}

#if os(Windows)
enum RemoteWinsock {
    static let isStarted: Bool = {
        var data = WSADATA()
        return WSAStartup(0x0202, &data) == 0
    }()
}

private final class RemoteInterfaceChanges: Sendable {
    let changed: @Sendable () -> Void

    init(_ changed: @escaping @Sendable () -> Void) {
        self.changed = changed
    }
}
#endif
