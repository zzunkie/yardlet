import SwiftUI

struct SidebarActivityFooterButton: View {
    let toggle: ActivityViewToggle
    @State private var isHovering = false
    @Environment(\.yardletInterfaceScale) private var interfaceScale

    var body: some View {
        Button(action: toggle.toggle) {
            icon
                .font(.system(size: 13 * interfaceScale))
                .frame(width: 30 * interfaceScale, height: SidebarAccountButton.height * interfaceScale)
                .contentShape(Rectangle())
                .background(toggle.isOn ? ParityTheme.selectedFill : isHovering ? ParityTheme.hoverFill : .clear,
                            in: SidebarMetrics.rowShape())
                .fixedSize()
        }
        .buttonStyle(.plain)
        .parityPointer()
        .onHover { isHovering = $0 }
        .help(ShortcutHelp.text(toggle.help, MacShortcut.toggleActivityView.binding))
        .accessibilityLabel(toggle.accessibilityLabel)
        .accessibilityHint(L10n.string("See chats that are unread, active, or awaiting a response"))
        .accessibilityAddTraits(toggle.isOn ? .isSelected : [])
    }

    @ViewBuilder
    private var icon: some View {
        if toggle.needsAttention {
            Image(systemName: "bell.badge")
                .symbolRenderingMode(.palette)
                .foregroundStyle(ParityTheme.accent, toggle.isOn || isHovering ? ParityTheme.text : ParityTheme.text2)
        } else {
            Image(systemName: "bell")
                .foregroundStyle(toggle.isOn || isHovering ? ParityTheme.text : ParityTheme.text2)
        }
    }
}
