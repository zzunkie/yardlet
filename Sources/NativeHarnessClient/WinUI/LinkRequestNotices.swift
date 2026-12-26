import Foundation
import Observation
import YardletRemote

@MainActor
final class LinkRequestNotices {
    private let service: RemoteControlService
    private let center: any SystemNotificationCenter
    private var shown: String?

    init(service: RemoteControlService, center: any SystemNotificationCenter) {
        self.service = service
        self.center = center
        follow()
    }

    private func follow() {
        let request = withObservationTracking { service.linkRequest } onChange: { [weak self] in
            Task { @MainActor in self?.follow() }
        }
        guard request?.id != shown else { return }
        if let shown { center.removeNotifications(identifiers: [Self.identifier(shown)]) }
        shown = request?.id
        guard let request else { return }
        let notice = Self.notice(for: request)
        Task {
            await center.post(notice)
            if shown != request.id { center.removeNotifications(identifiers: [notice.identifier]) }
        }
    }

    private static func identifier(_ requestID: String) -> String { "yardlet-remote-link-\(requestID)" }

    static func notice(for request: RemoteLinkRequest) -> SystemNotification {
        SystemNotification(title: L10n.format("%@ wants to connect to this computer", request.name),
                           body: "\(request.spacedCode)\n\(L10n.string("Allow it if the phone shows the same number."))",
                           identifier: identifier(request.id), target: .remoteSettings, showsWhileActive: true)
    }
}
