import Foundation

actor FileTaskIndex {
    struct Candidate: Sendable {
        let id: UUID
        let folders: [String]
        let claude: ClaudeSource?
        let liveTouches: [FileTouch]
        var spansHarnesses = false
    }

    struct ClaudeSource: Sendable {
        let reader: ClaudeSubagentTranscriptReader
        let sessionID: String
    }

    struct Match: Equatable, Sendable {
        let taskID: UUID
        let marks: FileTouchMarks
    }

    private let repository: FileTouchRepository
    private var touches: [UUID: FileTouches] = [:]
    private var resolver = FileRepositoryResolver()
    private var keys: [String: FileRepositoryKey] = [:]
    static let mostTasks = 64
    static let mostPaths = 4_096
    var heldTasks: Int { touches.count }
    var heldPaths: Int { keys.count }

    init(repository: FileTouchRepository) {
        self.repository = repository
    }

    func matches(for file: String, among candidates: [Candidate], knownWorktrees: [String: String]) -> [Match] {
        if resolver.knownWorktrees != knownWorktrees {
            resolver = FileRepositoryResolver(knownWorktrees: knownWorktrees)
            keys = [:]
        }
        let target = key(for: file)
        let targetPath = FileRepositoryResolver.standardized(file)
        var matches: [Match] = []
        var asked = Set<UUID>()
        for candidate in candidates {
            let worksThere = candidate.folders.contains { folder in
                if let repository = target.repository { return resolver.repository(of: folder) == repository }
                return PathRules.current.isStrictlyInside(targetPath, folder: FileRepositoryResolver.standardized(folder))
            }
            guard worksThere else { continue }
            asked.insert(candidate.id)
            let folders = candidate.folders.map { URL(filePath: $0, directoryHint: .isDirectory) }
            var marks = FileTouchMarks()
            for (path, pathMarks) in updated(candidate).marksWithOpenCalls
            where WorkspaceFileLocation.names(aFileHere: path, from: folders) && key(for: path) == target {
                if let edit = pathMarks.edit { marks.record(.edit, edit) }
                if let read = pathMarks.read { marks.record(.read, read) }
            }
            if marks.edit != nil || marks.read != nil { matches.append(Match(taskID: candidate.id, marks: marks)) }
        }
        for id in Array(touches.keys) where touches.count > Self.mostTasks && !asked.contains(id) {
            touches.removeValue(forKey: id)
        }
        return matches
    }

    func release(_ taskID: UUID) { touches.removeValue(forKey: taskID) }

    func remove(_ taskID: UUID) {
        touches.removeValue(forKey: taskID)
        repository.remove(for: taskID)
    }

    func record(_ made: [FileTouch], of taskID: UUID) {
        let before = kept(of: taskID)
        var current = before
        for touch in made { current.record(touch) }
        guard current != before else { return }
        touches[taskID] = current
        repository.save(current, for: taskID)
    }

    private func kept(of taskID: UUID) -> FileTouches {
        touches[taskID] ?? repository.load(for: taskID) ?? FileTouches()
    }

    private func updated(_ candidate: Candidate) -> FileTouches {
        let before = kept(of: candidate.id)
        var current = before
        if let claude = candidate.claude {
            if let read = try? claude.reader.fileTouchScan(sessionID: claude.sessionID, previous: current) {
                current = read
                if candidate.spansHarnesses { current.keep(before) }
            }
        }
        for touch in candidate.liveTouches { current.record(touch) }
        touches[candidate.id] = current
        if current != before { repository.save(current, for: candidate.id) }
        return current
    }

    private func key(for path: String) -> FileRepositoryKey {
        if let known = keys[path] { return known }
        let key = resolver.key(for: path)
        if keys.count >= Self.mostPaths { keys.removeAll() }
        keys[path] = key
        return key
    }
}
