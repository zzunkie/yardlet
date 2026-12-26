import Foundation

enum ConnectorProgramWords {
#if os(Windows)
    static var npxMissing: String { L10n.string("npx isn't on this PC. Install Node.js (nodejs.org), then try again.") }

    static var uvxMissing: String { L10n.string("uvx isn't on this PC. Install uv (docs.astral.sh/uv), then try again.") }

    static var dockerMissing: String {
        L10n.string("docker isn't on this PC. Install Docker Desktop and start it, then try again.")
    }

    static func missing(_ program: String) -> String { L10n.format("%@ isn't on this PC anymore.", program) }

    static var searchCaption: String {
        L10n.string("Matches in the GitHub MCP Registry and the official MCP Registry. A program that runs on this PC shows what it runs before you add it.")
    }

    static var browseCaption: String {
        L10n.string("Servers listed in the GitHub MCP Registry that run at the service, those the service publishes itself first. Search to find more, including programs that run on this PC.")
    }

    static func runs(with runtime: String, package: String) -> String {
        L10n.format("Runs on this PC with %@ · %@", runtime, package)
    }

    static func question(_ name: String) -> String { L10n.format("Run %@ on this PC?", name) }

    static var trust: String {
        L10n.string("This is a program, not a server at the service. It runs on this PC with your access to files, the network, and other apps, so add only one you trust.")
    }

    static var valuesKept: String {
        L10n.string("Kept on this computer, sealed for your Windows account. Yardlet gives them to this program only.")
    }

    static var run: String { L10n.string("Run on this PC") }

    static var agents: String { L10n.string("Agents on this PC") }

    static var agentsCaption: String {
        L10n.string("Found on this PC and off until you add one. Yardlet shows what runs before it starts.")
    }
#else
    static var npxMissing: String { L10n.string("npx isn't on this Mac. Install Node.js (nodejs.org), then try again.") }

    static var uvxMissing: String { L10n.string("uvx isn't on this Mac. Install uv (docs.astral.sh/uv), then try again.") }

    static var dockerMissing: String {
        L10n.string("docker isn't on this Mac. Install Docker Desktop and start it, then try again.")
    }

    static func missing(_ program: String) -> String { L10n.format("%@ isn't on this Mac anymore.", program) }

    static var searchCaption: String {
        L10n.string("Matches in the GitHub MCP Registry and the official MCP Registry. A program that runs on this Mac shows what it runs before you add it.")
    }

    static var browseCaption: String {
        L10n.string("Servers listed in the GitHub MCP Registry that run at the service, those the service publishes itself first. Search to find more, including programs that run on this Mac.")
    }

    static func runs(with runtime: String, package: String) -> String {
        L10n.format("Runs on this Mac with %@ · %@", runtime, package)
    }

    static func question(_ name: String) -> String { L10n.format("Run %@ on this Mac?", name) }

    static var trust: String {
        L10n.string("This is a program, not a server at the service. It runs on this Mac with your access to files, the network, and other apps, so add only one you trust.")
    }

    static var valuesKept: String { L10n.string("Kept in your keychain. Yardlet gives them to this program only.") }

    static var run: String { L10n.string("Run on this Mac") }

    static var agents: String { L10n.string("Agents on this Mac") }

    static var agentsCaption: String {
        L10n.string("Found on this Mac and off until you add one. Yardlet shows what runs before it starts.")
    }
#endif

    static func lifetime(_ runtime: ConnectorProgram.Runtime) -> String {
        switch runtime {
        case .docker:
            L10n.string("Yardlet starts it when a task first uses one of its tools and stops it when Yardlet quits. Docker keeps the image after you remove the connector; remove it in Docker if you no longer want it.")
        case .npx, .uvx:
            L10n.string("Yardlet starts it when a task first uses one of its tools and stops it when Yardlet quits. Removing the connector also deletes what was downloaded for it.")
        case .command:
            L10n.string("Yardlet starts it when a task first uses one of its tools and stops it when Yardlet quits. The settings it came from stay as they are.")
        }
    }
}
