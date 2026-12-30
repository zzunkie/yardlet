import AppKit
import SwiftUI

struct HomeRecipientAgent: Identifiable, Equatable, Sendable {
    var id: String
    var name: String
    var avatar: Data?
    var isOnline: Bool
}

@MainActor
struct HomeRecipients {
    let center: BotCenter
    var agents: [HomeRecipientAgent]
    var sendToAgent: (String, String) -> Void
    var reconnect: () -> Void

    var hasChoices: Bool { !center.bots.isEmpty || !agents.isEmpty }

    var chosen: BotHomeRecipient {
        switch center.recipient {
        case let .bot(id) where center.bot(id) == nil: .newTask
        case let .personalAgent(id) where !agents.contains(where: { $0.id == id }): .newTask
        default: center.recipient
        }
    }

    static func make(center: BotCenter, agents: PersonalAgentCenter, reveal: @escaping (PersonalAgentIdentity) -> Void,
                     reconnect: @escaping () -> Void) -> HomeRecipients {
        HomeRecipients(center: center, agents: agents.agents.map {
            HomeRecipientAgent(id: $0.id.roomKey, name: $0.name, avatar: agents.avatar(for: $0), isOnline: $0.connection == .online)
        }, sendToAgent: { key, text in
            guard let identity = agents.agents.first(where: { $0.id.roomKey == key })?.id else { return }
            reveal(identity)
            Task { await agents.send(text, to: identity) }
        }, reconnect: reconnect)
    }

    var unreachable: HomeRecipientAgent? {
        guard case let .personalAgent(id) = chosen else { return nil }
        return agents.first { $0.id == id && !$0.isOnline }
    }

    func canDeliver(_ text: String, carriesFiles: Bool) -> Bool {
        chosen != .newTask && unreachable == nil && !carriesFiles
            && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func deliver(_ text: String, carriesFiles: Bool) -> Bool {
        guard canDeliver(text, carriesFiles: carriesFiles) else { return false }
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        switch chosen {
        case .newTask: return false
        case let .bot(id):
            center.send(text, to: id)
            center.open(.chat(id))
            return true
        case let .personalAgent(id):
            guard unreachable == nil else { return false }
            sendToAgent(id, text)
            return true
        }
    }
}

private struct HomeRecipientsKey: EnvironmentKey {
    static var defaultValue: HomeRecipients? { nil }
}

extension EnvironmentValues {
    var homeRecipients: HomeRecipients? {
        get { self[HomeRecipientsKey.self] }
        set { self[HomeRecipientsKey.self] = newValue }
    }
}

struct BotHomeRecipientMenu<TaskItems: View>: View {
    let recipients: HomeRecipients
    let place: String
    let isChat: Bool
    @ViewBuilder let taskItems: () -> TaskItems
    @State private var isHovering = false
    @Environment(\.yardletInterfaceScale) private var scale

    var body: some View {
        Menu {
            Section(L10n.string("New task")) {
                Button { recipients.center.recipient = .newTask } label: {
                    Label(L10n.string("New task"), systemImage: recipients.chosen == .newTask ? "checkmark" : "square.and.pencil")
                }
                if recipients.chosen == .newTask { taskItems() }
            }
            if recipients.hasChoices { Divider() }
            ForEach(recipients.center.bots) { bot in
                Button { recipients.center.recipient = .bot(bot.id) } label: {
                    Label { Text(bot.name) } icon: { BotMenuIcon.image { BotFaceView(source: bot.face, size: 16) } }
                }
            }
            ForEach(recipients.agents) { agent in
                Button { recipients.center.recipient = .personalAgent(agent.id) } label: {
                    Label {
                        Text(agent.isOnline ? agent.name : L10n.format("%@ · Not connected", agent.name))
                    } icon: {
                        BotMenuIcon.image { PersonalAgentAvatarView(name: agent.name, data: agent.avatar, plays: false, size: 16) }
                    }
                }
            }
            Divider()
            Button { recipients.center.start() } label: { Label(L10n.string("New bot…"), systemImage: "plus") }
        } label: {
            HStack(spacing: 6) {
                label
                Image(systemName: "chevron.down")
                    .font(.system(size: 9 * scale, weight: .semibold))
                    .foregroundStyle(ParityTheme.text2)
            }
            .font(.parity(.control, scale: scale))
            .padding(.horizontal, 10)
            .frame(height: DesignMetrics.small * scale)
            .background(isHovering ? ParityTheme.hoverFill : .clear, in: .capsule)
            .contentShape(.capsule)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .onHover { isHovering = $0 }
        .parityPointer()
        .accessibilityLabel(L10n.string("Send to"))
    }

    @ViewBuilder private var label: some View {
        switch recipients.chosen {
        case .newTask:
            Image(systemName: isChat ? "bubble.left" : "folder")
                .font(.system(size: 11.5 * scale, weight: .medium))
                .foregroundStyle(ParityTheme.text2)
            Text(L10n.string("New task")).foregroundStyle(ParityTheme.text).fixedSize()
            Text(place)
                .foregroundStyle(ParityTheme.text2)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: 160 * scale, alignment: .leading)
                .fixedSize(horizontal: true, vertical: false)
        case let .bot(id):
            if let bot = recipients.center.bot(id) {
                BotFaceView(source: bot.face, size: 18, name: bot.name)
                Text(bot.name).foregroundStyle(ParityTheme.text).lineLimit(1)
            }
        case let .personalAgent(id):
            if let agent = recipients.agents.first(where: { $0.id == id }) {
                PersonalAgentAvatarView(name: agent.name, data: agent.avatar, plays: false, size: 18)
                Text(agent.name).foregroundStyle(ParityTheme.text).lineLimit(1)
            }
        }
    }
}

struct BotHomeUnreachableNotice: View {
    let agent: HomeRecipientAgent
    let recipients: HomeRecipients
    @Environment(\.yardletInterfaceScale) private var scale

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "wifi.exclamationmark")
                .font(.system(size: 14 * scale, weight: .medium))
                .foregroundStyle(ParityTheme.warningText)
            VStack(alignment: .leading, spacing: 4) {
                Text(L10n.format("Can't reach %@", agent.name))
                    .font(.parity(.body, weight: .semibold, scale: scale))
                    .foregroundStyle(ParityTheme.text)
                Text(L10n.string("Your draft is kept. You can send it when it is back."))
                    .font(.parity(.control, scale: scale))
                    .foregroundStyle(ParityTheme.text2)
                HStack(spacing: 8) {
                    Button(L10n.string("Switch to new task")) { recipients.center.recipient = .newTask }
                        .designButton(.secondary, height: DesignMetrics.small)
                    Button(L10n.string("Reconnect"), action: recipients.reconnect)
                        .designButton(.quiet, height: DesignMetrics.small)
                }
                .padding(.top, 6)
            }
            Spacer(minLength: 0)
        }
        .padding(16)
        .background(ParityTheme.well, in: RoundedRectangle(cornerRadius: ParityRadius.surface, style: .continuous))
    }
}

@MainActor
enum BotMenuIcon {
    static func image(@ViewBuilder _ content: () -> some View) -> Image {
        let renderer = ImageRenderer(content: content().frame(width: 16, height: 16))
        renderer.scale = NSScreen.main?.backingScaleFactor ?? 2
        guard let image = renderer.nsImage else { return Image(systemName: "circle") }
        image.isTemplate = false
        return Image(nsImage: image)
    }
}
