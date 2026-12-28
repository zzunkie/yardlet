import SwiftUI

struct SidebarTabMenuItems: View {
    private let switches = SidebarTabSwitches()

    var body: some View {
        ForEach(SidebarTabVisibility.hideableTabs) { tab in
            Toggle(tab.menuTitle, isOn: Binding(get: { switches.isShown(tab) }, set: { switches.setShown(tab, $0) }))
        }
    }
}
