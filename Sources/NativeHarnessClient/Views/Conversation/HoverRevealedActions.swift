import SwiftUI

private struct HoverRevealsActionsKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    fileprivate(set) var hoverRevealsActions: Bool {
        get { self[HoverRevealsActionsKey.self] }
        set { self[HoverRevealsActionsKey.self] = newValue }
    }
}

struct RevealsActionsOnHover: ViewModifier {
    @State private var isHovering = false

    func body(content: Content) -> some View {
        content
            .environment(\.hoverRevealsActions, isHovering)
            .pointerHover { isHovering = $0 }
    }
}

struct HoverRevealedAction<Content: View>: View {
    @ViewBuilder let content: Content

    @Environment(\.hoverRevealsActions) private var isHovering
    @Environment(\.revealsSentMessageActions) private var revealsActions
    @FocusState private var hasFocus: Bool

    var body: some View {
        content
            .focused($hasFocus)
            .opacity(isShown ? 1 : 0)
    }

    private var isShown: Bool {
#if DEBUG
        if HoverRevealedActionsCapture.hidesActions { return false }
#endif
        return revealsActions || isHovering || hasFocus
    }
}

struct ConversationMessageAction: Identifiable {
    let id: ConversationTurnAction
    let title: String
    let systemImage: String
    let perform: @MainActor () -> Void
    var copies: (@MainActor () -> String?)? = nil
}

private struct ConversationMessageActionsKey: EnvironmentKey {
    static let defaultValue: [ConversationMessageAction] = []
}

extension EnvironmentValues {
    var conversationMessageActions: [ConversationMessageAction] {
        get { self[ConversationMessageActionsKey.self] }
        set { self[ConversationMessageActionsKey.self] = newValue }
    }
}

struct ConversationMessageActionButtons: View {
    @Environment(\.yardletInterfaceScale) private var interfaceScale
    let actions: [ConversationMessageAction]

    var body: some View {
        ForEach(actions) { action in
            HoverRevealedAction {
                if let copies = action.copies {
                    TranscriptCopyButton(title: action.title, payload: copies)
                } else {
                    button(action)
                }
            }
        }
    }

    private func button(_ action: ConversationMessageAction) -> some View {
        Button(action: action.perform) {
            Label(action.title, systemImage: action.systemImage)
        }
        .buttonStyle(.borderless)
        .parityPointer()
        .font(.yardlet(.caption, scale: interfaceScale))
        .foregroundStyle(.secondary)
        .help(action.title)
    }
}

struct ConversationMessageTime: View {
    @Environment(\.yardletInterfaceScale) private var interfaceScale
    @Environment(\.hoverRevealsActions) private var isHovering
    @Environment(\.revealsSentMessageActions) private var revealsActions
    let date: Date

    var body: some View {
        HoverRevealedAction {
            Group {
                if revealsActions || isHovering {
                    Text(Self.text(for: date))
                        .help(date.formatted(date: .complete, time: .shortened))
                        .accessibilityLabel(date.formatted(date: .complete, time: .shortened))
                } else {
                    Text(verbatim: " ")
                        .accessibilityHidden(true)
                }
            }
            .font(.yardlet(.caption, scale: interfaceScale))
            .monospacedDigit()
            .foregroundStyle(.tertiary)
            .lineLimit(1)
            .fixedSize()
        }
    }

    static func text(for date: Date, now: Date = Date(), calendar: Calendar = .current,
                     locale: Locale = .autoupdatingCurrent) -> String {
        var style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
            .hour().minute()
        if !calendar.isDate(date, inSameDayAs: now) {
            style = style.month(.abbreviated).day()
            if calendar.component(.year, from: date) != calendar.component(.year, from: now) {
                style = style.year()
            }
        }
        return date.formatted(style)
    }
}

#if DEBUG
@MainActor
enum HoverRevealedActionsCapture {
    static var hidesActions = false
    static var hoveredSidebarTaskIDs: Set<UUID> = []
}
#endif
