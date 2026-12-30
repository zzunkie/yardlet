import SwiftUI

extension EnvironmentValues {
    @Entry var conversationMarkTracker: ConversationMarkTracker?
}

@MainActor @Observable
final class ConversationMarkTracker {
    nonisolated static let rowSpace = "conversationMarkRow"

    private(set) var marks: [ConversationMark] = []
    private(set) var active: Int?
    private(set) var pinned: ConversationMark?

    @ObservationIgnored private var index = ConversationMarkIndex()
    @ObservationIgnored private var spans: [String: ClosedRange<CGFloat>] = [:]
    @ObservationIgnored private var reading = ConversationMarkReading()
    @ObservationIgnored private var requeries = false
    @ObservationIgnored var requery: (() -> Void)?
    @ObservationIgnored private(set) var publications = 0

    init() {}

    func update(rows: [ConversationTurn]) {
        guard index.update(rows: rows) else { return }
        let kept = Set(index.marks.map(\.id))
        spans = spans.filter { kept.contains($0.key) }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if marks != index.marks {
                marks = index.marks
                publications += 1
            }
            publish(reading)
            requery?()
        }
    }

    func span(of id: String) -> ClosedRange<CGFloat>? { spans[id] }

    func report(_ span: ClosedRange<CGFloat>, for id: String) {
        guard spans[id] != span else { return }
        spans[id] = span
        guard !requeries else { return }
        requeries = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            requeries = false
            requery?()
        }
    }

    func observe(_ geometry: ConversationRowGeometry, top: CGFloat, bottom: CGFloat, atEnd: Bool, deferred: Bool) {
        let next = index.reading(in: geometry, top: top, bottom: bottom, atEnd: atEnd) { [spans] in spans[$0] }
        guard next != reading else { return }
        reading = next
        if deferred {
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                publish(reading)
            }
        } else {
            publish(next)
        }
    }

    private func publish(_ reading: ConversationMarkReading) {
        let marks = index.marks
        let active = reading.active.flatMap { marks.indices.contains($0) ? $0 : nil }
        let pinned = reading.pinned.flatMap { marks.indices.contains($0) ? marks[$0] : nil }
        if self.active != active {
            self.active = active
            publications += 1
        }
        if self.pinned != pinned {
            self.pinned = pinned
            publications += 1
        }
    }
}

struct ConversationMarkFrame: ViewModifier {
    let itemID: String
    @Environment(\.conversationMarkTracker) private var tracker

    func body(content: Content) -> some View {
        if let tracker {
            content.onGeometryChange(for: ClosedRange<CGFloat>.self) { proxy in
                let frame = proxy.frame(in: .named(ConversationMarkTracker.rowSpace))
                return frame.minY...max(frame.minY, frame.maxY)
            } action: { span in
                tracker.report(span, for: itemID)
            }
        } else {
            content
        }
    }
}
