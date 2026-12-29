import AppKit
import SwiftUI

struct SidebarResizeDivider: View {
    let width: CGFloat
    let onResize: (CGFloat) -> Void
    let onCommit: () -> Void
    @State private var startWidth: CGFloat?
    @State private var isHovering = false

    static let hitWidth: CGFloat = 7

    var body: some View {
        Rectangle()
            .fill(NewDesign.isOn ? Color.clear : ParityTheme.separator)
            .frame(width: 1)
            .overlay {
                Color.clear
                    .frame(width: Self.hitWidth)
                    .contentShape(Rectangle())
                    .onHover { hovering in
                        guard hovering != isHovering else { return }
                        isHovering = hovering
                        if hovering { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
                    }
                    .gesture(
                        DragGesture(minimumDistance: 1, coordinateSpace: .global)
                            .onChanged { value in
                                let start = startWidth ?? width
                                if startWidth == nil { startWidth = start }
                                onResize(start + value.translation.width)
                            }
                            .onEnded { _ in
                                startWidth = nil
                                onCommit()
                            }
                    )
                    .simultaneousGesture(TapGesture(count: 2).onEnded {
                        onResize(SidebarWidth.standard)
                        onCommit()
                    })
            }
            .onDisappear {
                if isHovering { NSCursor.pop() }
                isHovering = false
            }
            .accessibilityElement()
            .accessibilityLabel(L10n.string("Resize sidebar"))
            .accessibilityAdjustableAction { direction in
                onResize(width + (direction == .increment ? SidebarWidth.adjustmentStep : -SidebarWidth.adjustmentStep))
                onCommit()
            }
            .zIndex(1)
    }
}

struct SidebarColumn<Content: View>: View {
    let state: SidebarWidthState
    let windowWidth: CGFloat?
    @ViewBuilder let content: Content

    var body: some View {
        let width = state.shown(inWindowWidth: windowWidth)
        if NewDesign.isOn {
            content
                .frame(width: width)
                .designSidePlate()
                .padding([.leading, .vertical], DesignMetrics.sidebarInset)
                .zIndex(1)
        } else {
            content
                .frame(width: width)
        }
        SidebarResizeDivider(width: width, onResize: { state.resize(to: $0) }, onCommit: { state.commit() })
    }
}

extension View {
    @ViewBuilder
    func sidebarSurface() -> some View {
        if NewDesign.isOn { self } else { background(ParityTheme.sidebar) }
    }

    @ViewBuilder
    func plateWindowBackground() -> some View {
        if NewDesign.isOn { background(ParityTheme.canvas) } else { self }
    }

    @ViewBuilder
    func innerRailSurface() -> some View {
        if NewDesign.isOn { self } else { background(ParityTheme.innerRail) }
    }
}
