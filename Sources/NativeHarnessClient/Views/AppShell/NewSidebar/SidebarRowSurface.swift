import SwiftUI

struct SidebarRowSurface: ViewModifier {
    let isSelected: Bool
    let fill: Color

    func body(content: Content) -> some View {
        if NewDesign.isOn {
            content.background {
                if isSelected {
                    Color.clear.designPlate(SidebarMetrics.rowCornerRadius)
                } else {
                    SidebarMetrics.rowShape().fill(fill)
                }
            }
        } else {
            content
                .background(isSelected ? ParityTheme.selectedFill : fill, in: SidebarMetrics.rowShape())
                .overlay {
                    if isSelected {
                        SidebarMetrics.rowShape()
                            .strokeBorder(ParityTheme.separator, lineWidth: 0.5)
                            .allowsHitTesting(false)
                    }
                }
        }
    }
}
