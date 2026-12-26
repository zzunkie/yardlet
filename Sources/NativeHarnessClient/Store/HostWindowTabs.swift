import Foundation
import Observation

@MainActor
@Observable
final class HostWindowTabs {
    var items: [WindowItem] = []
    private(set) var histories: [WindowItem: WindowTabHistory] = [:]
    private(set) var closed: [ClosedWindowTab] = []
    @ObservationIgnored private var stepping: WindowItem?
    @ObservationIgnored private var switching: WindowItem?

    var showsStrip: Bool { items.count > 1 }

    func noteShown(_ new: WindowItem, from old: WindowItem) {
        follow(new, from: old)
        noteVisit(new, from: old)
    }

    func follow(_ shown: WindowItem, from old: WindowItem) {
        guard !items.isEmpty, !items.contains(shown), let index = items.firstIndex(of: old) else { return }
        items[index] = shown
    }

    func switching(to item: WindowItem) { switching = item }

    func move(_ item: WindowItem, before: WindowItem?) {
        guard item != before, let from = items.firstIndex(of: item) else { return }
        items.remove(at: from)
        items.insert(item, at: before.flatMap { items.firstIndex(of: $0) } ?? items.endIndex)
    }

    func open(_ item: WindowItem, before: WindowItem? = nil, shown: WindowItem) {
        if items.isEmpty { items = [shown] }
        items.removeAll { $0 == item && $0 != shown }
        guard !items.contains(item) else { return }
        let index = before.flatMap { items.firstIndex(of: $0) }
            ?? items.firstIndex(of: shown).map { $0 + 1 } ?? items.endIndex
        items.insert(item, at: index)
    }

    func close(_ item: WindowItem, shown: WindowItem) -> WindowItem? {
        guard showsStrip, let index = items.firstIndex(of: item) else { return nil }
        remove([item])
        let next = item == shown ? items[min(index, items.count - 1)] : nil
        endStripOfOne()
        return next
    }

    func closeOthers(than item: WindowItem) {
        remove(items.filter { $0 != item })
        items = []
    }

    func close(toTheRightOf item: WindowItem, shown: WindowItem) -> WindowItem? {
        guard let index = items.firstIndex(of: item) else { return nil }
        let closing = Array(items[(index + 1)...])
        guard !closing.isEmpty else { return nil }
        remove(closing)
        endStripOfOne()
        return closing.contains(shown) ? item : nil
    }

    func tab(by offset: Int, from shown: WindowItem) -> WindowItem? {
        guard let index = items.firstIndex(of: shown) else { return nil }
        return items[(index + offset + items.count) % items.count]
    }

    func canReopenClosed(from shown: WindowItem, isVisitable: (WindowItem) -> Bool) -> Bool {
        closed.contains { $0.slot.item != shown && isVisitable($0.slot.item) }
    }

    func reopenClosed(shown: WindowItem, isVisitable: (WindowItem) -> Bool) -> WindowItem? {
        while let last = closed.popLast() {
            let item = last.slot.item
            guard item != shown, isVisitable(item) else { continue }
            if !items.contains(item) {
                if items.isEmpty { items = [shown] }
                items.insert(item, at: min(last.index, items.count))
                histories[item] = last.slot.history
            }
            switching = item
            return item
        }
        return nil
    }

    func noteVisit(_ new: WindowItem, from old: WindowItem) {
        defer {
            stepping = nil
            switching = nil
        }
        guard new != old, new != switching else { return }
        var history = histories.removeValue(forKey: old) ?? WindowTabHistory()
        if new == stepping {
            histories[new] = history
            return
        }
        if !items.isEmpty, items.contains(old) {
            histories[old] = history
            return
        }
        history.noteVisit(from: old)
        histories[new] = history
    }

    func canGoBack(from shown: WindowItem, isVisitable: (WindowItem) -> Bool) -> Bool {
        (histories[shown]?.backItems ?? []).contains { self.isVisitable($0, from: shown, isVisitable) }
    }

    func canGoForward(from shown: WindowItem, isVisitable: (WindowItem) -> Bool) -> Bool {
        (histories[shown]?.forwardItems ?? []).contains { self.isVisitable($0, from: shown, isVisitable) }
    }

    func goBack(from shown: WindowItem, isVisitable: (WindowItem) -> Bool) -> WindowItem? {
        step(forward: false, from: shown, isVisitable: isVisitable)
    }

    func goForward(from shown: WindowItem, isVisitable: (WindowItem) -> Bool) -> WindowItem? {
        step(forward: true, from: shown, isVisitable: isVisitable)
    }

    func remove(_ closing: [WindowItem]) {
        let closed = closing.compactMap { item in
            items.firstIndex(of: item).map {
                ClosedWindowTab(slot: WindowTabSlot(item: item, history: histories[item] ?? WindowTabHistory()), index: $0)
            }
        }
        ClosedWindowTab.remember(closed, in: &self.closed)
        let removed = Set(closing)
        items.removeAll { removed.contains($0) }
        for item in closing { histories[item] = nil }
    }

    func removeGone(shown: WindowItem, isThere: (WindowItem) -> Bool) {
        let gone = items.filter { $0 != shown && $0 != .home && !isThere($0) }
        guard !gone.isEmpty else { return }
        remove(gone)
        endStripOfOne()
    }

    private func endStripOfOne() {
        if items.count == 1 { items = [] }
    }

    private func isVisitable(_ item: WindowItem, from shown: WindowItem, _ isVisitable: (WindowItem) -> Bool) -> Bool {
        item != shown && !items.contains(item) && isVisitable(item)
    }

    private func step(forward: Bool, from shown: WindowItem, isVisitable: (WindowItem) -> Bool) -> WindowItem? {
        var history = histories[shown] ?? WindowTabHistory()
        let target = history.step(forward: forward, from: shown) { self.isVisitable($0, from: shown, isVisitable) }
        histories[shown] = history
        stepping = target
        return target
    }
}
