import Foundation

struct RemoteComposerTasks {
    private(set) var sending: Set<String> = []
    private var hostNotices: [String: String] = [:]

    func isSending(_ taskID: String?) -> Bool { taskID.map(sending.contains) ?? false }

    mutating func begin(_ taskID: String) { sending.insert(taskID) }

    mutating func end(_ taskID: String) { sending.remove(taskID) }

    mutating func notice(fromHost words: String?, for taskID: String, over standing: String?) -> String? {
        let previous = hostNotices[taskID]
        guard words != previous else { return standing }
        hostNotices[taskID] = words
        return words ?? (standing == previous ? nil : standing)
    }
}
