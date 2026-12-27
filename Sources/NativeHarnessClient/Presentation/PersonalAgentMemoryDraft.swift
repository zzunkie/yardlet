struct PersonalAgentMemoryDraft: Equatable, Sendable {
    var text: String
    let base: PersonalAgentMemoryFile

    func isBehind(_ file: PersonalAgentMemoryFile) -> Bool { file.failure == nil && file.revision != base.revision }

    func problem(beside file: PersonalAgentMemoryFile) -> PersonalAgentFailure? { isBehind(file) ? .memoryChanged : nil }
}
