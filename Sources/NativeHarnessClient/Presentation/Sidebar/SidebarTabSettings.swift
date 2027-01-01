import Foundation

enum SidebarTabSettings {
#if os(Windows)
    static let isOffered = true
#else
    static var isOffered: Bool { !NewDesign.shows(.sidebarTabs) }
#endif

    static func tab(storedAt key: String) -> SidebarTab? {
        guard isOffered, NewDesign.shows(.sidebarTabs) else { return nil }
        return SidebarTabVisibility.hideableTabs.first { $0.visibilityKey == key }
    }
}
