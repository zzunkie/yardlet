import SwiftUI

enum SettingsWindowMetrics {
    static let sidebarWidth: CGFloat = 212
    static let headerHeight: CGFloat = 54
    static let rowHeight: CGFloat = 32
    static let sidebarInset: CGFloat = 10
    static let rowInset: CGFloat = 9
    static let pageInset: CGFloat = 26
    static let pageTopInset: CGFloat = 10
    static let groupSpacing: CGFloat = 26
    static let rowVerticalPadding: CGFloat = 11
}

private struct SettingsWindowStyleKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var settingsWindowStyle: Bool {
        get { self[SettingsWindowStyleKey.self] }
        set { self[SettingsWindowStyleKey.self] = newValue }
    }
}

struct SettingsWindowLayout<Sidebar: View, Detail: View>: View {
    let title: String
    var subtitle: String?
    @ViewBuilder let sidebar: Sidebar
    @ViewBuilder let detail: Detail

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 0) { sidebar }
                .padding(.top, SettingsWindowMetrics.headerHeight - DesignMetrics.sidebarInset)
                .frame(width: SettingsWindowMetrics.sidebarWidth)
                .frame(maxHeight: .infinity, alignment: .top)
                .designSidePlate()
                .padding([.leading, .vertical], DesignMetrics.sidebarInset)
                .zIndex(1)
            detail
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .safeAreaInset(edge: .top, spacing: 0) { header }
                .background(ParityTheme.canvas)
        }
        .background(ParityTheme.canvas)
        .foregroundStyle(ParityTheme.text)
        .tint(ParityTheme.accent)
        .environment(\.settingsWindowStyle, true)
        .ignoresSafeArea()
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: ParitySpace.s8) {
            Text(title)
                .font(.parity(.section, scale: 1))
                .foregroundStyle(ParityTheme.text)
                .lineLimit(1)
                .accessibilityAddTraits(.isHeader)
            if let subtitle {
                Text(subtitle)
                    .font(.parity(.control, scale: 1))
                    .foregroundStyle(ParityTheme.text2)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.leading, SettingsWindowMetrics.pageInset + 2)
        .padding(.trailing, SettingsWindowMetrics.pageInset)
        .frame(height: SettingsWindowMetrics.headerHeight)
        .frame(maxWidth: .infinity)
        .background(ParityTheme.canvas)
    }
}

struct SettingsWindowSectionRow: View {
    let systemName: String
    let title: String
    let isSelected: Bool
    var needsAttention = false
    let onSelect: () -> Void
    @State private var isHovering = false

    var body: some View {
        Button(action: onSelect) {
            HStack(spacing: 9) {
                Image(systemName: systemName)
                    .font(.parity(.control, weight: .medium, scale: 1))
                    .foregroundStyle(ParityTheme.accent)
                    .frame(width: 20)
                    .accessibilityHidden(true)
                Text(title)
                    .font(.parity(.control, weight: isSelected ? .medium : .regular, scale: 1))
                    .foregroundStyle(ParityTheme.text)
                    .lineLimit(1)
                Spacer(minLength: 0)
                if needsAttention {
                    Circle().fill(ParityTheme.statusBad).frame(width: 7, height: 7).accessibilityHidden(true)
                }
            }
            .padding(.horizontal, SettingsWindowMetrics.rowInset)
            .frame(height: SettingsWindowMetrics.rowHeight)
            .background { SettingsWindowRowBackground(isSelected: isSelected, isHovering: isHovering) }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .focusable(false)
        .parityPointer()
        .onHover { isHovering = $0 }
        .accessibilityLabel(title)
        .accessibilityValue(needsAttention ? L10n.string("Action required") : "")
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }
}

struct SettingsWindowResultRow: View {
    let item: SettingsSearchItem
    let isSelected: Bool
    let onSelect: () -> Void
    @State private var isHovering = false

    var body: some View {
        Button(action: onSelect) {
            HStack(alignment: .top, spacing: 9) {
                Image(systemName: item.section.systemName)
                    .font(.parity(.control, weight: .medium, scale: 1))
                    .foregroundStyle(ParityTheme.accent)
                    .frame(width: 20)
                    .padding(.top, 1)
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.title)
                        .font(.parity(.control, weight: isSelected ? .medium : .regular, scale: 1))
                        .foregroundStyle(ParityTheme.text)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                    if item.kind != .section {
                        Text(item.section.title)
                            .font(.parity(.caption, scale: 1))
                            .foregroundStyle(ParityTheme.text2)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, SettingsWindowMetrics.rowInset)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity, minHeight: SettingsWindowMetrics.rowHeight, alignment: .leading)
            .background { SettingsWindowRowBackground(isSelected: isSelected, isHovering: isHovering) }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .focusable(false)
        .parityPointer()
        .onHover { isHovering = $0 }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(item.title)
        .accessibilityValue(item.kind == .section ? "" : item.section.title)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }
}

struct SettingsWindowAccountRow: View {
    let summary: String
    let isSelected: Bool
    let onSelect: () -> Void
    @State private var isHovering = false

    var body: some View {
        Button(action: onSelect) {
            HStack(spacing: 9) {
                Image(systemName: "person.crop.circle.fill")
                    .font(.system(size: 24, weight: .regular))
                    .foregroundStyle(ParityTheme.text2)
                    .frame(width: 28)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(SettingsSection.yardletAccount.title)
                        .font(.parity(.control, weight: .medium, scale: 1))
                        .foregroundStyle(ParityTheme.text)
                        .lineLimit(1)
                    Text(summary)
                        .font(.parity(.caption, scale: 1))
                        .foregroundStyle(ParityTheme.text2)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 5)
            .frame(height: DesignMetrics.twoLine)
            .background { SettingsWindowRowBackground(isSelected: isSelected, isHovering: isHovering) }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .focusable(false)
        .parityPointer()
        .onHover { isHovering = $0 }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(SettingsSection.yardletAccount.title)
        .accessibilityValue(summary)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }
}

struct SettingsWindowGroupHeading: View {
    let title: String

    var body: some View {
        Text(title)
            .font(.parity(.caption, weight: .semibold, scale: 1))
            .foregroundStyle(ParityTheme.text2)
            .padding(.horizontal, SettingsWindowMetrics.rowInset)
            .padding(.top, ParitySpace.s12)
            .padding(.bottom, ParitySpace.s4)
            .accessibilityAddTraits(.isHeader)
    }
}

private struct SettingsWindowRowBackground: View {
    let isSelected: Bool
    let isHovering: Bool

    var body: some View {
        if isSelected {
            RoundedRectangle(cornerRadius: ParityRadius.row, style: .continuous).fill(ParityTheme.selectedFill)
        } else if isHovering {
            RoundedRectangle(cornerRadius: ParityRadius.row, style: .continuous).fill(ParityTheme.hoverFill)
        }
    }
}
