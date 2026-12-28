import Foundation

struct TaskDeleteConfirmation: Equatable, Identifiable {
    let session: SessionRecord
    var deletesProviderCopy = false

    var id: UUID { session.id }

    var offersProviderCopy: Bool { TaskProviderCopy.canDelete(session.harness) }

    var title: String { L10n.format("Delete “%@”?", session.title) }

    var checkboxTitle: String { L10n.format("Also delete in %@ app", session.harness.displayName) }

    var message: String {
        let harness = session.harness.displayName
        if !offersProviderCopy { return L10n.format("Deletes it from Yardlet only. The conversation stays in %@.", harness) }
        return deletesProviderCopy
            ? L10n.format("Deletes it from Yardlet and the %@ app. This can’t be undone.", harness)
            : L10n.format("Deletes it from Yardlet only. The conversation stays in the %@ app.", harness)
    }

    var providerCopy: TaskProviderCopy { offersProviderCopy && deletesProviderCopy ? .deleted : .kept }
}
