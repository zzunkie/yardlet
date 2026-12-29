import SwiftUI

struct SettingsWindowFollowing: ViewModifier {
    let route: SettingsWindowRoute
    let section: SettingsSection
    let isBusy: Bool
    let onRequest: (SettingsWindowRequest) -> Void
    @AppStorage(SettingsWindowMemory.sectionKey, store: .yardlet) private var localSection = ""
    @AppStorage(SettingsWindowMemory.remoteSectionKey, store: .yardlet) private var remoteSection = ""

    func body(content: Content) -> some View {
        content
            .onChange(of: section, initial: true) { _, section in
                route.show(section)
                if route.isRemote { remoteSection = section.rawValue } else { localSection = section.rawValue }
            }
            .onChange(of: isBusy, initial: true) { _, busy in route.isBusy = busy }
            .onChange(of: route.request) { _, request in
                if let request { onRequest(request) }
            }
    }
}

extension View {
    @ViewBuilder func settingsWindowFollowing(_ route: SettingsWindowRoute?, section: SettingsSection, isBusy: Bool,
                                              onRequest: @escaping (SettingsWindowRequest) -> Void) -> some View {
        if let route {
            modifier(SettingsWindowFollowing(route: route, section: section, isBusy: isBusy, onRequest: onRequest))
        } else {
            self
        }
    }
}
