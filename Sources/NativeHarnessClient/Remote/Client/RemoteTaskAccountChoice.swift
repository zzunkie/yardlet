import Foundation
import YardletRemote

extension RemoteAccount {
    var canChooseForTask: Bool { available == true && state != .unavailable }

    func choice(harness: HarnessKind) -> AccountChoice {
        let usage = usage.enumerated().map { index, window in
            AccountUsageMetric(id: String(index), label: window.label,
                usedFraction: window.usedPercent.map { Double($0) / 100 },
                detail: window.usedPercent.map { L10n.format("%.0f%% remaining", min(max(100 - Double($0), 0), 100)) } ?? "",
                resetsAt: window.resetsAt.map { Date(timeIntervalSince1970: Double($0) / 1000) }, evidence: .exactQuota)
        }
        let snapshot = HarnessAccountSnapshot(id: id, harness: harness, providerID: nil,
            state: state.flatMap { AccountAuthState(rawValue: $0.rawValue) } ?? .unknown,
            accountLabel: name, accountOrganization: organization, detail: detail ?? "", credentialOwner: "",
            checkedAt: checkedAt.map { Date(timeIntervalSince1970: Double($0) / 1000) } ?? .distantPast,
            usage: usage, canLogin: false, canLogout: false)
        return AccountChoice(harness: harness, connection: nil, snapshot: snapshot)
    }
}
