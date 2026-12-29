import SwiftUI

struct SettingsWindowFollowing: ViewModifier {
    let route: SettingsWindowRoute
    let section: SettingsSection
    let remembersSection: Bool
    let isBusy: Bool
    let onRequest: (SettingsWindowRequest) -> Void
    @AppStorage(SettingsWindowMemory.sectionKey, store: .yardlet) private var localSection = ""
    @AppStorage(SettingsWindowMemory.remoteSectionKey, store: .yardlet) private var remoteSection = ""

    func body(content: Content) -> some View {
        content
            .onChange(of: section, initial: true) { _, section in
                route.show(section)
                remember(section)
            }
            .onChange(of: remembersSection) { _, _ in remember(section) }
            .onChange(of: isBusy, initial: true) { _, busy in route.isBusy = busy }
            .onChange(of: route.request) { _, request in
                if let request { onRequest(request) }
            }
    }

    private func remember(_ section: SettingsSection) {
        guard remembersSection else { return }
        if route.isRemote { remoteSection = section.rawValue } else { localSection = section.rawValue }
    }
}

extension View {
    @ViewBuilder func settingsWindowFollowing(_ route: SettingsWindowRoute?, section: SettingsSection,
                                              remembersSection: Bool, isBusy: Bool,
                                              onRequest: @escaping (SettingsWindowRequest) -> Void) -> some View {
        if let route {
            modifier(SettingsWindowFollowing(route: route, section: section, remembersSection: remembersSection,
                                             isBusy: isBusy, onRequest: onRequest))
        } else {
            self
        }
    }
}
