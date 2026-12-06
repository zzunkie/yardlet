import Foundation

struct TaskInstructionSources: Equatable, Sendable {
    enum Origin: Equatable, Sendable {
        case provider
        case detected
    }

    var origin: Origin
    var paths: [String]

    var isEmpty: Bool { paths.isEmpty }
}

enum InstructionSourceProjection {
    static let fileNames = ["AGENTS.md", "CLAUDE.md"]

    static func existingPaths(
        cwd: URL,
        additionalRoots: [URL] = [],
        fileNames: [String] = fileNames,
        fileManager: FileManager = .default
    ) -> [String] {
        var seen = Set<String>()
        var result: [String] = []

        func append(_ directory: URL) {
            for name in fileNames {
                let candidate = directory.appending(path: name).standardizedFileURL
                let path = candidate.path(percentEncoded: false)
                guard fileManager.fileExists(atPath: path), seen.insert(path).inserted else { continue }
                result.append(path)
            }
        }

        for directory in folderChain(from: cwd) { append(directory) }
        for root in additionalRoots { append(root.standardizedFileURL) }
        return result
    }

    static func folderChain(from cwd: URL) -> [URL] {
        var chain: [URL] = []
        var current = cwd.standardizedFileURL
        while true {
            chain.append(current)
            let parent = current.deletingLastPathComponent().standardizedFileURL
            if ProjectSidebarPresentation.normalizedPath(for: parent)
                == ProjectSidebarPresentation.normalizedPath(for: current) { break }
            current = parent
        }
        return chain
    }

    static func sources(
        providerReported: [String]?,
        cwd: URL,
        additionalRoots: [URL],
        fileManager: FileManager = .default
    ) -> TaskInstructionSources {
        if let providerReported {
            return TaskInstructionSources(origin: .provider, paths: providerReported)
        }
        return TaskInstructionSources(
            origin: .detected,
            paths: existingPaths(
                cwd: cwd,
                additionalRoots: additionalRoots,
                fileManager: fileManager
            )
        )
    }
}
