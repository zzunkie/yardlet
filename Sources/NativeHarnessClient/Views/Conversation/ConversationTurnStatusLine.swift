import SwiftUI

struct ConversationTurnStatusLine: View {
    @Environment(\.yardletInterfaceScale) private var interfaceScale
    let progress: ConversationTurnProgress

    var body: some View {
        switch progress {
        case let .reconnecting(status):
            Label(status, systemImage: "arrow.clockwise")
                .font(.system(size: 12 * interfaceScale))
                .foregroundStyle(ConversationDesign.secondary)
        case .thinking:
            Text(L10n.string("Thinking"))
                .font(.system(size: 12 * interfaceScale))
                .foregroundStyle(ConversationDesign.tertiary)
        case .none:
            EmptyView()
        }
    }
}
