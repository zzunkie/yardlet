import AppKit
import Foundation
import YardletAgentTools

let arguments = CommandLine.arguments
guard let flag = arguments.firstIndex(of: ComputerUseWire.socketArgument), flag + 1 < arguments.count else {
    fputs("\(ComputerUseWire.helperName): only Yardlet starts this helper\n", stderr)
    exit(64)
}

let link: HelperLink
do {
    link = try HelperLink(connectingTo: arguments[flag + 1])
} catch {
    fputs("\(ComputerUseWire.helperName): \(error)\n", stderr)
    exit(65)
}

let application = NSApplication.shared
application.setActivationPolicy(.accessory)
let server = HelperServer(link: link)
server.start()
application.run()
