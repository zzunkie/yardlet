import SwiftUI

struct BotScreenHost: View {
    let center: BotCenter
    let screen: BotScreen
    let titleBar: (AnyView) -> AnyView
    @Environment(\.botWindowID) private var window
    @State private var width: CGFloat = 0

    private var aboutBotID: String? {
        if case let .chat(id) = screen, center.showsAbout(id, in: window) { id } else { nil }
    }

    private var makesRoom: Bool { aboutBotID != nil && width >= DesignMetrics.info + BotScreenHost.narrowestChat }

    static let narrowestChat: CGFloat = 480

    var body: some View {
        VStack(spacing: 0) {
            titleBar(AnyView(BotTitle(center: center, screen: screen)))
            switch screen {
            case .start: BotStartView(center: center)
            case .review: BotReviewView(center: center)
            case let .chat(id):
                BotChatView(center: center, botID: id).id(id)
                    .padding(.trailing, makesRoom ? DesignMetrics.info : 0)
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .overlay(alignment: .topTrailing) {
            if let id = aboutBotID {
                BotAboutCard(center: center, botID: id)
                    .padding(.top, ParityTheme.titleBarHeight)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            }
        }
        .background(ParityTheme.canvas)
    }
}

struct BotTitle: View {
    let center: BotCenter
    let screen: BotScreen
    @Environment(\.botWindowID) private var window
    @Environment(\.yardletInterfaceScale) private var scale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 10) {
            switch screen {
            case .start:
                lines(L10n.string("New bot"), L10n.string("Describe the job the way you'd say it"))
            case .review:
                lines(L10n.string("New bot"), L10n.string("Check before creating"))
            case let .chat(id):
                if let bot = center.bot(id) {
                    BotLivingFaceView(source: bot.face, size: 28 * scale, mood: bot.isOnline ? .rest : .off,
                                      animation: .pulse, name: bot.name)
                    lines(bot.name, bot.isOnline ? BotText.device(bot.device)
                          : L10n.format("%@ is offline", bot.device))
                }
            }
            Spacer(minLength: 8)
            if case let .chat(id) = screen, !center.showsAbout(id, in: window), let bot = center.bot(id) {
                DesignIconButton(systemName: "info.circle", help: L10n.format("About %@", bot.name)) {
                    withAnimation(ParityMotion.easeInOut(reduceMotion: reduceMotion)) { center.aboutBotID = id }
                }
            } else if case let .chat(id) = screen, center.showsAbout(id, in: window) {
                DesignIconButton(systemName: "info.circle", help: L10n.string("Close"), isOn: true) {
                    withAnimation(ParityMotion.easeInOut(reduceMotion: reduceMotion)) { center.aboutBotID = nil }
                }
                .keyboardShortcut(center.escapeTarget(id) == nil ? MacShortcut.dismiss.binding : nil)
            }
        }
    }

    private func lines(_ title: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title)
                .font(.parity(.control, weight: .semibold, scale: scale))
                .foregroundStyle(ParityTheme.text)
                .lineLimit(1)
            Text(detail)
                .font(.parity(.caption, scale: scale))
                .foregroundStyle(ParityTheme.text2)
                .lineLimit(1)
        }
    }
}

extension EnvironmentValues {
    @Entry var botWindowID: UUID? = nil
}
