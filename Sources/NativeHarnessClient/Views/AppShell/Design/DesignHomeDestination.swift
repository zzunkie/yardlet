import SwiftUI

struct DesignHomeDestinationMenu: View {
    @Bindable var draft: NewTaskDraft
    let projects: [Project]

    var body: some View {
        DesignHomeDestination(place: Self.place(draft, projects), isChat: draft.startsChat) {
            NewTaskDestinationMenuItems(draft: draft, projects: projects)
        }
    }

    static func place(_ draft: NewTaskDraft, _ projects: [Project]) -> String {
        if draft.startsChat { return L10n.string("Chat (no project)") }
        if let project = NewTaskDestination.project(for: draft, in: projects) { return project.name }
        return draft.workspaceURL?.lastPathComponent ?? L10n.string("Choose project")
    }
}

struct DesignHomeDestination<Items: View>: View {
    let place: String
    let isChat: Bool
    @ViewBuilder let items: () -> Items
    @State private var isHovering = false
    @Environment(\.yardletInterfaceScale) private var interfaceScale

    var body: some View {
        Menu {
            items()
        } label: {
            HStack(spacing: 5) {
                Image(systemName: isChat ? "bubble.left" : "folder")
                    .font(.system(size: 11.5 * interfaceScale, weight: .medium))
                    .foregroundStyle(ParityTheme.text2)
                Text(L10n.string("New task"))
                    .foregroundStyle(ParityTheme.text)
                    .fixedSize()
                Text(place)
                    .foregroundStyle(ParityTheme.text2)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: 160 * interfaceScale, alignment: .leading)
                    .fixedSize(horizontal: true, vertical: false)
                Image(systemName: "chevron.down")
                    .font(.system(size: 8 * interfaceScale, weight: .bold))
                    .foregroundStyle(ParityTheme.text2)
            }
            .font(.parity(.control, weight: .medium, scale: interfaceScale))
            .padding(.horizontal, 7)
            .frame(height: 24 * interfaceScale)
            .background(isHovering ? ParityTheme.hoverFill : .clear,
                        in: RoundedRectangle(cornerRadius: ParityRadius.control, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: ParityRadius.control, style: .continuous))
            .accessibilityElement(children: .ignore)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .parityPointer()
        .onHover { isHovering = $0 }
        .help(L10n.string("Project"))
        .accessibilityLabel(L10n.string("New task"))
        .accessibilityValue(place)
    }
}
