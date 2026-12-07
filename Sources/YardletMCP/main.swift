import Foundation
import YardletAgentTools

let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.1.0"
let environment = ProcessInfo.processInfo.environment
let server = MCPServer(
    version: version,
    instructions: AgentToolCatalog.serverInstructions(
        services: AgentToolEnvironment.services(in: environment),
        codeMode: AgentToolEnvironment.codeMode(in: environment),
        computerUse: AgentToolEnvironment.computerUse(in: environment)),
    invoker: UnixSocketToolInvoker(environment: environment)
)
await MCPStdioLoop.run(server)
