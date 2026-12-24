import Foundation

@MainActor
protocol TerminalHosting: AnyObject {
    var onOutput: ((ArraySlice<UInt8>) -> Void)? { get set }
    var onExit: ((Int32?) -> Void)? { get set }
    var onReady: (() -> Void)? { get set }
    var isReady: Bool { get }
    var statusMessage: String? { get }
    var processID: Int32? { get }
    var foregroundProcessGroup: Int32? { get }
    var workspaceURL: URL? { get }
    var isAtPrompt: Bool? { get }
    func refreshPromptState() async -> Bool?
    func start()
    func send(_ bytes: ArraySlice<UInt8>)
    func resize(columns: Int, rows: Int)
    func stop()
}
