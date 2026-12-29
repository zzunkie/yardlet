import SwiftUI

enum WorkSurfaceDesign {
    static var headerHeight: CGFloat { NewDesign.isOn ? ParityTheme.titleBarHeight : 42 }
    static var tabHeight: CGFloat { NewDesign.isOn ? 26 : ParityHeader.controlSize }
    static var headerInset: CGFloat { NewDesign.isOn ? ParitySpace.s12 : 8 }
    static var tabInset: CGFloat { NewDesign.isOn ? 7 : 9 }
    static var tabIconGap: CGFloat { NewDesign.isOn ? 6 : 8 }
}

private struct WorkSurfaceTabTrack: ViewModifier {
    func body(content: Content) -> some View {
        if NewDesign.isOn {
            content.padding(3).background(ParityTheme.selectedFill, in: .capsule)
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
