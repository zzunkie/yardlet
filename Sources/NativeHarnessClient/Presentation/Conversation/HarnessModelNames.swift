import Foundation

struct HarnessModelNames: Equatable, Sendable {
    let harness: HarnessKind
    var claude: [HarnessModelOption] = []
    var codex: [CodexModelOption] = []
    var threadModel: String? = nil

    var harnessName: String {
        HarnessCatalog.descriptor(for: harness)?.shortName ?? harness.displayName
    }

    func modelName(_ model: String) -> String {
        if harness == .claudeCode {
            return ClaudeComposerModelProjection.option(for: model, in: claude)?.exactName
                ?? ClaudeComposerModelProjection.displayName(model)
        }
        if harness == .codex, let option = codex.first(where: { $0.model == model || $0.id == model }) {
            return option.displayName
        }
        return model
    }

    func label(model: String?) -> String {
        let reported = model ?? (harness == .codex ? threadModel : nil)
        guard let reported, !reported.isEmpty else { return harnessName }
        return L10n.format("%@ · %@", harnessName, modelName(reported))
    }
}
