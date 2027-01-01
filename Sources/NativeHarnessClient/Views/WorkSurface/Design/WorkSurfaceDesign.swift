import SwiftUI

enum WorkSurfaceDesign {
    static var headerHeight: CGFloat { NewDesign.isOn ? DesignSidePanelMetrics.header : 42 }
    static var tabHeight: CGFloat { NewDesign.isOn ? DesignSidePanelMetrics.tabHeight : ParityHeader.controlSize }
    static var headerInset: CGFloat { NewDesign.isOn ? DesignSidePanelMetrics.headerInset : 8 }
    static var tabInset: CGFloat { NewDesign.isOn ? DesignSidePanelMetrics.tabInset : 9 }
    static var tabIconGap: CGFloat { NewDesign.isOn ? DesignSidePanelMetrics.tabIconGap : 8 }
}

private struct WorkSurfaceTabTrack: ViewModifier {
    func body(content: Content) -> some View {
        if NewDesign.isOn {
            content.padding(DesignSidePanelMetrics.trackPadding).background(ParityTheme.selectedFill, in: .capsule)
        } else {
            content
        }
    }
}

struct WorkSurfaceDesignTabBackground: View {
    let isSelected: Bool
    var isHovering = false

    var body: some View {
        if isSelected {
            Color.clear.designPlate(WorkSurfaceDesign.tabHeight / 2, isLifted: true)
        } else {
            Capsule().fill(isHovering ? ParityTheme.hoverFill : .clear)
        }
    }
}

extension View {
    func workSurfaceTabTrack() -> some View { modifier(WorkSurfaceTabTrack()) }
}
