import SwiftUI

struct DesignMenuItem: Identifiable {
    let id: String
    let title: String
    var detail: String?
    var key: String?
    var logo: Image?
    var isChecked = false
    var isDanger = false
    var isEnabled = true
    var startsSection = false
    let action: () -> Void
}

struct DesignMenuPanel: View {
    var title: String?
    let items: [DesignMenuItem]
    var width: CGFloat = DesignMenuPanelMetrics.width
    var highlighted: String?
    var takesFocus = true
    var onDismiss: () -> Void = {}

    @State private var current: String?
    @FocusState private var isFocused: Bool
    @Environment(\.yardletInterfaceScale) private var interfaceScale

    private var choosable: [String] { items.filter(\.isEnabled).map(\.id) }

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            if let title {
                Text(title)
                    .font(.parity(.caption, weight: .medium, scale: interfaceScale))
                    .foregroundStyle(ParityTheme.text2)
                    .padding(.leading, 10)
                    .padding(.top, 5)
                    .padding(.bottom, 3)
                    .accessibilityAddTraits(.isHeader)
            }
            ForEach(items) { item in
                if item.startsSection { DesignRule().padding(.vertical, 5).padding(.horizontal, 10) }
                Button(action: item.action) { DesignMenuRow(item: item, isHighlighted: item.id == current) }
                    .buttonStyle(.plain)
                    .focusable(false)
                    .disabled(!item.isEnabled)
                    .accessibilityAddTraits(item.isChecked ? .isSelected : [])
                    .onHover { isOver in
                        if isOver, item.isEnabled { current = item.id } else if current == item.id { current = nil }
                    }
            }
        }
        .padding(DesignMenuPanelMetrics.padding)
        .frame(width: width * interfaceScale)
        .designFloating(DesignMenuPanelMetrics.radius)
        .focusable(takesFocus)
        .focusEffectDisabled()
        .focused($isFocused)
        .modifier(ModalListNavigation(ids: choosable, selection: $current, choose: choose, toggle: choose))
        .onMacKeyPress(.dismiss) {
            onDismiss()
            return .handled
        }
        .onAppear {
            current = highlighted
            if takesFocus { isFocused = true }
        }
        .onChange(of: highlighted) { _, id in current = id }
        .accessibilityElement(children: .contain)
    }

    private func choose(_ id: String) {
        items.first { $0.id == id && $0.isEnabled }?.action()
    }
}

private struct DesignMenuRow: View {
    let item: DesignMenuItem
    let isHighlighted: Bool
    @Environment(\.yardletInterfaceScale) private var interfaceScale

    var body: some View {
        HStack(spacing: 9) {
            if let logo = item.logo {
                logo.resizable().interpolation(.high).frame(width: 16, height: 16).accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(item.title).foregroundStyle(item.isDanger ? ParityTheme.statusBad : ParityTheme.text)
                if let detail = item.detail {
                    Text(detail).font(.parity(.caption, scale: interfaceScale)).foregroundStyle(ParityTheme.text2)
                }
            }
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .layoutPriority(1)
            Spacer(minLength: 10)
            if let key = item.key {
                Text(key)
                    .font(.parity(.caption, scale: interfaceScale))
                    .foregroundStyle(ParityTheme.text2)
                    .fixedSize()
            }
            if item.isChecked {
                Image(systemName: "checkmark")
                    .font(.system(size: 11 * interfaceScale, weight: .semibold))
                    .foregroundStyle(ParityTheme.text)
                    .accessibilityHidden(true)
            }
        }
        .font(.parity(.control, scale: interfaceScale))
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .frame(minHeight: (item.detail == nil ? DesignMenuPanelMetrics.row : DesignMenuPanelMetrics.detailRow) * interfaceScale)
        .fixedSize(horizontal: false, vertical: true)
        .background(isHighlighted ? ParityTheme.selectedFill : .clear,
                    in: .rect(cornerRadius: DesignMenuPanelMetrics.rowRadius, style: .continuous))
        .opacity(item.isEnabled ? 1 : 0.4)
        .contentShape(.rect)
    }
}
