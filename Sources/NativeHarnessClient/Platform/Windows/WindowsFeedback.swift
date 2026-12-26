import Foundation

extension PrivateFeedbackContext {
    @MainActor static var installedVersion: String?

    @MainActor static func feedback(surface: Surface) -> Self { feedback(surface: surface, app: currentApp) }

    @MainActor
    static func problem(surface: Surface, harness: HarnessKind?, failure: Failure, message: String? = nil) -> Self {
        problem(surface: surface, harness: harness, failure: failure, message: message, app: currentApp,
                macOS: windowsName(ProcessInfo.processInfo.operatingSystemVersion))
    }

    @MainActor static var currentApp: String { installedVersion ?? "development build" }

    static func windowsName(_ system: OperatingSystemVersion) -> String {
        "Windows \(system.patchVersion >= 22000 ? 11 : 10) (\(system.patchVersion))"
    }
}

extension PrivateFeedbackClient {
    static let live: PrivateFeedbackClient = {
        var client = sending(toRelay: RemoteHostPlatform.relay(besides: Bundle.main.executableURL)?.url)
        if let transport = WindowsHTTPTransport.live() { client.post = { try await transport.send($0) } }
        return client
    }()
}
