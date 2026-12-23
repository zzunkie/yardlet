import Foundation

enum TaskServerWords {
    static func line(_ server: TaskServerPort) -> String {
        server.processName.isEmpty ? server.address : "\(server.address) · \(server.processName)"
    }

    static func help(_ servers: [TaskServerPort]) -> String {
        let lines = servers.map { "\(line($0)) (PID \($0.processID))" }
        return (lines + [L10n.string("Opens in this task's browser")]).joined(separator: "\n")
    }

    static func opening(_ server: TaskServerPort) -> String {
        L10n.format("Open %@ in this task's browser", server.address)
    }

    static func others(than servers: [TaskServerPort]) -> String? {
        servers.count > 1 ? L10n.format("and %lld more", servers.count - 1) : nil
    }
}
