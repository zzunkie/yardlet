import SwiftUI

struct ConversationRequestDock: View {
    let requests: [ConversationRequest]
    let actions: ConversationActions
    let maximumHeight: CGFloat

    static let maximumEdges = 2
    static let heightShare: CGFloat = 0.6
    static let edgeStep = ParitySpace.s8

    @State private var cardHeight: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        if NewDesign.isOn {
            DesignRequestDock(requests: requests, actions: actions, maximumHeight: maximumHeight)
        } else if let front = requests.first {
            let edges = min(requests.count - 1, Self.maximumEdges)
            let keyed = requests.first { NotificationApprovalProjection.pendingRequest(for: $0) != nil }?.id
            ScrollView {
                ConversationRequestCard(request: front, actions: actions, answeredByComposerKeys: front.id == keyed,
                                        waitingBehind: requests.count - 1)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { cardHeight = $0 }
            }
            .scrollBounceBehavior(.basedOnSize)
            .scrollIndicators(.automatic)
            .defaultScrollAnchor(.bottom)
            .frame(height: min(max(cardHeight, 1), maximumHeight))
            .clipShape(RoundedRectangle(cornerRadius: ParityTheme.panelCornerRadius))
            .overlay {
                if cardHeight > maximumHeight {
                    RoundedRectangle(cornerRadius: ParityTheme.panelCornerRadius)
                        .stroke(ParityTheme.strongSeparator)
                }
            }
            .background {
                RoundedRectangle(cornerRadius: ParityTheme.panelCornerRadius)
                    .fill(ParityTheme.elevated)
                    .shadow(color: .black.opacity(colorScheme == .dark ? 0.28 : 0.06), radius: 12, y: 4)
            }
            .background(alignment: .top) { edgesBehind(edges) }
            .id(front.id)
            .transition(.opacity)
            .animation(ParityMotion.easeOut(reduceMotion: reduceMotion), value: front.id)
            .padding(.top, CGFloat(edges) * Self.edgeStep)
            .conversationColumn()
            .padding(.bottom, 8)
            .accessibilityElement(children: .contain)
        }
    }

    private func edgesBehind(_ count: Int) -> some View {
        ZStack(alignment: .top) {
            ForEach((1...max(count, 1)).reversed(), id: \.self) { depth in
                if depth <= count {
                    ConversationRequestPanel()
                        .frame(height: 40)
                        .scaleEffect(x: 1 - 0.03 * CGFloat(depth), y: 1, anchor: .top)
                        .offset(y: -Self.edgeStep * CGFloat(depth))
                        .opacity(1 - 0.25 * Double(depth))
                }
            }
        }
        .accessibilityHidden(true)
    }
}
