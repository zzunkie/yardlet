import SwiftUI

@MainActor
enum RemoteSettingsWindow {
    private static var followedRequests: [String: Int] = [:]

    static func show(_ host: RemoteHostModel, services: SettingsWindowServices) {
        guard !host.hasEnded else { return }
        followedRequests[host.id] = host.settingsRequests
        let request = host.requestedSettingsSection.flatMap(SettingsSection.init(rawValue:))
            .map { SettingsWindowRequest(SettingsDestination($0)) }
        SettingsWindowPresenter.show(.remote(host.id), owner: host, request: request, hostName: host.name,
                                     onClose: { [weak host] in
            if host?.showsSettings == true { host?.closeSettings() }
        }) { route in
            SettingsCenterView(initialSection: host.requestedSettingsSection, remoteHost: host, windowRoute: route)
                .settingsWindowServices(services)
                .onChange(of: host.hasEnded) { _, ended in
                    if ended { close(host) }
                }
        }
    }

    static func follow(_ host: RemoteHostModel, services: SettingsWindowServices) {
        guard host.showsSettings, followedRequests[host.id] != host.settingsRequests else { return }
        show(host, services: services)
    }

    static func close(_ host: RemoteHostModel) {
        SettingsWindowPresenter.close(.remote(host.id), owner: host)
    }

    static func close(_ hostID: String) {
        followedRequests[hostID] = nil
        SettingsWindowPresenter.close(.remote(hostID))
    }
}

extension RemoteHostModel {
    var hasEnded: Bool { connection == .stopped || connection == .removed }
}

struct RemoteSettingsWindowFollower: ViewModifier {
    let model: RemoteHostModel
    let services: SettingsWindowServices

    func body(content: Content) -> some View {
        content
            .onChange(of: model.settingsRequests, initial: true) { _, _ in
                guard NewDesign.isOn else { return }
                RemoteSettingsWindow.follow(model, services: services)
            }
            .onChange(of: model.showsSettings) { _, shows in
                guard NewDesign.isOn, !shows else { return }
                RemoteSettingsWindow.close(model)
            }
            .onChange(of: model.hasEnded) { _, ended in
                guard NewDesign.isOn, ended else { return }
                RemoteSettingsWindow.close(model)
            }
    }
}
