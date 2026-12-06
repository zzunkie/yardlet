import Foundation
import YardletRemote

@MainActor
enum PushTargets {
    struct Entry: Codable, Equatable {
        var relay: URL
        var room: String
        var target: String
    }

    private static let savedKey = "pushTargets"
    private static let removalsKey = "pushTargetRemovals"
    private static var isRemoving = false
    private static var registering: Set<String> = []
    private static var arrived: [String: String] = [:]
    private static var waiting: [String: (id: UUID, continuation: CheckedContinuation<String?, Never>)] = [:]
    private static var removedCount: [String: Int] = [:]

    static func relay(for host: RemoteSavedHost) -> URL? {
        guard let relay = PhoneAccount.configuredRelay, let named = host.relayURL.flatMap(URL.init(string:)),
              relay.host()?.lowercased() == named.host()?.lowercased(), relay.port == named.port else { return nil }
        return relay
    }

    static func register(provider: String, token: String, relay: URL, room: String, hostID: String) async -> String? {
        let removedBefore = removedCount[hostID, default: 0]
        var saved = read([String: Entry].self, savedKey) ?? [:]
        let held = saved[hostID].flatMap { $0.relay == relay && $0.room == room ? $0.target : nil }
        registering.insert(room)
        arrived[room] = nil
        defer { registering.remove(room) }
        let answered: String?
        do {
            answered = try await RemoteAccountClient(baseURL: relay)
                .registerPushTarget(room: room, provider: provider, token: token, held: held)
        } catch {
            return nil
        }
        let sent = answered == nil ? await arrival(in: room) : nil
        guard let target = answered ?? sent else { return nil }
        let entry = Entry(relay: relay, room: room, target: target)
        guard removedCount[hostID, default: 0] == removedBefore else {
            write((read([Entry].self, removalsKey) ?? []) + [entry], removalsKey)
            removeWaiting()
            return nil
        }
        saved = read([String: Entry].self, savedKey) ?? [:]
        let earlier = saved.updateValue(entry, forKey: hostID)
        write(saved, savedKey)
        var removals = (read([Entry].self, removalsKey) ?? []).filter { $0 != entry }
        if let earlier, earlier != entry { removals.append(earlier) }
        write(removals, removalsKey)
        removeWaiting()
        return target
    }

    static func received(target: String, room: String) {
        guard registering.contains(room) else { return }
        if let waiter = waiting.removeValue(forKey: room) {
            waiter.continuation.resume(returning: target)
        } else {
            arrived[room] = target
        }
    }

    private static func arrival(in room: String) async -> String? {
        if let target = arrived.removeValue(forKey: room) { return target }
        let id = UUID()
        return await withCheckedContinuation { continuation in
            waiting[room] = (id, continuation)
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(30))
                guard waiting[room]?.id == id else { return }
                waiting.removeValue(forKey: room)?.continuation.resume(returning: nil)
            }
        }
    }

    static func remove(hostID: String) {
        removedCount[hostID, default: 0] += 1
        var saved = read([String: Entry].self, savedKey) ?? [:]
        guard let entry = saved.removeValue(forKey: hostID) else { return }
        write(saved, savedKey)
        write((read([Entry].self, removalsKey) ?? []) + [entry], removalsKey)
        removeWaiting()
    }

    static func removeWaiting() {
        let waiting = read([Entry].self, removalsKey) ?? []
        guard !waiting.isEmpty, !isRemoving else { return }
        isRemoving = true
        Task {
            var done: [Entry] = []
            for entry in waiting {
                do {
                    try await RemoteAccountClient(baseURL: entry.relay).removePushTarget(room: entry.room, target: entry.target)
                    done.append(entry)
                } catch let failure as RemoteAccountClient.Failure where failure.status == 400 || failure.status == 404 {
                    done.append(entry)
                } catch {}
            }
            write((read([Entry].self, removalsKey) ?? []).filter { !done.contains($0) }, removalsKey)
            isRemoving = false
        }
    }

    private static func read<Value: Decodable>(_ type: Value.Type, _ key: String) -> Value? {
        UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode(type, from: $0) }
    }

    private static func write(_ value: some Encodable, _ key: String) {
        UserDefaults.standard.set(try? JSONEncoder().encode(value), forKey: key)
    }
}
