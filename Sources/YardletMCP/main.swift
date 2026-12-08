#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif os(Windows)
import CRT
#endif
import Foundation
import YardletAgentTools

let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.1.0"
let environment = ProcessInfo.processInfo.environment
let arguments = Array(CommandLine.arguments.dropFirst())
let server: MCPServer
if let flag = arguments.firstIndex(of: ExternalAgentToolCatalog.clientFlag) {
    let raw = arguments.indices.contains(flag + 1) ? arguments[flag + 1] : ""
    guard let client = ExternalAgentToolCatalog.clientName(raw) else {
        FileHandle.standardError.write(Data(("\(ExternalAgentToolCatalog.clientFlag) needs a name of 1 to "
            + "\(ExternalAgentToolCatalog.maximumNameLength) ASCII letters, digits, spaces or - _ . ( ), such as "
            + "\(ExternalAgentToolCatalog.clientFlag) Hermes.\n").utf8))
        exit(64)
    }
    server = MCPServer(
        version: version,
        instructions: ExternalAgentToolCatalog.instructions,
        tools: ExternalAgentToolCatalog.tools,
        invoker: ExternalAgentToolInvoker(client: client, environment: environment)
    )
} else {
    server = MCPServer(
        version: version,
        instructions: AgentToolCatalog.serverInstructions(
            services: AgentToolEnvironment.services(in: environment),
            codeMode: AgentToolEnvironment.codeMode(in: environment),
            computerUse: AgentToolEnvironment.computerUse(in: environment)),
        invoker: UnixSocketToolInvoker(environment: environment)
    )
}
await MCPStdioLoop.run(server)
