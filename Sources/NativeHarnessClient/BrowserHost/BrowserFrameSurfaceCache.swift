import Foundation

struct BrowserFrameSurfaceCache<Surface> {
    struct Entry {
        var surface: Surface
        var tab: BrowserTabID?
        var layer: BrowserFrameLayer?
        var pixelWidth = 0
        var pixelHeight = 0
        var order: UInt64
    }

    static var ringCapacity: Int { 4 }
    static var pendingCapacity: Int { 16 }

    private(set) var entries: [UInt64: Entry] = [:]
    private var counter: UInt64 = 0

    var count: Int { entries.count }

    func surface(for token: UInt64) -> Surface? {
        entries[token]?.surface
    }

    mutating func store(_ surface: Surface, token: UInt64) {
        counter += 1
        entries[token] = Entry(surface: surface, order: counter)
        let pending = entries.filter { $0.value.tab == nil }.sorted { $0.value.order < $1.value.order }
        for (token, _) in pending.dropLast(Self.pendingCapacity) { entries.removeValue(forKey: token) }
    }

    mutating func noteFrame(_ frame: BrowserFrame, tab: BrowserTabID) {
        guard var entry = entries[frame.surface] else { return }
        counter += 1
        entry.tab = tab
        entry.layer = frame.layer
        entry.pixelWidth = frame.pixelWidth
        entry.pixelHeight = frame.pixelHeight
        entry.order = counter
        entries[frame.surface] = entry
        let sameLayer = entries.filter { $0.value.tab == tab && $0.value.layer == frame.layer }
        for (token, other) in sameLayer where other.pixelWidth != frame.pixelWidth || other.pixelHeight != frame.pixelHeight {
            entries.removeValue(forKey: token)
        }
        let ring = entries.filter { $0.value.tab == tab && $0.value.layer == frame.layer }
            .sorted { $0.value.order < $1.value.order }
        for (token, _) in ring.dropLast(Self.ringCapacity) { entries.removeValue(forKey: token) }
    }

    mutating func evict(tab: BrowserTabID, layer: BrowserFrameLayer? = nil) {
        entries = entries.filter { $0.value.tab != tab || (layer != nil && $0.value.layer != layer) }
    }

    mutating func removeAll() {
        entries.removeAll()
    }
}
