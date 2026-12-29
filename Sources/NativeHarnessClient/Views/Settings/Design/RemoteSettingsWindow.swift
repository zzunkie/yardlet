import SwiftUI

@MainActor
enum RemoteSettingsWindow {
    private static var followedRequests: [ObjectIdentifier: Int] = [:]

    static func show(_ host: RemoteHostModel, services: SettingsWindowServices) {
        guard !host.hasEnded else { return }
        followedRequests[ObjectIdentifier(host)] = host.settingsRequests
        let request = host.requestedSettingsSection.flatMap(SettingsSection.init(rawValue:))
            .map { SettingsWindowRequest(SettingsDestination($0)) }
        SettingsWindowPresenter.show(.remote(host.id), owner: host, request: request, hostName: host.name,
                                     onClose: { [weak host] in
            guard let host else { return }
            followedRequests[ObjectIdentifier(host)] = nil
            if host.showsSettings { host.closeSettings() }
        }) { route in
            RemoteSettingsWindowRoot(host: host, route: route).settingsWindowServices(services)
        }
    }

    static func follow(_ host: RemoteHostModel, services: SettingsWindowServices) {
        guard host.showsSettings, followedRequests[ObjectIdentifier(host)] != host.settingsRequests else { return }
        show(host, services: services)
    }

    static func close(_ host: RemoteHostModel) {
        followedRequests[ObjectIdentifier(host)] = nil
        SettingsWindowPresenter.close(.remote(host.id), owner: host)
    }

    static func close(_ hostID: String) {
        SettingsWindowPresenter.close(.remote(hostID))
    }
}

private struct RemoteSettingsWindowRoot: View {
    let host: RemoteHostModel
    let route: SettingsWindowRoute

    var body: some View {
        SettingsCenterView(initialSection: host.requestedSettingsSection, remoteHost: host, windowRoute: route)
            .onChange(of: host.hasEnded, initial: true) { _, ended in
                if ended { RemoteSettingsWindow.close(host) }
            }
    }
}

extension RemoteHostModel {
    var hasEnded: Bool { connection == .stopped || connection == .removed }
    var remoteModelID: ObjectIdentifier { ObjectIdentifier(self) }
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
