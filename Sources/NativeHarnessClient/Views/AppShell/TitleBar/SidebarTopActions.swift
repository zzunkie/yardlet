import SwiftUI

struct SidebarTopActions {
    var search: (() -> Void)?
    var new: SidebarNewAction = .task
    var perform: (SidebarNewAction) -> Void = { _ in }
}

extension EnvironmentValues {
    @Entry var sidebarTopActions: SidebarTopActions? = nil
}
