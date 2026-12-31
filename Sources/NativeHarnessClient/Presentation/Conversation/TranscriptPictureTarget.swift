import Foundation

enum TranscriptPictureTarget: Equatable {
    case image(URL)
    case movie(URL)
    case audio(URL)
    case file(URL)
    case web(URL)
    case none

    init(_ source: String, workspace: URL?) {
        let trimmed = source.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.lowercased().hasPrefix("data:") {
            let isDrawing = trimmed.lowercased().hasPrefix("data:image/svg+xml")
            guard trimmed.lowercased().hasPrefix("data:image/"),
                  let url = isDrawing ? Self.linkURL(trimmed.replacingOccurrences(of: "#", with: "%23")) : URL(string: trimmed)
            else { self = .none; return }
            self = .image(url)
            return
        }
        guard let url = Self.linkURL(trimmed) else { self = .none; return }
        let file: URL
        if let onADrive = TranscriptInlineContent.fileOnADrive(url) {
            file = onADrive
        } else {
            switch url.scheme?.lowercased() {
            case "http", "https":
                self = .web(url)
                return
            case "file":
                guard ["", "localhost"].contains(url.host()?.lowercased() ?? "") else { self = .none; return }
                file = URL(filePath: WorkspaceFileLocation.onDrive(url.path(percentEncoded: false), from: workspace))
            case nil:
                let path = WorkspaceFileLocation.onDrive(url.path(percentEncoded: false), from: workspace)
                if PathRules.current.isAbsolute(path) {
                    file = URL(filePath: path)
                } else if path.hasPrefix("~/") {
                    file = FileManager.default.homeDirectoryForCurrentUser.appending(path: String(path.dropFirst(2)))
                } else if let workspace, !path.isEmpty {
                    file = workspace.appending(path: path)
                } else {
                    self = .none
                    return
                }
            default:
                self = .none
                return
            }
        }
        guard Self.isHere(file, workspace: workspace) else { self = .none; return }
        let standardized = file.standardizedFileURL
        self = switch FileTypes.mediaKind(forExtension: standardized.pathExtension) {
        case .image: .image(standardized)
        case .movie: .movie(standardized)
        case .audio: .audio(standardized)
        case .pdf, nil: .file(standardized)
        }
    }

    static func isHere(_ file: URL, workspace: URL?) -> Bool {
        WorkspaceFileLocation.isHere(file, from: [workspace].compactMap { $0 })
    }

    var isLocalFile: Bool {
        switch self {
        case let .image(url), let .movie(url), let .audio(url), let .file(url): url.isFileURL
        case .web, .none: false
        }
    }

    var isImage: Bool {
        if case .image = self { return true }
        return false
    }

    var scales: Bool {
        switch self {
        case .image, .movie: true
        case .audio, .file, .web, .none: false
        }
    }

    static func linkURL(_ source: String) -> URL? {
        let trimmed = source.trimmingCharacters(in: .whitespacesAndNewlines)
        let escaped = trimmed.replacingOccurrences(of: "%(?![0-9A-Fa-f]{2})", with: "%25", options: .regularExpression)
        guard let encoded = escaped.addingPercentEncoding(withAllowedCharacters: linkCharacters) else { return nil }
        return URL(string: encoded)
    }

    private static let linkCharacters = CharacterSet(charactersIn:
        "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~:/?#[]@!$&'()*+,;=%")
}
