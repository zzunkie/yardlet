import Foundation

struct UnsavedReviewComments {
    struct Place: Hashable {
        let scope: GitDiffScope
        let commit: String?
        let repository: String?
        let section: DiffFileSection

        init(_ review: DiffReviewPreferences, section: DiffFileSection) {
            scope = review.scope
            commit = review.scope == .commit ? review.commit : nil
            repository = review.scope == .lastTurn ? nil : review.repositoryPath
            self.section = section
        }

        func isMissing(from snapshot: DiffSnapshot, of review: DiffReviewPreferences) -> Bool {
            scope != .lastTurn && self == Place(review, section: section) && !snapshot.isTruncated
                && !snapshot.files.contains { $0.path == section.path }
        }
    }

    private var held: [Place: DiffComment] = [:]

    mutating func keep(_ comment: DiffComment?, at place: Place) { held[place] = comment }

    mutating func take(at place: Place) -> DiffComment? { held.removeValue(forKey: place) }

    mutating func add(_ others: UnsavedReviewComments) { held.merge(others.held) { _, new in new } }

    mutating func takeAll() -> UnsavedReviewComments {
        defer { held = [:] }
        return self
    }

    mutating func drop(missingFrom snapshot: DiffSnapshot, of review: DiffReviewPreferences) {
        held = held.filter { !$0.key.isMissing(from: snapshot, of: review) }
    }
}
