import Foundation

struct BrowserAgentBox: Equatable, Hashable, Sendable {
    var x: Double
    var y: Double
    var width: Double
    var height: Double

    static let none = BrowserAgentBox(x: .infinity, y: .infinity, width: 0, height: 0)

    var isNone: Bool { !x.isFinite || !y.isFinite }
    var maxX: Double { x + width }
    var maxY: Double { y + height }

    func moved(_ dx: Double, _ dy: Double) -> BrowserAgentBox {
        isNone ? self : BrowserAgentBox(x: x + dx, y: y + dy, width: width, height: height)
    }

    func meets(_ other: BrowserAgentBox) -> Bool {
        guard !isNone, !other.isNone else { return false }
        return x <= other.maxX && maxX >= other.x && y <= other.maxY && maxY >= other.y
    }

    func intersection(_ other: BrowserAgentBox) -> BrowserAgentBox {
        guard !isNone, !other.isNone else { return .none }
        let left = max(x, other.x), top = max(y, other.y)
        let right = min(maxX, other.maxX), bottom = min(maxY, other.maxY)
        guard right > left, bottom > top else { return .none }
        return BrowserAgentBox(x: left, y: top, width: right - left, height: bottom - top)
    }
}

struct BrowserAgentCue: Equatable, Sendable {
    enum Action: String, Sendable, CaseIterable {
        case click, type, key, scroll, navigate, select, upload, fill
    }

    var action: Action
    var x: Double?
    var y: Double?
}

struct BrowserAgentMark: Equatable, Sendable {
    var label: String
    var box: BrowserAgentBox
}

struct BrowserAgentLayout: Equatable {
    struct Frame: Equatable {
        var content: BrowserAgentBox
        var shown: BrowserAgentBox
    }

    var boxes: [BrowserAgentSnapshot.Ref: BrowserAgentBox] = [:]
    var offscreen: Set<BrowserAgentSnapshot.Ref> = []
    var frames: [BrowserAgentSnapshot.Ref: Frame] = [:]
    var owners: Set<BrowserAgentSnapshot.Ref> = []

    static let captureParameters: [String: JSONValue] = [
        "computedStyles": .array([]), "includeDOMRects": .bool(true)
    ]

    mutating func add(_ snapshot: JSONValue, session: String?, frameContent: BrowserAgentBox? = nil, shown: BrowserAgentBox,
                      devicePixels: Double = 1) {
        let documents = snapshot["documents"]?.arrayValue ?? []
        guard !documents.isEmpty else { return }
        let unit = devicePixels.isFinite && devicePixels > 0 ? devicePixels : 1
        func scroll(_ document: JSONValue, _ axis: String) -> Double { (document[axis]?.doubleValue ?? 0) / unit }
        var placed: [Int: (dx: Double, dy: Double, shown: BrowserAgentBox)] = [:]
        var seenOnScreen: Set<BrowserAgentSnapshot.Ref> = []
        let top = documents[0]
        placed[0] = frameContent.map {
            ($0.x - scroll(top, "scrollOffsetX"), $0.y - scroll(top, "scrollOffsetY"), shown)
        } ?? (0, 0, shown)
        var pending = [0]
        var seen: Set<Int> = [0]
        while !pending.isEmpty {
            let index = pending.removeFirst()
            guard let place = placed[index] else { continue }
            let document = documents[index]
            let nodes = document["nodes"]
            let backends = nodes?["backendNodeId"]?.arrayValue?.map { $0.integerValue.map(Int.init) } ?? []
            var children: [Int: Int] = [:]
            if let holders = nodes?["contentDocumentIndex"]?["index"]?.arrayValue,
               let held = nodes?["contentDocumentIndex"]?["value"]?.arrayValue {
                for (holder, document) in zip(holders, held) {
                    if let holder = holder.integerValue, let document = document.integerValue {
                        children[Int(holder)] = Int(document)
                    }
                }
            }
            let layout = document["layout"]
            let indices = layout?["nodeIndex"]?.arrayValue ?? []
            let bounds = layout?["bounds"]?.arrayValue ?? []
            let inner = layout?["clientRects"]?.arrayValue ?? []
            for (position, nodeIndex) in indices.enumerated() {
                guard let nodeIndex = nodeIndex.integerValue.map(Int.init), backends.indices.contains(nodeIndex),
                      let backend = backends[nodeIndex], bounds.indices.contains(position),
                      let box = Self.box(bounds[position], unit) else { continue }
                let element = BrowserAgentSnapshot.Ref(node: backend, session: session)
                let onPage = box.moved(place.dx, place.dy)
                if onPage.meets(place.shown) {
                    if boxes[element].map({ !$0.meets(place.shown) }) ?? true { boxes[element] = onPage }
                    offscreen.remove(element)
                    seenOnScreen.insert(element)
                } else {
                    if boxes[element] == nil { boxes[element] = onPage }
                    if !seenOnScreen.contains(element) { offscreen.insert(element) }
                }
                let child = children[nodeIndex].flatMap { documents.indices.contains($0) ? $0 : nil }
                guard child != nil || owners.contains(element) else { continue }
                let client = inner.indices.contains(position) ? Self.box(inner[position], unit) : nil
                let content = BrowserAgentBox(x: onPage.x + (client?.x ?? 0), y: onPage.y + (client?.y ?? 0),
                                              width: client?.width ?? onPage.width, height: client?.height ?? onPage.height)
                let visible = content.intersection(place.shown)
                frames[element] = Frame(content: content, shown: visible)
                guard let child, seen.insert(child).inserted else { continue }
                let held = documents[child]
                placed[child] = (content.x - scroll(held, "scrollOffsetX"), content.y - scroll(held, "scrollOffsetY"), visible)
                pending.append(child)
            }
        }
    }

    static func devicePixels(in metrics: JSONValue) -> Double {
        guard let device = metrics["layoutViewport"]?["clientWidth"]?.doubleValue,
              let css = metrics["cssLayoutViewport"]?["clientWidth"]?.doubleValue, device > 0, css > 0 else { return 1 }
        return device / css
    }

    private static func box(_ value: JSONValue, _ unit: Double) -> BrowserAgentBox? {
        let numbers = value.arrayValue?.compactMap(\.doubleValue).map { $0 / unit } ?? []
        guard numbers.count == 4, numbers.allSatisfy(\.isFinite) else { return nil }
        return BrowserAgentBox(x: numbers[0], y: numbers[1], width: max(0, numbers[2]), height: max(0, numbers[3]))
    }
}
