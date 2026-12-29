import Foundation
import Observation

@MainActor
final class OpenAnswers {
    struct Draft: Equatable {
        var input: ConversationRequestFormInput
        var index: Int
        var customChosen: Set<String>
    }

    static let shared = OpenAnswers()
    private var kept: [String: [String: Draft]] = [:]
    private var watched: Set<String> = []

    func keep(_ drafts: [String: Draft], of place: String, while isOpen: @escaping @MainActor () -> Bool) {
        guard !drafts.isEmpty, isOpen() else { return }
        kept[place, default: [:]].merge(drafts) { $1 }
        if watched.insert(place).inserted { watch(place, while: isOpen) }
    }

    func take(_ key: String, of place: String) -> Draft? {
        guard let draft = kept[place]?.removeValue(forKey: key) else { return nil }
        if kept[place]?.isEmpty == true { kept[place] = nil }
        return draft
    }

    func retain(of place: String, where stays: (String) -> Bool) {
        guard let drafts = kept[place] else { return }
        let left = drafts.filter { stays($0.key) }
        kept[place] = left.isEmpty ? nil : left
    }

    func holds(_ place: String) -> Bool { kept[place] != nil }

    private func watch(_ place: String, while isOpen: @escaping @MainActor () -> Bool) {
        let stays = kept[place] != nil && withObservationTracking(isOpen) { [weak self] in
            Task { @MainActor in self?.watch(place, while: isOpen) }
        }
        guard !stays else { return }
        kept[place] = nil
        watched.remove(place)
    }
}
