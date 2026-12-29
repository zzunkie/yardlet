import Foundation

extension AppModel {
    static let noteRevisionModel = "sonnet"

    func noteModelTitle(_ model: String?, harness: HarnessKind?) -> String? {
        guard let harness, let model else { return nil }
        guard harness == .claudeCode else { return model }
        return modelCatalogs.claudeModels(for: connections.selected(for: harness)).first { $0.value == model }?.name ?? model
    }

    func noteReviser(model: String?, harness: HarnessKind?) -> NoteBook.Reviser {
        let chosen = harness == .claudeCode ? model : nil
        return { [weak self] passage, note, instruction in
            guard let self else { throw CancellationError() }
            return try await self.reviseNotePassage(passage, note: note, instruction: instruction, model: chosen)
        }
    }

    func reviseNotePassage(_ passage: String, note: String, instruction: String,
                           model requested: String?) async throws -> (replacement: String, summary: String) {
        let harness = HarnessKind.claudeCode
        guard let runtime = runtimeSelections.selectedURL(for: harness) else { throw HarnessAdapterError.runtimeNotFound(nil) }
        let executable = await registry.startedExecutable(for: harness, requested: runtime)
        guard ExecutableLookup.current.isProgram(executable) else { throw HarnessAdapterError.runtimeNotFound(executable) }
        let connection = connections.selected(for: harness)
        try connection?.validate(for: harness)
        let model = requested ?? Self.noteRevisionModel
        if let limit = PlanLimit(accountChoice(harness: harness, connection: connection), model: model) { throw limit }
        let answer = try await ClaudeTitleRequest.run(
            executableURL: executable, environment: connection?.environment ?? [:], model: model,
            prompt: NoteRevisionPrompt.prompt(selection: passage, note: note, instruction: instruction),
            systemPrompt: NoteRevisionPrompt.systemPrompt, timeout: .seconds(120),
            read: { try ClaudeTitleRequest.answer(fromOutput: $0, exitCode: $1, errorOutput: $2) })
        guard let revision = NoteRevisionPrompt.parse(answer) else {
            throw HarnessAdapterError.capabilityUnavailable(L10n.format("%@ did not suggest a revision.", harness.displayName))
        }
        return revision
    }
}
