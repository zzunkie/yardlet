import Foundation
import OSLog

enum SwiftUIUpdateFaults {
    static func messages(since start: Date) throws -> [String] {
        let store = try OSLogStore(scope: .currentProcessIdentifier)
        let ours = NSPredicate(format: "subsystem == %@ AND category == %@", "com.apple.SwiftUI", "Invalid Configuration")
        return try store.getEntries(at: store.position(date: start), matching: ours)
            .compactMap { $0 as? OSLogEntryLog }
            .filter { $0.date >= start }
            .map(\.composedMessage)
            .filter { $0.contains("multiple times per frame") || $0.contains("cycling between duplicate values")
                || $0.contains("during view update") }
    }
}
