import Foundation
import YardletAgentTools

struct ComposerConnectorsSlot: Equatable, Sendable {
    var sessionServers: [HarnessMCPServerStatus]?
    var carriesYardletConnectors: Bool
    var toolListFollowsNextTurn = false
}

struct ComposerConnectorList: Equatable, Sendable {
    struct Row: Equatable, Sendable, Identifiable {
        enum Source: Equatable, Sendable {
            case yardlet
            case session
        }

        enum State: Equatable, Sendable {
            case connected
            case pending
            case needsAuthentication
            case failed
            case disabled
            case notConnected
            case offInTask
            case harnessHasIt
            case yardletStandsIn
        }

        let id: String
        let name: String
        let state: State
        let toolCount: Int?
        let source: Source
        var connectorID: UUID? = nil
        var presetID: String? = nil
        var icons: ConnectorIconSources = .none
        var isOffEverywhere = false
        var failure: String?

        var needsAttention: Bool { state == .failed || state == .needsAuthentication }

        var isSwitchable: Bool {
            source == .yardlet && connectorID != nil && state != .harnessHasIt && !isOffEverywhere
        }

        var isOn: Bool { state != .offInTask }

        var canReconnect: Bool {
            source == .yardlet && (state == .needsAuthentication || state == .notConnected)
        }

        var reconnectTitle: String {
            state == .needsAuthentication ? L10n.string("Reconnect") : L10n.string("Connect")
        }

        var statusText: String {
            switch state {
            case .connected:
                switch toolCount {
                case 1?: L10n.string("Connected · 1 tool")
                case let count? where count > 1: L10n.format("Connected · %lld tools", Int64(count))
                default: L10n.string("Connected")
                }
            case .pending: L10n.string("Connecting…")
            case .needsAuthentication: L10n.string("Needs authentication")
            case .failed: L10n.string("Failed")
            case .disabled: L10n.string("Turned off for this project")
            case .notConnected: L10n.string("Not connected")
            case .offInTask: isOffEverywhere ? L10n.string("Turned off in Settings") : L10n.string("Off for this task")
            case .harnessHasIt: L10n.string("Uses the harness's own server")
            case .yardletStandsIn: L10n.string("Uses Yardlet's connector")
            }
        }
    }

    let rows: [Row]
    var toolListFollowsNextTurn = false

    static let followPauses: [Duration] = [.seconds(1), .seconds(2)]

    @MainActor
    func follow(refresh: () async -> Void, pause: (Duration) async throws -> Void) async {
        await refresh()
        guard rows.contains(where: { $0.state == .pending }) else { return }
        for duration in Self.followPauses {
            do { try await pause(duration) } catch { return }
            guard !Task.isCancelled else { return }
            await refresh()
        }
    }

    var needsReconnectionCount: Int { rows.filter(\.needsAttention).count }

    var hint: String? {
        switch needsReconnectionCount {
        case 0: nil
        case 1: L10n.string("1 needs reconnection")
        case let count: L10n.format("%lld need reconnection", Int64(count))
        }
    }

    var yardletRows: [Row] {
        let own = rows.filter { $0.source == .yardlet }
        return own.filter { !$0.canReconnect } + own.filter(\.canReconnect)
    }

    private var switchNote: String {
        toolListFollowsNextTurn
            ? L10n.string("A connector turned off here stops at once; the task's tool list follows from its next turn.")
            : L10n.string("A connector turned off here stops at once; the task's tool list follows when it next starts or resumes.")
    }

    var notesForSwitches: [String] {
        rows.contains(where: \.isSwitchable) ? [switchNote] : footnotes(switches: true)
    }

    func footnotes(switches: Bool) -> [String] {
        var notes: [String] = []
        if switches, rows.contains(where: { $0.state == .offInTask }) {
            notes.append(switchNote)
        }
        if rows.isEmpty {
            notes.append(L10n.string("No connectors yet."))
        }
        return notes
    }

    static func make(
        _ slot: ComposerConnectorsSlot?,
        connectors: [ConnectorRecord],
        taskState: (ConnectorRecord) -> ConnectorTaskState = { _ in .on },
        isOn: (ConnectorRecord) -> Bool = { _ in true },
        standInServerNames: Set<String> = []
    ) -> ComposerConnectorList? {
        guard let slot, slot.carriesYardletConnectors || slot.sessionServers != nil else {
            return nil
        }
        let yardletServer = slot.sessionServers?.first { $0.name == AgentToolEnvironment.serverName }
        var rows: [Row] = []
        if slot.carriesYardletConnectors {
            rows += connectors.map { record in
                var state: Row.State = switch record.status {
                case .connected: .connected
                case .signInRequired: .needsAuthentication
                case .notConnected: .notConnected
                }
                if state == .connected, let carrier = yardletServer?.state, carrier != .connected {
                    state = switch carrier {
                    case .pending: .pending
                    case .disabled: .disabled
                    case .connected, .failed, .needsAuthentication: .failed
                    }
                }
                switch taskState(record) {
                case .on: break
                case .off: state = .offInTask
                case .harnessHasIt: state = .harnessHasIt
                }
                return Row(id: "yardlet-\(record.id.uuidString)", name: record.displayName, state: state,
                           toolCount: state == .connected ? record.offeredTools.count : nil, source: .yardlet,
                           connectorID: record.id, presetID: record.presetID, icons: record.iconSources,
                           isOffEverywhere: state == .offInTask && !isOn(record))
            }
        }
        rows += (slot.sessionServers ?? []).filter { $0.name != AgentToolEnvironment.serverName }.map { server in
            let state: Row.State = if standInServerNames.contains(server.name) { .yardletStandsIn } else {
                switch server.state {
                case .connected: .connected
                case .pending: .pending
                case .needsAuthentication: .needsAuthentication
                case .failed: .failed
                case .disabled: .disabled
                }
            }
            let preset = ConnectorPreset.preset(forServerNamed: server.name)
            return Row(id: "session-\(server.name)", name: server.name, state: state, toolCount: server.toolCount,
                       source: .session, presetID: preset?.id, icons: .preset(preset?.id),
                       failure: state == .failed ? server.failure : nil)
        }
        let ordered = rows.filter(\.needsAttention) + rows.filter { !$0.needsAttention }
        return ComposerConnectorList(
            rows: ordered,
            toolListFollowsNextTurn: slot.toolListFollowsNextTurn
        )
    }
}
