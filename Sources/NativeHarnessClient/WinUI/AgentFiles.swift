import Foundation
import Observation
import WinUI

@MainActor @Observable
final class AgentFiles {
    enum State: Equatable {
        case reading, opened, failed(PersonalAgentFailure)
    }

    private enum Opened {
        case image(Data)
        case file(PersonalAgentPreviewFile)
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
        openings += 1
        let current = openings
        isOpening = true
        report(.reading)
        opening = Task { [weak self] in
            let file: Result<Opened, any Swift.Error>
            do {
                let download = try await read()
                file = .success(isImage ? .image(download.data) : .file(try PersonalAgentPreviewFile(download: download)))
            } catch {
                file = .failure(error)
            }
            guard let self, current == self.openings, !Task.isCancelled else { return }
            self.opening = nil
            self.isOpening = false
            switch file {
            case let .success(.image(data)):
                report(.opened)
                ImageViewer.open([.init(name: name) { data }], over: view.xamlRoot)
            case let .success(.file(file)):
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
