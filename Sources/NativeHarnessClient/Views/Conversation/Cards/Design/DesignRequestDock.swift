import SwiftUI

struct DesignRequestDock: View {
    let requests: [ConversationRequest]
    let actions: ConversationActions
    let maximumHeight: CGFloat

    @State private var cardHeight: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let shadowRoom = ParitySpace.s16

    var body: some View {
        if let front = requests.first {
            let keyed = requests.first { NotificationApprovalProjection.pendingRequest(for: $0) != nil }?.id
            ScrollView {
                DesignRequestCard(request: front, actions: actions, answeredByComposerKeys: front.id == keyed,
                                  waitingBehind: requests.count - 1)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { cardHeight = $0 }
                    .padding(.vertical, Self.shadowRoom)
            }
            .scrollBounceBehavior(.basedOnSize)
            .scrollIndicators(.automatic)
            .scrollClipDisabled(cardHeight + Self.shadowRoom * 2 <= maximumHeight)
            .defaultScrollAnchor(.bottom)
            .frame(height: min(max(cardHeight + Self.shadowRoom * 2, 1), maximumHeight))
            .padding(.vertical, -Self.shadowRoom)
            .id(front.id)
            .transition(.opacity)
            .animation(ParityMotion.easeOut(reduceMotion: reduceMotion), value: front.id)
            .conversationColumn()
            .padding(.bottom, ParitySpace.s8)
            .accessibilityElement(children: .contain)
        }
    }
}
