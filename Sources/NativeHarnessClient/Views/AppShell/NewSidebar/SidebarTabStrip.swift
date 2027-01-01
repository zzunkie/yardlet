import SwiftUI

struct SidebarTabStrip: View {
    let current: SidebarTab
    var marked: Set<SidebarTab> = []
    let onSelect: (SidebarTab) -> Void
    private let switches = SidebarTabSwitches()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if switches.showsStrip {
            HStack(spacing: 0) {
                ForEach(switches.shown) { tab in
                    SidebarTabButton(tab: tab, isSelected: tab == current, isMarked: marked.contains(tab) && tab != current) {
                        guard tab != current else { return }
                        withAnimation(ParityMotion.settle(reduceMotion: reduceMotion)) { onSelect(tab) }
                    }
                    .contextMenu {
                        if tab != .tasks {
                            Button(tab.hideTitle) {
                                withAnimation(ParityMotion.settle(reduceMotion: reduceMotion)) { switches.setShown(tab, false) }
                            }
                        }
                    }
                }
            }
            .padding(DesignSidebarMetrics.stripPadding)
            .background(ParityTheme.selectedFill, in: Capsule())
            .padding(.horizontal, SidebarMetrics.rowInset)
            .padding(.bottom, DesignSidebarMetrics.stripBelow)
            .sidebarSurface()
            .accessibilityElement(children: .contain)
            .accessibilityLabel(L10n.string("Sidebar tabs"))
            .accessibilitySortPriority(ParityAccessibility.sidebarPrimary + 1)
        }
    }
}

private struct SidebarTabButton: View {
    let tab: SidebarTab
    let isSelected: Bool
    let isMarked: Bool
    let action: () -> Void
    @Environment(\.yardletInterfaceScale) private var interfaceScale

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: isSelected ? tab.selectedSymbol : tab.symbol)
                    .font(.system(size: DesignSidebarMetrics.tabIcon * interfaceScale, weight: .medium))
                    .overlay(alignment: .topTrailing) {
                        if isMarked {
                            Circle()
                                .fill(ParityTheme.accent)
                                .frame(width: DesignSidebarMetrics.tabDot, height: DesignSidebarMetrics.tabDot)
                                .overlay { Circle().stroke(ParityTheme.selectedFill, lineWidth: 1.5) }
                                .offset(x: 4, y: -2)
                        }
                    }
                if isSelected {
                    Text(tab.title)
                        .font(.parity(.control, weight: .semibold, scale: interfaceScale))
                        .fixedSize()
                }
            }
            .foregroundStyle(isSelected ? ParityTheme.text : ParityTheme.text2)
            .frame(maxWidth: isSelected ? nil : .infinity)
            .padding(.horizontal, isSelected ? DesignSidebarMetrics.tabSide : 0)
            .frame(height: DesignSidebarMetrics.tabHeight * interfaceScale)
            .background { if isSelected { Color.clear.designPlate(DesignSidebarMetrics.tabRadius, isLifted: true) } }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .parityPointer()
        .help(tab.title)
        .accessibilityLabel(tab.title)
        .accessibilityValue(isMarked ? L10n.string("Unread") : "")
        .accessibilityAddTraits(isSelected ? [.isSelected, .isButton] : .isButton)
    }
}
