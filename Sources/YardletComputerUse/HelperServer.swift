import AppKit
import Foundation
import YardletAgentTools

@MainActor
final class HelperServer {
    private let link: HelperLink
    private var lastRequest = ContinuousClock.now

    init(link: HelperLink) {
        self.link = link
    }

    func start() {
        let (requests, continuation) = AsyncStream.makeStream(of: ComputerUseRequest.self)
        let link = link
        let reader = Thread {
            while let request = link.receive() { continuation.yield(request) }
            continuation.finish()
        }
        reader.name = "\(ComputerUseWire.helperName) requests"
        reader.start()
        Task { @MainActor in
            for await request in requests {
                lastRequest = .now
                if request.command == .quit { break }
                let outcome = await answer(request.command)
                link.send(ComputerUseResponse(id: request.id, outcome: outcome))
                lastRequest = .now
            }
            exit(0)
        }
        Task { @MainActor in
            while true {
                try? await Task.sleep(for: .seconds(30))
                if ContinuousClock.now - lastRequest > ComputerUseWire.idleLimit { exit(0) }
            }
        }
    }

    private func answer(_ command: ComputerUseRequest.Command) async -> ComputerUseResponse.Outcome {
        do {
            switch command {
            case .access:
                return .access(HelperAccess.current())
            case let .askForAccess(kind):
                HelperAccess.ask(for: kind)
                return .access(HelperAccess.current())
            case .apps:
                return .apps(HelperApps.running())
            case let .windows(pid, bundleID):
                try HelperApps.check(pid, is: bundleID)
                return .windows(try HelperApps.windows(of: pid))
            case let .snapshot(pid, bundleID, window, limit):
                try HelperApps.check(pid, is: bundleID)
                return .snapshot(try HelperAccessibility.tree(of: pid, window: window, limit: limit))
            case let .screenshot(pid, bundleID, window, longestEdge, region):
                try HelperApps.check(pid, is: bundleID)
                return .screenshot(try await HelperCapture.capture(pid: pid, window: window, longestEdge: longestEdge,
                                                                   region: region))
            case .quit:
                return .done
            }
        } catch let failure as ComputerUseHelperFailure {
            return .failed(failure)
        } catch {
            return .failed(ComputerUseHelperFailure(.failed, error.localizedDescription))
        }
    }
}

@MainActor
enum HelperAccess {
    private static var asked: Set<ComputerUseAccess.Kind> = []

    static func current() -> ComputerUseAccess {
        ComputerUseAccess(accessibility: AXIsProcessTrusted(), screenRecording: CGPreflightScreenCaptureAccess())
    }

    static func ask(for kind: ComputerUseAccess.Kind) {
        guard asked.insert(kind).inserted else { return }
        switch kind {
        case .accessibility:
            _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
        case .screenRecording:
            _ = CGRequestScreenCaptureAccess()
        }
    }

    static func require(_ kind: ComputerUseAccess.Kind) throws {
        switch kind {
        case .accessibility:
            guard AXIsProcessTrusted() else {
                ask(for: kind)
                throw ComputerUseHelperFailure(.noAccessibility, "Accessibility is not allowed")
            }
        case .screenRecording:
            guard CGPreflightScreenCaptureAccess() else {
                ask(for: kind)
                throw ComputerUseHelperFailure(.noScreenRecording, "Screen Recording is not allowed")
            }
        }
    }
}
