import SwiftUI

struct NewTaskHeaderIdentity: View {
    let identity: TaskHeaderIdentity
    @Environment(\.yardletInterfaceScale) private var interfaceScale

    var body: some View {
        let session = identity.session, actions = identity.actions
        VStack(alignment: .leading, spacing: DesignTitleBarMetrics.titleGap) {
            TaskTitleMenu(session: session, actions: actions, type: .body, weight: .semibold)
                .layoutPriority(1)
            HStack(spacing: ParitySpace.s4) {
                Text(actions.projectName(session))
                    .lineLimit(1)
                    .truncationMode(.tail)
                Text(verbatim: "·").fixedSize().accessibilityHidden(true)
                TaskHeaderStatus(session: session, actions: actions, compact: true,
                                 showsHarnessName: identity.showsHarnessName, dragsByHarness: identity.dragsByHarness)
            }
            .font(.parity(.caption, scale: interfaceScale))
            .foregroundStyle(ParityTheme.text2)
            .padding(.leading, 3)
        }
    }
}
