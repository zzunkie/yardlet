import Darwin
import Foundation
import YardletSimulatorHostProtocol

signal(SIGPIPE, SIG_IGN)

let arguments = HostArguments.parse()
let output = EventOutput()

guard !arguments.developerDirectory.isEmpty else {
    HostLog.write("no --developer-dir")
    exit(2)
}

let kit: SimulatorKit
switch SimulatorKit.load(developerDirectory: arguments.developerDirectory) {
case .loaded(let loaded):
    kit = loaded
case .unsupported(let xcode, let missing):
    HostLog.write("Xcode \(xcode) lacks \(missing.joined(separator: ", "))")
    output.write(.unsupported(xcode: xcode, missing: missing))
    exit(3)
}

let surfacePort = SurfacePort(name: arguments.surfacePortName, token: arguments.surfaceToken)
if surfacePort == nil, !arguments.surfacePortName.isEmpty {
    HostLog.write("Mach bootstrap name \(arguments.surfacePortName) was not found; no frames will be sent")
}
let host = SimulatorHost(kit: kit, output: output, surfacePort: surfacePort, idleExit: arguments.idleExit)
output.write(.ready(xcode: kit.xcodeVersion, capabilities: kit.capabilities))

CommandReader.start(
    onCommand: { host.receive($0) },
    onInvalid: { HostLog.write($0) },
    onEnd: {
        host.endAll()
        exit(0)
    }
)

let terminate = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
signal(SIGTERM, SIG_IGN)
terminate.setEventHandler {
    host.endAll()
    exit(0)
}
terminate.resume()

dispatchMain()
