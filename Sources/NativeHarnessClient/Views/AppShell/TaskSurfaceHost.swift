import AppKit
import SwiftUI

struct TaskSurfaceHost: NSViewRepresentable {
    let taskID: UUID
    let hostings: TaskSurfaceHostings
    let content: AnyView

    func makeNSView(context: Context) -> NSView { NSView() }

    func makeCoordinator() -> TaskSurfaceHostings { hostings }

    func updateNSView(_ container: NSView, context: Context) {
        let window = context.environment
        let (hosting, presence) = hostings.hosting(for: taskID)
        hostings.show(taskID)
        hosting.rootView = AnyView(content
            .environment(\.taskSurfacePresence, presence)
            .environment(\.yardletInterfaceScale, window.yardletInterfaceScale)
            .modifier(MacThemeContent(theme: window.yardletColorTheme))
            .environment(\.yardletCodeFont, window.yardletCodeFont)
            .dynamicTypeSize(window.dynamicTypeSize)
            .environment(\.windowDrag, window.windowDrag)
            .environment(\.taskWindowHeight, window.taskWindowHeight)
            .environment(\.openImageViewer, window.openImageViewer)
            .tint(Color.primary))
        guard hosting.superview !== container else { return }
        for shown in container.subviews { shown.removeFromSuperview() }
        hosting.frame = container.bounds
        hosting.autoresizingMask = [.width, .height]
        container.addSubview(hosting)
    }

    static func dismantleNSView(_ container: NSView, coordinator: TaskSurfaceHostings) {
        for shown in container.subviews { shown.removeFromSuperview() }
        coordinator.show(nil)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSView, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions()
    }
}

@MainActor
final class TaskSurfaceHostings {
    private struct Entry {
        let taskID: UUID
        let hosting: NSHostingView<AnyView>
        let presence: TaskSurfacePresence

        @MainActor func evict() {
            DeferredHostingRelease.enqueue {
                DeferredHostingRelease.enqueue(hosting)
                presence.dismantleConversations()
            }
        }
    }

    private var kept: [Entry] = []

    isolated deinit {
        for entry in kept { entry.evict() }
    }

    func hosting(for taskID: UUID) -> (NSHostingView<AnyView>, TaskSurfacePresence) {
        let found = kept.first { $0.taskID == taskID }
        let hosting = found?.hosting ?? Self.makeHosting()
        let presence = found?.presence ?? TaskSurfacePresence()
        kept.removeAll { $0.taskID == taskID }
        kept.append(Entry(taskID: taskID, hosting: hosting, presence: presence))
        if kept.count > ConversationRenderState.recentLimit {
            kept.removeFirst().evict()
        }
        return (hosting, presence)
    }

    func show(_ taskID: UUID?) {
        for kept in kept {
            let isInWindow = kept.taskID == taskID
            if kept.presence.isInWindow != isInWindow { kept.presence.isInWindow = isInWindow }
        }
    }

    private static func makeHosting() -> NSHostingView<AnyView> {
        let hosting = NSHostingView(rootView: AnyView(EmptyView()))
        hosting.sizingOptions = []
        hosting.safeAreaRegions = []
#if DEBUG
        PerfMemoryCensus.track(hosting, .taskSurfaceHosting)
#endif
        return hosting
    }
}

struct TaskSurfaceFocusScope<Content: View>: View {
    @FocusState private var focusedSurface: TaskSurface?
    @ViewBuilder let content: (FocusState<TaskSurface?>.Binding) -> Content

    var body: some View { content($focusedSurface) }
}

@MainActor
@Observable
final class TaskSurfacePresence {
    var isInWindow = true
    @ObservationIgnored private let conversationLists = NSHashTable<ConversationRowListController>.weakObjects()

    func register(_ list: ConversationRowListController) {
        conversationLists.add(list)
    }

    func dismantleConversations() {
        for list in conversationLists.allObjects { list.dismantle() }
    }
}

private struct TaskSurfacePresenceKey: EnvironmentKey {
    static let defaultValue: TaskSurfacePresence? = nil
}

extension EnvironmentValues {
    var taskSurfacePresence: TaskSurfacePresence? {
        get { self[TaskSurfacePresenceKey.self] }
        set { self[TaskSurfacePresenceKey.self] = newValue }
    }
}

@MainActor
final class DeferredHostingRelease {
    private static let shared = DeferredHostingRelease()
    private let now: () -> ContinuousClock.Instant
    private var pending: [@MainActor () -> Void] = []
    private var releasing: [@MainActor () -> Void] = []
    private var isDrainScheduled = false

    init(now: @escaping () -> ContinuousClock.Instant = { .now }) {
        self.now = now
    }

    static func enqueue(_ hosting: AnyObject) {
        shared.enqueue(hosting)
    }

    static func enqueue(_ release: @escaping @MainActor () -> Void) {
        shared.enqueue(release)
    }

    func enqueue(_ hosting: AnyObject) {
        enqueue { withExtendedLifetime(hosting) {} }
    }

    private func enqueue(_ release: @escaping @MainActor () -> Void) {
        pending.append(release)
        guard !isDrainScheduled else { return }
        isDrainScheduled = true
        scheduleDrain()
    }

    private func scheduleDrain() {
        DispatchQueue.main.async { self.drain() }
    }

    private func drain() {
        if releasing.isEmpty { swap(&releasing, &pending) }
        let deadline = now() + .milliseconds(4)
        repeat {
            autoreleasepool { releasing.removeLast()() }
        } while !releasing.isEmpty && now() < deadline

        if releasing.isEmpty && pending.isEmpty {
            isDrainScheduled = false
        } else {
            scheduleDrain()
        }
    }
}
