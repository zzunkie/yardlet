import Foundation
import Observation

struct SettingsWindowRequest: Equatable {
    var destination: SettingsDestination
    var harness: HarnessKind?
    var startsAddingAccount = false
    let id = UUID()

    init(_ destination: SettingsDestination, harness: HarnessKind? = nil, startsAddingAccount: Bool = false) {
        self.destination = destination
        self.harness = harness
        self.startsAddingAccount = startsAddingAccount
    }
}

@MainActor
@Observable
final class SettingsWindowRoute {
    let hostName: String?
    private(set) var request: SettingsWindowRequest?
    private(set) var title = ""
    var isBusy = false
    @ObservationIgnored var onTitle: ((String) -> Void)?
    @ObservationIgnored var onClose: (() -> Void)?

    init(hostName: String? = nil) {
        self.hostName = hostName
    }

    var isRemote: Bool { hostName != nil }

    func open(_ request: SettingsWindowRequest) {
        self.request = request
    }

    func show(_ section: SettingsSection) {
        title = SettingsWindowMemory.title(section: section, hostName: hostName)
        onTitle?(title)
    }

    func close() {
        onClose?()
    }
}

enum SettingsWindowMemory {
    static let sectionKey = "YardletSettingsSection"
    static let remoteSectionKey = "YardletRemoteSettingsSection"

    static func key(remote: Bool) -> String { remote ? remoteSectionKey : sectionKey }

    static func remembered(remote: Bool, in defaults: UserDefaults) -> String? {
        defaults.string(forKey: key(remote: remote)).flatMap { $0.isEmpty ? nil : $0 }
    }

    static func initialSection(requested: String?, remote: Bool, in defaults: UserDefaults) -> String? {
        requested ?? remembered(remote: remote, in: defaults)
    }

    static func title(section: SettingsSection, hostName: String?) -> String {
        guard let hostName else { return section.title }
        return L10n.format("%@ · %@", hostName, section.title)
    }
}

enum SettingsSectionStatus {
    static func needsAttention(_ states: some Sequence<AccountAuthState>) -> Bool {
        states.contains { [.signedOut, .paymentRequired, .actionRequired].contains($0) }
    }
}
