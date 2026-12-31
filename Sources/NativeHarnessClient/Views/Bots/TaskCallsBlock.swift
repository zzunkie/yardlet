import SwiftUI

struct TaskCallsBlock: View {
    let center: BotCenter
    let taskID: UUID
    let title: String
    @Environment(\.yardletInterfaceScale) private var scale

    private var conversation: BotParty { .task(taskID.uuidString, name: title) }
    private var shown: [BotCall] {
        center.calls(in: conversation).filter { $0.isFromPerson && $0.ownerReadAt == nil }
    }

    var body: some View {
        let held = center.held(in: conversation)
        VStack(alignment: .leading, spacing: 16) {
            ForEach(shown) { call in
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
            if held > 0 {
                BotContinueCard(held: held, onContinue: { center.continueChain(in: conversation) },
                                onStop: { center.stopChain(in: conversation) })
            }
        }
        .frame(maxWidth: DesignMetrics.column)
        .padding(.horizontal, 28)
        .padding(.vertical, shown.isEmpty && held == 0 ? 0 : 12)
        .frame(maxWidth: .infinity)
        .task(id: taskID) { center.refreshCalls(conversation) }
    }
}
