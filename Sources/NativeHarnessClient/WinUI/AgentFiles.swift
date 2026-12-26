import Foundation
import Observation
import WinUI

@MainActor @Observable
final class AgentFiles {
    enum State: Equatable {
        case reading, opened, failed(PersonalAgentFailure)
    }

    private(set) var isOpening = false
    @ObservationIgnored private let windowHandle: @MainActor () -> UInt64
    @ObservationIgnored private var opening: Task<Void, Never>?
    @ObservationIgnored private var openings = 0

    init(windowHandle: @escaping @MainActor () -> UInt64) { self.windowHandle = windowHandle }

    func open(_ name: String, isImage: Bool, over view: FrameworkElement,
              read: @escaping @MainActor () async throws -> PersonalAgentDownload,
              report: @escaping @MainActor (State) -> Void) {
        guard !isOpening else { return }
        if isImage { return ImageViewer.open([.init(name: name) { try? await read().data }], over: view.xamlRoot) }
        openings += 1
        let current = openings
        isOpening = true
        report(.reading)
        opening = Task { [weak self] in
            let file: Result<PersonalAgentPreviewFile, any Swift.Error>
            do {
                file = .success(try PersonalAgentPreviewFile(download: try await read()))
            } catch {
                file = .failure(error)
            }
            guard let self, current == self.openings, !Task.isCancelled else { return }
            self.opening = nil
            self.isOpening = false
            switch file {
            case let .success(file):
                report(.opened)
                await AgentFileDialog.open(file, over: view, windowHandle: self.windowHandle)
            case let .failure(error):
                report(.failed(error as? PersonalAgentFailure ?? .attachmentUnavailable))
            }
        }
    }

    func stop() {
        openings += 1
        opening?.cancel()
        opening = nil
        isOpening = false
    }
}
