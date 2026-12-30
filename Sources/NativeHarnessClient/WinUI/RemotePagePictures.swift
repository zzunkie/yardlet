import Foundation
import UWP
import WindowsFoundation
import WinUI

struct RemotePageStack: Equatable {
    private(set) var bars: Int?
    private(set) var base: Int?
    private(set) var top: Int?

    var order: [Int] {
        [bars, base, top].reduce(into: []) { order, layer in
            if let layer, !order.contains(layer) { order.append(layer) }
        }
    }

    mutating func put(_ layer: Int, over: Bool, isWhole: Bool, isSamePage: Bool) -> Bool {
        if !isSamePage { self = RemotePageStack() }
        top = layer
        guard !over || base == nil else { return false }
        base = layer
        if isWhole { bars = layer }
        return true
    }

    mutating func dropTop() { top = base }

    func free(of count: Int, after last: Int?) -> Int {
        let first = (last ?? count - 1) + 1
        return (0..<count).lazy.map { (first + $0) % count }.first { !order.contains($0) } ?? 0
    }
}

@MainActor
final class RemotePagePictures {
    typealias Size = RemotePageSheet.Size

    @MainActor
    private final class Layer {
        let view = Grid()
        let images = (0..<RemotePageDetail.mostParts).map { _ in Image() }
        var isOpen = false
        var page = ""
        var size: Size?
        var parts: [RemotePagePart] = []
        var placed: [RemotePagePart]?
        var fit: RemotePageFit?

        var image: Image { images[0] }

        init() {
            for image in images {
                image.stretch = .fill
                image.horizontalAlignment = .left
                image.verticalAlignment = .top
                view.children.append(image)
            }
        }

        func show(_ bitmap: BitmapImage?) {
            for (number, image) in images.enumerated() {
                let wanted = number < max(parts.count, 1) ? bitmap : nil
                if wanted != nil || image.source != nil { image.source = wanted }
            }
        }
    }

    private static let count = 4
    private static let rest: Duration = .milliseconds(300)

    let view = Grid()
    var onOpen: @MainActor () -> Void = {}
    private let layers = (0..<RemotePagePictures.count).map { _ in Layer() }
    private var order = Array(0..<RemotePagePictures.count)
    private var stack = RemotePageStack()
    private var coming: Int?
    private var last: Int?
    private var sheet = RemotePageSheet()
    private var area: Size = (0, 0)
    private var clearing: Task<Void, Never>?

    init() {
        for (index, layer) in layers.enumerated() {
            layer.image.imageOpened.addHandler { [weak self] _, _ in
                guard let self else { return }
                self.layers[index].isOpen = true
                if self.coming == index { self.onOpen() } else { self.clearSoon() }
            }
            view.children.append(layer.view)
        }
    }

    var shown: (size: Size, fit: RemotePageFit)? {
        guard let layer = stack.top.map({ layers[$0] }), let size = layer.size, let fit = layer.fit else { return nil }
        return (size, fit)
    }

    var hasBars: Bool { stack.bars != nil }

    func leavePage() { sheet.forget() }

    func clear() {
        stack = RemotePageStack()
        coming = nil
        sheet.forget()
        for index in layers.indices { empty(index) }
    }

    func begin(_ size: Size, of page: String, parts: [RemotePagePart]) -> BitmapImage {
        let index = stack.free(of: Self.count, after: last), bitmap = BitmapImage()
        coming = index
        last = index
        sheet.take(size, area: area)
        layers[index].isOpen = false
        layers[index].page = page
        layers[index].size = size
        layers[index].parts = parts
        place(index)
        layers[index].show(bitmap)
        return bitmap
    }

    func drop() {
        if let coming { empty(coming) }
        coming = nil
    }

    func finish(over: Bool) -> Bool {
        guard let coming, let size = layers[coming].size else { return false }
        self.coming = nil
        let whole = sheet.size(for: size, area: area), base = stack.base.map { layers[$0] }
        let isSamePage = base?.page == layers[coming].page && base?.size.map {
            RemotePageSheet.areAlike(sheet.size(for: $0, area: area), whole)
        } == true
        if !isSamePage { layers[coming].parts = [] }
        let isBase = stack.put(coming, over: over, isWhole: size == whole, isSamePage: isSamePage)
        arrange()
        if isSamePage { clearSoon() } else { clearFree() }
        return isBase
    }

    func dropTop() {
        guard stack.top != stack.base else { return }
        stack.dropTop()
        arrange()
        clearSoon()
    }

    func place(in area: Size, asked: Size?) {
        self.area = area
        sheet.asked = asked
        for index in layers.indices { place(index) }
    }

    private func place(_ index: Int) {
        let layer = layers[index]
        guard let size = layer.size,
              let fit = RemotePageFit(width: size.width, height: size.height, area: area, sheet: sheet) else { return }
        guard fit != layer.fit || layer.parts != layer.placed else { return }
        layer.fit = fit
        layer.placed = layer.parts
        for (number, image) in layer.images.enumerated() {
            image.margin = Thickness(left: fit.left, top: 0, right: 0, bottom: 0)
            image.width = fit.width
            image.height = fit.height
            image.clip = layer.parts.indices.contains(number) ? Self.shape(of: layer.parts[number], in: fit) : nil
        }
    }

    private static func shape(of part: RemotePagePart, in fit: RemotePageFit) -> RectangleGeometry {
        let shape = RectangleGeometry()
        shape.rect = Rect(x: Float(part.left * fit.width), y: Float(part.top * fit.height),
                          width: Float((part.right - part.left) * fit.width), height: Float((part.bottom - part.top) * fit.height))
        return shape
    }

    private func arrange() {
        for index in stack.order {
            guard let place = order.firstIndex(of: index), place != order.count - 1 else { continue }
            try? view.children.move(UInt32(place), UInt32(order.count - 1))
            order.append(order.remove(at: place))
        }
        for index in stack.order { place(index) }
    }

    private func clearSoon() {
        guard clearing == nil else { return }
        clearing = Task { [weak self] in
            try? await Task.sleep(for: Self.rest)
            guard let self else { return }
            self.clearing = nil
            self.clearFree()
        }
    }

    private func clearFree() {
        guard stack.order.allSatisfy({ layers[$0].isOpen }) else { return }
        for index in layers.indices where index != coming && !stack.order.contains(index) { empty(index) }
    }

    private func empty(_ index: Int) {
        layers[index].show(nil)
        layers[index].size = nil
        layers[index].parts = []
    }
}
