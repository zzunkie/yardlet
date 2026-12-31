import SwiftUI

struct TaskCallsBlock: View {
    let center: BotCenter
    let taskID: UUID
    let title: String
    @State private var showsEarlier = false
    @State private var rowsHeight: CGFloat = 0
    @Environment(\.yardletInterfaceScale) private var scale

    private var conversation: BotParty { .task(taskID.uuidString, name: title) }
    private var personCalls: [BotCall] { center.calls(in: conversation).filter(\.isFromPerson) }

    var body: some View {
        let held = center.held(in: conversation)
        let unread = personCalls.filter { $0.ownerReadAt == nil }
        let earlier = personCalls.filter { $0.ownerReadAt != nil }
        let shown = (showsEarlier ? earlier : []) + unread
        VStack(alignment: .leading, spacing: 12) {
            if !earlier.isEmpty {
                Button(showsEarlier ? L10n.string("Hide earlier calls")
                       : L10n.counted(earlier.count, "Show %lld earlier call", "Show %lld earlier calls")) {
                    showsEarlier.toggle()
                }
                .designButton(.quiet)
            }
            if !shown.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        ForEach(shown) { call in
                            callView(call)
                        }
                    }
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { rowsHeight = $0 }
                }
                .defaultScrollAnchor(.bottom)
                .frame(height: min(rowsHeight, 320 * scale))
            }
            if held > 0 {
                BotContinueCard(held: held, onContinue: { center.continueChain(in: conversation) },
                                onStop: { center.stopChain(in: conversation) })
            }
        }
        .frame(maxWidth: DesignMetrics.column)
        .padding(.horizontal, 28)
        .padding(.vertical, personCalls.isEmpty && held == 0 ? 0 : 12)
        .frame(maxWidth: .infinity)
        .task(id: taskID) { center.refreshCalls(conversation) }
    }

    @ViewBuilder private func callView(_ call: BotCall) -> some View {
        Text(call.text)
            .font(.parity(.body, scale: scale))
            .foregroundStyle(ParityTheme.text)
            .lineSpacing(5)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(ParityTheme.userBubbleFill, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .padding(.leading, 64)
            .frame(maxWidth: .infinity, alignment: .trailing)
        ForEach(Array(call.callees.enumerated()), id: \.offset) { _, callee in
            BotGuestReply(callee: callee, center: center)
        }
    }
}
