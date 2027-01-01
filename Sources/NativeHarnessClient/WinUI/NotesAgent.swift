import Foundation

@MainActor
struct NotesAgent {
    let model: AppModel

    var harness: HarnessKind? {
        let drafted = model.composerDrafts.home.harness
        return drafted.flatMap { HarnessCatalog.descriptor(for: $0)?.isPrimaryCodingHarness == false ? nil : $0 }
            ?? model.runtimeSelections.newTaskDescriptors.first?.id
    }

    var chosenModel: String? {
        harness.flatMap { harness in
            model.composerDrafts.home.modelChoices[harness].flatMap {
                AppModel.modelOption($0.providerOptions(for: harness), harness: harness)
            }
        }
    }

    var shown: (harness: HarnessKind, name: String)? {
        harness.map { ($0, model.noteModelTitle(chosenModel, harness: $0) ?? $0.displayName) }
    }

    var reviser: NoteBook.Reviser { model.noteReviser(model: chosenModel, harness: harness) }
}
