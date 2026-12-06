import SwiftUI

@MainActor
final class ScrollHoverRest {
    private(set) var isScrolling = false
    private var waiting: [ObjectIdentifier: (Bool) -> Void] = [:]

    private var delivery: DispatchWorkItem?

    func scrolls(_ isScrolling: Bool) {
        guard isScrolling != self.isScrolling else { return }
        self.isScrolling = isScrolling
        delivery?.cancel()
        delivery = nil
        guard !isScrolling, !waiting.isEmpty else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            delivery = nil
            let resting = waiting.values
            waiting = [:]
            for hover in resting { hover(true) }
        }
        delivery = work
        DispatchQueue.main.async(execute: work)
    }

    func pointer(isOver: Bool, _ row: AnyObject, hover: @escaping (Bool) -> Void) {
        if isOver, isScrolling || delivery != nil {
            waiting[ObjectIdentifier(row)] = hover
        } else {
            waiting[ObjectIdentifier(row)] = nil
            hover(isOver)
        }
    }

    func disappear() {
        delivery?.cancel()
        delivery = nil
        waiting.removeAll()
        isScrolling = false
    }

    func forget(_ row: AnyObject) {
        waiting[ObjectIdentifier(row)] = nil
    }
}

private struct ScrollHoverRestKey: EnvironmentKey {
    static let defaultValue: ScrollHoverRest? = nil
}

extension EnvironmentValues {
    var scrollHoverRest: ScrollHoverRest? {
        get { self[ScrollHoverRestKey.self] }
        set { self[ScrollHoverRestKey.self] = newValue }
    }
}

private struct RestsHoverWhileScrolling: ViewModifier {
    @State private var rest = ScrollHoverRest()

    func body(content: Content) -> some View {
        content
            .onScrollPhaseChange { _, phase in rest.scrolls(phase != .idle) }
            .onDisappear { rest.disappear() }
            .environment(\.scrollHoverRest, rest)
    }
}

private struct RestingHover: ViewModifier {
    let action: (Bool) -> Void
    @Environment(\.scrollHoverRest) private var rest
    @State private var row = Row()

    private final class Row {}

    func body(content: Content) -> some View {
        content
            .onHover { isOver in
                if let rest {
                    rest.pointer(isOver: isOver, row, hover: action)
                } else {
                    action(isOver)
                }
            }
            .onDisappear { rest?.forget(row) }
    }
}

extension View {
    func restsHoverWhileScrolling() -> some View {
        modifier(RestsHoverWhileScrolling())
    }

    func onRestingHover(perform action: @escaping (Bool) -> Void) -> some View {
        modifier(RestingHover(action: action))
    }
}
