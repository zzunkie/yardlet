import SwiftUI

@MainActor
enum RemoteSettingsWindow {
    static func show(_ host: RemoteHostModel) {
        let request = host.requestedSettingsSection.flatMap(SettingsSection.init(rawValue:))
            .map { SettingsWindowRequest(SettingsDestination($0)) }
        SettingsWindowPresenter.show(.remote(host.id), request: request, hostName: host.name, onClose: { [weak host] in
            if host?.showsSettings == true { host?.closeSettings() }
        }) { route in
            SettingsCenterView(initialSection: host.requestedSettingsSection, remoteHost: host, windowRoute: route)
        }
    }

    static func close(_ hostID: String) {
        SettingsWindowPresenter.close(.remote(hostID))
    }
}

struct RemoteSettingsWindowFollower: ViewModifier {
    let model: RemoteHostModel

    func body(content: Content) -> some View {
        content
            .onChange(of: model.settingsRequests, initial: true) { _, _ in
                guard NewDesign.isOn, model.showsSettings else { return }
                RemoteSettingsWindow.show(model)
            }
            .onChange(of: model.showsSettings) { _, shows in
                guard NewDesign.isOn, !shows else { return }
                RemoteSettingsWindow.close(model.id)
            }
    }
}
